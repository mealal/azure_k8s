# =============================================================================
# PKCS12 secret import — Opaque Secret with a single data key `cert.pfx`
# holding the raw PKCS12 blob from Azure Key Vault.
# =============================================================================

resource "kubernetes_secret" "pkcs12" {
  count = var.enable_pkcs12_secret ? 1 : 0

  metadata {
    name      = var.pkcs12_secret_name
    namespace = var.pkcs12_secret_namespace
  }

  # KV returns the PFX as base64 in .value. kubernetes_secret `data` expects
  # raw (non-base64) values — it will base64-encode on its own. So we decode.
  data = {
    "cert.pfx" = base64decode(data.azurerm_key_vault_secret.pkcs12_pfx[0].value)
  }

  lifecycle {
    precondition {
      condition     = var.kv_vault_name != "" && var.kv_resource_group_name != "" && var.pkcs12_kv_cert_name != ""
      error_message = "enable_pkcs12_secret requires kv_vault_name, kv_resource_group_name, and pkcs12_kv_cert_name."
    }
  }
}
