# =============================================================================
# Multi-region dev environment
#
# Composes:
#   - module.aks_az          → AKS in Arizona (westus3),     pod CIDR 10.244.0.0/16
#   - module.aks_tx          → AKS in Texas   (southcentralus), pod CIDR 10.245.0.0/16
#   - module.provisioner_az  → kubeconfig + ms_agent_config in Arizona
#   - module.provisioner_tx  → kubeconfig + ms_agent_config in Texas
#
# Phases currently deployed end-to-end by a single `terraform apply` on this
# env stack (state key: multi-region-dev.tfstate):
#   - Phase B: Foundations + VNet peering (read from foundation-{az,tx} states)
#   - Phase C: Two AKS clusters (one per region) with kubenet + UDR pod routing
#   - Phase D: Kubeconfig + ms_agent_config provisioners
#   - Phase E: Istio multi-primary service mesh (shared root CA, east-west GW)
#   - Phase F: MongoDB Kubernetes Controller (MCK) in TX operator cluster
#   - Phase G: MongoDBOpsManager + AppDB (multi-cluster topology)
#   - Phase H: Application Gateway + Traffic Manager (HTTPS-only, TLS+SCRAM)
#   - Phase I: MongoDBMultiCluster test-rs + Ops Manager backup (NFS + rsync)
#
# Naming:
#   - Cluster names use ${prefix}-${region_short} (e.g. aks-poc-az, aks-poc-tx)
#     rather than ${prefix}-${environment}, since multi-region the env name
#     loses meaning per cluster.
# =============================================================================

# Read both regional foundation outputs
data "terraform_remote_state" "foundation_az" {
  backend = "azurerm"
  config = {
    resource_group_name  = var.tfstate_resource_group_name
    storage_account_name = var.tfstate_storage_account_name
    container_name       = var.tfstate_container_name
    key                  = var.foundation_az_state_key
  }
}

data "terraform_remote_state" "foundation_tx" {
  backend = "azurerm"
  config = {
    resource_group_name  = var.tfstate_resource_group_name
    storage_account_name = var.tfstate_storage_account_name
    container_name       = var.tfstate_container_name
    key                  = var.foundation_tx_state_key
  }
}

locals {
  mongodb_ns     = "mongodb"
  cluster_tx     = "${var.prefix}-tx"
  cluster_az     = "${var.prefix}-az"
  om_name        = "ops-manager"
  om_port        = 8443
  tx_aks_subnet  = data.terraform_remote_state.foundation_tx.outputs.aks_subnet_name
  az_aks_subnet  = data.terraform_remote_state.foundation_az.outputs.aks_subnet_name

  common_tags = {
    managed_by  = "terraform"
    environment = var.environment
    prefix      = var.prefix
    stack       = "multi-region-dev"
  }
}

# -----------------------------------------------------------------------------
# Phase C — AKS Arizona
# -----------------------------------------------------------------------------

module "aks_az" {
  source = "../../modules/aks"

  aks_name = "aks-${var.prefix}-az"
  rg_name  = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  location = data.terraform_remote_state.foundation_az.outputs.location

  k8s_version  = null # latest AKS default
  sku_tier     = "Free"
  support_plan = "KubernetesOfficial"

  enable_image_cleaner         = true
  image_cleaner_interval_hours = 168

  node_size                       = var.node_size
  node_disk_size                  = var.node_disk_size
  default_pool_autoscaler_enabled = false
  node_count                      = 1
  max_pods                        = var.max_pods
  availability_zones              = []

  node_snet_id = data.terraform_remote_state.foundation_az.outputs.aks_subnet_id

  # Network — kubenet, AKS-managed outbound public IP.
  # Pod/service CIDRs MUST not overlap with the Texas cluster's CIDRs.
  aks_net_plugin     = "kubenet"
  aks_pod_cidr       = "10.244.0.0/16"
  aks_service_cidr   = "10.0.0.0/16"
  aks_dns_service_ip = "10.0.0.10"
  aks_routing_method = "loadBalancer"
  outbound_pub_ip    = []

  aad_admin_groups = []
  enable_az_rbac   = false

