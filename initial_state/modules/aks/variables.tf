# =============================================================================
# AKS module variables
#
# Variable names use snake_case (Terraform convention). The trailing comment on
# each variable maps to the camelCase name used in the source guide
# (azure-aks-platform-terraform-modules-implementation-guide.md) to make
# cross-referencing trivial.
#
# Defaults are tuned for a cheap POC: smallest viable B-series node, Free SKU
# control plane, autoscaler off, all optional features (CMK, private cluster,
# Managed Prometheus, federated identity, additional node pools) disabled.
# =============================================================================

# -----------------------------------------------------------------------------
# §4.1 — Naming, location, cluster basics
# -----------------------------------------------------------------------------

variable "aks_name" {
  description = "AKS cluster name."
  type        = string
}

variable "rg_name" {
  description = "Resource group that holds the cluster."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "k8s_version" {
  description = "Kubernetes version (e.g. 1.31.1). Set null to let AKS pick the default."
  type        = string
  default     = null
}

variable "sku_tier" {
  description = "Control plane SKU. Free | Standard | Premium. Free is fine for POC and saves ~$73/mo."
  type        = string
  default     = "Free"

  validation {
    condition     = contains(["Free", "Standard", "Premium"], var.sku_tier)
    error_message = "sku_tier must be one of Free, Standard, Premium."
  }
}

variable "support_plan" {
  description = "Support plan: KubernetesOfficial | AKSLongTermSupport."
  type        = string
  default     = "KubernetesOfficial"
}

variable "cost_analysis_enabled" {
  description = "Enable AKS cost analysis (requires Standard or Premium SKU)."
  type        = bool
  default     = false
}

variable "enable_image_cleaner" {
  description = "Enable Image Cleaner to remove unused container images from nodes." # enableImageCleaner
  type        = bool
  default     = true
}

variable "image_cleaner_interval_hours" {
  description = "Hours between Image Cleaner runs." # imageCleanerInvervalHours
  type        = number
  default     = 168
}

variable "tags" {
  description = "Tags applied to all resources."
  type        = map(string)
  default     = {}
}

# -----------------------------------------------------------------------------
# §4.1 — Private cluster
# -----------------------------------------------------------------------------

variable "private_cluster" {
  description = "Make the API server private." # privateCluster
  type        = bool
  default     = false
}

variable "private_dns_zone_id" {
  description = "Custom private DNS zone ID for the API server. Use 'System', 'None', or a resource ID." # privateDnsZoneId
  type        = string
  default     = null
}

variable "private_cluster_public_fqdn" {
  description = "When the cluster is private, also publish a public FQDN." # privateClusterPublicFQDN
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# §4.1.1 — Network profile
# -----------------------------------------------------------------------------

variable "aks_net_plugin" {
  description = "Network plugin: kubenet | azure." # aksNetPlugin
  type        = string
  default     = "kubenet"
}

variable "aks_pod_cidr" {
  description = "Pod CIDR (kubenet only). Must not overlap subnet/service CIDR." # aksPodCIDR
  type        = string
  default     = "10.244.0.0/16"
}

variable "aks_service_cidr" {
  description = "Service CIDR." # aksServiceCIDR
  type        = string
  default     = "10.0.0.0/16"
}

variable "aks_dns_service_ip" {
  description = "DNS service IP (must be inside aks_service_cidr)." # aksDnsServiceIP
  type        = string
  default     = "10.0.0.10"
}

variable "aks_routing_method" {
  description = "Outbound routing: loadBalancer | userDefinedRouting | userAssignedNATGateway." # aksRoutingMethod
  type        = string
  default     = "loadBalancer"
}

variable "outbound_pub_ip" {
  description = "List of outbound public IP resource IDs (only when aks_routing_method = loadBalancer). Empty = AKS auto-creates one." # outboundPubIP
  type        = list(string)
  default     = []
}

variable "snat_ports" {
  description = "SNAT ports allocated per node when using LB outbound." # snatPorts
  type        = number
  default     = 0
}

# -----------------------------------------------------------------------------
# §4.1.2 — Default node pool
# -----------------------------------------------------------------------------

variable "node_size" {
  description = "VM size for the default node pool. B2s = ~$30/mo, cheapest viable." # nodeSize
  type        = string
  default     = "Standard_B2s"
}

variable "node_disk_size" {
  description = "OS disk size (GB) for the default pool." # nodeDiskSize
  type        = number
  default     = 32
}

variable "default_pool_autoscaler_enabled" {
  description = "Enable cluster autoscaler on the default pool." # default_pool_autoscaler_enabled
  type        = bool
  default     = false
}

variable "node_count" {
  description = "Fixed node count when autoscaler is disabled." # nodeCount
  type        = number
  default     = 1
}

variable "node_min_count" {
  description = "Min nodes when autoscaler is enabled." # nodeMinCount
  type        = number
  default     = 1
}

variable "node_max_count" {
  description = "Max nodes when autoscaler is enabled." # nodeMaxCount
  type        = number
  default     = 3
}

variable "max_pods" {
  description = "Max pods per node." # maxPods
  type        = number
  default     = 30
}

variable "availability_zones" {
  description = "AZ list for the default pool. Empty/null = none (cheaper, no zone redundancy)." # availabilityZones
  type        = list(string)
  default     = []
}

variable "node_snet_id" {
  description = "Subnet ID for the default node pool." # nodeSNetID
  type        = string
}

# -----------------------------------------------------------------------------
# §4.1.3 — Identity
# -----------------------------------------------------------------------------

variable "user_assigned_identity_id" {
  description = "Pre-existing UAI ID to attach to the cluster. Null = SystemAssigned (or module-managed UAI when CMK/private cluster is on)." # userAssignedIdentityId
  type        = string
  default     = null
}

# -----------------------------------------------------------------------------
# §4.2 — Azure AD / RBAC
# -----------------------------------------------------------------------------

variable "aad_tenant_id" {
  description = "Azure AD tenant ID for cluster RBAC. Null = use the subscription's tenant." # aadTenantID
  type        = string
  default     = null
}

variable "aad_admin_groups" {
  description = "Object IDs of AAD groups granted cluster-admin." # aadAdminGroups
  type        = list(string)
  default     = []
}

variable "enable_az_rbac" {
  description = "Enable Azure RBAC for Kubernetes authorization." # enableAzRBAC
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# §4.3 — Workload identity / OIDC / CSI
# -----------------------------------------------------------------------------

variable "enable_oidc_issuer" {
  description = "Expose the OIDC issuer." # enableOidcIssuer
  type        = bool
  default     = false
}

variable "enable_workload_identity" {
  description = "Enable AKS workload identity." # enableWorkloadIdentity
  type        = bool
  default     = false
}

variable "enable_csi_driver" {
  description = "Enable Key Vault Secrets Provider CSI driver." # enableCsiDriver
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# §4.4 — Autoscaler profile (only consulted when any pool's autoscaler is on)
# -----------------------------------------------------------------------------

variable "autoscaler_balance_similar_nodes" { # autoscalerBalanceSimilarNodes
  type    = bool
  default = false
}
variable "autoscaler_daemonset_evict_empty_nodes" { # autoscalerDaemonsetEcivtEmptyNodes
  type    = bool
  default = true
}
variable "autoscaler_daemonset_evict_occupied_nodes" { # autoscalerDaemonsetEcivtOccupyNodes
  type    = bool
  default = true
}
variable "autoscaler_empty_bulk_delete" { # autoscalerEmptyBulkDelete
  type    = string
  default = "10"
}
variable "autoscaler_expander" { # autoscalerExpander — least-waste|priority|most-pods|random
  type    = string
  default = "random"
}
variable "autoscaler_ignore_daemonsets_util" { # autoscalerIgnoreDaemonsetsUtil
  type    = bool
  default = false
}
variable "autoscaler_max_term_sec" { # autoscalerMaxTermSec
  type    = string
  default = "600"
}
variable "autoscaler_max_node_provision_time" { # autoscalerMaxNodeProvisionTime
  type    = string
  default = "15m"
}
variable "autoscaler_max_unready_nodes" { # autoscalerMaxUnreadyNodes
  type    = number
  default = 3
}
variable "autoscaler_max_unready_percent" { # autoscalerMaxUnreadyPercent
  type    = number
  default = 45
}
variable "autoscaler_new_pod_scaleup_delay" { # autoscalerNewPodScaleUpDelay
  type    = string
  default = "10s"
}
variable "autoscaler_scaledown_delay_add" { # autoscalerScaledownDelayAdd
  type    = string
  default = "10m"
}
variable "autoscaler_scaledown_delay_delete" { # autoscalerScaledownDelayDelete
  type    = string
  default = "10s"
}
variable "autoscaler_scaledown_delay_failure" { # autoscalerScaledownDelayFailure
  type    = string
  default = "3m"
}
variable "autoscaler_scaledown_unneeded" { # autoscalerScaledownUnneeded
  type    = string
  default = "10m"
}
variable "autoscaler_scaledown_unready" { # autoscalerScaledownUnready
  type    = string
  default = "20m"
}
variable "autoscaler_scaledown_util_threshold" { # autoscalerScaledownUtilThreshold
  type    = string
  default = "0.5"
}
variable "autoscaler_scan_interval" { # autoscalerScanInterval
  type    = string
  default = "10s"
}
variable "autoscaler_skip_nodes_with_local_storage" { # autoscalerSkipNodesWithLS
  type    = bool
  default = false
}
variable "autoscaler_skip_nodes_with_system_pods" { # autoscalerSkipNodesWithSystemPods
  type    = bool
  default = true
}

# -----------------------------------------------------------------------------
# §4.5.1 — Fixed second node pool (nodePool01)
# -----------------------------------------------------------------------------

variable "enable_node_pool_01" {
  description = "Create the fixed second node pool." # enableNodePool01
  type        = bool
  default     = false
}

variable "node_pool_01_name" {
  type    = string
  default = "pool01"
}

variable "node_pool_01_os" {
  description = "Linux | Windows" # nodePool01OS
  type        = string
  default     = "Linux"
}

variable "node_pool_01_node_size" {
  type    = string
  default = "Standard_B2s"
}

variable "node_pool_01_os_sku" {
  type    = string
  default = "Ubuntu"
}

variable "node_pool_01_node_disk_size" {
  type    = number
  default = 32
}

variable "node_pool_01_autoscaler_enabled" {
  type    = bool
  default = false
}

variable "node_pool_01_node_count" {
  type    = number
  default = 1
}

variable "node_pool_01_node_min_count" {
  type    = number
  default = 1
}

variable "node_pool_01_node_max_count" {
  type    = number
  default = 3
}

variable "node_pool_01_snet_id" {
  type    = string
  default = null
}

variable "node_pool_01_node_labels" {
  type    = map(string)
  default = {}
}

variable "node_pool_01_node_taints" {
  type    = list(string)
  default = ["dedicated=workload:NoSchedule"]
}

variable "node_pool_01_win_outbound_nat" {
  description = "Windows outbound NAT enabled (Windows pools only). Null = block omitted." # nodePool01WinOutNat
  type        = bool
  default     = null
}

# -----------------------------------------------------------------------------
# §4.5.2 — Generic additional pools (map of objects)
# -----------------------------------------------------------------------------

variable "additional_node_pools" {
  description = "Arbitrary node pools keyed by logical id."
  type = map(object({
    name                        = string
    vm_size                     = optional(string, "Standard_B2s")
    os_type                     = optional(string, "Linux")
    os_sku                      = optional(string, "Ubuntu")
    os_disk_size_gb             = optional(number, 40)
    auto_scaling_enabled        = bool
    min_count                   = optional(number)
    max_count                   = optional(number)
    node_count                  = optional(number, 1)
    max_pods                    = optional(number)
    vnet_subnet_id              = optional(string)
    zones                       = optional(list(string))
    node_labels                 = optional(map(string), {})
    node_taints                 = optional(list(string), [])
    enable_windows_outbound_nat = optional(bool)
    enable_vm_max_map_count     = optional(bool, false)
  }))
  default = {}
}

# -----------------------------------------------------------------------------
# §5 — Customer-managed disk encryption (CMK)
# -----------------------------------------------------------------------------

variable "customer_managed_key" {
  description = "Master flag for CMK disk encryption." # customerManagedKey
  type        = bool
  default     = false
}

variable "cmk_kv_id" {
  description = "Key Vault resource ID hosting the CMK." # cmkKvId
  type        = string
  default     = null
}

variable "cmk_kv_key_perms" {
  description = "Key permissions for the operator (access policy variant)." # cmkKvKeyPerms
  type        = list(string)
  default     = ["Get", "Create", "Delete", "List", "Restore", "Recover", "UnwrapKey", "WrapKey", "Purge", "Encrypt", "Decrypt", "Sign", "Verify", "GetRotationPolicy", "SetRotationPolicy"]
}

variable "cmk_kv_aks_key_perms" {
  description = "Key permissions for the AKS managed identity." # cmkKvAksKeyPerms
  type        = list(string)
  default     = ["Get", "WrapKey", "UnwrapKey"]
}

variable "cmk_kv_key_type" {
  type    = string
  default = "RSA"
}

variable "cmk_kv_key_size" {
  type    = number
  default = 4096
}

variable "cmk_kv_key_opts" {
  type    = list(string)
  default = ["decrypt", "encrypt", "sign", "unwrapKey", "verify", "wrapKey"]
}

variable "cmk_create_kv_access_policy" {
  description = "Create a Key Vault access policy for the current operator." # cmkCreateKvAccessPolicy
  type        = bool
  default     = false
}

variable "cmk_create_rbac_access_policy" {
  description = "Use RBAC role assignment instead of an access policy." # cmkCreateRbacAccessPolicy
  type        = bool
  default     = true
}

# -----------------------------------------------------------------------------
# §6 — Managed Prometheus (Azure Monitor Metrics)
# -----------------------------------------------------------------------------

variable "enable_monitor_metrics" {
  description = "Provision Monitor workspace + DCE/DCR + associations for AKS." # enableMonitorMetrics
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------
# §7 — Federated identity (workload identity)
# -----------------------------------------------------------------------------

variable "enable_federated_identity" {
  description = "Create a federated identity credential bound to the cluster's OIDC issuer." # enableFederatedIdentity
  type        = bool
  default     = false
}

variable "federated_credential_namespace" {
  description = "Kubernetes namespace for the service account." # federatedCredentialNamespace
  type        = string
  default     = ""
}

variable "federated_credential_sa_name" {
  description = "Kubernetes service account name." # federatedCredentialSaName
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# §8 — OMS agent (Log Analytics)
# -----------------------------------------------------------------------------

variable "log_analytics_workspace_id" {
  description = "Log Analytics workspace ID for the OMS agent. Empty = OMS disabled." # logAnalyticsWorkspaceId
  type        = string
  default     = ""
}
