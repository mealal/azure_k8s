# =============================================================================
# MongoDB cluster module — variables (§29-31 of the doc)
#
# Deploys a MongoDB Enterprise ReplicaSet via the operator, connected to an
# existing Ops Manager (deployed by modules/mongodb/ops-manager).
# =============================================================================

# -----------------------------------------------------------------------------
# §30.1 — Core cluster identity
# -----------------------------------------------------------------------------

variable "cluster_name" {
  description = "Logical name of the MongoDB ReplicaSet (used as MongoDB CR name and service prefix)."
  type        = string
  default     = "mdb-test"
}

variable "namespace" {
  description = "Namespace to deploy the test cluster into. Created if create_namespace is true."
  type        = string
  default     = "mdb-test"
}

variable "create_namespace" {
  description = "Whether the module should create the namespace (true) or expect it to exist."
  type        = bool
  default     = true
}

variable "namespace_annotations" {
  description = "Annotations applied to the namespace when created by this module."
  type        = map(string)
  default     = {}
}

# -----------------------------------------------------------------------------
# §30.2 — Ops Manager connection
# -----------------------------------------------------------------------------

variable "om_namespace" {
  description = "Namespace where Ops Manager is running (modules/mongodb/ops-manager defaults to 'mongodb')."
  type        = string
  default     = "mongodb"
}

variable "om_name" {
  description = "Name of the OpsManager CR (modules/mongodb/ops-manager defaults to 'ops-manager')."
  type        = string
  default     = "ops-manager"
}

variable "om_admin_username" {
  description = "Username of the OM admin user. Currently unused — the cluster module reads the auto-generated programmatic API key from the operator's `mongodb-<om_name>-admin-key` secret instead. Kept here for documentation."
  type        = string
  default     = "admin"
}

variable "om_admin_password" {
  description = "Password of the OM admin user. Currently unused (see om_admin_username). Kept so the dev env can wire it through without breaking."
  type        = string
  default     = ""
  sensitive   = true
}

variable "om_url" {
  description = "Internal Ops Manager URL the operator + agents will use to reach OM. The ops-manager module exposes svc/<om_name>-svc on port 8080."
  type        = string
  default     = "http://ops-manager-svc.mongodb.svc.cluster.local:8080"
}

variable "project_name" {
  description = "OM project name. The operator finds-or-creates a project with this name in the discovered org."
  type        = string
  default     = "POC"
}

# -----------------------------------------------------------------------------
# §30.4 — MongoDB core configuration
# -----------------------------------------------------------------------------

variable "mongodb_version" {
  description = "MongoDB Enterprise version. Must match a version OM knows how to deploy (binaries fetched from mongodb.com)."
  type        = string
  default     = "8.0.4-ent"
}

variable "replica_count" {
  description = "Number of ReplicaSet members."
  type        = number
  default     = 3

  validation {
    condition     = var.replica_count >= 1 && var.replica_count <= 50
    error_message = "replica_count must be between 1 and 50."
  }
}

variable "enable_authentication" {
  description = "Enable SCRAM authentication on the ReplicaSet."
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# §30.3 — TLS
# -----------------------------------------------------------------------------

variable "enable_tls" {
  description = "Generate a CA + per-cluster TLS cert and configure the ReplicaSet for TLS."
  type        = bool
  default     = true
}

variable "tls_organization" {
  type    = string
  default = "POC Self-Signed"
}

variable "tls_country" {
  type    = string
  default = "US"
}

variable "tls_validity_hours" {
  type    = number
  default = 8760
}

# -----------------------------------------------------------------------------
# §30.6 — Resources, storage, scheduling
# -----------------------------------------------------------------------------

variable "resource_requests" {
  type = object({
    cpu    = string
    memory = string
  })
  default = {
    cpu    = "200m"
    memory = "500Mi"
  }
}

variable "resource_limits" {
  type = object({
    cpu    = string
    memory = string
  })
  default = {
    cpu    = "500m"
    memory = "1500Mi"
  }
}

variable "data_storage_size" {
  type    = string
  default = "5Gi"
}

variable "logs_storage_size" {
  type    = string
  default = "1Gi"
}

variable "journal_storage_size" {
  type    = string
  default = "1Gi"
}

variable "storage_class" {
  description = "Storage class for cluster PVCs. Empty = AKS default (managed-csi)."
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# §30.7 — MongoDB user
# -----------------------------------------------------------------------------

variable "create_mongodb_user" {
  description = "Create a MongoDBUser CR for an admin user."
  type        = bool
  default     = true
}

variable "mongodb_username" {
  type    = string
  default = "mdb-admin"
}

variable "mongodb_user_password" {
  description = "Password for the MongoDB admin user. Empty = generate via random_password."
  type        = string
  default     = ""
  sensitive   = true
}

variable "mongodb_user_database" {
  type    = string
  default = "admin"
}

variable "mongodb_user_roles" {
  description = "Roles granted to the admin user (each entry is name/database)."
  type = list(object({
    name = string
    db   = string
  }))
  default = [
    { name = "root", db = "admin" },
  ]
}

# -----------------------------------------------------------------------------
# Ordering / shell
# -----------------------------------------------------------------------------

variable "aks_host" {
  description = "AKS API server FQDN — used as a stable identifier in null_resource triggers."
  type        = string
}

variable "kubeconfig_path" {
  type = string
}

variable "ops_manager_id" {
  description = "ID of the ops-manager null_resource. Forces dependency ordering."
  type        = string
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
  description = "How long to wait for the MongoDB CR to reach Running phase."
  default     = 15
}
