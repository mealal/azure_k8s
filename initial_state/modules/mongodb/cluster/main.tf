# =============================================================================
# MongoDB cluster module — native provider resources
#
# Order of operations (implicit via depends_on chains):
#   1. Namespace + labels + database-pods ServiceAccount/Role/RoleBinding
#   2. Discover OM org ID via a small null_resource (imperative REST call)
#   3. OM API-key secret copied into the cluster namespace
#   4. OM connection ConfigMap pointing at the project + discovered orgId
#   5. TLS materials (CA ConfigMap + server/agent Secrets) if enabled
#   6. User password Secret (if create_mongodb_user)
#   7. MongoDB CR applied via kubectl_manifest
#   8. MongoDBUser CR applied via kubectl_manifest
# =============================================================================

locals {
  shell_interpreter = var.run_from_local ? ["powershell", "-Command"] : ["bash", "-c"]

  effective_user_password = var.mongodb_user_password != "" ? var.mongodb_user_password : random_password.user[0].result

  # Operator stores the auto-generated API key in this secret (in OM's namespace).
  om_admin_key_secret = "mongodb-${var.om_name}-admin-key"

  workdir     = "${path.module}/.work/${var.cluster_name}"
  org_id_file = "${local.workdir}/orgId.txt"

  om_credentials_secret_name = "${var.cluster_name}-om-credentials"
  om_connection_cm_name      = "${var.cluster_name}-om-connection"
  ca_configmap_name          = "${var.cluster_name}-ca"
  tls_secret_prefix          = "mongodb"
  server_tls_secret_name     = "${local.tls_secret_prefix}-${var.cluster_name}-cert"
  agent_tls_secret_name      = "${local.tls_secret_prefix}-${var.cluster_name}-agent-certs"
  user_password_secret_name  = "${var.cluster_name}-${var.mongodb_username}-password"

  cluster_service_fqdn = "${var.cluster_name}-svc.${var.namespace}.svc.cluster.local"
  member_dns_names = [
    for i in range(var.replica_count) :
    "${var.cluster_name}-${i}.${var.cluster_name}-svc.${var.namespace}.svc.cluster.local"
  ]
  tls_dns_names = distinct(concat(
    [var.cluster_name, "${var.cluster_name}-svc", local.cluster_service_fqdn, "localhost"],
    local.member_dns_names,
  ))

  mongodb_cr = merge(
    {
      apiVersion = "mongodb.com/v1"
      kind       = "MongoDB"
      metadata = {
        name      = var.cluster_name
        namespace = var.namespace
      }
      spec = merge(
        {
          members    = var.replica_count
          version    = var.mongodb_version
          type       = "ReplicaSet"
          opsManager = { configMapRef = { name = local.om_connection_cm_name } }
          credentials = local.om_credentials_secret_name
          persistent  = true
          podSpec = {
            podTemplate = {
              spec = {
                containers = [{
                  name = "mongodb-enterprise-database"
                  resources = {
                    requests = { cpu = var.resource_requests.cpu, memory = var.resource_requests.memory }
                    limits   = { cpu = var.resource_limits.cpu, memory = var.resource_limits.memory }
                  }
                }]
              }
            }
            persistence = merge(
              { single = { storage = var.data_storage_size } },
              var.storage_class != "" ? { single = { storage = var.data_storage_size, storageClass = var.storage_class } } : {}
            )
          }
          security = merge(
            {
              tls = var.enable_tls ? { ca = local.ca_configmap_name } : { enabled = false }
              authentication = {
                enabled            = var.enable_authentication
                modes              = var.enable_authentication ? ["SCRAM"] : []
                ignoreUnknownUsers = true
              }
            },
            var.enable_tls ? { certsSecretPrefix = local.tls_secret_prefix } : {}
          )
        }
      )
    }
  )

  mongodb_user_cr = {
    apiVersion = "mongodb.com/v1"
    kind       = "MongoDBUser"
    metadata = {
      name      = var.mongodb_username
      namespace = var.namespace
    }
    spec = {
      passwordSecretKeyRef = { name = local.user_password_secret_name, key = "password" }
      username             = var.mongodb_username
      db                   = var.mongodb_user_database
      mongodbResourceRef   = { name = var.cluster_name }
      roles                = [for r in var.mongodb_user_roles : { name = r.name, db = r.db }]
    }
  }
}

