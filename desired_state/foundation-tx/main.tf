# =============================================================================
# Foundation stack — Texas region (southcentralus)
#
# Mirrors initial_state/foundation/ but for Texas, with non-overlapping CIDRs.
# Same conventions: rg-<prefix>-<region_short>, vnet-<prefix>-<region_short>,
# kv-<prefix>-<region_short>-<rand5>, law-<prefix>-<region_short>.
#
# Owns:
#   - Resource group for Texas AKS + supporting infra
#   - VNet with one subnet for AKS nodes and one for private endpoints
#   - Key Vault (per-region; can hold region-specific certs/keys later)
#   - Log Analytics workspace (consumed by Texas AKS oms_agent)
#
# Does NOT own:
#   - VNet peering — see ../peering/ (separate stack so it can depend on
#     both foundation-az and foundation-tx outputs).
# =============================================================================

data "azurerm_client_config" "current" {}

locals {
  base = "${var.prefix}-${var.region_short}"
  tags = merge(var.tags, {
    region      = var.location
    region_tag  = var.region_short
    environment = var.environment
    prefix      = var.prefix
  })
}

resource "azurerm_resource_group" "platform" {
  name     = "rg-${local.base}"
  location = var.location
  tags     = local.tags
}

# -----------------------------------------------------------------------------
# Networking
# -----------------------------------------------------------------------------

resource "azurerm_virtual_network" "platform" {
  name                = "vnet-${local.base}"
  location            = azurerm_resource_group.platform.location
  resource_group_name = azurerm_resource_group.platform.name
  address_space       = var.vnet_address_space
  tags                = local.tags
}

resource "azurerm_subnet" "aks_nodes" {
  name                 = "snet-${local.base}-aks"
  resource_group_name  = azurerm_resource_group.platform.name
  virtual_network_name = azurerm_virtual_network.platform.name
  address_prefixes     = [var.aks_subnet_cidr]
}

resource "azurerm_subnet" "private_endpoints" {
  name                 = "snet-${local.base}-pe"
  resource_group_name  = azurerm_resource_group.platform.name
  virtual_network_name = azurerm_virtual_network.platform.name
  address_prefixes     = [var.pe_subnet_cidr]
}

resource "azurerm_subnet" "appgw" {
  name                 = "snet-${local.base}-appgw"
  resource_group_name  = azurerm_resource_group.platform.name
  virtual_network_name = azurerm_virtual_network.platform.name
  address_prefixes     = [var.appgw_subnet_cidr]
}

resource "azurerm_subnet" "netapp" {
  name                 = "snet-${local.base}-netapp"
  resource_group_name  = azurerm_resource_group.platform.name
  virtual_network_name = azurerm_virtual_network.platform.name
  address_prefixes     = [var.netapp_subnet_cidr]

  delegation {
    name = "netapp"
    service_delegation {
      name    = "Microsoft.Netapp/volumes"
      actions = ["Microsoft.Network/networkinterfaces/*", "Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# -----------------------------------------------------------------------------
# Log Analytics
# -----------------------------------------------------------------------------

resource "azurerm_log_analytics_workspace" "platform" {
  name                = "law-${local.base}"
  location            = azurerm_resource_group.platform.location
  resource_group_name = azurerm_resource_group.platform.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

# -----------------------------------------------------------------------------
# Key Vault
# -----------------------------------------------------------------------------

resource "random_string" "kv_suffix" {
  length  = 5
  upper   = false
  special = false
  numeric = true
}

resource "azurerm_key_vault" "platform" {
  name                = "kv-${local.base}-${random_string.kv_suffix.result}"
  location            = azurerm_resource_group.platform.location
  resource_group_name = azurerm_resource_group.platform.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  enabled_for_disk_encryption     = true
  enabled_for_deployment          = false
  enabled_for_template_deployment = false
  purge_protection_enabled        = true
  soft_delete_retention_days      = 7

  rbac_authorization_enabled    = true
  public_network_access_enabled = true

  tags = local.tags
}

resource "azurerm_role_assignment" "kv_admin_self" {
  scope                = azurerm_key_vault.platform.id
  role_definition_name = "Key Vault Administrator"
  principal_id         = data.azurerm_client_config.current.object_id
}
