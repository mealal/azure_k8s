# =============================================================================
# Peering stack — Arizona ↔ Texas VNet peering
#
# Reads outputs from both foundation stacks (foundation.tfstate for Arizona,
# foundation-tx.tfstate for Texas) and creates two `azurerm_virtual_network_peering`
# resources — one in each direction. Azure requires both for traffic to flow.
#
# Why a separate stack:
#   - A single peering resource has to live in one VNet's RG, but the resource
#     references the OTHER VNet by ID. If we put peering inside foundation-tx,
#     foundation-tx would have a hard data-source dependency on foundation-az
#     existing. Splitting into a third stack lets each foundation be applied
#     independently and idempotently; peering is composed AFTER both are up.
#
# Pod-to-pod considerations:
#   - Arizona AKS uses kubenet → pods get IPs from var.aks_pod_cidr (10.244.0.0/16),
#     NOT from the VNet address space. For pods in TX to reach AZ pod IPs (and
#     vice versa), the AKS-managed user-defined route table on the node subnet
#     auto-installs a route for the pod CIDR via the local node. Cross-cluster
#     pod-IP routing requires that route to be reachable from the peer side,
#     which works as long as `allow_forwarded_traffic = true`.
#   - Service-cluster-IP traffic does NOT cross the peer (each cluster's
#     ServiceCIDR is a kube-proxy iptables fiction). To call Service IPs across
#     clusters, use Istio (Phase D) which discovers via cross-cluster API.
# =============================================================================

# Read Arizona foundation outputs
data "terraform_remote_state" "az" {
  backend = "azurerm"
  config = {
    resource_group_name  = var.tfstate_resource_group_name
    storage_account_name = var.tfstate_storage_account_name
    container_name       = var.tfstate_container_name
    key                  = var.foundation_az_state_key
  }
}

# Read Texas foundation outputs
data "terraform_remote_state" "tx" {
  backend = "azurerm"
  config = {
    resource_group_name  = var.tfstate_resource_group_name
    storage_account_name = var.tfstate_storage_account_name
    container_name       = var.tfstate_container_name
    key                  = var.foundation_tx_state_key
  }
}

locals {
  az_rg        = data.terraform_remote_state.az.outputs.resource_group_name
  az_vnet_id   = data.terraform_remote_state.az.outputs.vnet_id
  az_vnet_name = element(split("/", local.az_vnet_id), length(split("/", local.az_vnet_id)) - 1)

  tx_rg        = data.terraform_remote_state.tx.outputs.resource_group_name
  tx_vnet_id   = data.terraform_remote_state.tx.outputs.vnet_id
  tx_vnet_name = data.terraform_remote_state.tx.outputs.vnet_name
}

# Peering: Arizona → Texas
resource "azurerm_virtual_network_peering" "az_to_tx" {
  name                         = "peer-to-tx"
  resource_group_name          = local.az_rg
  virtual_network_name         = local.az_vnet_name
  remote_virtual_network_id    = local.tx_vnet_id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = var.allow_forwarded_traffic
  allow_gateway_transit        = var.allow_gateway_transit
  use_remote_gateways          = false
}

# Peering: Texas → Arizona
resource "azurerm_virtual_network_peering" "tx_to_az" {
  name                         = "peer-to-az"
  resource_group_name          = local.tx_rg
  virtual_network_name         = local.tx_vnet_name
  remote_virtual_network_id    = local.az_vnet_id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = var.allow_forwarded_traffic
  allow_gateway_transit        = var.allow_gateway_transit
  use_remote_gateways          = false
}
