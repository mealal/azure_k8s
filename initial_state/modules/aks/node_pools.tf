# =============================================================================
# Additional node pools — §4.5
#
# Two patterns supported:
#   1. A single fixed pool (`nodePool01`) gated on enable_node_pool_01
#   2. An arbitrary map of pools via additional_node_pools
# Both default to empty/off so the POC apply doesn't create any extra pools.
# =============================================================================

# -----------------------------------------------------------------------------
# §4.5.1 — Fixed second node pool
# -----------------------------------------------------------------------------

resource "azurerm_kubernetes_cluster_node_pool" "node_pool_01" {
  count = var.enable_node_pool_01 ? 1 : 0

  kubernetes_cluster_id = azurerm_kubernetes_cluster.aks.id

  name            = var.node_pool_01_name
  os_type         = var.node_pool_01_os
  os_sku          = var.node_pool_01_os_sku
  vm_size         = var.node_pool_01_node_size
  os_disk_size_gb = var.node_pool_01_node_disk_size
  max_pods        = var.max_pods
  zones           = length(var.availability_zones) > 0 ? var.availability_zones : null
  vnet_subnet_id  = coalesce(var.node_pool_01_snet_id, var.node_snet_id)

  auto_scaling_enabled = var.node_pool_01_autoscaler_enabled
  node_count           = var.node_pool_01_autoscaler_enabled ? null : var.node_pool_01_node_count
  min_count            = var.node_pool_01_autoscaler_enabled ? var.node_pool_01_node_min_count : null
  max_count            = var.node_pool_01_autoscaler_enabled ? var.node_pool_01_node_max_count : null

  node_labels = var.node_pool_01_node_labels
  node_taints = var.node_pool_01_node_taints

  dynamic "windows_profile" {
    for_each = var.node_pool_01_win_outbound_nat != null ? [1] : []
    content {
      outbound_nat_enabled = var.node_pool_01_win_outbound_nat
    }
  }

  tags = var.tags

  lifecycle {
    ignore_changes = [upgrade_settings]
  }
}

# -----------------------------------------------------------------------------
# §4.5.2 — Generic additional pools
# -----------------------------------------------------------------------------

resource "azurerm_kubernetes_cluster_node_pool" "additional" {
  for_each = var.additional_node_pools

  kubernetes_cluster_id = azurerm_kubernetes_cluster.aks.id

  name            = each.value.name
  os_type         = each.value.os_type
  os_sku          = each.value.os_sku
  vm_size         = each.value.vm_size
  os_disk_size_gb = each.value.os_disk_size_gb
  max_pods        = coalesce(each.value.max_pods, var.max_pods)
  zones           = each.value.zones != null ? each.value.zones : (length(var.availability_zones) > 0 ? var.availability_zones : null)
  vnet_subnet_id  = coalesce(each.value.vnet_subnet_id, var.node_snet_id)

  auto_scaling_enabled = each.value.auto_scaling_enabled
  node_count           = each.value.auto_scaling_enabled ? null : each.value.node_count
  min_count            = each.value.auto_scaling_enabled ? each.value.min_count : null
  max_count            = each.value.auto_scaling_enabled ? each.value.max_count : null

  node_labels = each.value.node_labels
  node_taints = each.value.node_taints

  dynamic "windows_profile" {
    for_each = each.value.enable_windows_outbound_nat != null ? [1] : []
    content {
      outbound_nat_enabled = each.value.enable_windows_outbound_nat
    }
  }

  dynamic "linux_os_config" {
    for_each = each.value.enable_vm_max_map_count ? [1] : []
    content {
      sysctl_config {
        vm_max_map_count = 262144
      }
    }
  }

  tags = var.tags

  lifecycle {
    ignore_changes = [upgrade_settings]
  }
}
