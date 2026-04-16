# =============================================================================
# Default Istio Gateway — HTTP/80 (redirect), HTTPS/443, optional gRPC.
# Applied via kubectl_manifest so the Istio CRD only needs to exist at apply
# time (not plan time, which kubernetes_manifest requires).
# =============================================================================

resource "kubectl_manifest" "default_gateway" {
  count = var.enable_default_gw ? 1 : 0

  yaml_body = yamlencode({
    apiVersion = "networking.istio.io/v1"
    kind       = "Gateway"
    metadata = {
      name      = var.istio_gw_name
      namespace = "istio-system"
    }
    spec = {
      selector = { istio = "ingressgateway" }
      servers = concat(
        [
          {
            port  = { number = 80, name = "http", protocol = "HTTP" }
            hosts = [var.istio_gw_domain]
            tls   = { httpsRedirect = true }
          },
          {
            port  = { number = 443, name = "https", protocol = "HTTPS" }
            hosts = [var.istio_gw_domain]
            tls   = { mode = "SIMPLE", credentialName = var.k8s_secret_name }
          },
        ],
        var.enable_grpc ? [
          {
            port  = { number = var.istio_grpc_port, name = "grpc", protocol = "GRPC" }
            hosts = [var.istio_grpc_domain]
            tls   = { mode = "SIMPLE", credentialName = var.k8s_secret_name }
          }
        ] : []
      )
    }
  })

  depends_on = [helm_release.istio_ingress, kubernetes_secret.gw_cert_self_signed, kubernetes_secret.gw_cert_imported]
}
