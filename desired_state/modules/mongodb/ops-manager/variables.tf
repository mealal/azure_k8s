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
  description = "OM admin email address."
  type        = string
  default     = "admin@mongodb.local"
}

variable "om_admin_password" {
  description = "OM admin password. Must meet OM complexity requirements."
  type        = string
  sensitive   = true
  default     = "Admin1234!"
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
  description = "Memory request+limit for each Ops Manager pod. OM 8.x JVM needs ~6-8 GiB; default 5 GiB OOMKills under load."
  type        = string
  default     = "8Gi"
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
