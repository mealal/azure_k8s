subscription_id              = "253f373f-7db3-40c6-a715-485de06701f4"
tenant_id                    = "6c591104-e47e-466b-84fd-af3337c3e4ac"
prefix                       = "poc"
environment                  = "dev"

# Backend coordinates of the foundation stacks
tfstate_resource_group_name  = "rg-poc-tfstate"
tfstate_storage_account_name = "REPLACE_WITH_BOOTSTRAP_OUTPUT"
tfstate_container_name       = "tfstate"
foundation_az_state_key      = "foundation-az.tfstate"
foundation_tx_state_key      = "foundation-tx.tfstate"
