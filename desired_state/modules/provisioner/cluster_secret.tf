# =============================================================================
# Cluster-wide ACR pull secret + CronJob that replicates it into every
# non-system namespace.
# =============================================================================

locals {
  dockerconfigjson = jsonencode({
    auths = {
      "${var.acr_name}.azurecr.io" = {
        username = var.acr_username
        password = var.acr_password
        auth     = base64encode("${var.acr_username}:${var.acr_password}")
      }
    }
  })
}

resource "kubernetes_secret" "acrpull" {
  count = var.enable_cluster_secret ? 1 : 0

  type = "kubernetes.io/dockerconfigjson"

  metadata {
    name      = "acrpull"
    namespace = "default"
  }

  data = {
    ".dockerconfigjson" = local.dockerconfigjson
  }
}

# CronJob from files/copy-acrpull.yaml (plain K8s manifest, no CRDs).
resource "kubectl_manifest" "copy_acrpull" {
  count     = var.enable_cluster_secret ? 1 : 0
  yaml_body = file("${path.module}/files/copy-acrpull.yaml")

  depends_on = [kubernetes_secret.acrpull]
}
