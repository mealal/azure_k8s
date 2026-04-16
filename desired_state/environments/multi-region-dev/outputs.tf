output "aks_az_name" {
  value = module.aks_az.aks_name
}

output "aks_az_fqdn" {
  value = module.aks_az.fqdn
}

output "aks_az_kube_config_raw" {
  description = "Run: terraform output -raw aks_az_kube_config_raw > ~/.kube/config-poc-az"
  value       = module.aks_az.kube_admin_config_raw
  sensitive   = true
}

output "aks_tx_name" {
  value = module.aks_tx.aks_name
}

output "aks_tx_fqdn" {
  value = module.aks_tx.fqdn
}

output "aks_tx_kube_config_raw" {
  description = "Run: terraform output -raw aks_tx_kube_config_raw > ~/.kube/config-poc-tx"
  value       = module.aks_tx.kube_admin_config_raw
  sensitive   = true
}

output "provisioner_az_kubeconfig_path" {
  value = module.provisioner_az.kubeconfig_path
}

output "provisioner_tx_kubeconfig_path" {
  value = module.provisioner_tx.kubeconfig_path
}

output "istio_az_kubeconfig_path" {
  value = module.istio_multicluster.az_kubeconfig_path
}

output "istio_tx_kubeconfig_path" {
  value = module.istio_multicluster.tx_kubeconfig_path
}

output "mongodb_operator_namespace" {
  value = module.mongodb_multicluster_operator.operator_namespace
}

output "mongodb_mc_secret_name" {
  value = module.mongodb_multicluster_operator.mc_secret_name
}

output "ops_manager_name" {
  value = module.ops_manager.om_name
}

output "ops_manager_namespace" {
  value = module.ops_manager.om_namespace
}

output "frontdoor_hostname" {
  description = "Public FQDN of the Front Door endpoint."
  value       = module.front_door.frontdoor_hostname
}

output "frontdoor_profile_name" {
  description = "Front Door profile name."
  value       = module.front_door.profile_name
}

output "test_rs_name" {
  description = "Name of the multi-cluster test ReplicaSet."
  value       = module.test_rs.rs_name
}

output "test_rs_namespace" {
  description = "Namespace of the test ReplicaSet."
  value       = module.test_rs.rs_namespace
}

output "az_node_ip" {
  description = "AZ cluster node IP used as next-hop for cross-cluster pod routing."
  value       = local.az_node_ip
}

output "tx_node_ip" {
  description = "TX cluster node IP used as next-hop for cross-cluster pod routing."
  value       = local.tx_node_ip
}