  private_cluster           = false
  enable_oidc_issuer        = false
  enable_workload_identity  = false
  enable_csi_driver         = false
  customer_managed_key      = false
  enable_monitor_metrics    = false
  enable_federated_identity = false

  log_analytics_workspace_id = data.terraform_remote_state.foundation_az.outputs.log_analytics_workspace_id

  tags = merge(local.common_tags, { region = "az", region_long = "westus3" })
}

# -----------------------------------------------------------------------------
# Phase C — AKS Texas
# -----------------------------------------------------------------------------

module "aks_tx" {
  source = "../../modules/aks"

  aks_name = "aks-${var.prefix}-tx"
  rg_name  = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  location = data.terraform_remote_state.foundation_tx.outputs.location

  k8s_version  = null
  sku_tier     = "Free"
  support_plan = "KubernetesOfficial"

  enable_image_cleaner         = true
  image_cleaner_interval_hours = 168

  node_size                       = var.node_size
  node_disk_size                  = var.node_disk_size
  default_pool_autoscaler_enabled = false
  node_count                      = 1
  max_pods                        = var.max_pods
  availability_zones              = []

  node_snet_id = data.terraform_remote_state.foundation_tx.outputs.aks_subnet_id

  # Network — DIFFERENT pod/service CIDRs from Arizona to allow cross-cluster
  # pod-to-pod IP routing across the VNet peering without conflict.
  aks_net_plugin     = "kubenet"
  aks_pod_cidr       = "10.245.0.0/16"
  aks_service_cidr   = "10.1.0.0/16"
  aks_dns_service_ip = "10.1.0.10"
  aks_routing_method = "loadBalancer"
  outbound_pub_ip    = []

  aad_admin_groups = []
  enable_az_rbac   = false

  private_cluster           = false
  enable_oidc_issuer        = false
  enable_workload_identity  = false
  enable_csi_driver         = false
  customer_managed_key      = false
  enable_monitor_metrics    = false
  enable_federated_identity = false

  log_analytics_workspace_id = data.terraform_remote_state.foundation_tx.outputs.log_analytics_workspace_id

  tags = merge(local.common_tags, { region = "tx", region_long = "southcentralus" })
}

# CA is now generated inside the multicluster-operator module (tls.tf).
# The operator Helm release mounts the CA ConfigMap at install time.
# CA cert+key are passed to ops_manager via module outputs.

# -----------------------------------------------------------------------------
# Phase C — Provisioner per cluster (kubeconfig + ms_agent_config only for now)
#
# All optional add-ons (Istio, KEDA, ACR, gateway cert, default GW) are OFF.
# Phase D will flip Istio on for both clusters with multi-primary config.
# -----------------------------------------------------------------------------

module "provisioner_az" {
  source = "../../modules/provisioner"

  providers = {
    kubernetes = kubernetes.az
    helm       = helm.az
    kubectl    = kubectl.az
  }

  rg_name         = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  aks_name        = module.aks_az.aks_name
  aks_id          = module.aks_az.aks_id
  subscription_id = var.subscription_id

  run_from_local  = false
  extra_path_dirs = var.helm_extra_path_dir

  namespaces             = []
  enable_ms_agent_config = true
  enable_cluster_secret  = false
  enable_keda            = false
  enable_istio           = false
  enable_gw_cert         = false
  enable_default_gw      = false
  aks_ro_group           = ""
}

module "provisioner_tx" {
  source = "../../modules/provisioner"

  providers = {
    kubernetes = kubernetes.tx
    helm       = helm.tx
    kubectl    = kubectl.tx
  }

  rg_name         = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  aks_name        = module.aks_tx.aks_name
  aks_id          = module.aks_tx.aks_id
  subscription_id = var.subscription_id

  run_from_local  = false
  extra_path_dirs = var.helm_extra_path_dir

  namespaces             = []
  enable_ms_agent_config = true
  enable_cluster_secret  = false
  enable_keda            = false
  enable_istio           = false
  enable_gw_cert         = false
  enable_default_gw      = false
  aks_ro_group           = ""
}

