# =============================================================================
# KEDA — installed via the official kedacore/keda Helm chart.
# =============================================================================

resource "helm_release" "keda" {
  count = var.enable_keda ? 1 : 0

  name             = "keda"
  repository       = "https://kedacore.github.io/charts"
  chart            = "keda"
  version          = var.keda_version
  namespace        = var.keda_namespace
  create_namespace = true
  wait             = true
  timeout          = 300
}
