# =============================================================================
# Provisioner module variables
#
# camelCase doc names are noted alongside snake_case Terraform names.
# Defaults are POC-minimal: kubeconfig + ms_agent_config are on, everything
# else (Istio, KEDA, ACR pull, RBAC group, default gateway) is OFF.
# =============================================================================

# -----------------------------------------------------------------------------
# §12.1 — Cluster identity & execution context
# -----------------------------------------------------------------------------

variable "rg_name" {
  description = "Resource group of the AKS cluster." # rgName
  type        = string
}

variable "aks_name" {
  description = "AKS cluster name." # aksName
  type        = string
}

variable "aks_host" {
  description = "AKS API server FQDN — used as a stable cluster identifier in null_resource triggers." # aksHost
  type        = string
}

variable "aks_id" {
  description = "AKS resource ID. Used as a depends_on anchor on the cluster module."
  type        = string
}

variable "subscription_id" {
  description = "Azure subscription ID."
  type        = string
}

variable "tenant_id" {
  description = "Azure AD tenant ID."
  type        = string
}

variable "use_az_cli_auth" {
  description = "When true, the local-exec provisioners assume the operator already ran `az login` (interactive). When false, they expect SPN env vars (ARM_CLIENT_ID/SECRET)."
  type        = bool
  default     = true
}

variable "run_from_local" {
  description = "True if running from a Windows shell — switches the local-exec interpreter to PowerShell." # runFromLocal
  type        = bool
  default     = false
}

variable "depends_on_token" {
  description = "Opaque string used to force evaluation order between modules." # dependson
  type        = string
  default     = ""
}