# -----------------------------------------------------------------------------
# Phase E — MongoDB multi-cluster operator (TX = operator cluster)
#
# Installs MCK in TX with a cross-cluster kubeconfig secret that lets the
# operator manage MongoDB resources in AZ as well. Must run after istio so
# the kubeconfigs written by per_cluster.tf are available.
# -----------------------------------------------------------------------------

module "mongodb_multicluster_operator" {
  source = "../../modules/mongodb/multicluster-operator"

  providers = {
    kubernetes.operator = kubernetes.tx
    kubernetes.member   = kubernetes.az
    helm.operator       = helm.tx
    kubectl.operator    = kubectl.tx
  }

  operator_cluster_name  = local.cluster_tx
  member_cluster_name    = local.cluster_az
  operator_namespace     = local.mongodb_ns
  operator_chart_version = "1.6.0"

  operator_host                   = module.aks_tx.host
  operator_cluster_ca_certificate = module.aks_tx.cluster_ca_certificate
  member_host                     = module.aks_az.host
  member_cluster_ca_certificate   = module.aks_az.cluster_ca_certificate

  enable_tls = true

  depends_on = [module.istio_multicluster]
}

# -----------------------------------------------------------------------------
# Phase F — Ops Manager multi-cluster (TX=cluster0, AZ=cluster1)
#
# Deploys a MongoDBOpsManager CR into TX. MCK reconciles it:
#   - 1 OM pod per cluster (2 total)
#   - AppDB: 3 pods in TX + 2 pods in AZ (5-member replica set)
#   - LoadBalancer per AppDB pod for cross-cluster RS member discovery
# -----------------------------------------------------------------------------

module "ops_manager" {
  source = "../../modules/mongodb/ops-manager"

  providers = {
    kubernetes.operator = kubernetes.tx
    kubernetes.member   = kubernetes.az
    kubectl.operator    = kubectl.tx
    kubectl.member      = kubectl.az
  }

  operator_cluster_name = local.cluster_tx
  member_cluster_name   = local.cluster_az

  om_version    = "8.0.4"
  appdb_version = "8.0.4-ent"

  om_admin_username = var.om_admin_username
  om_admin_password = var.om_admin_password

  tx_om_members    = 1
  az_om_members    = 1
  tx_appdb_members = 3
  az_appdb_members = 2

  enable_tls         = true
  rs_names = ["test-rs"]
  sharded_clusters = [
    { name = "test-sharded", shard_count = 1 },
  ]
  ca_cert_pem        = module.mongodb_multicluster_operator.ca_cert_pem
  ca_private_key_pem = module.mongodb_multicluster_operator.ca_private_key_pem

  enable_backup                  = var.enable_backup
  backup_nfs_server_tx           = var.enable_backup ? azurerm_netapp_volume.backup_tx[0].mount_ip_addresses[0] : ""
  backup_nfs_path_tx             = var.enable_backup ? "/${azurerm_netapp_volume.backup_tx[0].volume_path}" : ""
  backup_nfs_server_az           = var.enable_backup ? azurerm_netapp_volume.backup_az[0].mount_ip_addresses[0] : ""
  backup_nfs_path_az             = var.enable_backup ? "/${azurerm_netapp_volume.backup_az[0].volume_path}" : ""
  backup_snapshot_interval_hours = var.backup_snapshot_interval_hours
  backup_snapshot_retention_days = var.backup_snapshot_retention_days
  backup_pit_window_hours        = var.backup_pit_window_hours

  depends_on = [module.mongodb_multicluster_operator]
}


# -----------------------------------------------------------------------------
# Phase G — Application Gateway (per-region) + Traffic Manager for OM HA
#
# App Gateway supports custom trusted root certificates, so it can verify
# our self-signed CA when proxying HTTPS to OM backends. One App GW per
# region; Traffic Manager provides the global DNS entry.
# -----------------------------------------------------------------------------

module "appgw_tx" {
  source = "../../modules/application-gateway"

