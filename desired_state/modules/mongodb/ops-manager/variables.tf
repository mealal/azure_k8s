# =============================================================================
# MongoDB Ops Manager — multi-cluster deployment (Phase F)
#
# Deploys a MongoDBOpsManager resource via MCK (already running in TX).
# OM topology: MultiCluster — N OM pods per clusterSpecList.
# AppDB topology: MultiCluster — 3 pods in TX + 2 pods in AZ = 5-member RS.
#
# OM 8.x requires all 6 mail config entries or it exits silently with code 1.
# For POC a fake SMTP hostname is fine; OM won't crash if the server is
# unreachable at startup, only when it actually tries to send.
# =============================================================================

variable "operator_cluster_name" {
  description = "MCK cluster name for TX — must match the member-list ConfigMap key."
  type        = string
  default     = "poc-tx"
}

variable "member_cluster_name" {
  description = "MCK cluster name for AZ — must match the member-list ConfigMap key."
  type        = string
  default     = "poc-az"
}

variable "namespace" {
  description = "Kubernetes namespace for all OM/AppDB resources."
  type        = string
  default     = "mongodb"
}

# -----------------------------------------------------------------------------
# OpsManager resource naming + versions
# -----------------------------------------------------------------------------

variable "om_name" {
  description = "Name of the OpsManager custom resource."
  type        = string
  default     = "ops-manager"
}

variable "om_version" {
  description = "Ops Manager application version (must be supported by MCK 1.6.x)."
  type        = string
  default     = "8.0.4"
}

variable "appdb_version" {
  description = "AppDB MongoDB Enterprise version (e.g. 8.0.4-ent)."
  type        = string
  default     = "8.0.4-ent"
}

# -----------------------------------------------------------------------------
# Admin credentials (stored as a Kubernetes Secret)
# -----------------------------------------------------------------------------

variable "om_admin_username" {
  description = "OM admin email address. Required — set in terraform.tfvars."
  type        = string

  validation {
    condition     = length(var.om_admin_username) > 0 && can(regex("@", var.om_admin_username))
    error_message = "om_admin_username must be a non-empty email address."
  }
}

variable "om_admin_password" {
  description = "OM admin password. Required — set in terraform.tfvars. Min 12 chars, must include upper/lower/digit/special."
  type        = string
  sensitive   = true

  validation {
    condition = (
      length(var.om_admin_password) >= 12 &&
      can(regex("[A-Z]", var.om_admin_password)) &&
      can(regex("[a-z]", var.om_admin_password)) &&
      can(regex("[0-9]", var.om_admin_password)) &&
      can(regex("[^A-Za-z0-9]", var.om_admin_password))
    )
    error_message = "om_admin_password must be >=12 chars and contain uppercase, lowercase, digit, and special character."
  }
}

variable "om_admin_first_name" {
  description = "OM admin first name."
  type        = string
  default     = "Admin"
}

variable "om_admin_last_name" {
  description = "OM admin last name."
  type        = string
  default     = "User"
}

# -----------------------------------------------------------------------------
# Mail config — all 6 entries required by OM 8.x (silently exits without them)
# -----------------------------------------------------------------------------

variable "smtp_hostname" {
  description = "SMTP hostname for OM notifications. Fake value OK for POC."
  type        = string
  default     = "smtp.mongodb.local"
}

variable "smtp_port" {
  description = "SMTP port."
  type        = string
  default     = "25"
}

variable "smtp_from_addr" {
  description = "From/reply-to email address for OM notifications."
  type        = string
  default     = "mms-no-reply@mongodb.local"
}

variable "smtp_admin_addr" {
  description = "Admin email address for OM system alerts."
  type        = string
  default     = "admin@mongodb.local"
}

# -----------------------------------------------------------------------------
# Pod distribution
# -----------------------------------------------------------------------------

variable "tx_om_members" {
  description = "Number of OM pods in TX (operator cluster)."
  type        = number
  default     = 1
}

variable "az_om_members" {
  description = "Number of OM pods in AZ (member cluster)."
  type        = number
  default     = 1
}

