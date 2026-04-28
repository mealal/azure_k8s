output "rs_name" {
  description = "Name of the MongoDB sharded cluster resource."
  value       = var.rs_name
}

output "rs_namespace" {
  description = "Kubernetes namespace where the sharded cluster is deployed."
  value       = var.namespace
}
