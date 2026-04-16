terraform {
  required_version = ">= 1.5"

  required_providers {
    kubernetes = {
      source                = "hashicorp/kubernetes"
      version               = "~> 2.30"
      configuration_aliases = [kubernetes.operator, kubernetes.member]
    }
    helm = {
      source                = "hashicorp/helm"
      version               = "~> 2.15"
      configuration_aliases = [helm.operator]
    }
  }
}
