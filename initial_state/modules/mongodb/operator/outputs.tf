output "operator_id" {
  description = "ID of the operator helm_release. Use as a depends_on anchor for downstream MongoDB modules (ops-manager, cluster)."
  value       = helm_release.operator.id
}

output "operator_namespace" {
  value = var.operator_namespace
}

output "operator_chart_version" {
  value = var.operator_chart_version
}
