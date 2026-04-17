# =============================================================================
# MongoDB Controllers for Kubernetes — multi-cluster operator (MCK).
#
# Installs MCK in the TX (operator) cluster and wires cross-cluster access
# so the operator can manage MongoDB resources in the AZ (member) cluster.
# All Kubernetes / Helm work uses provider aliases passed from the root stack.
# =============================================================================

variable "operator_cluster_name" {
  description = "MCK cluster name for TX — key used in the multi-cluster kubeconfig secret."
  type        = string
  default     = "poc-tx"
}

variable "member_cluster_name" {
  description = "MCK cluster name for AZ — key used in the multi-cluster kubeconfig secret."
  type        = string
  default     = "poc-az"
}

variable "operator_namespace" {
  description = "Namespace to install MCK into (also where the kubeconfig secret + member-list CM live)."
  type        = string
  default     = "mongodb"
}

variable "operator_chart_version" {
  description = "Helm chart version of mongodb/mongodb-kubernetes."
  type        = string
  default     = "1.6.0"
}

variable "kubeconfig_secret_name" {
  description = "Name of the Kubernetes Secret that holds per-cluster kubeconfigs for MCK multi-cluster mode."
  type        = string
  default     = "mongodb-enterprise-operator-multi-cluster-kubeconfig"
}

# -----------------------------------------------------------------------------
# Per-cluster AKS coordinates — used to construct the merged kubeconfig secret
# that MCK reads to authenticate against each cluster.
# -----------------------------------------------------------------------------

variable "operator_host" {
  description = "TX (operator) cluster API server URL (from module.aks_tx.host)."
  type        = string
}

variable "operator_client_certificate" {
  description = "Base64 client certificate for the TX admin kubeconfig."
  type        = string
  sensitive   = true
}

variable "operator_client_key" {
  description = "Base64 client key for the TX admin kubeconfig."
  type        = string
  sensitive   = true
}

variable "operator_cluster_ca_certificate" {
  description = "Base64 CA certificate for the TX admin kubeconfig."
  type        = string
  sensitive   = true
}

variable "member_host" {
  description = "AZ (member) cluster API server URL (from module.aks_az.host)."
  type        = string
}

variable "member_client_certificate" {
  description = "Base64 client certificate for the AZ admin kubeconfig."
  type        = string
  sensitive   = true
}

variable "member_client_key" {
  description = "Base64 client key for the AZ admin kubeconfig."
  type        = string
  sensitive   = true
}

variable "member_cluster_ca_certificate" {
  description = "Base64 CA certificate for the AZ admin kubeconfig."
  type        = string
  sensitive   = true
}

variable "enable_tls" {
  description = "Generate TLS CA and create ConfigMap for OM. The operator Helm release is configured to trust this CA."
  type        = bool
  default     = false
}

variable "om_name" {
  description = "OpsManager CR name (used for CA ConfigMap naming)."
  type        = string
  default     = "ops-manager"
}

variable "tls_organization" {
  description = "Organization field in CA certificate subject."
  type        = string
  default     = "MongoDB POC"
}

variable "tls_validity_hours" {
  description = "CA certificate validity (hours)."
  type        = number
  default     = 87600
}
