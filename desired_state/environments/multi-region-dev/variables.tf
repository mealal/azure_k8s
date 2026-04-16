variable "subscription_id" {
  type = string
}

variable "tenant_id" {
  type    = string
  default = "6c591104-e47e-466b-84fd-af3337c3e4ac"
}

variable "prefix" {
  type    = string
  default = "poc"
}

variable "environment" {
  type    = string
  default = "dev"
}

# -----------------------------------------------------------------------------
# Backend coordinates (same storage account as bootstrap; per-stack state keys)
# -----------------------------------------------------------------------------

variable "tfstate_resource_group_name" {
  type = string
}

variable "tfstate_storage_account_name" {
  type = string
}

variable "tfstate_container_name" {
  type    = string
  default = "tfstate"
}

variable "foundation_az_state_key" {
  type    = string
  default = "foundation-az.tfstate"
}

variable "foundation_tx_state_key" {
  type    = string
  default = "foundation-tx.tfstate"
}

# -----------------------------------------------------------------------------
# Helm path (winget gotcha — see memory tool_paths.md)
# -----------------------------------------------------------------------------

variable "helm_extra_path_dir" {
  description = "Directory containing the helm binary, prepended to PATH inside local-exec provisioners."
  type        = string
  default     = "/c/Users/Alexey/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"
}

# -----------------------------------------------------------------------------
# Per-cluster overrides (defaults match what initial_state used)
# -----------------------------------------------------------------------------

variable "node_size" {
  type    = string
  default = "Standard_D4s_v4"
}

variable "node_disk_size" {
  type    = number
  default = 64
}

variable "max_pods" {
  type    = number
  default = 60
}
