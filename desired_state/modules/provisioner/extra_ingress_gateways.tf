# =============================================================================
# Extra Istio ingress gateways — zero or more additional helm_release copies
# of the vendored gateway chart. Each isolates a traffic class to its own LB.
# =============================================================================

locals {
  extra_gateways_by_name = { for gw in var.extra_ingress_gateways : gw.name => gw }
}

resource "helm_release" "extra_ingress_gateway" {
  for_each = local.extra_gateways_by_name

  name             = each.key
  chart            = local.istio_chart_gateway
  namespace        = each.value.namespace
  create_namespace = true
  wait             = true
  timeout          = 600

  set {
    name  = "autoscaling.minReplicas"
    value = each.value.min_replica_count
  }

  dynamic "set" {
    for_each = each.value.lb_pip_id != "" ? [1] : []
    content {
      name  = "service.annotations.service\\.beta\\.kubernetes\\.io/azure-pip-name"
      value = basename(each.value.lb_pip_id)
    }
  }
  dynamic "set" {
    for_each = each.value.lb_pip_id != "" ? [1] : []
    content {
      name  = "service.annotations.service\\.beta\\.kubernetes\\.io/azure-load-balancer-resource-group"
      value = each.value.azure_pip_rg
    }
  }

  depends_on = [helm_release.istio_ingress]

  lifecycle {
    precondition {
      condition     = each.value.lb_pip_id == "" || each.value.azure_pip_rg != ""
      error_message = "extra_ingress_gateways entry '${each.key}': azure_pip_rg required when lb_pip_id is set."
    }
  }
}
