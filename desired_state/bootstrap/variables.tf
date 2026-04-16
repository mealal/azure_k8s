variable "subscription_id" {
  description = "Azure subscription ID where the Terraform state backend will live."
  type        = string
}

variable "location" {
  description = "Azure region for the state RG and storage account."
  type        = string
  default     = "westus3"
}

variable "prefix" {
  description = "Short naming prefix shared across the platform (4-8 chars, lowercase)."
  type        = string
  default     = "poc"

  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.prefix))
    error_message = "prefix must be 2-8 lowercase alphanumerics."
  }
}

variable "tags" {
  description = "Tags applied to all bootstrap resources."
  type        = map(string)
  default = {
    managed_by = "terraform"
    purpose    = "tfstate-backend"
    stack      = "bootstrap"
  }
}
