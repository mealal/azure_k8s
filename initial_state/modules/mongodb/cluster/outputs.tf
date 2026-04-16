output "cluster_name" {
  value = var.cluster_name
}

output "namespace" {
  value = var.namespace
}

output "service_fqdn" {
  description = "Internal cluster service FQDN — connect mongo clients to this hostname."
  value       = local.cluster_service_fqdn
}

output "member_dns_names" {
  description = "Per-member internal DNS names. Use these for direct member connections."
  value       = local.member_dns_names
}

output "mongodb_username" {
  value = var.create_mongodb_user ? var.mongodb_username : null
}

output "mongodb_user_password" {
  description = "Run: terraform output -raw mongodb_user_password (or use the supplied override)."
  value       = var.create_mongodb_user ? local.effective_user_password : null
  sensitive   = true
}

output "mongodb_cr_id" {
  description = "ID of the kubectl_manifest that reconciled the MongoDB CR. Use as a depends_on token."
  value       = kubectl_manifest.mongodb.id
}

output "ca_cert_pem" {
  description = "PEM-encoded CA used to sign the cluster TLS cert. Clients verifying TLS need to trust this."
  value       = var.enable_tls ? tls_self_signed_cert.ca[0].cert_pem : null
}

output "connection_string_internal" {
  description = "Internal mongodb:// URI (not URL-encoded; password is shown via terraform output -raw)."
  value = var.create_mongodb_user ? format(
    "mongodb://%s:%s@%s/%s?replicaSet=%s%s",
    var.mongodb_username,
    local.effective_user_password,
    join(",", [for n in local.member_dns_names : "${n}:27017"]),
    var.mongodb_user_database,
    var.cluster_name,
    var.enable_tls ? "&ssl=true&tlsInsecure=true" : "",
  ) : null
  sensitive = true
}
