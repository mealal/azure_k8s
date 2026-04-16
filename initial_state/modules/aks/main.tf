# =============================================================================
# AKS module — main cluster + identity + AAD RBAC + autoscaler + OMS agent
#
# Maps to sections 4.1, 4.2, 4.3, 4.4, and 8 of the source guide.
# Optional features (CMK, additional node pools, Monitor metrics, federated
# identity) live in their own files (cmk.tf, node_pools.tf, monitor.tf,
# federated.tf) and stay dormant until their boolean flag is flipped.
# =============================================================================

data "azurerm_client_config" "current" {}

locals {
  # When CMK or private cluster is enabled the module owns a UAI; otherwise
  # we either use the caller-supplied UAI or fall back to SystemAssigned.
  use_module_uai = var.customer_managed_key || var.private_cluster
  use_user_uai   = var.user_assigned_identity_id != null

  identity_type = (local.use_module_uai || local.use_user_uai) ? "UserAssigned" : "SystemAssigned"
  identity_ids = local.use_module_uai ? [azurerm_user_assigned_identity.aks[0].id] : (
    local.use_user_uai ? [var.user_assigned_identity_id] : null
  )

  effective_tenant_id = coalesce(var.aad_tenant_id, data.azurerm_client_config.current.tenant_id)
}

# -----------------------------------------------------------------------------
# Module-managed user-assigned identity (created only when CMK or private cluster)
# -----------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "aks" {
  count = local.use_module_uai ? 1 : 0

  name                = "${var.aks_name}-uai"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags
}

# -----------------------------------------------------------------------------
# AKS cluster
# -----------------------------------------------------------------------------

