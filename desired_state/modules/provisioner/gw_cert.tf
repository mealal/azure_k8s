# =============================================================================
# Gateway TLS secret in istio-system. Two mutually-exclusive paths:
#   - enable_gw_cert           — self-signed via the tls provider
#   - enable_imported_gw_cert  — pulled from Azure Key Vault (PFX split with
#                                openssl in a small null_resource, then the
#                                resulting PEMs feed a kubernetes_secret)
# =============================================================================

# -----------------------------------------------------------------------------
# Self-signed path
# -----------------------------------------------------------------------------

resource "tls_private_key" "gw" {
  count = var.enable_gw_cert ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "gw" {
  count = var.enable_gw_cert ? 1 : 0

  private_key_pem = tls_private_key.gw[0].private_key_pem

  subject {
    common_name  = var.gw_cert_common_name
    organization = "POC Self-Signed"
  }

  dns_names = distinct(concat([var.gw_cert_common_name], var.gw_cert_extra_sans))

  validity_period_hours = var.gw_cert_validity_hours
  early_renewal_hours   = 720

  allowed_uses = ["key_encipherment", "digital_signature", "server_auth", "client_auth"]
}

resource "kubernetes_secret" "gw_cert_self_signed" {
  count = var.enable_gw_cert ? 1 : 0

  type = "kubernetes.io/tls"

  metadata {
    name      = var.k8s_secret_name
    namespace = "istio-system"
  }

  data = {
    "tls.crt" = tls_self_signed_cert.gw[0].cert_pem
    "tls.key" = tls_private_key.gw[0].private_key_pem
  }

  lifecycle {
    precondition {
      condition     = !(var.enable_gw_cert && var.enable_imported_gw_cert)
      error_message = "enable_gw_cert and enable_imported_gw_cert are mutually exclusive — set only one."
    }
  }
}

# -----------------------------------------------------------------------------
# Imported-from-Key-Vault path
#
# KV stores the cert as a PFX (PKCS12). We need it split into cert.pem +
# key.pem to create a kubernetes.io/tls Secret. There's no native Terraform
# PKCS12 parser, so a small null_resource shells out to openssl and writes
# the two PEM files. The Secret itself is then a native kubernetes_secret
# reading those files.
# -----------------------------------------------------------------------------

resource "null_resource" "gw_cert_pfx_split" {
  count = var.enable_imported_gw_cert ? 1 : 0

  triggers = {
    thumbprint  = data.azurerm_key_vault_certificate.gw_cert[0].thumbprint
    secret_name = var.k8s_secret_name
  }

  lifecycle {
    precondition {
      condition     = !(var.enable_gw_cert && var.enable_imported_gw_cert)
      error_message = "enable_gw_cert and enable_imported_gw_cert are mutually exclusive — set only one."
    }
    precondition {
      condition     = var.kv_vault_name != "" && var.kv_resource_group_name != "" && var.kv_gw_cert_name != ""
      error_message = "enable_imported_gw_cert requires kv_vault_name, kv_resource_group_name, and kv_gw_cert_name to be set."
    }
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      PFX_B64    = data.azurerm_key_vault_secret.gw_cert_pfx[0].value
      WORKDIR    = "${path.module}/.tls"
      KEY_OUT    = "${path.module}/.tls/${var.aks_name}-${var.k8s_secret_name}.imported.key.pem"
      CERT_OUT   = "${path.module}/.tls/${var.aks_name}-${var.k8s_secret_name}.imported.crt.pem"
      PFX_BIN    = "${path.module}/.tls/${var.aks_name}-${var.k8s_secret_name}.pfx"
    }
    command = "mkdir -p \"$WORKDIR\" && printf '%s' \"$PFX_B64\" | base64 -d > \"$PFX_BIN\" && openssl pkcs12 -in \"$PFX_BIN\" -nocerts -nodes -passin pass: -out \"$KEY_OUT\" && openssl pkcs12 -in \"$PFX_BIN\" -clcerts -nokeys -passin pass: -out \"$CERT_OUT\""
  }
}

resource "kubernetes_secret" "gw_cert_imported" {
  count = var.enable_imported_gw_cert ? 1 : 0

  type = "kubernetes.io/tls"

  metadata {
    name      = var.k8s_secret_name
    namespace = "istio-system"
  }

  data = {
    "tls.crt" = file("${path.module}/.tls/${var.aks_name}-${var.k8s_secret_name}.imported.crt.pem")
    "tls.key" = file("${path.module}/.tls/${var.aks_name}-${var.k8s_secret_name}.imported.key.pem")
  }

  depends_on = [null_resource.gw_cert_pfx_split]
}
