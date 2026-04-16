# =============================================================================
# Per-cluster Istio multi-primary installation — native providers.
#
# Each cluster gets identical resources via its provider alias (.az / .tx):
#   1. istio-system Namespace
#   2. cacerts Secret (shared plug-in CA) if files exist on disk
#   3. istio-base helm_release (CRDs)
#   4. istiod helm_release (control plane with multi-primary config)
#   5. istio-eastwestgateway helm_release (SNI-DNAT cross-cluster gateway)
#   6. cross-network Gateway CR
# =============================================================================

locals {
  chart_base    = "${path.module}/charts/base"
  chart_istiod  = "${path.module}/charts/istiod"
  chart_gateway = "${path.module}/charts/gateway"

  az_kubeconfig = "${path.module}/.kube/${var.az_aks_name}.config"
  tx_kubeconfig = "${path.module}/.kube/${var.tx_aks_name}.config"

  cacerts_dir       = var.cacerts_dir != "" ? var.cacerts_dir : "${path.module}/certs"
  cacerts_available = fileexists("${local.cacerts_dir}/ca-cert.pem")

  ewgw_az_values = "${path.module}/files/ewgw-az.yaml"
  ewgw_tx_values = "${path.module}/files/ewgw-tx.yaml"

  istiod_boolean_sets = {
    "global.multiCluster.enabled" = "true"
  }
  # proxyMetadata values MUST be strings in YAML. If Helm serialises them as
  # booleans (unquoted true), the sidecar ignores them and DNS capture /
  # cross-cluster service resolution silently break.
  istiod_string_sets = {
    "meshConfig.defaultConfig.proxyMetadata.ISTIO_META_DNS_CAPTURE"       = "true"
    "meshConfig.defaultConfig.proxyMetadata.ISTIO_META_DNS_AUTO_ALLOCATE" = "true"
  }

  cross_network_gateway = {
    apiVersion = "networking.istio.io/v1alpha3"
    kind       = "Gateway"
    metadata = {
      name      = "cross-network-gateway"
      namespace = "istio-system"
    }
    spec = {
      selector = { istio = "eastwestgateway" }
      servers = [{
        port = {
          number   = 15443
          name     = "tls"
          protocol = "TLS"
        }
        tls   = { mode = "AUTO_PASSTHROUGH" }
        hosts = ["*.local"]
      }]
    }
  }
}

# -----------------------------------------------------------------------------
# AZ cluster
# -----------------------------------------------------------------------------

resource "kubernetes_namespace" "istio_system_az" {
  provider = kubernetes.az
  metadata {
    name   = "istio-system"
    labels = { "topology.istio.io/network" = var.az_network }
  }
}

resource "kubernetes_secret" "cacerts_az" {
  count    = local.cacerts_available ? 1 : 0
  provider = kubernetes.az

  metadata {
    name      = "cacerts"
    namespace = "istio-system"
  }

  data = {
    "ca-cert.pem"    = file("${local.cacerts_dir}/ca-cert.pem")
    "ca-key.pem"     = file("${local.cacerts_dir}/ca-key.pem")
    "root-cert.pem"  = file("${local.cacerts_dir}/root-cert.pem")
    "cert-chain.pem" = file("${local.cacerts_dir}/cert-chain.pem")
  }

  depends_on = [kubernetes_namespace.istio_system_az]
}

resource "helm_release" "istio_base_az" {
  provider = helm.az

  name             = "istio-base"
  chart            = local.chart_base
  namespace        = "istio-system"
  wait             = true
  timeout          = 300
  force_update     = true

  depends_on = [kubernetes_namespace.istio_system_az, kubernetes_secret.cacerts_az]
}

resource "helm_release" "istiod_az" {
  provider = helm.az

  name         = "istiod"
  chart        = local.chart_istiod
  namespace    = "istio-system"
  wait         = true
  timeout      = 600
  force_update = true

  set {
    name  = "global.meshID"
    value = var.mesh_id
  }
  set {
    name  = "global.clusterName"
    value = var.az_cluster_name
  }
  set {
    name  = "global.network"
    value = var.az_network
  }
  set {
    name  = "global.multiCluster.clusterName"
    value = var.az_cluster_name
  }
  # Required for istiod's cross-network EDS to identify its own network and
  # generate remote endpoints via the east-west gateway. The istiod helm chart
  # does not derive PILOT_NETWORK from global.network — must set explicitly.
  set {
    name  = "pilot.env.PILOT_NETWORK"
    value = var.az_network
  }
  set {
    name  = "meshConfig.trustDomain"
    value = var.trust_domain
  }
  dynamic "set" {
    for_each = local.istiod_boolean_sets
    content {
      name  = set.key
      value = set.value
    }
  }

  dynamic "set" {
    for_each = local.istiod_string_sets
    content {
      name  = set.key
      value = set.value
      type  = "string"
    }
  }

  depends_on = [helm_release.istio_base_az]
}

