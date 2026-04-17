variable "name" {
  description = "Application Gateway name."
  type        = string
}

variable "resource_group_name" {
  type = string
}

variable "location" {
  type = string
}

variable "subnet_id" {
  description = "Dedicated App Gateway subnet ID."
  type        = string
}

variable "backend_ip" {
  description = "OM external LoadBalancer IP for this region."
  type        = string
}

variable "backend_port" {
  description = "OM HTTPS port."
  type        = number
  default     = 8443
}

variable "ca_cert_pem" {
  description = "PEM-encoded CA certificate to trust for backend HTTPS."
  type        = string
  sensitive   = true
}

variable "frontend_cert_pem" {
  description = "PEM-encoded certificate for App Gateway HTTPS frontend."
  type        = string
  sensitive   = true
}

variable "frontend_key_pem" {
  description = "PEM-encoded private key for App Gateway HTTPS frontend."
  type        = string
  sensitive   = true
}

variable "tags" {
  type    = map(string)
  default = {}
}
