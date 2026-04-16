# =============================================================================
# Azure Front Door Standard — Ops Manager HA endpoint
#
# Creates an AFD profile with two origins: the TX OM pod and the AZ OM pod.
# Health probes on GET /monitor (port 8080, HTTP). If one origin fails health
# checks, all traffic routes to the surviving origin automatically.
#
# Also creates per-pod LoadBalancer services for the OM pods so they are
# publicly reachable by Front Door. Port 8080 only (HTTP).
# =============================================================================

variable "extra_path_dirs" {
  description = "Colon-separated dirs prepended to PATH in local-exec (for winget az/kubectl)."
  type        = string
  default     = ""
}

# -----------------------------------------------------------------------------
# Azure placement
# -----------------------------------------------------------------------------

variable "resource_group_name" {
  description = "Resource group where the Front Door profile is created (typically TX foundation RG)."
  type        = string
}

variable "subscription_id" {
  description = "Azure subscription ID."
  type        = string
}

# -----------------------------------------------------------------------------
# Front Door naming
# -----------------------------------------------------------------------------

variable "profile_name" {
  description = "Front Door profile name (must be globally unique within subscription)."
  type        = string
  default     = "fd-poc-om"
}

variable "endpoint_name" {
  description = "Front Door endpoint name. Final hostname: <profile>-<endpoint>.z01.azurefd.net"
  type        = string
  default     = "ops-manager"
}

variable "origin_group_name" {
  description = "Name of the AFD origin group."
  type        = string
  default     = "om-origins"
}

variable "route_name" {
  description = "Name of the AFD route."
  type        = string
  default     = "om-route"
}

# -----------------------------------------------------------------------------
# OM Kubernetes details
# -----------------------------------------------------------------------------

variable "namespace" {
  description = "Kubernetes namespace where OM is running."
  type        = string
  default     = "mongodb"
}

variable "om_name" {
  description = "OpsManager CR name (used to derive pod/service names)."
  type        = string
  default     = "ops-manager"
}

variable "om_port" {
  description = "Port OM HTTP interface listens on."
  type        = number
  default     = 8080
}

variable "health_probe_path" {
  description = "HTTP path Front Door uses to probe OM health."
  type        = string
  default     = "/monitor"
}