resource "azurerm_kubernetes_cluster" "aks" {
  name                = var.aks_name
  resource_group_name = var.rg_name
  location            = var.location

  kubernetes_version = var.k8s_version
  sku_tier           = var.sku_tier
  support_plan       = var.support_plan

  # DNS prefix differs for public vs private clusters.
  dns_prefix                 = var.private_cluster ? null : var.aks_name
  dns_prefix_private_cluster = var.private_cluster ? var.aks_name : null

  private_cluster_enabled             = var.private_cluster
  private_dns_zone_id                 = var.private_cluster ? var.private_dns_zone_id : null
  private_cluster_public_fqdn_enabled = var.private_cluster ? var.private_cluster_public_fqdn : false

  cost_analysis_enabled        = var.cost_analysis_enabled
  image_cleaner_enabled        = var.enable_image_cleaner
  image_cleaner_interval_hours = var.image_cleaner_interval_hours

  oidc_issuer_enabled       = var.enable_oidc_issuer
  workload_identity_enabled = var.enable_workload_identity

  role_based_access_control_enabled = true

  # Optional CSI Secrets Store driver.
  dynamic "key_vault_secrets_provider" {
    for_each = var.enable_csi_driver ? [1] : []
    content {
      secret_rotation_enabled = true
    }
  }

  # Customer-managed disk encryption (resources defined in cmk.tf).
  disk_encryption_set_id = var.customer_managed_key ? azurerm_disk_encryption_set.dek[0].id : null

  # ---------------------------------------------------------------------------
  # Network profile
  # ---------------------------------------------------------------------------
  network_profile {
    network_plugin    = var.aks_net_plugin
    dns_service_ip    = var.aks_dns_service_ip
    pod_cidr          = var.aks_net_plugin == "kubenet" ? var.aks_pod_cidr : null
    service_cidr      = var.aks_service_cidr
    outbound_type     = var.aks_routing_method
    load_balancer_sku = "standard"

    # Only attach a load_balancer_profile when caller supplied outbound IPs.
    # Empty list = let AKS auto-create a public IP (cheapest POC path).
    dynamic "load_balancer_profile" {
      for_each = (var.aks_routing_method == "loadBalancer" && length(var.outbound_pub_ip) > 0) ? [1] : []
      content {
        outbound_ip_address_ids = var.outbound_pub_ip
        outbound_ports_allocated = var.snat_ports
      }
    }
  }

  # ---------------------------------------------------------------------------
  # Default node pool
  # ---------------------------------------------------------------------------
  default_node_pool {
    name                 = "default"
    vm_size              = var.node_size
    type                 = "VirtualMachineScaleSets"
    orchestrator_version = var.k8s_version
    os_disk_size_gb      = var.node_disk_size
    max_pods             = var.max_pods
    zones                = length(var.availability_zones) > 0 ? var.availability_zones : null
    vnet_subnet_id       = var.node_snet_id

    # Required by azurerm v4 when changing any immutable default-pool field
    # (vm_size, os_disk_size_gb, max_pods, etc). Provider creates a transient
    # surge pool with this name during the rotation.
    temporary_name_for_rotation = "tmpdefault"

    auto_scaling_enabled = var.default_pool_autoscaler_enabled
    node_count           = var.default_pool_autoscaler_enabled ? null : var.node_count
    min_count            = var.default_pool_autoscaler_enabled ? var.node_min_count : null
    max_count            = var.default_pool_autoscaler_enabled ? var.node_max_count : null
  }

  # ---------------------------------------------------------------------------
  # Identity (computed in locals)
  # ---------------------------------------------------------------------------
  identity {
    type         = local.identity_type
    identity_ids = local.identity_ids
  }

  # ---------------------------------------------------------------------------
  # Azure AD RBAC
  # ---------------------------------------------------------------------------
  dynamic "azure_active_directory_role_based_access_control" {
    for_each = length(var.aad_admin_groups) > 0 || var.enable_az_rbac ? [1] : []
    content {
      tenant_id              = local.effective_tenant_id
      admin_group_object_ids = var.aad_admin_groups
      azure_rbac_enabled     = var.enable_az_rbac
    }
  }

  # ---------------------------------------------------------------------------
  # Autoscaler profile (only consulted when an autoscaler is on, but always
  # safe to set)
  # ---------------------------------------------------------------------------
  auto_scaler_profile {
    balance_similar_node_groups                   = var.autoscaler_balance_similar_nodes
    daemonset_eviction_for_empty_nodes_enabled    = var.autoscaler_daemonset_evict_empty_nodes
    daemonset_eviction_for_occupied_nodes_enabled = var.autoscaler_daemonset_evict_occupied_nodes
    empty_bulk_delete_max                         = var.autoscaler_empty_bulk_delete
    expander                                      = var.autoscaler_expander
    ignore_daemonsets_utilization_enabled         = var.autoscaler_ignore_daemonsets_util
    max_graceful_termination_sec                  = var.autoscaler_max_term_sec
    max_node_provisioning_time                    = var.autoscaler_max_node_provision_time
    max_unready_nodes                             = var.autoscaler_max_unready_nodes
    max_unready_percentage                        = var.autoscaler_max_unready_percent
    new_pod_scale_up_delay                        = var.autoscaler_new_pod_scaleup_delay
    scale_down_delay_after_add                    = var.autoscaler_scaledown_delay_add
    scale_down_delay_after_delete                 = var.autoscaler_scaledown_delay_delete
    scale_down_delay_after_failure                = var.autoscaler_scaledown_delay_failure
    scale_down_unneeded                           = var.autoscaler_scaledown_unneeded
    scale_down_unready                            = var.autoscaler_scaledown_unready
    scale_down_utilization_threshold              = var.autoscaler_scaledown_util_threshold
    scan_interval                                 = var.autoscaler_scan_interval
    skip_nodes_with_local_storage                 = var.autoscaler_skip_nodes_with_local_storage
    skip_nodes_with_system_pods                   = var.autoscaler_skip_nodes_with_system_pods
  }

  # ---------------------------------------------------------------------------
  # OMS agent (Azure Monitor / Log Analytics) — §8
  # ---------------------------------------------------------------------------
  dynamic "oms_agent" {
    for_each = var.log_analytics_workspace_id != "" ? [1] : []
    content {
      log_analytics_workspace_id = var.log_analytics_workspace_id
    }
  }

  # ---------------------------------------------------------------------------
  # Managed Prometheus on the cluster itself (§6 — supporting resources live
  # in monitor.tf). The block is only present when the feature is enabled.
  # ---------------------------------------------------------------------------
  dynamic "monitor_metrics" {
    for_each = var.enable_monitor_metrics ? [1] : []
    content {
      annotations_allowed = null
      labels_allowed      = null
    }
  }

  tags = var.tags

  lifecycle {
    ignore_changes = [
      default_node_pool[0].upgrade_settings,
    ]
  }
}
