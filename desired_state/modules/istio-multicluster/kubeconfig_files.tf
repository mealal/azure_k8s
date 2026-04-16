# =============================================================================
# Optional kubeconfig files on disk for ad-hoc operator use (kubectl/helm from
# a terminal). Terraform itself does not consume these — all in-module work
# uses the provider aliases passed in from the root stack.
# =============================================================================

resource "local_sensitive_file" "az_kubeconfig" {
  filename = local.az_kubeconfig
  content  = var.az_kube_admin_config_raw
}

resource "local_sensitive_file" "tx_kubeconfig" {
  filename = local.tx_kubeconfig
  content  = var.tx_kube_admin_config_raw
}
