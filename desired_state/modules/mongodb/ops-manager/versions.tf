terraform {
  required_version = ">= 1.5"

  required_providers {
    kubernetes = {
      source                = "hashicorp/kubernetes"
      version               = "~> 2.30"
      configuration_aliases = [kubernetes.operator, kubernetes.member]
    }
    kubectl = {
      source                = "alekc/kubectl"
      version               = "~> 2.0"
      configuration_aliases = [kubectl.operator, kubectl.member]
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}
