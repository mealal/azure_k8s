output "public_ip" {
  value = azurerm_public_ip.appgw.ip_address
}

output "public_ip_id" {
  value = azurerm_public_ip.appgw.id
}

output "id" {
  value = azurerm_application_gateway.om.id
}
