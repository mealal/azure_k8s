
# =============================================================================
# MongoDB Kubernetes Operator (MCK) — native helm_release of the
# mongodb/mongodb-kubernetes chart.
# =============================================================================

resource "helm_release" "operator" {
  name             = "mongodb-kubernetes"
  repository       = "https://mongodb.github.io/helm-charts"
  chart            = "mongodb-kubernetes"
  version          = var.operator_chart_version
  namespace        = var.operator_namespace
  create_namespace = var.create_namespace
  wait             = true
  timeout          = 600

  set {
    name  = "operator.watchNamespace"
    value = var.watch_namespaces
  }
}