resource "helm_release" "istio_eastwestgateway_az" {
  provider = helm.az

  name                     = "istio-eastwestgateway"
  chart                    = local.chart_gateway
  namespace                = "istio-system"
  values                   = [file(local.ewgw_az_values)]
  disable_openapi_validation = true
  wait                     = true
  timeout                  = 300

  depends_on = [helm_release.istiod_az]
}

resource "kubectl_manifest" "cross_network_gateway_az" {
  provider = kubectl.az

  yaml_body = yamlencode(local.cross_network_gateway)

  depends_on = [helm_release.istiod_az]
}

# -----------------------------------------------------------------------------
# TX cluster
# -----------------------------------------------------------------------------

resource "kubernetes_namespace" "istio_system_tx" {
  provider = kubernetes.tx
  metadata {
    name   = "istio-system"
    labels = { "topology.istio.io/network" = var.tx_network }
  }
}

resource "kubernetes_secret" "cacerts_tx" {
  count    = local.cacerts_available ? 1 : 0
  provider = kubernetes.tx

  metadata {
    name      = "cacerts"
    namespace = "istio-system"
  }

  data = {
    "ca-cert.pem"    = file("${local.cacerts_dir}/ca-cert.pem")
    "ca-key.pem"     = file("${local.cacerts_dir}/ca-key.pem")
    "root-cert.pem"  = file("${local.cacerts_dir}/root-cert.pem")
    "cert-chain.pem" = file("${local.cacerts_dir}/cert-chain.pem")
  }

  depends_on = [kubernetes_namespace.istio_system_tx]
}

resource "helm_release" "istio_base_tx" {
  provider = helm.tx

  name             = "istio-base"
  chart            = local.chart_base
  namespace        = "istio-system"
  wait             = true
  timeout          = 300
  force_update     = true

  depends_on = [kubernetes_namespace.istio_system_tx, kubernetes_secret.cacerts_tx]
}

resource "helm_release" "istiod_tx" {
  provider = helm.tx

  name         = "istiod"
  chart        = local.chart_istiod
  namespace    = "istio-system"
  wait         = true
  timeout      = 600
  force_update = true

  set {
    name  = "global.meshID"
    value = var.mesh_id
  }
  set {
    name  = "global.clusterName"
    value = var.tx_cluster_name
  }
  set {
    name  = "global.network"
    value = var.tx_network
  }
  set {
    name  = "global.multiCluster.clusterName"
    value = var.tx_cluster_name
  }
  # Required for istiod's cross-network EDS to identify its own network and
  # generate remote endpoints via the east-west gateway. The istiod helm chart
  # does not derive PILOT_NETWORK from global.network — must set explicitly.
  set {
    name  = "pilot.env.PILOT_NETWORK"
    value = var.tx_network
  }
  set {
    name  = "meshConfig.trustDomain"
    value = var.trust_domain
  }
  dynamic "set" {
    for_each = local.istiod_boolean_sets
    content {
      name  = set.key
      value = set.value
    }
  }

  dynamic "set" {
    for_each = local.istiod_string_sets
    content {
      name  = set.key
      value = set.value
      type  = "string"
    }
  }

  depends_on = [helm_release.istio_base_tx]
}

resource "helm_release" "istio_eastwestgateway_tx" {
  provider = helm.tx

  name                       = "istio-eastwestgateway"
  chart                      = local.chart_gateway
  namespace                  = "istio-system"
  values                     = [file(local.ewgw_tx_values)]
  disable_openapi_validation = true
  wait                       = true
  timeout                    = 300

  depends_on = [helm_release.istiod_tx]
}

resource "kubectl_manifest" "cross_network_gateway_tx" {
  provider = kubectl.tx

  yaml_body = yamlencode(local.cross_network_gateway)

  depends_on = [helm_release.istiod_tx]
}
