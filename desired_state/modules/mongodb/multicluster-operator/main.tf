# =============================================================================
# Multi-cluster MongoDB Kubernetes operator setup — native providers.
#
# Order of operations (enforced by depends_on):
#   1. Namespaces in both clusters (operator + member), istio-injection labels
#   2. Member-cluster ServiceAccounts + RBAC (absent from the MCK Helm chart)
#   3. Merged kubeconfig secret in the operator cluster (YAML constructed from
#      AKS module outputs — no external shell / sed / kubectl config view)
#   4. Member-list ConfigMap in the operator cluster
#   5. MCK helm_release in the operator cluster, multi-cluster mode
# =============================================================================

locals {
  # MCK's memberwatch healthcheck calls GET /readyz with "Authorization:
  # Bearer <token>". Client-cert auth (AKS admin creds) doesn't provide a
  # Bearer token, so the healthcheck always fails → clusters marked unhealthy
  # → MongoDBMultiCluster reconciliation blocked.
  #
  # Fix: create long-lived SA token secrets for the multicluster SA in both
  # clusters, then build the kubeconfig with Bearer tokens.
  merged_kubeconfig = yamlencode({
    apiVersion = "v1"
    kind       = "Config"
    clusters = [
      {
        name = var.operator_cluster_name
        cluster = {
          server                     = var.operator_host
          "certificate-authority-data" = var.operator_cluster_ca_certificate
        }
      },
      {
        name = var.member_cluster_name
        cluster = {
          server                     = var.member_host
          "certificate-authority-data" = var.member_cluster_ca_certificate
        }
      },
    ]
    contexts = [
      {
        name = var.operator_cluster_name
        context = {
          cluster   = var.operator_cluster_name
          user      = var.operator_cluster_name
          namespace = var.operator_namespace
        }
      },
      {
        name = var.member_cluster_name
        context = {
          cluster   = var.member_cluster_name
          user      = var.member_cluster_name
          namespace = var.operator_namespace
        }
      },
    ]
    users = [
      {
        name = var.operator_cluster_name
        user = {
          token = kubernetes_secret.operator_sa_token.data["token"]
        }
      },
      {
        name = var.member_cluster_name
        user = {
          token = kubernetes_secret.member_sa_token.data["token"]
        }
      },
    ]
    "current-context" = var.operator_cluster_name
  })
}

# -----------------------------------------------------------------------------
# 1. Namespaces
# -----------------------------------------------------------------------------

resource "kubernetes_namespace" "operator_ns" {
  provider = kubernetes.operator

  metadata {
    name   = var.operator_namespace
    labels = { "istio-injection" = "enabled" }
  }
}

resource "kubernetes_namespace" "member_ns" {
  provider = kubernetes.member

  metadata {
    name   = var.operator_namespace
    labels = { "istio-injection" = "enabled" }
  }
}

# -----------------------------------------------------------------------------
# 2. Member-cluster ServiceAccounts + RBAC (the MCK chart creates these only
#    in the operator cluster).
# -----------------------------------------------------------------------------

locals {
  member_sa_names = ["mongodb-kubernetes-appdb", "mongodb-kubernetes-database-pods", "mongodb-kubernetes-ops-manager"]
}

resource "kubernetes_service_account" "member_sa" {
  provider = kubernetes.member
  for_each = toset(local.member_sa_names)

  metadata {
    name      = each.key
    namespace = var.operator_namespace
  }

  depends_on = [kubernetes_namespace.member_ns]
}

resource "kubernetes_role" "member_appdb" {
  provider = kubernetes.member

  metadata {
    name      = "mongodb-kubernetes-appdb"
    namespace = var.operator_namespace
  }

  rule {
    api_groups = [""]
    resources  = ["secrets"]
    verbs      = ["get"]
  }
  rule {
    api_groups = [""]
    resources  = ["pods"]
    verbs      = ["patch", "delete", "get"]
  }

  depends_on = [kubernetes_namespace.member_ns]
}

resource "kubernetes_role_binding" "member_appdb" {
  provider = kubernetes.member

  metadata {
    name      = "mongodb-kubernetes-appdb"
    namespace = var.operator_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role.member_appdb.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "mongodb-kubernetes-appdb"
    namespace = var.operator_namespace
  }

  depends_on = [kubernetes_service_account.member_sa]
}

# -----------------------------------------------------------------------------
# 2b. Operator multi-cluster SA + Role in the OPERATOR (central) cluster.
#     MCK's memberwatch healthcheck requires this SA to exist.
# -----------------------------------------------------------------------------

resource "kubernetes_service_account" "operator_multicluster_sa" {
  provider = kubernetes.operator

  metadata {
    name      = "mongodb-kubernetes-operator-multicluster"
    namespace = var.operator_namespace
    labels    = { "multi-cluster" = "true" }
  }

  depends_on = [kubernetes_namespace.operator_ns]
}

