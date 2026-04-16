output "az_to_tx_peering_id" {
  value = azurerm_virtual_network_peering.az_to_tx.id
}

output "tx_to_az_peering_id" {
  value = azurerm_virtual_network_peering.tx_to_az.id
}

output "az_vnet_address_space" {
  value = data.terraform_remote_state.az.outputs.vnet_id != "" ? "10.40.0.0/16" : "(unknown)"
}

output "tx_vnet_address_space" {
  value = data.terraform_remote_state.tx.outputs.vnet_address_space
}
