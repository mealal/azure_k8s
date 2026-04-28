output "om_name" {
  description = "Name of the OpsManager custom resource."
  value       = var.om_name
}

output "om_namespace" {
  description = "Namespace where OpsManager is deployed."
  value       = var.namespace
}

output "om_id" {
  description = "Opaque anchor ID — depend on this to sequence resources after OM CR applied."
  value       = kubectl_manifest.ops_manager.id
}

output "om_tls_enabled" {
  description = "Whether TLS is enabled on OM/AppDB."
  value       = var.enable_tls
}

output "tls_cert_prefix" {
  description = "certsSecretPrefix used for MCK TLS secrets."
  value       = var.enable_tls ? var.tls_cert_prefix : null
}

output "rs_ca_configmap_names" {
  description = "Map of RS / sharded-cluster name → CA ConfigMap name for downstream modules."
  value = var.enable_tls ? merge(
    { for name in var.rs_names : name => "${name}-ca" },
    { for sc in var.sharded_clusters : sc.name => "${sc.name}-ca" },
  ) : {}
}

output "ca_cert_pem" {
  description = "PEM-encoded CA certificate (for App Gateway trusted root)."
  value       = var.enable_tls ? var.ca_cert_pem : null
  sensitive   = true
}

output "frontend_cert_pem" {
  description = "PEM-encoded frontend certificate for App Gateway HTTPS listener."
  value       = var.enable_tls ? tls_locally_signed_cert.frontend[0].cert_pem : null
  sensitive   = true
}

output "frontend_key_pem" {
  description = "PEM-encoded frontend private key for App Gateway HTTPS listener."
  value       = var.enable_tls ? tls_private_key.frontend[0].private_key_pem : null
  sensitive   = true
}

output "oplog_uri" {
  description = "AppDB connection URI for oplog store (used by backup configuration script)."
  value       = var.enable_backup ? local.oplog_uri : ""
  sensitive   = true
}

