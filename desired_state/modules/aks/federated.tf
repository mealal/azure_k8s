# =============================================================================
# Federated identity / workload identity — §7
#
# Gated on (customer_managed_key OR private_cluster) AND enable_federated_identity
# per the doc, because the federated credential reuses the module-managed UAI
# which only exists in those scenarios.
#
# A precondition forbids using the "default" namespace + "default" SA for
# security (matches the source guide).
# =============================================================================

resource "azurerm_federated_identity_credential" "aks" {
  count = (var.customer_managed_key || var.private_cluster) && var.enable_federated_identity ? 1 : 0

  name                = "${var.aks_name}-fic"
  resource_group_name = var.rg_name
  audience            = ["api://AzureADTokenExchange"]
  issuer              = azurerm_kubernetes_cluster.aks.oidc_issuer_url
  parent_id           = azurerm_user_assigned_identity.aks[0].id
  subject             = "system:serviceaccount:${var.federated_credential_namespace}:${var.federated_credential_sa_name}"

  lifecycle {
    precondition {
      condition     = !(var.federated_credential_namespace == "default" && var.federated_credential_sa_name == "default")
      error_message = "Refusing to bind a federated credential to default/default. Use a dedicated namespace and service account."
    }
  }
}

# Role assignments that the AKS UAI typically needs (gated on the UAI existing).
# Subnet/RG/DNS scopes are caller-supplied via additional role_assignment
# resources in the root module — we only do the most universal one here:
# Network Contributor on the node subnet, so AKS can manage NICs/LB rules.

resource "azurerm_role_assignment" "aks_uai_subnet_network_contributor" {
  count = (var.customer_managed_key || var.private_cluster) ? 1 : 0

  scope                = var.node_snet_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.aks[0].principal_id
}

# System-assigned identity needs Network Contributor on the subnet for internal
# load balancers when using kubenet with a custom VNet.
resource "azurerm_role_assignment" "aks_system_subnet_network_contributor" {
  count = local.identity_type == "SystemAssigned" ? 1 : 0

  scope                = var.node_snet_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_kubernetes_cluster.aks.identity[0].principal_id
}
