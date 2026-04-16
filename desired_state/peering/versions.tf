terraform {
  required_version = ">= 1.5.4"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  backend "azurerm" {
    key = "peering.tfstate"
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id
  features {}
}