  name                = "appgw-om-tx"
  resource_group_name = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  location            = data.terraform_remote_state.foundation_tx.outputs.location
  subnet_id           = data.terraform_remote_state.foundation_tx.outputs.appgw_subnet_id
  backend_ip          = data.kubernetes_service.om_tx_ext.status[0].load_balancer[0].ingress[0].ip
  ca_cert_pem         = module.ops_manager.ca_cert_pem
  frontend_cert_pem   = module.ops_manager.frontend_cert_pem
  frontend_key_pem    = module.ops_manager.frontend_key_pem

  depends_on = [module.ops_manager]
}

module "appgw_az" {
  source = "../../modules/application-gateway"

  name                = "appgw-om-az"
  resource_group_name = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  location            = data.terraform_remote_state.foundation_az.outputs.location
  subnet_id           = data.terraform_remote_state.foundation_az.outputs.appgw_subnet_id
  backend_ip          = data.kubernetes_service.om_az_ext.status[0].load_balancer[0].ingress[0].ip
  ca_cert_pem         = module.ops_manager.ca_cert_pem
  frontend_cert_pem   = module.ops_manager.frontend_cert_pem
  frontend_key_pem    = module.ops_manager.frontend_key_pem

  depends_on = [module.ops_manager]
}

# Per-pod OM internal LB services (App Gateway backends).
# Uses kubectl_manifest instead of kubernetes_service to avoid the
# "Unexpected Identity Change" provider bug with LoadBalancer services.
#
# wait_for_rollout = false: kubectl_manifest's default rollout wait is tuned
# for workload resources (Deployments/StatefulSets) and returns immediately for
# Services, but the Azure cloud-controller still needs ~2-3 min to allocate
# the internal LB IP. The time_sleep.wait_for_lb below bridges that gap before
# the data.kubernetes_service reads run.
resource "kubectl_manifest" "om_tx_ext" {
  provider  = kubectl.tx
  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Service"
    metadata = {
      name      = "${local.om_name}-0-0-svc-external"
      namespace = local.mongodb_ns
      annotations = {
        "service.beta.kubernetes.io/azure-load-balancer-internal" = "true"
        "service.beta.kubernetes.io/azure-load-balancer-internal-subnet" = local.tx_aks_subnet
      }
    }
    spec = {
      type     = "LoadBalancer"
      selector = { controller = "mongodb-enterprise-operator", "statefulset.kubernetes.io/pod-name" = "${local.om_name}-0-0" }
      ports    = [{ port = local.om_port, targetPort = local.om_port }]
    }
  })
  wait_for_rollout = false
  timeouts { create = "5m" }
  depends_on = [module.ops_manager]
}

resource "kubectl_manifest" "om_az_ext" {
  provider  = kubectl.az
  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Service"
    metadata = {
      name      = "${local.om_name}-1-0-svc-external"
      namespace = local.mongodb_ns
      annotations = {
        "service.beta.kubernetes.io/azure-load-balancer-internal" = "true"
        "service.beta.kubernetes.io/azure-load-balancer-internal-subnet" = local.az_aks_subnet
      }
    }
    spec = {
      type     = "LoadBalancer"
      selector = { controller = "mongodb-enterprise-operator", "statefulset.kubernetes.io/pod-name" = "${local.om_name}-1-0" }
      ports    = [{ port = local.om_port, targetPort = local.om_port }]
    }
  })
  wait_for_rollout = false
  timeouts { create = "5m" }
  depends_on = [module.ops_manager]
}

# Wait for Azure internal LB IP assignment. Observed 2-6 min depending on
# service-controller cache freshness after the RBAC grant settles; 300s
# covers the p99 case. If this still times out, the downstream data source
# reads return an empty list and terraform errors "Invalid index". In that
# case, terraform apply again; the data source re-reads with current state.
resource "time_sleep" "wait_for_lb" {
  create_duration = "300s"
  depends_on      = [kubectl_manifest.om_tx_ext, kubectl_manifest.om_az_ext]
}

data "kubernetes_service" "om_tx_ext" {
  provider = kubernetes.tx
  metadata {
    name      = "${local.om_name}-0-0-svc-external"
    namespace = local.mongodb_ns
  }
  depends_on = [time_sleep.wait_for_lb]
}

