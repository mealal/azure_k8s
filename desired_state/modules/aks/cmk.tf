# =============================================================================
# Customer-managed key (CMK) disk encryption — §5
#
# All resources here are gated on var.customer_managed_key. POC apply with
# customer_managed_key = false creates none of them.
#
# Three Key Vault key variants exist depending on how the operator wants to
# grant access (access policy / RBAC / pre-existing access). Exactly one is
# created per the create_kv_access_policy / create_rbac_access_policy flags.
# =============================================================================

# -----------------------------------------------------------------------------
# §5.2 — Operator and AKS-identity access to the Key Vault
# -----------------------------------------------------------------------------

# Operator access policy variant
resource "azurerm_key_vault_access_policy" "self" {
  count = var.customer_managed_key && var.cmk_create_kv_access_policy ? 1 : 0

  key_vault_id = var.cmk_kv_id
  tenant_id    = local.effective_tenant_id
  object_id    = data.azurerm_client_config.current.object_id

  key_permissions = var.cmk_kv_key_perms
}

# Operator RBAC variant
resource "azurerm_role_assignment" "self_kv_crypto_officer" {
  count = var.customer_managed_key && var.cmk_create_rbac_access_policy ? 1 : 0

  scope                = var.cmk_kv_id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# AKS identity access policy (always created when CMK is on, per §5.2)
resource "azurerm_key_vault_access_policy" "aks" {
  count = var.customer_managed_key ? 1 : 0

  key_vault_id = var.cmk_kv_id
  tenant_id    = local.effective_tenant_id
  object_id    = azurerm_user_assigned_identity.aks[0].principal_id

  key_permissions = var.cmk_kv_aks_key_perms
}

# AKS identity RBAC variant (optional alternative)
resource "azurerm_role_assignment" "aks_kv_crypto_officer" {
  count = var.customer_managed_key && var.cmk_create_rbac_access_policy ? 1 : 0

  scope                = var.cmk_kv_id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = azurerm_user_assigned_identity.aks[0].principal_id
}

# -----------------------------------------------------------------------------
# §5.3 — Key Vault keys (three variants — exactly one created)
# -----------------------------------------------------------------------------

resource "azurerm_key_vault_key" "cmk_with_policy" {
  count = var.customer_managed_key && var.cmk_create_kv_access_policy ? 1 : 0

  name         = "${var.aks_name}-cmk"
  key_vault_id = var.cmk_kv_id
  key_type     = var.cmk_kv_key_type
  key_size     = var.cmk_kv_key_size
  key_opts     = var.cmk_kv_key_opts

  depends_on = [azurerm_key_vault_access_policy.self]
}

resource "azurerm_key_vault_key" "cmk_with_rbac" {
  count = var.customer_managed_key && var.cmk_create_rbac_access_policy ? 1 : 0

  name         = "${var.aks_name}-cmk"
  key_vault_id = var.cmk_kv_id
  key_type     = var.cmk_kv_key_type
  key_size     = var.cmk_kv_key_size
  key_opts     = var.cmk_kv_key_opts

  depends_on = [azurerm_role_assignment.self_kv_crypto_officer]
}

resource "azurerm_key_vault_key" "cmk" {
  count = var.customer_managed_key && !var.cmk_create_kv_access_policy && !var.cmk_create_rbac_access_policy ? 1 : 0

  name         = "${var.aks_name}-cmk"
  key_vault_id = var.cmk_kv_id
  key_type     = var.cmk_kv_key_type
  key_size     = var.cmk_kv_key_size
  key_opts     = var.cmk_kv_key_opts
}

# -----------------------------------------------------------------------------
# §5.4 — Disk Encryption Set
# -----------------------------------------------------------------------------

locals {
  cmk_key_id = var.customer_managed_key ? coalesce(
    try(azurerm_key_vault_key.cmk_with_policy[0].versionless_id, null),
    try(azurerm_key_vault_key.cmk_with_rbac[0].versionless_id, null),
    try(azurerm_key_vault_key.cmk[0].versionless_id, null),
  ) : null
}

resource "azurerm_disk_encryption_set" "dek" {
  count = var.customer_managed_key ? 1 : 0

  name                = "${var.aks_name}-des"
  resource_group_name = var.rg_name
  location            = var.location

  key_vault_key_id          = local.cmk_key_id
  auto_key_rotation_enabled = true

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks[0].id]
  }

  tags = var.tags
}
