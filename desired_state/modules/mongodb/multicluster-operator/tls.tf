# =============================================================================
# TLS CA generation for MongoDB multi-cluster.
#
# The CA is generated HERE (in the MCK operator module) so the CA ConfigMap
# exists BEFORE the operator Helm chart installs. This eliminates the need
# for post-install kubectl patch — the operator pod mounts the ConfigMap
# at startup without any race condition.
#
# The CA cert + key are passed downstream to the ops-manager module (which
# generates leaf certs for OM, AppDB, and downstream ReplicaSets).
# =============================================================================

resource "tls_private_key" "ca" {
  count     = var.enable_tls ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "ca" {
  count           = var.enable_tls ? 1 : 0
  private_key_pem = tls_private_key.ca[0].private_key_pem

  subject {
    common_name  = "${var.om_name}-ca"
    organization = var.tls_organization
  }

  validity_period_hours = var.tls_validity_hours
  is_ca_certificate     = true

  allowed_uses = [
    "cert_signing",
    "crl_signing",
  ]
}

resource "kubernetes_config_map" "om_ca" {
  count    = var.enable_tls ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "${var.om_name}-ca"
    namespace = var.operator_namespace
  }

  data = {
    "mms-ca.crt" = tls_self_signed_cert.ca[0].cert_pem
    "ca-pem"     = tls_self_signed_cert.ca[0].cert_pem
  }

  depends_on = [kubernetes_namespace.operator_ns]
}
