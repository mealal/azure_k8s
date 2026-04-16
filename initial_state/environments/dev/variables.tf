variable "subscription_id" {
  description = "Azure subscription ID."
  type        = string
}

variable "prefix" {
  description = "Naming prefix shared with foundation stack."
  type        = string
  default     = "poc"
}

variable "environment" {
  type    = string
  default = "dev"
}

# Backend coordinates of the foundation stack — used to read its outputs
# via terraform_remote_state. Pass at apply time.
variable "tfstate_resource_group_name" {
  type        = string
  description = "RG that holds the Terraform state storage account (from bootstrap)."
}

variable "tfstate_storage_account_name" {
  type        = string
  description = "Storage account holding state blobs (from bootstrap)."
}

variable "tfstate_container_name" {
  type    = string
  default = "tfstate"
}

variable "foundation_state_key" {
  type    = string
  default = "foundation-dev.tfstate"
}
