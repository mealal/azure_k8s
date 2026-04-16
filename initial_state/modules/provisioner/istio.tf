# =============================================================================
# Istio install via native helm_release resources against the vendored charts.
#
# Three releases: istio-base (CRDs), istiod (control plane), istio-ingress
# (gateway). Mesh-level ConfigMap follows via kubectl_manifest because the CRDs
# aren't needed for it — it's a plain core/v1 ConfigMap.
# =============================================================================

locals {
  istio_chart_base    = "${path.module}/charts/base"
  istio_chart_istiod  = "${path.module}/charts/istiod"
  istio_chart_gateway = "${path.module}/charts/gateway"
  istio_configmap     = "${path.module}/files/istio-configmap.yml"
}

resource "helm_release" "istio_base" {
  count = var.enable_istio ? 1 : 0

  name      = "istio-base"
  chart     = local.istio_chart_base
  namespace = "istio-system"
  # helm_release will create the namespace if missing.
  create_namespace = true
  wait             = true
  timeout          = 300
}

resource "helm_release" "istiod" {
  count = var.enable_istio ? 1 : 0

  name      = "istiod"
  chart     = local.istio_chart_istiod
  namespace = "istio-system"
  wait      = true
  timeout   = 600

  set {
    name  = "autoscaleMin"
    value = var.istio_min_replica_count
  }

  depends_on = [helm_release.istio_base]
}

resource "helm_release" "istio_ingress" {
  count = var.enable_istio ? 1 : 0

  name      = "istio-ingress"
  chart     = local.istio_chart_gateway
  namespace = "istio-system"
  wait      = true
  timeout   = 600

  set {
    name  = "autoscaling.minReplicas"
    value = var.istio_min_replica_count
  }

  # Optional: bind to a pre-created Azure public IP via annotations.
  dynamic "set" {
    for_each = var.istio_lb_pip_id != "" ? [1] : []
    content {
      name  = "service.annotations.service\\.beta\\.kubernetes\\.io/azure-pip-name"
      value = basename(var.istio_lb_pip_id)
    }
  }
  dynamic "set" {
    for_each = var.istio_lb_pip_id != "" ? [1] : []
    content {
      name  = "service.annotations.service\\.beta\\.kubernetes\\.io/azure-load-balancer-resource-group"
      value = var.azure_public_ip_rg
    }
  }

  depends_on = [helm_release.istiod]
}

resource "kubectl_manifest" "istio_configmap" {
  count     = var.enable_istio ? 1 : 0
  yaml_body = file(local.istio_configmap)

  depends_on = [helm_release.istiod]
}
