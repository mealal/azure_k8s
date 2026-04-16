output "resource_group_name" {
  description = "Resource group holding the Terraform state storage account."
  value       = azurerm_resource_group.tfstate.name
}

output "storage_account_name" {
  description = "Storage account that holds Terraform remote state blobs."
  value       = azurerm_storage_account.tfstate.name
}

output "container_name" {
  description = "Blob container that holds state files."
  value       = azurerm_storage_container.tfstate.name
}

output "backend_init_args" {
  description = "Copy-paste backend args for downstream `terraform init`."
  value = join(" ", [
    "-backend-config=\"resource_group_name=${azurerm_resource_group.tfstate.name}\"",
    "-backend-config=\"storage_account_name=${azurerm_storage_account.tfstate.name}\"",
    "-backend-config=\"container_name=${azurerm_storage_container.tfstate.name}\"",
  ])
}
