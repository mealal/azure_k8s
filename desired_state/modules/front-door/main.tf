# =============================================================================
# Azure Front Door Standard for Ops Manager HA — native providers.
#
# Two per-pod LoadBalancer Services (kubernetes_service in TX and AZ) feed the
# Front Door via azurerm_cdn_frontdoor_* resources. Origin hostnames use the
# Services' assigned external IPs, pulled via data.kubernetes_service so the
# origin is always pinned to the latest LB IP.
# =============================================================================

locals {
  tx_om_pod   = "${var.om_name}-0-0"
  az_om_pod   = "${var.om_name}-1-0"
  tx_svc_name = "${local.tx_om_pod}-svc-external"
  az_svc_name = "${local.az_om_pod}-svc-external"
}

# -----------------------------------------------------------------------------
# 1. Per-pod LoadBalancer Services in both clusters.
# -----------------------------------------------------------------------------

resource "kubernetes_service" "om_tx_external" {
  provider = kubernetes.operator

  metadata {
    name      = local.tx_svc_name
    namespace = var.namespace
    labels    = { "ops-manager-external" = "true" }
  }

  spec {
    type = "LoadBalancer"
    selector = {
      "statefulset.kubernetes.io/pod-name" = local.tx_om_pod
    }
    port {
      name        = "http"
      port        = var.om_port
      target_port = var.om_port
      protocol    = "TCP"
    }
  }
}

resource "kubernetes_service" "om_az_external" {
  provider = kubernetes.member

  metadata {
    name      = local.az_svc_name
    namespace = var.namespace
    labels    = { "ops-manager-external" = "true" }
  }

  spec {
    type = "LoadBalancer"
    selector = {
      "statefulset.kubernetes.io/pod-name" = local.az_om_pod
    }
    port {
      name        = "http"
      port        = var.om_port
      target_port = var.om_port
      protocol    = "TCP"
    }
  }
}

# -----------------------------------------------------------------------------
# 2. Front Door profile + origin group + origins + endpoint + route.
# Origin host IPs come from the LB Service status — Terraform waits for the
# load_balancer.ingress[].ip field to populate via the data source.
# -----------------------------------------------------------------------------

data "kubernetes_service" "om_tx_external" {
  provider = kubernetes.operator

  metadata {
    name      = local.tx_svc_name
    namespace = var.namespace
  }

  depends_on = [kubernetes_service.om_tx_external]
}

data "kubernetes_service" "om_az_external" {
  provider = kubernetes.member

  metadata {
    name      = local.az_svc_name
    namespace = var.namespace
  }

  depends_on = [kubernetes_service.om_az_external]
}

resource "azurerm_cdn_frontdoor_profile" "om" {
  name                = var.profile_name
  resource_group_name = var.resource_group_name
  sku_name            = "Standard_AzureFrontDoor"
}

resource "azurerm_cdn_frontdoor_origin_group" "om" {
  name                     = var.origin_group_name
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.om.id

  load_balancing {
    sample_size                 = 4
    successful_samples_required = 3
    additional_latency_in_milliseconds = 50
  }

  # Health probe disabled. OM returns 303 on all unauthenticated
  # paths; FD treats non-2xx as unhealthy → marks all origins down
  # → returns its own 404. Without a probe, FD assumes origins healthy.
}

resource "azurerm_cdn_frontdoor_origin" "tx" {
  name                           = "tx-om"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.om.id
  enabled                        = true
  host_name                      = data.kubernetes_service.om_tx_external.status[0].load_balancer[0].ingress[0].ip
  http_port                      = var.om_port
  https_port                     = 443
  origin_host_header             = data.kubernetes_service.om_tx_external.status[0].load_balancer[0].ingress[0].ip
  priority                       = 1
  weight                         = 500
  certificate_name_check_enabled = false
}

resource "azurerm_cdn_frontdoor_origin" "az" {
  name                           = "az-om"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.om.id
  enabled                        = true
  host_name                      = data.kubernetes_service.om_az_external.status[0].load_balancer[0].ingress[0].ip
  http_port                      = var.om_port
  https_port                     = 443
  origin_host_header             = data.kubernetes_service.om_az_external.status[0].load_balancer[0].ingress[0].ip
  priority                       = 1
  weight                         = 500
  certificate_name_check_enabled = false
}

resource "azurerm_cdn_frontdoor_endpoint" "om" {
  name                     = var.endpoint_name
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.om.id
  enabled                  = true
}

resource "azurerm_cdn_frontdoor_route" "om" {
  name                          = var.route_name
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.om.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.om.id
  cdn_frontdoor_origin_ids = [
    azurerm_cdn_frontdoor_origin.tx.id,
    azurerm_cdn_frontdoor_origin.az.id,
  ]

  supported_protocols    = ["Http", "Https"]
  patterns_to_match      = ["/*"]
  forwarding_protocol    = "HttpOnly"
  https_redirect_enabled = false
  link_to_default_domain = true
}
