output "resource_group_name" {
  value       = azurerm_resource_group.platform.name
  description = "Platform resource group name (consumed by the AKS module as rgName)."
}

output "location" {
  value = azurerm_resource_group.platform.location
}

output "vnet_id" {
  value = azurerm_virtual_network.platform.id
}

output "vnet_name" {
  value = azurerm_virtual_network.platform.name
}

output "aks_subnet_id" {
  value       = azurerm_subnet.aks_nodes.id
  description = "Subnet ID for AKS node NICs (nodeSNetID in the doc)."
}

output "private_endpoints_subnet_id" {
  value       = azurerm_subnet.private_endpoints.id
  description = "Subnet ID for private endpoints (Key Vault, Storage, Redis)."
}

output "key_vault_id" {
  value       = azurerm_key_vault.platform.id
  description = "Key Vault ID (cmkKvId in the doc)."
}

output "key_vault_name" {
  value = azurerm_key_vault.platform.name
}

output "key_vault_uri" {
  value = azurerm_key_vault.platform.vault_uri
}

output "log_analytics_workspace_id" {
  value       = azurerm_log_analytics_workspace.platform.id
  description = "Log Analytics workspace ID (logAnalyticsWorkspaceId in the doc)."
}

output "appgw_subnet_id" {
  value = azurerm_subnet.appgw.id
}

output "aks_subnet_name" {
  value = azurerm_subnet.aks_nodes.name
}

output "netapp_subnet_id" {
  value = azurerm_subnet.netapp.id
}
