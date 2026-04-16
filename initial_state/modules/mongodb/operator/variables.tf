# =============================================================================
# MongoDB Controllers for Kubernetes — Operator install
#
# Installs the official mongodb/mongodb-kubernetes Helm chart (formerly
# enterprise-operator). Pinned to a known-good version; bump explicitly when
# upgrading.
# =============================================================================

variable "aks_host" {
  description = "AKS API server FQDN — used as a stable cluster identifier in null_resource triggers."
  type        = string
}

variable "kubeconfig_path" {
  description = "Path to the per-cluster kubeconfig file written by the provisioner module."
  type        = string
}

variable "operator_namespace" {
  description = "Namespace to install the operator into."
  type        = string
  default     = "mongodb"
}

variable "operator_chart_version" {
  description = "Helm chart version of mongodb/mongodb-kubernetes."
  type        = string
  default     = "1.6.0"
}

variable "watch_namespaces" {
  description = "Comma-separated list of namespaces the operator should watch for MongoDB CRs. Use '*' for all namespaces. Default 'mongodb' watches only its own namespace, which prevents test clusters in other namespaces from being reconciled."
  type        = string
  default     = "*"
}

variable "create_namespace" {
  description = "Whether the operator install should create its namespace (true) or expect it to already exist."
  type        = bool
  default     = true
}

variable "extra_path_dirs" {
  description = "Colon-separated dirs prepended to PATH before each local-exec, so winget-installed helm is reachable."
  type        = string
  default     = ""
}

variable "depends_on_token" {
  description = "Opaque string forcing dependency ordering against the provisioner module's all_kubeconfigs anchor."
  type        = string
  default     = ""
}

variable "run_from_local" {
  description = "True when the local-exec interpreter should be PowerShell instead of bash."
  type        = bool
  default     = false
}
