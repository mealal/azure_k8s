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
    spec = {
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
    }
  }
}

# -----------------------------------------------------------------------------
# OM URL discovery + OM admin API key read
# -----------------------------------------------------------------------------

data "kubernetes_service" "om_external" {
  provider = kubernetes.member

  metadata {
    name      = var.om_external_svc_name
    namespace = var.namespace
  }

  # Defer until OM CR has been applied so the MCK-managed external Service
  # exists before we read it. Without this the data source evaluates at plan
  # time and fails with "status is null".
  depends_on = [terraform_data.om_gate]
}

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
  om_url = "http://${data.kubernetes_service.om_external.status[0].load_balancer[0].ingress[0].ip}:${var.om_external_svc_port}"
}

# -----------------------------------------------------------------------------
# Org ID discovery — single external data source because the Terraform http
# provider does not implement HTTP digest auth that OM requires.
# -----------------------------------------------------------------------------

data "external" "om_org" {
  program = ["bash", "${path.module}/scripts/discover_org.sh"]

  query = {
    om_url   = local.om_url
    pub_key  = data.kubernetes_secret.om_admin_key.data["publicKey"]
    priv_key = data.kubernetes_secret.om_admin_key.data["privateKey"]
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

  data = {
    baseUrl     = local.om_url
    orgId       = data.external.om_org.result["org_id"]
    projectName = var.rs_name
  }
}

# -----------------------------------------------------------------------------
# MongoDBMultiCluster CR
# -----------------------------------------------------------------------------

resource "kubectl_manifest" "rs" {
  provider         = kubectl.operator
  yaml_body        = yamlencode(local.mongodb_multicluster_cr)
  wait_for_rollout = false

  depends_on = [
    kubernetes_secret.rs_credentials,
    kubernetes_config_map.rs_om_config,
  ]
}
