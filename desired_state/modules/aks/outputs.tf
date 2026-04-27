# =============================================================================
# AKS module outputs — §9
# =============================================================================

# -----------------------------------------------------------------------------
# Cluster connectivity
#
# AKS exposes two kubeconfig blocks:
#   - kube_admin_config — only populated when AAD admin groups are configured
#   - kube_config       — always populated for non-AAD or AAD-with-local-accounts
# We try the admin block first and fall back to the regular one so the outputs
# work in both modes without conditional logic in the caller.
# -----------------------------------------------------------------------------

locals {
  effective_kube_config = try(
    azurerm_kubernetes_cluster.aks.kube_admin_config[0],
    azurerm_kubernetes_cluster.aks.kube_config[0],
  )
  effective_kube_config_raw = try(
    azurerm_kubernetes_cluster.aks.kube_admin_config_raw,
    "",
  ) != "" ? azurerm_kubernetes_cluster.aks.kube_admin_config_raw : azurerm_kubernetes_cluster.aks.kube_config_raw
}

output "host" {
  description = "Kube API server URL from the admin (or regular) kubeconfig."
  value       = local.effective_kube_config.host
  sensitive   = true
}

output "fqdn" {
  description = "Cluster FQDN."
  value       = azurerm_kubernetes_cluster.aks.fqdn
}

output "client_certificate" {
  value     = local.effective_kube_config.client_certificate
  sensitive = true
}

output "client_key" {
  value     = local.effective_kube_config.client_key
  sensitive = true
}

output "cluster_ca_certificate" {
  value     = local.effective_kube_config.cluster_ca_certificate
  sensitive = true
}

output "kube_admin_config_raw" {
  description = "Raw kubeconfig (admin if AAD is on, regular otherwise) — write to disk for kubectl access."
  value       = local.effective_kube_config_raw
  sensitive   = true
}

# -----------------------------------------------------------------------------
# Identity
# -----------------------------------------------------------------------------

output "aks_name" {
  value = azurerm_kubernetes_cluster.aks.name
}

output "aks_id" {
  value = azurerm_kubernetes_cluster.aks.id
}

