# =============================================================================
# Namespace bootstrap — one kubernetes_namespace per entry in var.namespaces.
# =============================================================================

resource "kubernetes_namespace" "ns" {
  for_each = toset(var.namespaces)

  metadata {
    name = each.value
  }

  lifecycle {
    # istio-injection labels etc. are applied by other modules; ignore drift.
    ignore_changes = [metadata[0].labels, metadata[0].annotations]
  }
}
