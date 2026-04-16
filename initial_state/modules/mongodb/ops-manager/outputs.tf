output "ops_manager_id" {
  description = "ID of the kubectl_manifest that reconciled the OpsManager CR. Use as a depends_on token for downstream MongoDB clusters."
  value       = kubectl_manifest.ops_manager.id
}

output "namespace" {
  value = var.namespace
}

output "om_name" {
  value = var.om_name
}

output "admin_username" {
  value = var.admin_username
}

output "admin_password" {
  description = "Generated (or supplied) Ops Manager admin password. Use `terraform output -raw admin_password` to retrieve."
  value       = local.effective_password
  sensitive   = true
}

output "ui_port_forward_command" {
  description = "Run this in a separate shell to access the OM UI on http://localhost:8080"
  value       = "kubectl -n ${var.namespace} port-forward svc/${var.om_name}-svc 8080:8080"
}