# -----------------------------------------------------------------------------
# 1. Namespace + labels + database-pods ServiceAccount/Role/RoleBinding
# -----------------------------------------------------------------------------

resource "kubernetes_namespace" "ns" {
  count = var.create_namespace ? 1 : 0

  metadata {
    name = var.namespace
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
      "app.kubernetes.io/component"  = "mongodb-cluster"
      "app.kubernetes.io/instance"   = var.cluster_name
    }
  }
}

resource "kubernetes_service_account" "database_pods" {
  metadata {
    name      = "mongodb-kubernetes-database-pods"
    namespace = var.namespace
  }

  depends_on = [kubernetes_namespace.ns]
}

resource "kubernetes_role" "database_pods" {
  metadata {
    name      = "mongodb-kubernetes-database-pods"
    namespace = var.namespace
  }

  rule {
    api_groups = [""]
    resources  = ["secrets"]
    verbs      = ["get"]
  }

  rule {
    api_groups = [""]
    resources  = ["pods"]
    verbs      = ["patch", "delete", "get"]
  }

  depends_on = [kubernetes_namespace.ns]
}

resource "kubernetes_role_binding" "database_pods" {
  metadata {
    name      = "mongodb-kubernetes-database-pods"
    namespace = var.namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role.database_pods.metadata[0].name
  }

  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account.database_pods.metadata[0].name
    namespace = var.namespace
  }
}

# -----------------------------------------------------------------------------
# 2. Discover OM org ID via a small shell call to the OM REST API.
#    Still null_resource because Terraform's http provider doesn't support
#    HTTP digest auth that OM requires. Writes the org ID to a file.
# -----------------------------------------------------------------------------

data "kubernetes_secret" "om_admin_key" {
  metadata {
    name      = local.om_admin_key_secret
    namespace = var.om_namespace
  }
}

resource "null_resource" "discover_org" {
  triggers = {
    om_url        = var.om_url
    om_key_change = data.kubernetes_secret.om_admin_key.data["publicKey"]
    workdir       = local.workdir
  }

  provisioner "local-exec" {
    interpreter = local.shell_interpreter
    environment = {
      OM_URL   = var.om_url
      PUB_KEY  = data.kubernetes_secret.om_admin_key.data["publicKey"]
      PRIV_KEY = data.kubernetes_secret.om_admin_key.data["privateKey"]
      OUT      = local.org_id_file
      WORKDIR  = local.workdir
    }
    command = "mkdir -p \"$WORKDIR\" && curl -fsS --digest -u \"$PUB_KEY:$PRIV_KEY\" \"$OM_URL/api/public/v1.0/orgs\" | tr ',' '\\n' | grep -o '\"id\":\"[^\"]*\"' | head -1 | cut -d'\"' -f4 > \"$OUT\" && test -s \"$OUT\" || (echo 'empty orgId file' >&2; exit 1)"
  }
}

data "local_file" "org_id" {
  filename   = local.org_id_file
  depends_on = [null_resource.discover_org]
}

# -----------------------------------------------------------------------------
# 3. OM API key copied into the cluster namespace (MongoDB CR `credentials`
#    expects a same-namespace secret).
# -----------------------------------------------------------------------------

resource "kubernetes_secret" "om_credentials" {
  metadata {
    name      = local.om_credentials_secret_name
    namespace = var.namespace
  }

  data = {
    user         = data.kubernetes_secret.om_admin_key.data["publicKey"]
    publicApiKey = data.kubernetes_secret.om_admin_key.data["privateKey"]
  }

  depends_on = [kubernetes_namespace.ns]
}

# -----------------------------------------------------------------------------
# 4. OM connection ConfigMap
# -----------------------------------------------------------------------------

resource "kubernetes_config_map" "om_connection" {
  metadata {
    name      = local.om_connection_cm_name
    namespace = var.namespace
  }

  data = {
    baseUrl     = var.om_url
    projectName = var.project_name
    orgId       = trimspace(data.local_file.org_id.content)
  }

  depends_on = [kubernetes_namespace.ns]
}

# -----------------------------------------------------------------------------
# 5. TLS materials
# -----------------------------------------------------------------------------