variable "extra_path_dirs" {
  description = "Colon-separated directories to prepend to PATH before each local-exec runs. Use this when winget-installed binaries (helm) are on the user PATH but not on Terraform's inherited PATH."
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# §23 — Namespace bootstrap
# -----------------------------------------------------------------------------

variable "namespaces" {
  description = "Kubernetes namespaces to ensure exist before other add-ons run." # namespaces
  type        = list(string)
  default     = []
}

# -----------------------------------------------------------------------------
# §13 — ACR cluster pull secret (OFF by default — no ACR yet)
# -----------------------------------------------------------------------------

variable "enable_cluster_secret" {
  description = "Create the cluster-wide acrpull docker-registry secret + replication CronJob." # enableClusterSecret
  type        = bool
  default     = false
}

variable "acr_name" {
  type    = string
  default = ""
} # acr_name
variable "acr_username" {
  type    = string
  default = ""
} # acr_uname
variable "acr_password" {
  type      = string
  default   = ""
  sensitive = true
} # acr_passwd

# -----------------------------------------------------------------------------
# §21 — Container Insights agent ConfigMap (ON by default — free, useful)
# -----------------------------------------------------------------------------

variable "enable_ms_agent_config" {
  description = "Apply container-azm-ms-agentconfig to kube-system." # enableMSAgentConfig
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# §26 — Read-only AAD group cluster binding
# -----------------------------------------------------------------------------

variable "aks_ro_group" {
  description = "Azure AD group object ID granted cluster-view via ClusterRoleBinding. Empty disables." # aksRoGroup
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# §22 — KEDA
# -----------------------------------------------------------------------------

variable "enable_keda" {
  description = "Install KEDA via Helm in ns-core (or var.keda_namespace)." # enableKeda
  type        = bool
  default     = false
}

variable "keda_version" {
  description = "KEDA Helm chart version." # kedaVersion
  type        = string
  default     = "2.16.0"
}

variable "keda_namespace" {
  type    = string
  default = "keda"
}

# -----------------------------------------------------------------------------
# §19 — Istio
# -----------------------------------------------------------------------------

variable "enable_istio" {
  description = "Install Istio (istio-base + istiod + istio-ingress) from vendored charts." # enableIstio
  type        = bool
  default     = false
}

variable "istio_version" {
  description = "Vendored Istio chart version. Must match the chart copies under modules/provisioner/charts." # istioVersion
  type        = string
  default     = "1.24.2"
}

variable "istio_min_replica_count" {
  description = "Min replicas for istiod and ingress autoscaler." # istioMinReplicaCount
  type        = number
  default     = 1
}

variable "istio_lb_pip_id" {
  description = "Optional Azure public IP resource ID to bind the istio-ingress LB to. Empty = AKS auto-assigns one." # istioLBip
  type        = string
  default     = ""
}

variable "azure_public_ip_rg" {
  description = "Resource group that holds the Istio public IP (when one is supplied)." # azurePublicIpRG
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# §24 + §20.1 — Self-signed gateway TLS cert + default Istio Gateway
# -----------------------------------------------------------------------------

variable "enable_gw_cert" {
  description = "Generate a self-signed TLS cert and create a kubernetes.io/tls secret in istio-system." # importGwCert (repurposed for self-signed)
  type        = bool
  default     = false
}

variable "gw_cert_common_name" {
  description = "CN/SAN for the self-signed gateway certificate."
  type        = string
  default     = "default.example.local"
}

variable "gw_cert_extra_sans" {
  description = "Additional DNS SANs for the gateway certificate."
  type        = list(string)
  default     = []
}

variable "gw_cert_validity_hours" {
  description = "Validity of the self-signed cert in hours (default 1 year)."
  type        = number
  default     = 8760
}

variable "k8s_secret_name" {
  description = "Name of the kubernetes.io/tls secret that holds the gateway cert in istio-system." # k8SecretName
  type        = string
  default     = "default-gw-tls"
}

variable "enable_default_gw" {
  description = "Create the Istio Gateway resource that uses the TLS secret above." # enableMyDefaultGW (was enableIvantiDefaultGW)
  type        = bool
  default     = false
}

variable "istio_gw_name" {
  description = "Logical name for the default Istio Gateway." # istioDefaultGwName
  type        = string
  default     = "default-gw"
}

variable "istio_gw_domain" {
  description = "Hostname the Gateway answers for." # istioGwDomain
  type        = string
  default     = "default.example.local"
}

variable "enable_grpc" {
  description = "Add a gRPC port to the default Gateway." # enableGrpc
  type        = bool
  default     = false
}

variable "istio_grpc_domain" {
  type    = string
  default = ""
} # istioGrpcDomain
variable "istio_grpc_port" {
  type    = number
  default = 8443
} # istioGrpcPort

# -----------------------------------------------------------------------------
# Key Vault cert import — alternative to self-signed gateway cert
#
# Mutually exclusive with enable_gw_cert. When enabled, pulls a TLS certificate
# from Azure Key Vault and writes it to the same kubernetes.io/tls secret
# (var.k8s_secret_name) the self-signed path would have written.
# -----------------------------------------------------------------------------

variable "enable_imported_gw_cert" {
  description = "Import a TLS cert from Azure Key Vault and create kubernetes.io/tls secret in istio-system. Mutually exclusive with enable_gw_cert."
  type        = bool
  default     = false
}

variable "kv_resource_group_name" {
  description = "Resource group of the Azure Key Vault used by enable_imported_gw_cert and enable_pkcs12_secret."
  type        = string
  default     = ""
}

variable "kv_vault_name" {
  description = "Name of the Azure Key Vault used by enable_imported_gw_cert and enable_pkcs12_secret."
  type        = string
  default     = ""
}

variable "kv_gw_cert_name" {
  description = "Name of the certificate in Key Vault to import as the gateway TLS secret."
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# PKCS12 secret import — generic Key-Vault → k8s Secret bridge
#
# Creates an opaque k8s Secret containing a single data key `cert.pfx` with the
# raw PKCS12 blob pulled from Key Vault. Independent from the gateway cert flow.
# -----------------------------------------------------------------------------

variable "enable_pkcs12_secret" {
  description = "Import a PKCS12 cert from Key Vault and create an opaque k8s secret containing the PFX blob."
  type        = bool
  default     = false
}

variable "pkcs12_kv_cert_name" {
  description = "Name of the PKCS12 certificate in Key Vault (uses kv_resource_group_name + kv_vault_name)."
  type        = string
  default     = ""
}

variable "pkcs12_secret_namespace" {
  description = "Kubernetes namespace where the PKCS12 secret will be created."
  type        = string
  default     = "default"
}

variable "pkcs12_secret_name" {
  description = "Name of the opaque k8s secret holding the PFX blob."
  type        = string
  default     = "pkcs12-cert"
}

# -----------------------------------------------------------------------------
# Extra Istio ingress gateways (optional, list form)
#
# Each entry deploys the same vendored gateway chart (charts/gateway) under a
# distinct Helm release name. Used for isolating traffic classes onto dedicated
# ingress LoadBalancers. Default empty = feature off.
# -----------------------------------------------------------------------------

variable "extra_ingress_gateways" {
  description = <<-DESC
    Additional Istio ingress gateways to deploy beyond the default istio-ingress.
    Each entry deploys the vendored gateway chart under a distinct name.
    Empty list disables this feature.

    Fields:
      name              Helm release / Service name.
      namespace         Namespace the gateway is deployed to (default istio-system).
      lb_pip_id         Optional Azure public IP resource ID; empty = AKS auto-assigns.
      azure_pip_rg      Resource group of lb_pip_id (required when lb_pip_id is set).
      min_replica_count Min replicas for the HPA.
  DESC
  type = list(object({
    name              = string
    namespace         = optional(string, "istio-system")
    lb_pip_id         = optional(string, "")
    azure_pip_rg      = optional(string, "")
    min_replica_count = optional(number, 1)
  }))
  default = []
}

# -----------------------------------------------------------------------------
# Common
# -----------------------------------------------------------------------------

variable "tags" {
  description = "Tags for any Azure resources created by this module."
  type        = map(string)
  default     = {}
}
