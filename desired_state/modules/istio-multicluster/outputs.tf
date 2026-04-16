output "az_kubeconfig_path" {
  description = "Path to the Arizona cluster kubeconfig written by this module."
  value       = local.az_kubeconfig
}

output "tx_kubeconfig_path" {
  description = "Path to the Texas cluster kubeconfig written by this module."
  value       = local.tx_kubeconfig
}
