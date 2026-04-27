output "rs_name" {
  description = "Name of the MongoDBMultiCluster resource."
  value       = var.rs_name
}

output "rs_namespace" {
  description = "Kubernetes namespace where the RS is deployed."
  value       = var.namespace
}

