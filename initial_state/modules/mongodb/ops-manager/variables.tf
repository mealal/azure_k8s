# =============================================================================
# Ops Manager module variables
#
# Creates the OM admin user secret and a single MongoDBOpsManager CR. The
# operator (already running in the same namespace from Stage 3B) reconciles the
# CR into a real Ops Manager + AppDB ReplicaSet.
# =============================================================================

variable "aks_host" {
  type        = string
  description = "AKS API server FQDN — used as a stable cluster identifier."
}

variable "kubeconfig_path" {
  type        = string
  description = "Per-cluster kubeconfig path written by the provisioner module."
}

variable "namespace" {
  type        = string
  description = "Namespace where Ops Manager is deployed (same as the operator)."
  default     = "mongodb"
}

variable "om_name" {
  type        = string
  description = "Name of the OpsManager resource (also used as service prefix)."
  default     = "ops-manager"
}

# -----------------------------------------------------------------------------
# Versions
# -----------------------------------------------------------------------------

variable "om_version" {
  type        = string
  description = "Ops Manager version. Must be a published image tag."
  default     = "8.0.4"
}

variable "appdb_version" {
  type        = string
  description = "AppDB MongoDB version. Must be a community-edition tag (-ubi9)."
  default     = "8.0.4-ubi9"
}

# -----------------------------------------------------------------------------
# Admin user
# -----------------------------------------------------------------------------

variable "admin_username" {
  type        = string
  description = "Ops Manager admin login (this is the field labeled 'Username' in the OM UI)."
  default     = "admin"
}

variable "admin_email" {
  type    = string
  default = "admin@example.local"
}

variable "admin_first_name" {
  type    = string
  default = "POC"
}

variable "admin_last_name" {
  type    = string
  default = "Admin"
}

variable "admin_password" {
  type        = string
  description = "Optional override. If empty the module generates a strong random password."
  default     = ""
  sensitive   = true
}

# -----------------------------------------------------------------------------
# Sizing
# -----------------------------------------------------------------------------

variable "om_replicas" {
  type    = number
  default = 1
}

variable "om_cpu_request" {
  type    = string
  default = "500m"
}

variable "om_cpu_limit" {
  type    = string
  default = "1500m"
}

variable "om_memory_request" {
  type    = string
  default = "2Gi"
}

variable "om_memory_limit" {
  type    = string
  default = "4Gi"
}

variable "appdb_members" {
  type    = number
  default = 3
}

variable "appdb_cpu_request" {
  type    = string
  default = "100m"
}

variable "appdb_cpu_limit" {
  type    = string
  default = "500m"
}

variable "appdb_memory_request" {
  type    = string
  default = "500Mi"
}

variable "appdb_memory_limit" {
  type    = string
  default = "1200Mi"
}

variable "appdb_storage_size" {
  type    = string
  default = "5Gi"
}

variable "om_persistence_size" {
  type    = string
  default = "20Gi"
}

variable "storage_class" {
  type        = string
  description = "Storage class for AppDB + OM head DB PVCs. Empty = AKS default (managed-csi → Standard SSD)."
  default     = ""
}

# -----------------------------------------------------------------------------
# Ordering / shell
# -----------------------------------------------------------------------------

variable "operator_id" {
  type        = string
  description = "ID of the operator install null_resource. Use as depends_on token."
  default     = ""
}

variable "extra_path_dirs" {
  type    = string
  default = ""
}

variable "run_from_local" {
  type    = bool
  default = false
}

variable "wait_for_ready_minutes" {
  type        = number
  description = "How long to wait for the OpsManager CR to reach Running phase before considering the apply failed."
  default     = 25
}

# -----------------------------------------------------------------------------
# Mail configuration — REQUIRED placeholders, OM 8.x refuses to start without
# them even if mail is never sent. See main.tf comment block for context.
# -----------------------------------------------------------------------------

variable "mail_from_addr" {
  type    = string
  default = "noreply@example.local"
}

variable "mail_admin_addr" {
  type    = string
  default = "admin@example.local"
}

variable "mail_reply_to_addr" {
  type    = string
  default = "noreply@example.local"
}

variable "mail_transport" {
  description = "smtp | sendmail. Must be smtp for the mail.hostname/port settings to apply."
  type        = string
  default     = "smtp"
}

variable "mail_hostname" {
  type    = string
  default = "localhost"
}

variable "mail_port" {
  type    = string
  default = "25"
}
