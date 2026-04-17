terraform {
  required_version = ">= 1.5.4"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.15"
    }
    kubectl = {
      source  = "alekc/kubectl"
      version = "~> 2.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.11"
    }
  }

  backend "azurerm" {
    key = "multi-region-dev.tfstate"
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id
  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
  }
}

# -----------------------------------------------------------------------------
# Per-cluster provider configuration (aliased).
#
# Each aliased provider reads the AKS module outputs directly — Terraform
# defers evaluation until the AKS resource is created on first apply.
# -----------------------------------------------------------------------------

provider "kubernetes" {
  alias                  = "tx"
  host                   = module.aks_tx.host
  client_certificate     = base64decode(module.aks_tx.client_certificate)
  client_key             = base64decode(module.aks_tx.client_key)
  cluster_ca_certificate = base64decode(module.aks_tx.cluster_ca_certificate)
}

provider "kubernetes" {
  alias                  = "az"
  host                   = module.aks_az.host
  client_certificate     = base64decode(module.aks_az.client_certificate)
  client_key             = base64decode(module.aks_az.client_key)
  cluster_ca_certificate = base64decode(module.aks_az.cluster_ca_certificate)
}

provider "helm" {
  alias = "tx"
  kubernetes {
    host                   = module.aks_tx.host
    client_certificate     = base64decode(module.aks_tx.client_certificate)
    client_key             = base64decode(module.aks_tx.client_key)
    cluster_ca_certificate = base64decode(module.aks_tx.cluster_ca_certificate)
  }
}

provider "helm" {
  alias = "az"
  kubernetes {
    host                   = module.aks_az.host
    client_certificate     = base64decode(module.aks_az.client_certificate)
    client_key             = base64decode(module.aks_az.client_key)
    cluster_ca_certificate = base64decode(module.aks_az.cluster_ca_certificate)
  }
}

provider "kubectl" {
  alias                  = "tx"
  host                   = module.aks_tx.host
  client_certificate     = base64decode(module.aks_tx.client_certificate)
  client_key             = base64decode(module.aks_tx.client_key)
  cluster_ca_certificate = base64decode(module.aks_tx.cluster_ca_certificate)
  load_config_file       = false
}

provider "kubectl" {
  alias                  = "az"
  host                   = module.aks_az.host
  client_certificate     = base64decode(module.aks_az.client_certificate)
  client_key             = base64decode(module.aks_az.client_key)
  cluster_ca_certificate = base64decode(module.aks_az.cluster_ca_certificate)
  load_config_file       = false
}
