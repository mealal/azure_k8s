# =============================================================================
# MongoDB Multi-Cluster Sharded Cluster — Istio service mesh mode.
#
# Same DR topology pattern as the multicluster-rs ReplicaSet module:
#   - TX side gets <tx_*_members> mongods, the first one votes (priority=1),
#     the rest are read-only (priority=0, votes=0).
#   - AZ side gets <az_*_members> mongods, all primary-candidates (priority=5).
# Applied independently to each shard and to the config server replica set.
#
# mongos routers are stateless — one per cluster is enough for HA. They get
# clusterSpecList entries with `members` only (no memberConfig).
# =============================================================================

variable "operator_cluster_name" {
  description = "Name of the operator (TX) cluster as registered in MCK."
  type        = string
}

variable "member_cluster_name" {
  description = "Name of the member (AZ) cluster as registered in MCK."
  type        = string
}

variable "rs_name" {
  description = "Name of the MongoDB sharded cluster resource."
  type        = string
  default     = "test-sharded"
}

variable "create_test_user" {
  description = "Create a SCRAM test user for this cluster."
  type        = bool
  default     = true
}

variable "namespace" {
  description = "Kubernetes namespace."
  type        = string
  default     = "mongodb"
}

variable "mongodb_version" {
  description = "MongoDB Enterprise version."
  type        = string
  default     = "8.0.4-ent"
}

variable "shard_count" {
  description = "Number of shards in the cluster. Each shard is its own replica set with the TX/AZ split below."
  type        = number
  default     = 2
}

# -----------------------------------------------------------------------------
# Shard RS topology (applies to every shard)
# -----------------------------------------------------------------------------

variable "tx_shard_members" {
  description = "Mongod members per shard in TX. First one votes (priority=1), the rest are RO (priority=0, votes=0)."
  type        = number
  default     = 3
}

variable "az_shard_members" {
  description = "Mongod members per shard in AZ. All are primary-candidates (priority=5)."
  type        = number
  default     = 2
}

# -----------------------------------------------------------------------------
# Config-server RS topology
# -----------------------------------------------------------------------------

variable "tx_config_members" {
  description = "Config-server replica set members in TX (same priority pattern as shards)."
  type        = number
  default     = 3
}

variable "az_config_members" {
  description = "Config-server replica set members in AZ."
  type        = number
  default     = 2
}

# -----------------------------------------------------------------------------
# mongos routers (stateless — one per cluster is enough for HA)
# -----------------------------------------------------------------------------

variable "tx_mongos_count" {
  description = "mongos pods in TX."
  type        = number
  default     = 1
}

variable "az_mongos_count" {
  description = "mongos pods in AZ."
  type        = number
  default     = 1
}

# -----------------------------------------------------------------------------
# OM linkage (matches multicluster-rs)
# -----------------------------------------------------------------------------

variable "om_api_key_secret_name" {
  description = "Name of the MCK-managed OM admin API key secret."
  type        = string
  default     = "mongodb-ops-manager-admin-key"
}

variable "om_url" {
  description = "External OM URL for Terraform API calls (e.g. Traffic Manager URL). When set, overrides the auto-discovered LB IP URL."
  type        = string
  default     = ""
}

variable "om_applied_anchor" {
  description = "Pass module.ops_manager.om_id here. Used to defer OM admin-key Secret read until OM is Running."
  type        = string
}

# -----------------------------------------------------------------------------
# TLS — cert secret and CA ConfigMap must be pre-created by the ops-manager module
# -----------------------------------------------------------------------------

variable "enable_tls" {
  description = "Enable TLS on the MongoDB sharded cluster CR."
  type        = bool
  default     = false
}

variable "tls_cert_prefix" {
  description = "certsSecretPrefix matching the pre-created secret name."
  type        = string
  default     = "mongodb"
}

variable "tls_ca_configmap_name" {
  description = "Name of the CA ConfigMap (with key ca-pem) in the operator cluster."
  type        = string
  default     = ""

  validation {
    condition     = !var.enable_tls || var.tls_ca_configmap_name != ""
    error_message = "tls_ca_configmap_name must be set when enable_tls is true."
  }
}
