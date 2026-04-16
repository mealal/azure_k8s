output "om_name" {
  description = "Name of the OpsManager custom resource."
  value       = var.om_name
}

output "om_namespace" {
  description = "Namespace where OpsManager is deployed."
  value       = var.namespace
}

output "om_id" {
  description = "Opaque anchor ID — depend on this to sequence resources after OM CR applied."
  value       = kubectl_manifest.ops_manager.id
}

