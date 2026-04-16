# =============================================================================
# Environment: dev
#
# Composes the modules and feeds them outputs from the foundation stack.
# Phase 1 wires only the AKS module. Phase 2 (provisioner) and Phase 3 (mongodb)
# will be added here as additional `module` blocks once they exist.
# =============================================================================

# Read the foundation stack's outputs (RG, subnets, KV, LAW).
data "terraform_remote_state" "foundation" {
  backend = "azurerm"
  config = {
    resource_group_name  = var.tfstate_resource_group_name
    storage_account_name = var.tfstate_storage_account_name
    container_name       = var.tfstate_container_name
    key                  = var.foundation_state_key
  }
}

locals {
  base = "${var.prefix}-${var.environment}"

  common_tags = {
    managed_by  = "terraform"
    environment = var.environment
    prefix      = var.prefix
  }
}

module "aks" {
  source = "../../modules/aks"

  # ---------------------------------------------------------------------------
  # Naming + location (from foundation)
  # ---------------------------------------------------------------------------
  aks_name = "aks-${local.base}"
  rg_name  = data.terraform_remote_state.foundation.outputs.resource_group_name
  location = data.terraform_remote_state.foundation.outputs.location

  # ---------------------------------------------------------------------------
  # POC defaults — cheap path
  # ---------------------------------------------------------------------------
  k8s_version  = null # let AKS pick the default
  sku_tier     = "Free"
  support_plan = "KubernetesOfficial"

  enable_image_cleaner         = true
  image_cleaner_interval_hours = 168

  # Phase 3 sizing: D4s_v4 (4 vCPU, 16 GB) needed to host the MongoDB
  # Enterprise Operator + Ops Manager (~4 GB heap) + AppDB ReplicaSet + the
  # test MongoDB ReplicaSet + system pods. Single node, no autoscaler.
  # v4 instead of v5 because subscription has 0 DSv5 quota in westus3 but 10
  # vCPU available in DSv4 family — same RAM/CPU, same price.
  node_size                       = "Standard_D4s_v4"
  node_disk_size                  = 64
  default_pool_autoscaler_enabled = false
  node_count                      = 1
  max_pods                        = 60
  availability_zones              = []

  node_snet_id = data.terraform_remote_state.foundation.outputs.aks_subnet_id

  # ---------------------------------------------------------------------------
  # Network — kubenet, AKS-managed outbound IP (cheapest)
  # ---------------------------------------------------------------------------
  aks_net_plugin     = "kubenet"
  aks_pod_cidr       = "10.244.0.0/16"
  aks_service_cidr   = "10.0.0.0/16"
  aks_dns_service_ip = "10.0.0.10"
  aks_routing_method = "loadBalancer"
  outbound_pub_ip    = [] # AKS auto-creates one

  # ---------------------------------------------------------------------------
  # AAD RBAC — kept off for the first apply (no admin groups configured yet).
  # When you have a group object ID, set aad_admin_groups = ["<guid>"] and
  # optionally enable_az_rbac = true.
  # ---------------------------------------------------------------------------
  aad_admin_groups = []
  enable_az_rbac   = false

  # ---------------------------------------------------------------------------
  # Optional features — all OFF for POC. Flip a flag, re-plan, re-apply.
  # ---------------------------------------------------------------------------
  private_cluster           = false
  enable_oidc_issuer        = false
  enable_workload_identity  = false
  enable_csi_driver         = false
  customer_managed_key      = false
  enable_monitor_metrics    = false
  enable_federated_identity = false

  # ---------------------------------------------------------------------------
  # OMS agent — wired to the foundation Log Analytics workspace
  # (free under 5 GB ingested/month)
  # ---------------------------------------------------------------------------
  log_analytics_workspace_id = data.terraform_remote_state.foundation.outputs.log_analytics_workspace_id

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Phase 2 — Provisioner module (post-cluster add-ons)
#
# POC-minimal toggles: kubeconfig + ms_agent_config are on (free, useful).
# Everything else (Istio, KEDA, ACR pull, RBAC, default gateway, gw cert) is
# off until you flip a flag and re-apply.
# -----------------------------------------------------------------------------

module "provisioner" {
  source = "../../modules/provisioner"

  rg_name         = data.terraform_remote_state.foundation.outputs.resource_group_name
  aks_name        = module.aks.aks_name
  aks_id          = module.aks.aks_id
  aks_host        = module.aks.fqdn
  subscription_id = var.subscription_id
  tenant_id       = "6c591104-e47e-466b-84fd-af3337c3e4ac"

  use_az_cli_auth = true
  run_from_local  = false

  # Helm was installed via winget; the install dir is on the user PATH but
  # not on Terraform's inherited PATH. Prepend it for every local-exec.
  extra_path_dirs = "/c/Users/Alexey/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"

  # No application namespaces by default — add them when you have workloads.
  namespaces = []

  # Container Insights agent ConfigMap (default ON, free, pairs with our LAW).
  enable_ms_agent_config = true

