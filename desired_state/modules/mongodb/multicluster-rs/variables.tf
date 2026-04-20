# =============================================================================
# MongoDB Multi-Cluster ReplicaSet — Istio service mesh mode.
#
# Inter-member traffic uses <pod>-svc.<ns>.svc.cluster.local; Istio multi-
# primary routes cross-cluster calls through the east-west gateway.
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
  description = "Name of the MongoDBMultiCluster resource."
  type        = string
  default     = "test-rs"
}

variable "create_test_user" {
  description = "Create a SCRAM test user for this RS."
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

variable "tx_members" {
  description = "Number of mongod members in TX."
  type        = number
  default     = 2
}

variable "az_members" {
  description = "Number of mongod members in AZ."
  type        = number
  default     = 1
}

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
  description = "Pass module.ops_manager.om_id here. Used to defer OM admin-key Secret read until OM is Running (kubectl_manifest waits on status.opsManager.phase)."
  type        = string
}

# -----------------------------------------------------------------------------
# TLS — cert secret and CA ConfigMap must be pre-created by the ops-manager module
# -----------------------------------------------------------------------------

variable "enable_tls" {
  description = "Enable TLS on the MongoDBMultiCluster CR."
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

