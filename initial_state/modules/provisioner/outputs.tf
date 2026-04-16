# =============================================================================
# §27 — Provisioner outputs
# =============================================================================

output "kubeconfig_id" {
  description = "ID of the all_kubeconfigs anchor — depend on this to wait for every add-on."
  value       = null_resource.all_kubeconfigs.id
}

output "kubeconfig_path" {
  description = "Per-cluster kubeconfig file written by null_resource.kubeconfig."
  value       = local.kubeconfig_path
}

output "gw_cert_pem" {
  description = "PEM-encoded self-signed gateway certificate (when generated). Useful for clients that need to trust it."
  value       = try(tls_self_signed_cert.gw[0].cert_pem, null)
}
