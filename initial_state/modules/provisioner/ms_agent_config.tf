# =============================================================================
# Container Insights agent ConfigMap in kube-system.
# Rendered via kubectl_manifest so we don't have to parse the YAML file.
# =============================================================================

resource "kubectl_manifest" "ms_agent_config" {
  count     = var.enable_ms_agent_config ? 1 : 0
  yaml_body = file("${path.module}/files/azm-ms-agentconfig.yaml")
}
