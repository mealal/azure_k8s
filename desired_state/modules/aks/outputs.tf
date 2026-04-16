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

output "aks_kubelet_identity_id" {
  description = "Kubelet identity object ID (used to grant ACR pull, etc.)."
  value       = try(azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id, null)
}

output "aks_identity_id" {
  description = "Cluster identity principal ID."
  value       = try(azurerm_kubernetes_cluster.aks.identity[0].principal_id, null)
}

output "aks_user_identity_id" {
  description = "Module-managed UAI principal ID (when CMK or private cluster)."
  value       = try(azurerm_user_assigned_identity.aks[0].principal_id, null)
}

output "aks_user_client_id" {
  description = "Module-managed UAI client ID."
  value       = try(azurerm_user_assigned_identity.aks[0].client_id, null)
}

# -----------------------------------------------------------------------------
# OIDC / workload identity
# -----------------------------------------------------------------------------

output "oidc_issuer_url" {
  value = azurerm_kubernetes_cluster.aks.oidc_issuer_url
}

output "oidc_issuer_enabled" {
  value = var.enable_oidc_issuer
}

output "workload_identity_enabled" {
  value = var.enable_workload_identity
}

# -----------------------------------------------------------------------------
# Managed Prometheus
# -----------------------------------------------------------------------------

output "prometheus_workspace_id" {
  value = try(azurerm_monitor_workspace.prometheus[0].id, null)
}

output "prometheus_query_endpoint" {
  value = try(azurerm_monitor_workspace.prometheus[0].query_endpoint, null)
}

output "data_collection_rule_id" {
  value = try(azurerm_monitor_data_collection_rule.dcr[0].id, null)
}

# -----------------------------------------------------------------------------
# AKS managed resource group (where route tables, NSGs, etc. live)
# -----------------------------------------------------------------------------

output "node_resource_group" {
  description = "Name of the AKS-managed node resource group (MC_…)."
  value       = azurerm_kubernetes_cluster.aks.node_resource_group
}
