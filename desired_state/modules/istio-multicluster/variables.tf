# =============================================================================
# istio-multicluster module variables
#
# Installs Istio multi-primary on two AKS clusters in the same Azure mesh ID.
# Both clusters are primaries (no remote-only). Each gets its own istiod +
# east-west gateway. Cross-cluster secrets are written after both are up.
# =============================================================================

variable "subscription_id" {
  description = "Azure subscription ID (same for both clusters in this POC)."
  type        = string
}

variable "mesh_id" {
  description = "Istio mesh ID shared by both clusters."
  type        = string
  default     = "mesh1"
}

variable "trust_domain" {
  description = "Istio SPIFFE trust domain — must match across all clusters for cross-cluster mTLS."
  type        = string
  default     = "cluster.local"
}

variable "extra_path_dirs" {
  description = "Colon-separated directories prepended to PATH in local-exec (for winget helm)."
  type        = string
  default     = ""
}

variable "cacerts_dir" {
  description = <<-EOT
    Path to a directory containing the shared Istio plug-in CA files:
      ca-cert.pem, ca-key.pem, root-cert.pem, cert-chain.pem

    Both clusters are configured with this CA so that cross-cluster mTLS
    succeeds (each cluster's workload certs are signed by the same root).
    Defaults to the module-local certs/ subdirectory.

    Generate once with:
      openssl genrsa -out certs/root-key.pem 4096
      openssl req -new -x509 -days 3650 -key certs/root-key.pem \
        -out certs/root-cert.pem -subj "//O=cluster.local"
      cp certs/root-cert.pem certs/ca-cert.pem
      cp certs/root-key.pem  certs/ca-key.pem
      cp certs/root-cert.pem certs/cert-chain.pem
  EOT
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# Cluster AZ (Arizona / westus3)
# -----------------------------------------------------------------------------

variable "az_cluster_name" {
  description = "Istio cluster name for Arizona cluster — must be unique in the mesh."
  type        = string
}

variable "az_rg_name" {
  description = "Azure resource group containing the Arizona AKS cluster."
  type        = string
}

variable "az_aks_name" {
  description = "AKS resource name for the Arizona cluster."
  type        = string
}

variable "az_aks_id" {
  description = "AKS resource ID for Arizona — triggers re-run when cluster is replaced."
  type        = string
}

variable "az_aks_host" {
  description = "Arizona AKS API server FQDN — used as stable trigger identifier."
  type        = string
}

variable "az_network" {
  description = "Istio network label for the Arizona cluster."
  type        = string
  default     = "network-az"
}

# -----------------------------------------------------------------------------
# Cluster TX (Texas / southcentralus)
# -----------------------------------------------------------------------------

variable "tx_cluster_name" {
  description = "Istio cluster name for Texas cluster — must be unique in the mesh."
  type        = string
}

variable "tx_rg_name" {
  description = "Azure resource group containing the Texas AKS cluster."
  type        = string
}

variable "tx_aks_name" {
  description = "AKS resource name for the Texas cluster."
  type        = string
}

variable "tx_aks_id" {
  description = "AKS resource ID for Texas — triggers re-run when cluster is replaced."
  type        = string
}

variable "tx_aks_host" {
  description = "Texas AKS API server FQDN — used as stable trigger identifier."
  type        = string
}

variable "tx_network" {
  description = "Istio network label for the Texas cluster."
  type        = string
  default     = "network-tx"
}

# -----------------------------------------------------------------------------
# Raw admin kubeconfigs — needed to build Istio remote-cluster secrets that
# each istiod uses to watch the peer cluster's endpoints.
# -----------------------------------------------------------------------------

variable "az_kube_admin_config_raw" {
  description = "Raw admin kubeconfig YAML for the AZ cluster (from module.aks_az.kube_admin_config_raw)."
  type        = string
  sensitive   = true
}

variable "tx_kube_admin_config_raw" {
  description = "Raw admin kubeconfig YAML for the TX cluster (from module.aks_tx.kube_admin_config_raw)."
  type        = string
  sensitive   = true
}
