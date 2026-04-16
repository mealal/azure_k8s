variable "subscription_id" {
  description = "Azure subscription ID."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "westus3"
}

variable "prefix" {
  description = "Short naming prefix (matches bootstrap)."
  type        = string
  default     = "poc"
}

variable "environment" {
  description = "Environment short name (dev, stg, prd)."
  type        = string
  default     = "dev"

  validation {
    condition     = can(regex("^[a-z0-9]{2,5}$", var.environment))
    error_message = "environment must be 2-5 lowercase alphanumerics."
  }
}

variable "vnet_address_space" {
  description = "VNet CIDR (must contain all subnets below)."
  type        = list(string)
  default     = ["10.40.0.0/16"]
}

variable "aks_subnet_cidr" {
  description = "Subnet CIDR for AKS node pool NICs (kubenet — pods get their own pod CIDR)."
  type        = string
  default     = "10.40.0.0/22"
}

variable "pe_subnet_cidr" {
  description = "Subnet CIDR for private endpoints (Key Vault, Storage, Redis later)."
  type        = string
  default     = "10.40.4.0/24"
}

variable "tags" {
  description = "Common tags."
  type        = map(string)
  default = {
    managed_by = "terraform"
    stack      = "foundation"
  }
}
