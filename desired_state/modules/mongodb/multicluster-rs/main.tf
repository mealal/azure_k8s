# =============================================================================
# MongoDB MultiCluster ReplicaSet — Istio service mesh mode.
#
# No externalAccess, no external domain, no Private DNS. MCK creates per-pod
# <pod>-svc.<ns>.svc.cluster.local Services; Istio multi-primary handles
# cross-cluster resolution and routing via the east-west gateway. The mongodb
# namespace is istio-injected and a DestinationRule disables mTLS for the
# MongoDB wire protocol (applied in the ops-manager module).
#
# OM URL + org ID:
#   - URL:   data.kubernetes_service against the AZ OM external LB.
#   - orgId: external data source running curl with HTTP digest auth (the
#            terraform http provider does not support digest natively).
# =============================================================================

locals {
  mongodb_multicluster_cr = {
    apiVersion = "mongodb.com/v1"
    kind       = "MongoDBMultiCluster"
    metadata = {
      name      = var.rs_name
      namespace = var.namespace
    }
    spec = merge({
      version     = var.mongodb_version
      type        = "ReplicaSet"
      credentials = "${var.rs_name}-credentials"
      opsManager  = { configMapRef = { name = "${var.rs_name}-om-config" } }
      clusterSpecList = [
        {
          clusterName = var.operator_cluster_name
          members     = var.tx_members
          memberConfig = [
            for i in range(var.tx_members) :
            i == 0 ? { priority = "1", votes = 1 } : { priority = "0", votes = 0 }
          ]
        },
        {
          clusterName = var.member_cluster_name
          members     = var.az_members
          memberConfig = [
            for i in range(var.az_members) :
            { priority = "5", votes = 1 }
          ]
        },
      ]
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
  om_protocol = var.enable_tls ? "https" : "http"
  om_port     = var.enable_tls ? 8443 : 8080
  # MCK agents (inside cluster) use internal DNS
  om_url_internal = "${local.om_protocol}://ops-manager-svc.${var.namespace}.svc.cluster.local:${local.om_port}"
  om_url_external = var.om_url != "" ? var.om_url : local.om_url_internal
  # ConfigMap baseUrl: always internal DNS for agents
  om_url = local.om_url_internal
}

# -----------------------------------------------------------------------------
# Org ID discovery — single external data source because the Terraform http
# provider does not implement HTTP digest auth that OM requires.
# -----------------------------------------------------------------------------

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
# RS credentials secret + OM connection ConfigMap in the operator cluster
# -----------------------------------------------------------------------------

resource "kubernetes_secret" "rs_credentials" {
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

resource "kubernetes_config_map" "rs_om_config" {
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
    sslMMSCAConfigMap                      = var.tls_ca_configmap_name
    sslRequireValidMMSServerCertificates   = "true"
  } : {})
}

# -----------------------------------------------------------------------------
# MongoDBMultiCluster CR
# -----------------------------------------------------------------------------

resource "kubectl_manifest" "rs" {
  provider         = kubectl.operator
  yaml_body        = yamlencode(local.mongodb_multicluster_cr)
  wait_for_rollout = false

  # Block until MCK has fully reconciled the RS: pods Running, agents healthy,
  # and crucially — the project + backupConfig registered in OM. The env-level
  # data.external.enable_test_rs_backup depends on this module, so waiting here
  # means the backup-enable script runs against an OM that already knows the
  # cluster, instead of racing the reconciler.
  wait_for {
    field {
      key   = "status.phase"
      value = "Running"
    }
  }

  timeouts {
    create = "30m"
  }

  depends_on = [
    kubernetes_secret.rs_credentials,
    kubernetes_config_map.rs_om_config,
  ]
}

# -----------------------------------------------------------------------------
# Test DB user (SCRAM) — MongoDBUser CRD + password Secret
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
        name = var.rs_name
        namespace = var.namespace
      }
      roles = [
        { db = "admin", name = "readWriteAnyDatabase" },
        { db = "admin", name = "clusterMonitor" },
      ]
    }
  })

  depends_on = [
    kubectl_manifest.rs,
    kubernetes_secret.test_user_password,
  ]
}
