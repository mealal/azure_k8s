# =============================================================================
# Multi-region dev environment
#
# Composes:
#   - module.aks_az          → AKS in Arizona (westus3),     pod CIDR 10.244.0.0/16
#   - module.aks_tx          → AKS in Texas   (southcentralus), pod CIDR 10.245.0.0/16
#   - module.provisioner_az  → kubeconfig + ms_agent_config in Arizona
#   - module.provisioner_tx  → kubeconfig + ms_agent_config in Texas
#
# Phase progression (by toggle, see the comments inside each module call):
#   - Phase C (here): just the two AKS clusters + minimal provisioner
#   - Phase D: enable Istio multi-primary (modify provisioner)
#   - Phase E: add MongoDB operator in Texas (control plane)
#   - Phase F: add multi-cluster OpsManager
#   - Phase G: Application Gateway + Traffic Manager (HTTPS-only)
#   - Phase H: add multi-cluster MongoDB test cluster
#
# Each phase modifies THIS env file rather than spawning new dirs, so the env
# stays a single coherent stack throughout. State key: multi-region-dev.tfstate.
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
  aks_host        = module.aks_az.fqdn
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id

  use_az_cli_auth = true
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

  tags = local.common_tags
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
  aks_host        = module.aks_tx.fqdn
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id

  use_az_cli_auth = true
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

  tags = local.common_tags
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
  operator_client_certificate     = module.aks_tx.client_certificate
  operator_client_key             = module.aks_tx.client_key
  operator_cluster_ca_certificate = module.aks_tx.cluster_ca_certificate
  member_host                     = module.aks_az.host
  member_client_certificate       = module.aks_az.client_certificate
  member_client_key               = module.aks_az.client_key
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

  tx_om_members    = 1
  az_om_members    = 1
  tx_appdb_members = 3
  az_appdb_members = 2

  enable_tls         = true
  rs_names           = ["test-rs"]
  ca_cert_pem        = module.mongodb_multicluster_operator.ca_cert_pem
  ca_private_key_pem = module.mongodb_multicluster_operator.ca_private_key_pem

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

# Wait for Azure internal LB IP assignment (~2-3 min after service creation)
resource "time_sleep" "wait_for_lb" {
  create_duration = "180s"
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

  subscription_id = var.subscription_id
  extra_path_dirs = var.helm_extra_path_dir

  mesh_id      = "mesh1"
  trust_domain = "cluster.local"

  az_cluster_name = "poc-az"
  az_rg_name      = data.terraform_remote_state.foundation_az.outputs.resource_group_name
  az_aks_name     = module.aks_az.aks_name
  az_aks_id       = module.aks_az.aks_id
  az_aks_host     = module.aks_az.fqdn
  az_network      = "network-az"

  tx_cluster_name = "poc-tx"
  tx_rg_name      = data.terraform_remote_state.foundation_tx.outputs.resource_group_name
  tx_aks_name     = module.aks_tx.aks_name
  tx_aks_id       = module.aks_tx.aks_id
  tx_aks_host     = module.aks_tx.fqdn
  tx_network      = "network-tx"

  az_kube_admin_config_raw = module.aks_az.kube_admin_config_raw
  tx_kube_admin_config_raw = module.aks_tx.kube_admin_config_raw

  depends_on = [module.provisioner_az, module.provisioner_tx]
}