data "kubernetes_service" "om_az_ext" {
  provider = kubernetes.az
  metadata {
    name      = "${local.om_name}-1-0-svc-external"
    namespace = local.mongodb_ns
  }
  depends_on = [time_sleep.wait_for_lb]
}

# Traffic Manager — global DNS entry routing to healthy App Gateway
resource "azurerm_traffic_manager_profile" "om" {
  name                   = "tm-${var.prefix}-om"
  resource_group_name    = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  traffic_routing_method = "Priority"

  dns_config {
    relative_name = "${var.prefix}-om"
    ttl           = 60
  }

  monitor_config {
    protocol                  = "HTTPS"
    port                      = 443
    path                      = "/"
    expected_status_code_ranges = ["200-399"]
  }
}

resource "azurerm_traffic_manager_azure_endpoint" "tx" {
  name               = "tx-appgw"
  profile_id         = azurerm_traffic_manager_profile.om.id
  target_resource_id = module.appgw_tx.public_ip_id
  priority           = 1
}

resource "azurerm_traffic_manager_azure_endpoint" "az" {
  name               = "az-appgw"
  profile_id         = azurerm_traffic_manager_profile.om.id
  target_resource_id = module.appgw_az.public_ip_id
  priority           = 2
}

# -----------------------------------------------------------------------------
# Phase H — Multi-cluster MongoDB test ReplicaSet
#
# Deploys a 3-member RS (2 TX + 1 AZ) managed by the multi-cluster OM.
# Members talk via <pod>-svc.mongodb.svc.cluster.local; Istio east-west
# gateway routes cross-cluster traffic — no external LB per pod.
# The AZ OM external LB IP is used as the agent→OM URL since AZ agents
# cannot reach the TX-internal ops-manager-svc ClusterIP.
# -----------------------------------------------------------------------------

module "test_rs" {
  source = "../../modules/mongodb/multicluster-rs"

  providers = {
    kubernetes.operator = kubernetes.tx
    kubernetes.member   = kubernetes.az
    kubectl.operator    = kubectl.tx
  }

  operator_cluster_name = local.cluster_tx
  member_cluster_name   = local.cluster_az

  # DR topology — PRIMARY in AZ, 1 SECONDARY in AZ, 1 SECONDARY in TX, 2 RO in TX.
  tx_members = 3
  az_members = 2

  om_applied_anchor = module.ops_manager.om_id
  om_url            = "https://${azurerm_traffic_manager_profile.om.fqdn}"

  enable_tls            = module.ops_manager.om_tls_enabled
  tls_cert_prefix       = module.ops_manager.tls_cert_prefix
  tls_ca_configmap_name = try(module.ops_manager.rs_ca_configmap_names["test-rs"], "")

  depends_on = [module.appgw_tx, module.appgw_az, azurerm_traffic_manager_azure_endpoint.tx, azurerm_traffic_manager_azure_endpoint.az]
}

# -----------------------------------------------------------------------------
# Phase H.2 — Multi-cluster sharded cluster (same DR topology pattern as test-rs)
#
# POC sizing: 1 shard, smaller member counts (TX=2, AZ=1 per shard / config),
# 1 mongos per cluster — keeps the additional pod footprint inside the
# Standard_D4s_v4 / 16 GiB single-node-pool budget alongside OM, AppDB,
# test-rs, MCK, Istio, and the backup daemons. Production sizing should:
#   - bump shard_count to N (one mongo data set per shard partition)
#   - restore the canonical TX=3 (1 SEC + 2 RO) / AZ=2 split
#   - move to a multi-node pool first (sharded clusters with RS=5 per shard
#     plus 5-member config server overflow a single 16 GiB node).
# -----------------------------------------------------------------------------

module "test_sharded" {
  source = "../../modules/mongodb/multicluster-sharded"

  providers = {
    kubernetes.operator = kubernetes.tx
    kubernetes.member   = kubernetes.az
    kubectl.operator    = kubectl.tx
  }

  operator_cluster_name = local.cluster_tx
  member_cluster_name   = local.cluster_az

