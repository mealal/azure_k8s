# =============================================================================
# MongoDB Multi-Cluster Sharded Cluster — Istio service mesh mode.
#
# Uses the MongoDB CRD with `type: ShardedCluster, topology: MultiCluster`.
# Three sections — shard, configSrv, mongos — each carries its own
# clusterSpecList. Inter-pod traffic is via <pod>-svc.<ns>.svc.cluster.local
# resolved cross-cluster by the same Istio multi-primary mesh that the
# multicluster-rs module relies on.
#
# OM linkage and TLS plumbing are identical to multicluster-rs: this module
# expects the ops-manager module to have already created the cert Secret and
# CA ConfigMap matching `var.rs_name`.
# =============================================================================

locals {
  # Shared memberConfig blocks — same DR pattern as the RS module.
  tx_dr_member_config = [
    for i in range(var.tx_shard_members) :
    i == 0 ? { priority = "1", votes = 1 } : { priority = "0", votes = 0 }
  ]
  az_dr_member_config = [
    for i in range(var.az_shard_members) :
    { priority = "5", votes = 1 }
  ]

  tx_cfg_member_config = [
    for i in range(var.tx_config_members) :
    i == 0 ? { priority = "1", votes = 1 } : { priority = "0", votes = 0 }
  ]
  az_cfg_member_config = [
    for i in range(var.az_config_members) :
    { priority = "5", votes = 1 }
  ]

  sharded_cr = {
    apiVersion = "mongodb.com/v1"
    kind       = "MongoDB"
    metadata = {
      name      = var.rs_name
      namespace = var.namespace
    }
    spec = merge({
      version     = var.mongodb_version
      type        = "ShardedCluster"
      topology    = "MultiCluster"
      shardCount  = var.shard_count
      credentials = "${var.rs_name}-credentials"
      opsManager  = { configMapRef = { name = "${var.rs_name}-om-config" } }

      # Per-shard topology applies to every shard.
      shard = {
        clusterSpecList = [
          {
            clusterName  = var.operator_cluster_name
            members      = var.tx_shard_members
            memberConfig = local.tx_dr_member_config
          },
          {
            clusterName  = var.member_cluster_name
            members      = var.az_shard_members
            memberConfig = local.az_dr_member_config
          },
        ]
      }

      configSrv = {
        clusterSpecList = [
          {
            clusterName  = var.operator_cluster_name
            members      = var.tx_config_members
            memberConfig = local.tx_cfg_member_config
          },
          {
            clusterName  = var.member_cluster_name
            members      = var.az_config_members
            memberConfig = local.az_cfg_member_config
          },
        ]
      }

      mongos = {
        clusterSpecList = [
          {
            clusterName = var.operator_cluster_name
            members     = var.tx_mongos_count
          },
          {
            clusterName = var.member_cluster_name
            members     = var.az_mongos_count
          },
        ]
      }
    }, jsondecode(var.enable_tls ? jsonencode({
      security = {
        certsSecretPrefix = var.tls_cert_prefix
        tls               = { ca = var.tls_ca_configmap_name }
        authentication    = { enabled = true, modes = ["SCRAM"] }
      }
    }) : jsonencode({
      security = {
        authentication = { enabled = true, modes = ["SCRAM"] }
      }
    })))
  }
}

# -----------------------------------------------------------------------------
# OM URL discovery + OM admin API key read
# -----------------------------------------------------------------------------

resource "terraform_data" "om_gate" {
  input = var.om_applied_anchor
}

data "kubernetes_secret" "om_admin_key" {
  provider = kubernetes.operator

  metadata {
    name      = var.om_api_key_secret_name
    namespace = var.namespace
  }

  depends_on = [terraform_data.om_gate]
}

locals {
  om_protocol     = var.enable_tls ? "https" : "http"
  om_port         = var.enable_tls ? 8443 : 8080
  om_url_internal = "${local.om_protocol}://ops-manager-svc.${var.namespace}.svc.cluster.local:${local.om_port}"
  om_url_external = var.om_url != "" ? var.om_url : local.om_url_internal
  om_url          = local.om_url_internal
}

data "external" "om_org" {
  program = ["bash", "${path.module}/scripts/discover_org.sh"]

  query = {
    om_url     = var.om_url != "" ? var.om_url : local.om_url_external
    pub_key    = data.kubernetes_secret.om_admin_key.data["publicKey"]
    priv_key   = data.kubernetes_secret.om_admin_key.data["privateKey"]
    tls_verify = var.enable_tls ? "false" : ""
  }
}

# -----------------------------------------------------------------------------
# Credentials secret + OM connection ConfigMap in the operator cluster
# -----------------------------------------------------------------------------

resource "kubernetes_secret" "credentials" {
  provider = kubernetes.operator

  metadata {
    name      = "${var.rs_name}-credentials"
    namespace = var.namespace
  }

  data = {
    publicKey  = data.kubernetes_secret.om_admin_key.data["publicKey"]
    privateKey = data.kubernetes_secret.om_admin_key.data["privateKey"]
  }
}

resource "kubernetes_config_map" "om_config" {
  provider = kubernetes.operator

  metadata {
    name      = "${var.rs_name}-om-config"
    namespace = var.namespace
  }

  data = merge({
    baseUrl     = local.om_url
    orgId       = data.external.om_org.result["org_id"]
    projectName = var.rs_name
  }, var.enable_tls ? {
    sslMMSCAConfigMap                    = var.tls_ca_configmap_name
    sslRequireValidMMSServerCertificates = "true"
  } : {})
}

# -----------------------------------------------------------------------------
# MongoDB ShardedCluster CR (multi-cluster topology)
# -----------------------------------------------------------------------------

resource "kubectl_manifest" "sharded" {
  provider         = kubectl.operator
  yaml_body        = yamlencode(local.sharded_cr)
  wait_for_rollout = false

  # Block until MCK fully reconciles every section: shards + config + mongos
  # all running. Sharded clusters take longer than ReplicaSets — config server
  # initiates first, then shards register with it, then mongos comes up.
  wait_for {
    field {
      key   = "status.phase"
      value = "Running"
    }
  }

  timeouts {
    create = "60m"
  }

  depends_on = [
    kubernetes_secret.credentials,
    kubernetes_config_map.om_config,
  ]
}

# -----------------------------------------------------------------------------
# Test DB user (SCRAM)
# -----------------------------------------------------------------------------

resource "random_password" "test_user" {
  count   = var.create_test_user ? 1 : 0
  length  = 24
  special = false
}

resource "kubernetes_secret" "test_user_password" {
  count    = var.create_test_user ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "${var.rs_name}-test-user-password"
    namespace = var.namespace
  }

  data = {
    password = random_password.test_user[0].result
  }
}

resource "kubectl_manifest" "test_user" {
  count    = var.create_test_user ? 1 : 0
  provider = kubectl.operator

  yaml_body = yamlencode({
    apiVersion = "mongodb.com/v1"
    kind       = "MongoDBUser"
    metadata = {
      name      = "${var.rs_name}-test-user"
      namespace = var.namespace
    }
    spec = {
      username = "testuser"
      db       = "admin"
      passwordSecretKeyRef = {
        name = "${var.rs_name}-test-user-password"
        key  = "password"
      }
      mongodbResourceRef = {
        name      = var.rs_name
        namespace = var.namespace
      }
      roles = [
        { db = "admin", name = "readWriteAnyDatabase" },
        { db = "admin", name = "clusterMonitor" },
      ]
    }
  })

  depends_on = [
    kubectl_manifest.sharded,
    kubernetes_secret.test_user_password,
  ]
}
