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

variable "om_external_svc_name" {
  description = "Name of the OM external LoadBalancer Service in the member cluster (MCK creates this when externalConnectivity is set on the OM CR clusterSpecList)."
  type        = string
  default     = "ops-manager-svc-ext"
}

variable "om_external_svc_port" {
  description = "Port of the OM external LB."
  type        = number
  default     = 8080
}

variable "om_applied_anchor" {
  description = "Pass module.ops_manager.om_id here. Used to defer OM admin-key Secret read until OM is Running (kubectl_manifest waits on status.opsManager.phase)."
  type        = string
}

