# =============================================================================
# Cross-cluster remote secrets
#
# Each istiod needs a kubeconfig secret for the peer cluster so it can watch
# that cluster's endpoints. We build the Secret natively from the peer's raw
# admin kubeconfig (passed as a module input). CRLF stripping (needed because
# az aks get-credentials emits \r\n on Windows and istiod's YAML parser
# rejects the \r) is done inline via replace().
# =============================================================================

locals {
  az_kubeconfig_clean = replace(var.az_kube_admin_config_raw, "\r", "")
  tx_kubeconfig_clean = replace(var.tx_kube_admin_config_raw, "\r", "")
}

# In AZ cluster: remote secret pointing to TX.
resource "kubernetes_secret" "remote_tx_in_az" {
  provider = kubernetes.az

  metadata {
    name      = "istio-remote-secret-${var.tx_cluster_name}"
    namespace = "istio-system"
    annotations = {
      "networking.istio.io/cluster" = var.tx_cluster_name
    }
    labels = {
      "istio/multiCluster" = "true"
    }
  }

  data = {
    (var.tx_cluster_name) = local.tx_kubeconfig_clean
  }

  depends_on = [helm_release.istiod_az, helm_release.istiod_tx]
}

# In TX cluster: remote secret pointing to AZ.
resource "kubernetes_secret" "remote_az_in_tx" {
  provider = kubernetes.tx

  metadata {
    name      = "istio-remote-secret-${var.az_cluster_name}"
    namespace = "istio-system"
    annotations = {
      "networking.istio.io/cluster" = var.az_cluster_name
    }
    labels = {
      "istio/multiCluster" = "true"
    }
  }

  data = {
    (var.az_cluster_name) = local.az_kubeconfig_clean
  }

  depends_on = [helm_release.istiod_az, helm_release.istiod_tx]
}
