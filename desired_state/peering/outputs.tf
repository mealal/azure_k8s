output "az_to_tx_peering_id" {
  description = "Peering resource ID in the AZ-side VNet."
  value       = azurerm_virtual_network_peering.az_to_tx.id
}

output "tx_to_az_peering_id" {
  description = "Peering resource ID in the TX-side VNet."
  value       = azurerm_virtual_network_peering.tx_to_az.id
}
