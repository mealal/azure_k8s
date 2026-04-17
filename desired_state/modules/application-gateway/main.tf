# =============================================================================
# Azure Application Gateway — OM regional endpoint with self-signed CA trust.
#
# Unlike Front Door, App Gateway supports custom trusted root certificates
# for backend HTTPS connections. Each region gets its own App Gateway
# targeting the local OM pod's LoadBalancer IP.
# =============================================================================

# Generate PKCS12 from PEM cert+key for App Gateway ssl_certificate
data "external" "pfx" {
  program = ["bash", "${path.module}/scripts/gen_pfx.sh"]

  query = {
    cert = var.frontend_cert_pem
    key  = var.frontend_key_pem
  }
}

locals {
  pfx_base64 = data.external.pfx.result["pfx"]
}

resource "azurerm_public_ip" "appgw" {
  name                = "${var.name}-pip"
  resource_group_name = var.resource_group_name
  location            = var.location
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = var.name
  tags                = var.tags
}

resource "azurerm_application_gateway" "om" {
  name                = var.name
  resource_group_name = var.resource_group_name
  location            = var.location
  tags                = var.tags

  sku {
    name     = "Standard_v2"
    tier     = "Standard_v2"
    capacity = 1
  }

  gateway_ip_configuration {
    name      = "gateway-ip"
    subnet_id = var.subnet_id
  }

  frontend_ip_configuration {
    name                 = "frontend"
    public_ip_address_id = azurerm_public_ip.appgw.id
  }

  frontend_port {
    name = "https"
    port = 443
  }

  ssl_certificate {
    name     = "frontend-cert"
    data     = local.pfx_base64
    password = ""
  }

  trusted_root_certificate {
    name = "om-ca"
    data = base64encode(var.ca_cert_pem)
  }

  backend_address_pool {
    name  = "om-pool"
    ip_addresses = [var.backend_ip]
  }

  backend_http_settings {
    name                  = "om-https"
    cookie_based_affinity = "Disabled"
    port                  = var.backend_port
    protocol              = "Https"
    request_timeout       = 30
    trusted_root_certificate_names = ["om-ca"]
    host_name             = "ops-manager-svc.mongodb.svc.cluster.local"
  }

  # HTTPS only — no HTTP listener
  http_listener {
    name                           = "https-listener"
    frontend_ip_configuration_name = "frontend"
    frontend_port_name             = "https"
    protocol                       = "Https"
    ssl_certificate_name           = "frontend-cert"
  }

  request_routing_rule {
    name                       = "om-rule"
    priority                   = 1
    rule_type                  = "Basic"
    http_listener_name         = "https-listener"
    backend_address_pool_name  = "om-pool"
    backend_http_settings_name = "om-https"
  }

  probe {
    name                = "om-health"
    protocol            = "Https"
    path                = "/"
    host                = "ops-manager-svc.mongodb.svc.cluster.local"
    interval            = 30
    timeout             = 30
    unhealthy_threshold = 3
    match {
      status_code = ["200-399"]
    }
  }
}
