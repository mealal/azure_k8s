variable "subscription_id" {
  type = string
}

# Backend coordinates of the foundation stacks (same storage account, different keys).

variable "tfstate_resource_group_name" {
  type        = string
  description = "RG that holds the Terraform state storage account (from bootstrap)."
}

variable "tfstate_storage_account_name" {
  type        = string
  description = "Storage account holding state blobs (from bootstrap)."
}

variable "tfstate_container_name" {
  type    = string
  default = "tfstate"
}

variable "foundation_az_state_key" {
  description = "State key for the desired-state Arizona foundation. Kept distinct from the initial_state tree's 'foundation-dev.tfstate' so the two trees don't collide on the shared tfstate backend."
  type        = string
  default     = "foundation-az.tfstate"
}

variable "foundation_tx_state_key" {
  type    = string
  default = "foundation-tx.tfstate"
}

variable "allow_forwarded_traffic" {
  description = "Required if either side runs an SDN that forwards traffic from another VNet (e.g., Azure CNI overlay, kubenet). AKS kubenet pods get IPs OUTSIDE the VNet's address space, so the peering must allow forwarded traffic for cross-cluster pod-to-pod to work."
  type        = bool
  default     = true
}

variable "allow_gateway_transit" {
  description = "Set true on one side and use_remote_gateways true on the other only if a VPN/ExpressRoute gateway exists in one peer. We have no gateway, so leave false."
  type        = bool
  default     = false
}
