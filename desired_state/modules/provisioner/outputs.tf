# =============================================================================
# §27 — Provisioner outputs
# =============================================================================

output "kubeconfig_path" {
  description = "Per-cluster kubeconfig file written by null_resource.kubeconfig."
  value       = local.kubeconfig_path
}