  rs_name     = "test-sharded"
  shard_count = 1

  tx_shard_members  = 2
  az_shard_members  = 1
  tx_config_members = 2
  az_config_members = 1
  tx_mongos_count   = 1
  az_mongos_count   = 1

  om_applied_anchor = module.ops_manager.om_id
  om_url            = "https://${azurerm_traffic_manager_profile.om.fqdn}"

  enable_tls            = module.ops_manager.om_tls_enabled
  tls_cert_prefix       = module.ops_manager.tls_cert_prefix
  tls_ca_configmap_name = try(module.ops_manager.rs_ca_configmap_names["test-sharded"], "")

  depends_on = [module.appgw_tx, module.appgw_az, azurerm_traffic_manager_azure_endpoint.tx, azurerm_traffic_manager_azure_endpoint.az]
}

# -----------------------------------------------------------------------------
# Phase I.1 — Enable backup for test-rs + set snapshot schedule
#
# Re-runs the backup config script after test_rs is deployed. The ops_manager
# module configures FS store + oplog store, but the target project doesn't
# exist until test_rs deploys. This step enables backup on test-rs cluster
# and sets the snapshot schedule.
# -----------------------------------------------------------------------------

data "external" "enable_test_rs_backup" {
  count   = var.enable_backup ? 1 : 0
  program = ["bash", "${path.module}/../../modules/mongodb/ops-manager/scripts/configure_fs_store.sh"]

  query = {
    om_url                   = "https://${azurerm_traffic_manager_profile.om.fqdn}"
    pub_key                  = data.kubernetes_secret.om_admin_key_env[0].data["publicKey"]
    priv_key                 = data.kubernetes_secret.om_admin_key_env[0].data["privateKey"]
    store_id                 = "fs-nfs-backup"
    store_path               = "/mongodb-backup"
    oplog_uri                = module.ops_manager.oplog_uri
    target_project           = "test-rs"
    snapshot_interval_hours  = tostring(var.backup_snapshot_interval_hours)
    snapshot_retention_days  = tostring(var.backup_snapshot_retention_days)
    pit_window_hours         = tostring(var.backup_pit_window_hours)
  }

  depends_on = [module.test_rs]
}

data "kubernetes_secret" "om_admin_key_env" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.tx

  metadata {
    name      = "mongodb-${local.om_name}-admin-key"
    namespace = local.mongodb_ns
  }

  depends_on = [module.ops_manager]
}

# -----------------------------------------------------------------------------
# Phase I — Backup NFS Infrastructure (Azure NetApp Files)
#
# Single NetApp NFS volume in TX for backup daemon snapshot storage.
# Backup daemon in TX mounts this volume at /mongodb-backup.
#
# Limitation: Azure NetApp Files cross-region replication is not supported
# between southcentralus and westus3 (not a paired region). Backup data
# lives in TX only. If TX goes down, backup data is unavailable until
# TX recovers. For cross-region backup redundancy, use regions that are
# a supported ANF replication pair (e.g. southcentralus ↔ northcentralus).
# -----------------------------------------------------------------------------

# --- TX primary volume (R/W) ---

resource "azurerm_netapp_account" "backup_tx" {
  count = var.enable_backup ? 1 : 0

  name                = "anf-${var.prefix}-tx"
  location            = data.terraform_remote_state.foundation_tx.outputs.location
  resource_group_name = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  tags                = local.common_tags
}

resource "azurerm_netapp_pool" "backup_tx" {
  count = var.enable_backup ? 1 : 0

  name                = "pool-backup-tx"
  location            = data.terraform_remote_state.foundation_tx.outputs.location
  resource_group_name = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  account_name        = azurerm_netapp_account.backup_tx[0].name
  service_level       = "Standard"
  size_in_tb          = 4
  tags                = local.common_tags
}

