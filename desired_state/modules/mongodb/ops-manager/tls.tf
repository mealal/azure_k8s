# =============================================================================
# TLS certificate generation for OM, AppDB, and downstream ReplicaSets.
#
# All resources gated by var.enable_tls. Uses Terraform tls provider to
# generate a self-signed CA + leaf certs. Secrets and ConfigMaps created in
# the operator cluster only — MCK distributes certs to member pods.
# =============================================================================

# CA cert+key are passed in from the environment (generated before MCK operator
# so the CA ConfigMap exists when the operator pod starts).

# -----------------------------------------------------------------------------
# OM application cert
# -----------------------------------------------------------------------------

resource "tls_private_key" "om" {
  count     = var.enable_tls ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "om" {
  count           = var.enable_tls ? 1 : 0
  private_key_pem = tls_private_key.om[0].private_key_pem

  subject {
    common_name  = "${var.om_name}-svc.${var.namespace}.svc.cluster.local"
    organization = var.tls_organization
  }

  dns_names = [
    "*.${var.namespace}.svc.cluster.local",
    "${var.om_name}-svc.${var.namespace}.svc.cluster.local",
    "localhost",
  ]
}

resource "tls_locally_signed_cert" "om" {
  count              = var.enable_tls ? 1 : 0
  cert_request_pem   = tls_cert_request.om[0].cert_request_pem
  ca_private_key_pem = var.ca_private_key_pem
  ca_cert_pem        = var.ca_cert_pem

  validity_period_hours = var.tls_validity_hours

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
    "client_auth",
  ]
}

# -----------------------------------------------------------------------------
# AppDB cert (wildcard covers all pod-svc names)
# -----------------------------------------------------------------------------

resource "tls_private_key" "appdb" {
  count     = var.enable_tls ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "appdb" {
  count           = var.enable_tls ? 1 : 0
  private_key_pem = tls_private_key.appdb[0].private_key_pem

  subject {
    common_name  = "*.${var.namespace}.svc.cluster.local"
    organization = var.tls_organization
  }

  dns_names = [
    "*.${var.namespace}.svc.cluster.local",
    "*.${var.om_name}-db-svc.${var.namespace}.svc.cluster.local",
  ]
}

resource "tls_locally_signed_cert" "appdb" {
  count              = var.enable_tls ? 1 : 0
  cert_request_pem   = tls_cert_request.appdb[0].cert_request_pem
  ca_private_key_pem = var.ca_private_key_pem
  ca_cert_pem        = var.ca_cert_pem

  validity_period_hours = var.tls_validity_hours

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
    "client_auth",
  ]
}

# -----------------------------------------------------------------------------
# Downstream RS certs (one per var.rs_names entry)
# -----------------------------------------------------------------------------

resource "tls_private_key" "rs" {
  for_each  = var.enable_tls ? toset(var.rs_names) : toset([])
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "rs" {
  for_each        = var.enable_tls ? toset(var.rs_names) : toset([])
  private_key_pem = tls_private_key.rs[each.key].private_key_pem

  subject {
    common_name  = "*.${var.namespace}.svc.cluster.local"
    organization = var.tls_organization
  }

  dns_names = [
    "*.${var.namespace}.svc.cluster.local",
  ]
}

resource "tls_locally_signed_cert" "rs" {
  for_each           = var.enable_tls ? toset(var.rs_names) : toset([])
  cert_request_pem   = tls_cert_request.rs[each.key].cert_request_pem
  ca_private_key_pem = var.ca_private_key_pem
  ca_cert_pem        = var.ca_cert_pem

  validity_period_hours = var.tls_validity_hours

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
    "client_auth",
  ]
}

# -----------------------------------------------------------------------------
# Kubernetes Secrets (operator cluster, type kubernetes.io/tls)
# -----------------------------------------------------------------------------

resource "kubernetes_secret" "om_cert" {
  count    = var.enable_tls ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "${var.tls_cert_prefix}-${var.om_name}-cert"
    namespace = var.namespace
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_locally_signed_cert.om[0].cert_pem
    "tls.key" = tls_private_key.om[0].private_key_pem
  }
}

resource "kubernetes_secret" "appdb_cert" {
  count    = var.enable_tls ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "${var.tls_cert_prefix}-${var.om_name}-db-cert"
    namespace = var.namespace
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_locally_signed_cert.appdb[0].cert_pem
    "tls.key" = tls_private_key.appdb[0].private_key_pem
  }
}

resource "kubernetes_secret" "rs_cert" {
  for_each = var.enable_tls ? toset(var.rs_names) : toset([])
  provider = kubernetes.operator

  metadata {
    name      = "${var.tls_cert_prefix}-${each.key}-cert"
    namespace = var.namespace
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = tls_locally_signed_cert.rs[each.key].cert_pem
    "tls.key" = tls_private_key.rs[each.key].private_key_pem
  }
}

# -----------------------------------------------------------------------------
# CA ConfigMaps (operator cluster)
# MCK expects different CA refs for OM vs AppDB vs RS.
# All contain the same CA PEM but are separate resources.
# -----------------------------------------------------------------------------

# Frontend cert for App Gateway HTTPS listener (wildcard, same CA)
resource "tls_private_key" "frontend" {
  count     = var.enable_tls ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "frontend" {
  count           = var.enable_tls ? 1 : 0
  private_key_pem = tls_private_key.frontend[0].private_key_pem

  subject {
    common_name  = "*.trafficmanager.net"
    organization = var.tls_organization
  }

  dns_names = [
    "*.trafficmanager.net",
    "*.southcentralus.cloudapp.azure.com",
    "*.westus3.cloudapp.azure.com",
  ]
}

resource "tls_locally_signed_cert" "frontend" {
  count              = var.enable_tls ? 1 : 0
  cert_request_pem   = tls_cert_request.frontend[0].cert_request_pem
  ca_private_key_pem = var.ca_private_key_pem
  ca_cert_pem        = var.ca_cert_pem

  validity_period_hours = var.tls_validity_hours

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
  ]
}

# om_ca ConfigMap created at the environment level (before MCK operator).

resource "kubernetes_config_map" "appdb_ca" {
  count    = var.enable_tls ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "${var.om_name}-appdb-ca"
    namespace = var.namespace
  }

  data = {
    "ca-pem" = var.ca_cert_pem
  }
}

resource "kubernetes_config_map" "rs_ca" {
  for_each = var.enable_tls ? toset(var.rs_names) : toset([])
  provider = kubernetes.operator

  metadata {
    name      = "${each.key}-ca"
    namespace = var.namespace
  }

  data = {
    "ca-pem"     = var.ca_cert_pem
    "mms-ca.crt" = var.ca_cert_pem
  }
}
