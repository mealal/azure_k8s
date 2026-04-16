# -----------------------------------------------------------------------------
# Bootstrap stack
#
# Creates the Azure resources that host Terraform remote state for every other
# stack in this repo. This stack itself uses LOCAL state (terraform.tfstate
# committed-ignored). Run once per subscription.
#
# Outputs are consumed as backend config by the foundation/, modules/aks/, and
# environments/* stacks via:
#
#   terraform init \
#     -backend-config="resource_group_name=<rg>" \
#     -backend-config="storage_account_name=<sa>" \
#     -backend-config="container_name=tfstate" \
#     -backend-config="key=<stack>.tfstate"
# -----------------------------------------------------------------------------

# Random suffix to make the storage account name globally unique while keeping
# it deterministic across re-runs (state-tracked).
resource "random_string" "sa_suffix" {
  length  = 6
  upper   = false
  special = false
  numeric = true
}

resource "azurerm_resource_group" "tfstate" {
  name     = "rg-${var.prefix}-tfstate"
  location = var.location
  tags     = var.tags
}

resource "azurerm_storage_account" "tfstate" {
  name                          = "st${var.prefix}tfst${random_string.sa_suffix.result}"
  resource_group_name           = azurerm_resource_group.tfstate.name
  location                      = azurerm_resource_group.tfstate.location
  account_tier                  = "Standard"
  account_replication_type      = "LRS"
  account_kind                  = "StorageV2"
  min_tls_version               = "TLS1_2"
  https_traffic_only_enabled    = true
  public_network_access_enabled = true # bootstrap-only; foundation stacks lock down via PE
  shared_access_key_enabled     = true # required for backend auth via access key

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 30
    }

    container_delete_retention_policy {
      days = 30
    }
  }

  tags = var.tags
}

resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tfstate.id
  container_access_type = "private"
}
