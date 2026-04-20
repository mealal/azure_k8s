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
  description = "Directory containing the helm binary, prepended to PATH inside local-exec provisioners. Set via terraform.tfvars or HELM_DIR env var. Leave empty if helm is already on PATH."
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# Ops Manager admin credentials — REQUIRED, set in terraform.tfvars
# -----------------------------------------------------------------------------

variable "om_admin_username" {
  description = "OM admin email address."
  type        = string
}

variable "om_admin_password" {
  description = "OM admin password (min 12 chars, must include upper/lower/digit/special)."
  type        = string
  sensitive   = true
}

# -----------------------------------------------------------------------------
# Backup — NFS filesystem store + oplog in AppDB
# -----------------------------------------------------------------------------

variable "enable_backup" {
  description = "Enable Ops Manager backup infrastructure (NFS storage, oplog store, filesystem store)."
  type        = bool
  default     = true
}

variable "backup_netapp_volume_gb" {
  description = "Size of the Azure NetApp Files volume for MongoDB backups (GiB)."
  type        = number
  default     = 100
}

variable "backup_snapshot_interval_hours" {
  description = "Hours between snapshot creation (default 24 = daily)."
  type        = number
  default     = 24
}

variable "backup_snapshot_retention_days" {
  description = "Days to retain snapshots."
  type        = number
  default     = 7
}

variable "backup_pit_window_hours" {
  description = "Point-in-time restore window in hours."
  type        = number
  default     = 24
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