  # Everything else default OFF.
  enable_cluster_secret = false
  enable_keda           = false
  enable_istio          = false
  enable_gw_cert        = false
  enable_default_gw     = false
  aks_ro_group          = ""

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# Phase 3 — MongoDB Controllers for Kubernetes Operator (Stage 3B)
# -----------------------------------------------------------------------------

module "mongodb_operator" {
  source = "../../modules/mongodb/operator"

  aks_host        = module.aks.fqdn
  kubeconfig_path = module.provisioner.kubeconfig_path

  operator_namespace     = "mongodb"
  operator_chart_version = "1.6.0"
  create_namespace       = true

  extra_path_dirs  = "/c/Users/Alexey/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"
  depends_on_token = module.provisioner.kubeconfig_id

  # Hard-depend on the provisioner module so the kubeconfig file exists.
  depends_on = [module.provisioner]
}

# -----------------------------------------------------------------------------
# Phase 3 — Ops Manager (Stage 3C)
# -----------------------------------------------------------------------------

module "mongodb_ops_manager" {
  source = "../../modules/mongodb/ops-manager"

  aks_host        = module.aks.fqdn
  kubeconfig_path = module.provisioner.kubeconfig_path
  namespace       = module.mongodb_operator.operator_namespace
  operator_id     = module.mongodb_operator.operator_id

  om_name       = "ops-manager"
  om_version    = "8.0.4"
  appdb_version = "8.0.4-ubi9"

  # POC sizing — fits inside the ~12 GB allocatable budget on the D4s_v4 node.
  # OM gets 6 GB limit (was 4 GB) because Java heap auto-tunes from cgroup
  # memory and OM 8.x's overhead pushes RSS past 4 GB during init.
  om_replicas         = 1
  om_cpu_request      = "500m"
  om_cpu_limit        = "1500m"
  om_memory_request   = "3Gi"
  om_memory_limit     = "6Gi"
  om_persistence_size = "20Gi"

  appdb_members        = 3
  appdb_cpu_request    = "100m"
  appdb_cpu_limit      = "500m"
  appdb_memory_request = "500Mi"
  appdb_memory_limit   = "1200Mi"
  appdb_storage_size   = "5Gi"

  storage_class = "" # AKS default = managed-csi (Standard SSD)

  extra_path_dirs        = "/c/Users/Alexey/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"
  wait_for_ready_minutes = 25

  depends_on = [module.mongodb_operator]
}

# -----------------------------------------------------------------------------
# Phase 3 — MongoDB test cluster (Stage 3D)
# -----------------------------------------------------------------------------

module "mongodb_cluster" {
  source = "../../modules/mongodb/cluster"

  aks_host        = module.aks.fqdn
  kubeconfig_path = module.provisioner.kubeconfig_path
  ops_manager_id  = module.mongodb_ops_manager.ops_manager_id

  cluster_name     = "mdb-test"
  namespace        = "mdb-test"
  create_namespace = true

  # Connection back to the OM in the mongodb namespace
  om_namespace      = module.mongodb_ops_manager.namespace
  om_name           = module.mongodb_ops_manager.om_name
  om_admin_username = module.mongodb_ops_manager.admin_username
  om_admin_password = module.mongodb_ops_manager.admin_password
  om_url            = "http://ops-manager-svc.mongodb.svc.cluster.local:8080"
  project_name      = "POC"

  # 3-member ReplicaSet, MongoDB 8.0.4 Enterprise
  mongodb_version       = "8.0.4-ent"
  replica_count         = 3
  enable_authentication = true

  # TLS via self-signed CA generated by the module
  enable_tls         = true
  tls_validity_hours = 8760

  # POC sizing — fits in the remaining ~6 GB headroom on the D4s_v4 node
  resource_requests = {
    cpu    = "200m"
    memory = "500Mi"
  }
  resource_limits = {
    cpu    = "500m"
    memory = "1500Mi"
  }
  # persistence.single bundles data + journal + logs into one PVC per pod,
  # so data_storage_size sets the total per-pod volume size. Keep at 5Gi
  # which is plenty for a POC cluster with no real workload.
  data_storage_size    = "5Gi"
  logs_storage_size    = "1Gi" # unused when persistence.single
  journal_storage_size = "1Gi" # unused when persistence.single
  # managed-csi = Azure StandardSSD via disk.csi.azure.com. WiredTiger-compat,
  # RWO, supports POSIX file locking. 3 pods × 1 PVC each = 3 disks, plus
  # OM+AppDB 4 disks = 7 ≤ 8 (D4s_v4 cap). Using managed-csi (Standard SSD)
  # instead of default (also StandardSSD but with a different name) for
  # explicitness and consistency across OM/AppDB/test.
  storage_class        = "managed-csi"

  # Admin user with `root` role on `admin` db
  create_mongodb_user = true
  mongodb_username    = "mdb-admin"
  mongodb_user_database = "admin"

  extra_path_dirs        = "/c/Users/Alexey/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"
  wait_for_ready_minutes = 15

  depends_on = [module.mongodb_ops_manager]
}