variable "om_memory" {
  description = "Memory request+limit for each Ops Manager pod. OM 8.x JVM needs ~6-8 GiB for production; 4Gi works for POC with single-node clusters."
  type        = string
  default     = "3Gi"
}

variable "tx_appdb_members" {
  description = "Number of AppDB replica set members in TX."
  type        = number
  default     = 3
}

variable "az_appdb_members" {
  description = "Number of AppDB replica set members in AZ."
  type        = number
  default     = 2
}

# -----------------------------------------------------------------------------
# Backup — PIT backup with NFS filesystem store + oplog in AppDB
# -----------------------------------------------------------------------------

variable "enable_backup" {
  description = "Enable Ops Manager backup with oplog store (AppDB) + NFS filesystem store."
  type        = bool
  default     = false
}

variable "tx_backup_members" {
  description = "Number of backup daemon pods in TX (operator cluster). Each daemon mounts the TX NetApp volume."
  type        = number
  default     = 1
}

variable "az_backup_members" {
  description = "Number of backup daemon pods in AZ (member cluster). Each daemon mounts the AZ NetApp volume (rsync replica of TX)."
  type        = number
  default     = 1
}

variable "backup_head_db_storage" {
  description = "Storage size for backup daemon head database (metadata for queryable restores)."
  type        = string
  default     = "50Gi"
}

variable "backup_snapshot_interval_hours" {
  description = "Hours between snapshot creation (default 24 = daily)."
  type        = number
  default     = 24
}

variable "backup_snapshot_retention_days" {
  description = "Days to retain snapshots (both interval and daily)."
  type        = number
  default     = 7
}

variable "backup_pit_window_hours" {
  description = "Point-in-time restore window in hours."
  type        = number
  default     = 24
}

variable "backup_nfs_server_tx" {
  description = "NFS server IP for TX NetApp volume."
  type        = string
  default     = ""
}

variable "backup_nfs_path_tx" {
  description = "NFS export path for TX (/<volume-path>)."
  type        = string
  default     = ""
}

variable "backup_nfs_server_az" {
  description = "NFS server IP for AZ NetApp volume (rsync'd replica)."
  type        = string
  default     = ""
}

variable "backup_nfs_path_az" {
  description = "NFS export path for AZ (/<volume-path>)."
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# TLS — optional, generates self-signed CA + leaf certs at apply time
# -----------------------------------------------------------------------------

variable "enable_tls" {
  description = "Enable TLS for OM, AppDB, and generate certs for downstream RS."
  type        = bool
  default     = false
}

variable "tls_cert_prefix" {
  description = "certsSecretPrefix for MCK TLS. Secret names: <prefix>-<cr-name>-cert."
  type        = string
  default     = "mongodb"
}

variable "tls_organization" {
  description = "Organization field in TLS certificate subjects."
  type        = string
  default     = "MongoDB POC"
}

variable "tls_validity_hours" {
  description = "Validity period for generated TLS certificates (hours)."
  type        = number
  default     = 87600
}

variable "rs_names" {
  description = "Downstream MongoDBMultiCluster CR names (ReplicaSet type) that need cert secrets. Each gets <prefix>-<name>-cert secret + <name>-ca ConfigMap."
  type        = list(string)
  default     = []
}

variable "sharded_clusters" {
  description = <<-EOT
    Downstream sharded cluster CRs that need cert secrets. MCK requires
    one cert per component (config server RS, mongos pool, each shard RS),
    not a single cluster-wide cert. For each entry, the module generates:
      - <prefix>-<name>-config-cert       (config server RS)
      - <prefix>-<name>-mongos-cert       (mongos)
      - <prefix>-<name>-<i>-cert          (one per shard, 0..shard_count-1)
      - <name>-ca                         (shared CA ConfigMap)
  EOT
  type = list(object({
    name        = string
    shard_count = number
  }))
  default = []
}

variable "ca_cert_pem" {
  description = "PEM-encoded CA certificate (generated at environment level)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "ca_private_key_pem" {
  description = "PEM-encoded CA private key (generated at environment level)."
  type        = string
  default     = ""
  sensitive   = true
}
