# =============================================================================
# Read-only ClusterRoleBinding for an Azure AD group.
# Binds the built-in `view` ClusterRole to var.aks_ro_group. Empty disables.
# =============================================================================

resource "kubernetes_cluster_role_binding" "readonly" {
  count = var.aks_ro_group != "" ? 1 : 0

  metadata {
    name = "aks-readonly"
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = "view"
  }

  subject {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Group"
    name      = var.aks_ro_group
  }
}
