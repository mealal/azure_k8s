# =============================================================================
# Key Vault data sources — shared by enable_imported_gw_cert and
# enable_pkcs12_secret. Each resource is gated via count so the module works
# cleanly when neither feature is enabled (no KV lookup happens).
# =============================================================================

data "azurerm_key_vault" "cert_kv" {
  count = (var.enable_imported_gw_cert || var.enable_pkcs12_secret) ? 1 : 0

  name                = var.kv_vault_name
  resource_group_name = var.kv_resource_group_name
}

data "azurerm_key_vault_certificate" "gw_cert" {
  count = var.enable_imported_gw_cert ? 1 : 0

  name         = var.kv_gw_cert_name
  key_vault_id = data.azurerm_key_vault.cert_kv[0].id
}

# KV exposes certs under the same name as a "secret" too. The secret returns
# the full PFX (base64) in .value, which we split into cert + key via openssl
# inside null_resource.gw_cert_imported.
data "azurerm_key_vault_secret" "gw_cert_pfx" {
  count = var.enable_imported_gw_cert ? 1 : 0

  name         = var.kv_gw_cert_name
  key_vault_id = data.azurerm_key_vault.cert_kv[0].id
}

data "azurerm_key_vault_certificate" "pkcs12_cert" {
  count = var.enable_pkcs12_secret ? 1 : 0

  name         = var.pkcs12_kv_cert_name
  key_vault_id = data.azurerm_key_vault.cert_kv[0].id
}

# Raw secret form — we need the PKCS12 bytes (not just the parsed certificate
# metadata) to write into the k8s secret. KV exposes certs as secrets under the
# same name; azurerm_key_vault_secret returns the base64-encoded PFX blob in
# .value.
data "azurerm_key_vault_secret" "pkcs12_pfx" {
  count = var.enable_pkcs12_secret ? 1 : 0

  name         = var.pkcs12_kv_cert_name
  key_vault_id = data.azurerm_key_vault.cert_kv[0].id
}
