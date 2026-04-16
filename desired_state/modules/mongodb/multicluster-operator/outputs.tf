output "operator_namespace" {
  description = "Namespace where MCK operator was installed (used by downstream OM/cluster modules)."
  value       = var.operator_namespace
}

output "operator_id" {
  description = "Opaque anchor ID — depend on this to sequence resources after the operator is ready."
  value       = helm_release.operator.id
}

output "mc_secret_name" {
  description = "Name of the multi-cluster kubeconfig secret in the operator namespace."
  value       = var.kubeconfig_secret_name
}
