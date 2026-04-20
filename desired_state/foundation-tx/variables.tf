variable "subscription_id" {
  description = "Azure subscription ID."
  type        = string
}

variable "location" {
  description = "Azure region — Texas."
  type        = string
  default     = "southcentralus"
}

variable "prefix" {
  description = "Short naming prefix (matches bootstrap)."
  type        = string
  default     = "poc"
}

variable "region_short" {
  description = "Short region tag baked into resource names (az / tx)."
  type        = string
  default     = "tx"
}

variable "environment" {
  description = "Environment short name."
  type        = string
  default     = "dev"
}

variable "vnet_address_space" {
  description = "VNet CIDR. MUST not overlap with the Arizona VNet (10.40.0.0/16)."
  type        = list(string)
  default     = ["10.50.0.0/16"]
}

variable "aks_subnet_cidr" {
  description = "Subnet CIDR for AKS node NICs."
  type        = string
  default     = "10.50.0.0/22"
}

variable "pe_subnet_cidr" {
  description = "Subnet CIDR for private endpoints."
  type        = string
  default     = "10.50.4.0/24"
}

variable "appgw_subnet_cidr" {
  description = "Subnet CIDR for Application Gateway (requires dedicated /24+)."
  type        = string
  default     = "10.50.5.0/24"
}

variable "netapp_subnet_cidr" {
  description = "Subnet CIDR delegated to Microsoft.NetApp/volumes for Azure NetApp Files."
  type        = string
  default     = "10.50.6.0/24"
}

variable "tags" {
  description = "Common tags."
  type        = map(string)
  default = {
    managed_by = "terraform"
    stack      = "foundation-tx"
  }
}