resource "azurerm_netapp_volume" "backup_tx" {
  count = var.enable_backup ? 1 : 0

  name                = "vol-backup-tx"
  location            = data.terraform_remote_state.foundation_tx.outputs.location
  resource_group_name = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  account_name        = azurerm_netapp_account.backup_tx[0].name
  pool_name           = azurerm_netapp_pool.backup_tx[0].name
  volume_path         = "mongodb-backup"
  service_level       = "Standard"
  subnet_id           = data.terraform_remote_state.foundation_tx.outputs.netapp_subnet_id
  storage_quota_in_gb = var.backup_netapp_volume_gb
  protocols           = ["NFSv4.1"]
  tags                = local.common_tags

  export_policy_rule {
    rule_index          = 1
    allowed_clients     = ["10.50.0.0/16"]
    protocols_enabled   = ["NFSv4.1"]
    unix_read_write     = true
    root_access_enabled = true
  }

  # Speed bump: toggling enable_backup=false or renaming this resource would
  # destroy the NFS volume and the snapshots it holds. Operators must remove
  # this block explicitly before destruction is allowed.
  lifecycle {
    prevent_destroy = true
  }
}

# --- AZ NetApp volume (rsync'd replica from TX) ---

resource "azurerm_netapp_account" "backup_az" {
  count = var.enable_backup ? 1 : 0

  name                = "anf-${var.prefix}-az"
  location            = data.terraform_remote_state.foundation_az.outputs.location
  resource_group_name = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  tags                = local.common_tags
}

resource "azurerm_netapp_pool" "backup_az" {
  count = var.enable_backup ? 1 : 0

  name                = "pool-backup-az"
  location            = data.terraform_remote_state.foundation_az.outputs.location
  resource_group_name = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  account_name        = azurerm_netapp_account.backup_az[0].name
  service_level       = "Standard"
  size_in_tb          = 4
  tags                = local.common_tags
}

resource "azurerm_netapp_volume" "backup_az" {
  count = var.enable_backup ? 1 : 0

  name                = "vol-backup-az"
  location            = data.terraform_remote_state.foundation_az.outputs.location
  resource_group_name = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  account_name        = azurerm_netapp_account.backup_az[0].name
  pool_name           = azurerm_netapp_pool.backup_az[0].name
  volume_path         = "mongodb-backup"
  service_level       = "Standard"
  subnet_id           = data.terraform_remote_state.foundation_az.outputs.netapp_subnet_id
  storage_quota_in_gb = var.backup_netapp_volume_gb
  protocols           = ["NFSv4.1"]
  tags                = local.common_tags

  export_policy_rule {
    rule_index          = 1
    allowed_clients     = ["10.40.0.0/16"]
    protocols_enabled   = ["NFSv4.1"]
    unix_read_write     = true
    root_access_enabled = true
  }

  # Speed bump: toggling enable_backup=false or renaming this resource would
  # destroy the replica volume. Operators must remove this block explicitly
  # before destruction is allowed.
  lifecycle {
    prevent_destroy = true
  }
}

# -----------------------------------------------------------------------------
# Phase D — Istio multi-primary
#
# Installs istiod + east-west gateway on each cluster and writes cross-cluster
# remote secrets so each istiod can watch the other cluster's endpoints.
#
# depends_on both provisioners ensures AKS is up and kubeconfigs are valid
# before this module runs.
# -----------------------------------------------------------------------------

module "istio_multicluster" {
  source = "../../modules/istio-multicluster"

  providers = {
    kubernetes.az = kubernetes.az
    kubernetes.tx = kubernetes.tx
    helm.az       = helm.az
    helm.tx       = helm.tx
    kubectl.az    = kubectl.az
    kubectl.tx    = kubectl.tx
  }

  mesh_id      = "mesh1"
  trust_domain = "cluster.local"

  az_cluster_name = local.cluster_az
  az_aks_name     = module.aks_az.aks_name
  az_network      = "network-az"

  tx_cluster_name = local.cluster_tx
  tx_aks_name     = module.aks_tx.aks_name
  tx_network      = "network-tx"

  az_kube_admin_config_raw = module.aks_az.kube_admin_config_raw
  tx_kube_admin_config_raw = module.aks_tx.kube_admin_config_raw

  depends_on = [module.provisioner_az, module.provisioner_tx]
}
