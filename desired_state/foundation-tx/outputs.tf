output "resource_group_name" {
  value = azurerm_resource_group.platform.name
}

output "location" {
  value = azurerm_resource_group.platform.location
}

output "region_short" {
  value = var.region_short
}

output "vnet_id" {
  value = azurerm_virtual_network.platform.id
}

output "vnet_name" {
  value = azurerm_virtual_network.platform.name
}

output "vnet_address_space" {
  value = azurerm_virtual_network.platform.address_space
}

output "aks_subnet_id" {
  value = azurerm_subnet.aks_nodes.id
}

output "private_endpoints_subnet_id" {
  value = azurerm_subnet.private_endpoints.id
}

output "key_vault_id" {
  value = azurerm_key_vault.platform.id
}

output "key_vault_name" {
  value = azurerm_key_vault.platform.name
}

output "key_vault_uri" {
  value = azurerm_key_vault.platform.vault_uri
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.platform.id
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
