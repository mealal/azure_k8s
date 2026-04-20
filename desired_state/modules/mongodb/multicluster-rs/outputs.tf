output "rs_name" {
  description = "Name of the MongoDBMultiCluster resource."
  value       = var.rs_name
}

output "rs_namespace" {
  description = "Kubernetes namespace where the RS is deployed."
  value       = var.namespace
}

output "om_org_id" {
  description = "OM organization ID discovered during deploy."
  value       = data.external.om_org.result["org_id"]
}
