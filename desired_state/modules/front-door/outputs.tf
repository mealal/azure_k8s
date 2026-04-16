output "frontdoor_hostname" {
  description = "Public FQDN of the Front Door endpoint (includes the AFD-assigned unique suffix)."
  value       = azurerm_cdn_frontdoor_endpoint.om.host_name
}

output "profile_name" {
  description = "Front Door profile name."
  value       = azurerm_cdn_frontdoor_profile.om.name
}
