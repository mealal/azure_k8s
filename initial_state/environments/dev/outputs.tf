output "aks_name" {
  value = module.aks.aks_name
}

output "aks_id" {
  value = module.aks.aks_id
}

output "fqdn" {
  value = module.aks.fqdn
}

output "oidc_issuer_url" {
  value = module.aks.oidc_issuer_url
}

output "kube_admin_config_raw" {
  description = "Run: terraform output -raw kube_admin_config_raw > ~/.kube/config-poc-dev"
  value       = module.aks.kube_admin_config_raw
  sensitive   = true
}

output "provisioner_kubeconfig_id" {
  value = module.provisioner.kubeconfig_id
}

output "provisioner_kubeconfig_path" {
  value = module.provisioner.kubeconfig_path
}

output "mongodb_operator_namespace" {
  value = module.mongodb_operator.operator_namespace
}

output "mongodb_operator_chart_version" {
  value = module.mongodb_operator.operator_chart_version
}

output "ops_manager_namespace" {
  value = module.mongodb_ops_manager.namespace
}

output "ops_manager_admin_username" {
  value = module.mongodb_ops_manager.admin_username
}

output "ops_manager_admin_password" {
  description = "Run: terraform output -raw ops_manager_admin_password"
  value       = module.mongodb_ops_manager.admin_password
  sensitive   = true
}

output "ops_manager_ui_command" {
  value = module.mongodb_ops_manager.ui_port_forward_command
}

output "mongodb_cluster_name" {
  value = module.mongodb_cluster.cluster_name
}

output "mongodb_namespace" {
  value = module.mongodb_cluster.namespace
}

output "mongodb_service_fqdn" {
  value = module.mongodb_cluster.service_fqdn
}

output "mongodb_username" {
  value = module.mongodb_cluster.mongodb_username
}

output "mongodb_user_password" {
  description = "Run: terraform output -raw mongodb_user_password"
  value       = module.mongodb_cluster.mongodb_user_password
  sensitive   = true
}

output "mongodb_connection_string" {
  description = "Run: terraform output -raw mongodb_connection_string"
  value       = module.mongodb_cluster.connection_string_internal
  sensitive   = true
}

output "mongodb_ca_cert" {
  description = "Run: terraform output -raw mongodb_ca_cert > ca.crt"
  value       = module.mongodb_cluster.ca_cert_pem
}
