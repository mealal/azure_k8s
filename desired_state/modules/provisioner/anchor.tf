# =============================================================================
# all_kubeconfigs ordering anchor
#
# Synthetic barrier — downstream modules depend on this so they wait for every
# provisioner add-on without having to reference each individually.
# =============================================================================

resource "null_resource" "all_kubeconfigs" {
  triggers = {
    run_always = timestamp()
  }

  depends_on = [
    null_resource.kubeconfig,
    kubernetes_namespace.ns,
    kubernetes_secret.acrpull,
    kubectl_manifest.copy_acrpull,
    kubectl_manifest.ms_agent_config,
    kubernetes_cluster_role_binding.readonly,
    helm_release.keda,
    helm_release.istio_base,
    helm_release.istiod,
    helm_release.istio_ingress,
    kubectl_manifest.istio_configmap,
    kubernetes_secret.gw_cert_self_signed,
    kubernetes_secret.gw_cert_imported,
    null_resource.gw_cert_pfx_split,
    kubernetes_secret.pkcs12,
    kubectl_manifest.default_gateway,
    helm_release.extra_ingress_gateway,
  ]
}
