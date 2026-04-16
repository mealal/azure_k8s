# =============================================================================
# Ops Manager — admin secret (kubernetes_secret) + MongoDBOpsManager CR
# (kubectl_manifest, since the CRD is installed by the operator helm_release
# and must exist at APPLY time, not plan time).
# =============================================================================

locals {
  effective_password = var.admin_password != "" ? var.admin_password : random_password.admin[0].result
  admin_secret_name  = "${var.om_name}-admin-secret"
}

# Generated admin password (only when caller didn't supply one)
resource "random_password" "admin" {
  count = var.admin_password == "" ? 1 : 0

  length           = 24
  upper            = true
  lower            = true
  numeric          = true
  special          = true
  override_special = "-_"
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 1
}

# Admin credentials secret consumed by OM on first boot.
resource "kubernetes_secret" "admin" {
  metadata {
    name      = local.admin_secret_name
    namespace = var.namespace
  }

  data = {
    Username  = var.admin_username
    Password  = local.effective_password
    FirstName = var.admin_first_name
    LastName  = var.admin_last_name
  }
}

# MongoDBOpsManager CR. Uses kubectl_manifest so the CRD (installed by the
# mongodb-kubernetes operator chart upstream) only needs to exist at apply
# time — native kubernetes_manifest would require it at plan time.
resource "kubectl_manifest" "ops_manager" {
  yaml_body = yamlencode(merge({
    apiVersion = "mongodb.com/v1"
    kind       = "MongoDBOpsManager"
    metadata = {
      name      = var.om_name
      namespace = var.namespace
    }
    spec = {
      replicas         = var.om_replicas
      version          = var.om_version
      adminCredentials = local.admin_secret_name
      configuration = {
        "mms.ignoreInitialUiSetup" = "true"
        "mms.fromEmailAddr"        = var.mail_from_addr
        "mms.adminEmailAddr"       = var.mail_admin_addr
        "mms.replyToEmailAddr"     = var.mail_reply_to_addr
        "mms.mail.transport"       = var.mail_transport
        "mms.mail.hostname"        = var.mail_hostname
        "mms.mail.port"            = var.mail_port
      }
      statefulSet = {
        spec = {
          template = {
            spec = {
              containers = [{
                name            = "mongodb-ops-manager"
                securityContext = { readOnlyRootFilesystem = false }
                resources = {
                  requests = { cpu = var.om_cpu_request, memory = var.om_memory_request }
                  limits   = { cpu = var.om_cpu_limit, memory = var.om_memory_limit }
                }
              }]
            }
          }
          volumeClaimTemplates = [{
            metadata = { name = "data" }
            spec = merge(
              {
                accessModes = ["ReadWriteOnce"]
                resources   = { requests = { storage = var.om_persistence_size } }
              },
              var.storage_class != "" ? { storageClassName = var.storage_class } : {}
            )
          }]
        }
      }
      backup = { enabled = false }
      applicationDatabase = {
        members = var.appdb_members
        version = var.appdb_version
        podSpec = merge(
          {
            persistence = { single = { storage = var.appdb_storage_size } }
            podTemplate = {
              spec = {
                containers = [{
                  name = "mongod"
                  resources = {
                    requests = { cpu = var.appdb_cpu_request, memory = var.appdb_memory_request }
                    limits   = { cpu = var.appdb_cpu_limit, memory = var.appdb_memory_limit }
                  }
                }]
              }
            }
          },
          var.storage_class != "" ? { persistence = { single = { storage = var.appdb_storage_size, storageClass = var.storage_class } } } : {}
        )
      }
    }
  }))

  wait_for_rollout = false

  depends_on = [kubernetes_secret.admin]
}
