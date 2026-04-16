terraform {
  required_version = ">= 1.5"

  required_providers {
    kubernetes = {
      source                = "hashicorp/kubernetes"
      version               = "~> 2.30"
      configuration_aliases = [kubernetes.az, kubernetes.tx]
    }
    helm = {
      source                = "hashicorp/helm"
      version               = "~> 2.15"
      configuration_aliases = [helm.az, helm.tx]
    }
    kubectl = {
      source                = "alekc/kubectl"
      version               = "~> 2.0"
      configuration_aliases = [kubectl.az, kubectl.tx]
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}