resource "kubernetes_role" "operator_multi_role" {
  provider = kubernetes.operator

  metadata {
    name      = "mongodb-kubernetes-operator-multi-role"
    namespace = var.operator_namespace
    labels    = { "multi-cluster" = "true" }
  }

  rule {
    api_groups = ["mongodb.com"]
    resources  = ["mongodbmulticluster", "mongodbusers", "opsmanagers", "mongodb", "mongodbsearch", "mongodbcommunity"]
    verbs      = ["*"]
  }
  rule {
    api_groups = [""]
    resources  = ["secrets", "configmaps", "services"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "deletecollection"]
  }
  rule {
    api_groups = [""]
    resources  = ["persistentvolumeclaims"]
    verbs      = ["get", "list", "create", "update", "watch", "patch"]
  }
  rule {
    api_groups = [""]
    resources  = ["pods"]
    verbs      = ["get", "list", "watch", "delete", "deletecollection"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["statefulsets", "deployments"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "deletecollection"]
  }

  depends_on = [kubernetes_namespace.operator_ns]
}

resource "kubernetes_role_binding" "operator_multi_role" {
  provider = kubernetes.operator

  metadata {
    name      = "mongodb-kubernetes-operator-multi-role-binding"
    namespace = var.operator_namespace
    labels    = { "multi-cluster" = "true" }
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role.operator_multi_role.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "mongodb-kubernetes-operator-multicluster"
    namespace = var.operator_namespace
  }

  depends_on = [kubernetes_service_account.operator_multicluster_sa]
}

resource "kubernetes_cluster_role" "operator_multi_cluster" {
  provider = kubernetes.operator

  metadata {
    name   = "mongodb-kubernetes-operator-multi-cluster-role"
    labels = { "multi-cluster" = "true" }
  }

  rule {
    api_groups = [""]
    resources  = ["secrets", "configmaps", "services", "persistentvolumeclaims", "pods", "namespaces", "nodes"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "patch", "deletecollection"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["statefulsets", "deployments"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "deletecollection"]
  }
  rule {
    non_resource_urls = ["/version", "/readyz", "/healthz"]
    verbs             = ["get"]
  }
}

resource "kubernetes_cluster_role_binding" "operator_multi_cluster" {
  provider = kubernetes.operator

  metadata {
    name   = "mongodb-kubernetes-operator-multi-cluster-role-binding"
    labels = { "multi-cluster" = "true" }
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role.operator_multi_cluster.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "mongodb-kubernetes-operator-multicluster"
    namespace = var.operator_namespace
  }
}

resource "kubernetes_secret" "operator_sa_token" {
  provider = kubernetes.operator

  metadata {
    name      = "mongodb-kubernetes-operator-multicluster-token"
    namespace = var.operator_namespace
    annotations = {
      "kubernetes.io/service-account.name" = "mongodb-kubernetes-operator-multicluster"
    }
  }

  type       = "kubernetes.io/service-account-token"
  depends_on = [kubernetes_service_account.operator_multicluster_sa]
}

# -----------------------------------------------------------------------------
# 2c. Operator multi-cluster SA + token + Role + RoleBinding in the MEMBER cluster.
# -----------------------------------------------------------------------------

resource "kubernetes_service_account" "member_multicluster_sa" {
  provider = kubernetes.member

  metadata {
    name      = "mongodb-kubernetes-operator-multicluster"
    namespace = var.operator_namespace
    labels    = { "multi-cluster" = "true" }
  }

  depends_on = [kubernetes_namespace.member_ns]
}

resource "kubernetes_cluster_role" "member_multi_cluster" {
  provider = kubernetes.member

  metadata {
    name   = "mongodb-kubernetes-operator-multi-cluster-role"
    labels = { "multi-cluster" = "true" }
  }

  rule {
    api_groups = [""]
    resources  = ["secrets", "configmaps", "services", "persistentvolumeclaims", "pods", "namespaces", "nodes"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "patch", "deletecollection"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["statefulsets", "deployments"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "deletecollection"]
  }
  rule {
    non_resource_urls = ["/version", "/readyz", "/healthz"]
    verbs             = ["get"]
  }
}

resource "kubernetes_cluster_role_binding" "member_multi_cluster" {
  provider = kubernetes.member

  metadata {
    name   = "mongodb-kubernetes-operator-multi-cluster-role-binding"
    labels = { "multi-cluster" = "true" }
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role.member_multi_cluster.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "mongodb-kubernetes-operator-multicluster"
    namespace = var.operator_namespace
  }
}

resource "kubernetes_secret" "member_sa_token" {
  provider = kubernetes.member

  metadata {
    name      = "mongodb-kubernetes-operator-multicluster-token"
    namespace = var.operator_namespace
    annotations = {
      "kubernetes.io/service-account.name" = "mongodb-kubernetes-operator-multicluster"
    }
  }

  type       = "kubernetes.io/service-account-token"
  depends_on = [kubernetes_service_account.member_multicluster_sa]
}

resource "kubernetes_role" "member_operator_multi" {
  provider = kubernetes.member

  metadata {
    name      = "mongodb-kubernetes-operator-multi-role"
    namespace = var.operator_namespace
  }

  rule {
    api_groups = [""]
    resources  = ["secrets", "configmaps", "services"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "deletecollection"]
  }
  rule {
    api_groups = [""]
    resources  = ["persistentvolumeclaims"]
    verbs      = ["get", "list", "create", "update", "watch", "patch"]
  }
  rule {
    api_groups = [""]
    resources  = ["pods"]
    verbs      = ["get", "list", "watch", "delete", "deletecollection"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["statefulsets", "deployments"]
    verbs      = ["get", "list", "create", "update", "delete", "watch", "deletecollection"]
  }

  depends_on = [kubernetes_namespace.member_ns]
}

resource "kubernetes_role_binding" "member_operator_multi" {
  provider = kubernetes.member

  metadata {
    name      = "mongodb-kubernetes-operator-multi-role-binding"
    namespace = var.operator_namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role.member_operator_multi.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = "mongodb-kubernetes-operator-multicluster"
    namespace = var.operator_namespace
  }

  depends_on = [kubernetes_namespace.member_ns]
}

# -----------------------------------------------------------------------------
# 3. Merged kubeconfig secret in the operator cluster
# -----------------------------------------------------------------------------

resource "kubernetes_secret" "mc_kubeconfig" {
  provider = kubernetes.operator

  metadata {
    name      = var.kubeconfig_secret_name
    namespace = var.operator_namespace
  }

  data = {
    kubeconfig = local.merged_kubeconfig
  }

  depends_on = [kubernetes_namespace.operator_ns]
}

# -----------------------------------------------------------------------------
# 4. Member-list ConfigMap in the operator cluster
# -----------------------------------------------------------------------------

resource "kubernetes_config_map" "member_list" {
  provider = kubernetes.operator

  metadata {
    name      = "mongodb-kubernetes-operator-member-list"
    namespace = var.operator_namespace
    labels    = { "multi-cluster" = "true" }
  }

  data = {
    (var.operator_cluster_name) = ""
    (var.member_cluster_name)   = ""
  }

  depends_on = [kubernetes_namespace.operator_ns]
}

# -----------------------------------------------------------------------------
# 5. MCK operator install in multi-cluster mode
# -----------------------------------------------------------------------------

resource "helm_release" "operator" {
  provider = helm.operator

  name       = "mongodb-kubernetes"
  repository = "https://mongodb.github.io/helm-charts"
  chart      = "mongodb-kubernetes"
  version    = var.operator_chart_version
  namespace  = var.operator_namespace
  wait       = true
  timeout    = 600

  set {
    name  = "operator.watchNamespace"
    value = "*"
  }
  set {
    name  = "multiCluster.kubeConfigSecretName"
    value = var.kubeconfig_secret_name
  }
  set {
    name  = "multiCluster.clusters[0]"
    value = var.operator_cluster_name
  }
  set {
    name  = "multiCluster.clusters[1]"
    value = var.member_cluster_name
  }

  depends_on = [
    kubernetes_secret.mc_kubeconfig,
    kubernetes_config_map.member_list,
    kubernetes_role_binding.member_appdb,
    kubernetes_config_map.om_ca,
  ]
}

# Patch operator deployment to mount the CA ConfigMap. Runs immediately after
# Helm install (API is quiet — no rate limiting). The ConfigMap already exists
# (created by tls.tf above). Uses server_side_apply for atomic merge.
resource "kubectl_manifest" "operator_ca_patch" {
  count    = var.enable_tls ? 1 : 0
  provider = kubectl.operator

  yaml_body = yamlencode({
    apiVersion = "apps/v1"
    kind       = "Deployment"
    metadata = {
      name      = "mongodb-kubernetes-operator"
      namespace = var.operator_namespace
    }
    spec = {
      template = {
        spec = {
          volumes = [
            { name = "kube-config-volume", secret = { secretName = var.kubeconfig_secret_name } },
            { name = "om-ca", configMap = { name = "${var.om_name}-ca" } },
          ]
          containers = [{
            name = "mongodb-kubernetes-operator"
            env = [
              { name = "SSL_CERT_FILE", value = "/etc/ssl/certs/om-ca.pem" },
            ]
            volumeMounts = [
              { name = "kube-config-volume", mountPath = "/etc/config/kubeconfig" },
              { name = "om-ca", mountPath = "/etc/ssl/certs/om-ca.pem", subPath = "ca-pem", readOnly = true },
            ]
          }]
        }
      }
    }
  })

  server_side_apply = true
  force_conflicts   = true
  wait_for_rollout  = true

  depends_on = [helm_release.operator]
}