resource "tls_private_key" "ca" {
  count     = var.enable_tls ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "ca" {
  count           = var.enable_tls ? 1 : 0
  private_key_pem = tls_private_key.ca[0].private_key_pem

  subject {
    common_name  = "${var.cluster_name}-ca"
    organization = var.tls_organization
    country      = var.tls_country
  }

  validity_period_hours = var.tls_validity_hours
  is_ca_certificate     = true

  allowed_uses = ["cert_signing", "crl_signing", "key_encipherment", "digital_signature"]
}

resource "tls_private_key" "cluster" {
  count     = var.enable_tls ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "cluster" {
  count           = var.enable_tls ? 1 : 0
  private_key_pem = tls_private_key.cluster[0].private_key_pem

  subject {
    common_name  = local.cluster_service_fqdn
    organization = var.tls_organization
    country      = var.tls_country
  }

  dns_names = local.tls_dns_names
}

resource "tls_locally_signed_cert" "cluster" {
  count              = var.enable_tls ? 1 : 0
  cert_request_pem   = tls_cert_request.cluster[0].cert_request_pem
  ca_private_key_pem = tls_private_key.ca[0].private_key_pem
  ca_cert_pem        = tls_self_signed_cert.ca[0].cert_pem

  validity_period_hours = var.tls_validity_hours

  allowed_uses = ["key_encipherment", "digital_signature", "server_auth", "client_auth"]
}

resource "kubernetes_config_map" "ca" {
  count = var.enable_tls ? 1 : 0

  metadata {
    name      = local.ca_configmap_name
    namespace = var.namespace
  }

  data = {
    "ca-pem"     = tls_self_signed_cert.ca[0].cert_pem
    "ca.crt"     = tls_self_signed_cert.ca[0].cert_pem
    "mms-ca.crt" = tls_self_signed_cert.ca[0].cert_pem
  }

  depends_on = [kubernetes_namespace.ns]
}

resource "kubernetes_secret" "server_tls" {
  count = var.enable_tls ? 1 : 0

  type = "kubernetes.io/tls"

  metadata {
    name      = local.server_tls_secret_name
    namespace = var.namespace
  }

  data = {
    "tls.crt" = tls_locally_signed_cert.cluster[0].cert_pem
    "tls.key" = tls_private_key.cluster[0].private_key_pem
  }

  depends_on = [kubernetes_namespace.ns]
}

resource "kubernetes_secret" "agent_tls" {
  count = var.enable_tls ? 1 : 0

  type = "kubernetes.io/tls"

  metadata {
    name      = local.agent_tls_secret_name
    namespace = var.namespace
  }

  data = {
    "tls.crt" = tls_locally_signed_cert.cluster[0].cert_pem
    "tls.key" = tls_private_key.cluster[0].private_key_pem
  }

  depends_on = [kubernetes_namespace.ns]
}

# -----------------------------------------------------------------------------
# 6. MongoDB user password + secret
# -----------------------------------------------------------------------------

resource "random_password" "user" {
  count = var.create_mongodb_user && var.mongodb_user_password == "" ? 1 : 0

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

resource "kubernetes_secret" "user_password" {
  count = var.create_mongodb_user ? 1 : 0

  metadata {
    name      = local.user_password_secret_name
    namespace = var.namespace
  }

  data = {
    password = local.effective_user_password
  }

  depends_on = [kubernetes_namespace.ns]
}

# -----------------------------------------------------------------------------
# 7. MongoDB CR
# -----------------------------------------------------------------------------

resource "kubectl_manifest" "mongodb" {
  yaml_body = yamlencode(local.mongodb_cr)

  wait_for_rollout = false

  depends_on = [
    kubernetes_secret.om_credentials,
    kubernetes_config_map.om_connection,
    kubernetes_config_map.ca,
    kubernetes_secret.server_tls,
    kubernetes_secret.agent_tls,
    kubernetes_secret.user_password,
    kubernetes_service_account.database_pods,
    kubernetes_role_binding.database_pods,
  ]
}

# -----------------------------------------------------------------------------
# 8. MongoDBUser CR
# -----------------------------------------------------------------------------

resource "kubectl_manifest" "mongodb_user" {
  count = var.create_mongodb_user ? 1 : 0

  yaml_body = yamlencode(local.mongodb_user_cr)

  wait_for_rollout = false

  depends_on = [kubectl_manifest.mongodb]
}
