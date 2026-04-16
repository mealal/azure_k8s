terraform {
  required_version = ">= 1.5.4"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Backend config supplied at `terraform init` time via -backend-config args,
  # using values from the bootstrap stack output. Same storage account as
  # foundation-az; different state key.
  backend "azurerm" {
    key = "foundation-tx.tfstate"
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id
  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      # AKS monitoring add-on (Container Insights) provisions a
      # Microsoft.OperationsManagement/solutions resource into the cluster RG
      # outside of Terraform. Without this flag, RG destroy fails because the
      # provider refuses to delete an RG containing unmanaged resources.
      prevent_deletion_if_contains_resources = false
    }
  }
}
