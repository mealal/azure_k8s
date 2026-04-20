# =============================================================================
# MongoDB Ops Manager + AppDB — multi-cluster deployment via Istio service mesh.
#
# No externalAccess on AppDB. MCK uses <pod>-svc.<ns>.svc.cluster.local for
# inter-member traffic. Istio multi-primary handles cross-network routing via
# the east-west gateway (port 15443, SNI-DNAT). PeerAuthentication=PERMISSIVE
# in the mongodb namespace lets the AppDB plaintext mongod traffic pass.
# =============================================================================

locals {
  admin_secret_name = "${var.om_name}-admin-secret"

  ops_manager_cr = {
    apiVersion = "mongodb.com/v1"
    kind       = "MongoDBOpsManager"
    metadata = {
      name      = var.om_name
      namespace = var.namespace
    }
    spec = merge({
      replicas         = var.tx_om_members + var.az_om_members
      version          = var.om_version
      adminCredentials = local.admin_secret_name
      topology         = "MultiCluster"
      # Top-level spec.statefulSet override applies to OM pods in ALL clusters.
      # Per-cluster statefulSet override hits a nil-pointer panic in MCK 1.6.x's
      # WithStsOverride merge logic — top-level avoids that codepath.
      statefulSet = {
        spec = {
          template = {
            spec = {
              containers = [{
                name = "mongodb-ops-manager"
                resources = {
                  requests = { memory = var.om_memory }
                  limits   = { memory = var.om_memory }
                }
              }]
            }
          }
        }
      }
      clusterSpecList = [
        merge({
          clusterName = var.operator_cluster_name
          members     = var.tx_om_members
          backup      = { members = 1 }
        }, var.enable_backup ? {
          statefulSet = {
            spec = {
              template = {
                spec = {
                  volumes = [{
                    name = "backup-nfs"
                    nfs = {
                      server = var.backup_nfs_server_tx
                      path   = var.backup_nfs_path_tx
                    }
                  }]
                  containers = [{
                    name = "mongodb-ops-manager"
                    volumeMounts = [{
                      name      = "backup-nfs"
                      mountPath = "/mongodb-backup"
                    }]
                  }]
                }
              }
            }
          }
        } : {}),
        merge({
          clusterName = var.member_cluster_name
          members     = var.az_om_members
        }, var.enable_backup ? {
          statefulSet = {
            spec = {
              template = {
                spec = {
                  volumes = [{
                    name = "backup-nfs"
                    nfs = {
                      server = var.backup_nfs_server_az
                      path   = var.backup_nfs_path_az
                    }
                  }]
                  containers = [{
                    name = "mongodb-ops-manager"
                    volumeMounts = [{
                      name      = "backup-nfs"
                      mountPath = "/mongodb-backup"
                    }]
                  }]
                }
              }
            }
          }
        } : {}),
      ]
      configuration = merge({
        "mms.fromEmailAddr"                      = var.smtp_from_addr
        "mms.replyToEmailAddr"                   = var.smtp_from_addr
        "mms.adminEmailAddr"                     = var.smtp_admin_addr
        "mms.mail.transport"                     = "smtp"
        "mms.mail.hostname"                      = var.smtp_hostname
        "mms.mail.port"                          = var.smtp_port
        "mms.publicApi.apiKeyAccessListRequired" = "false"
      }, var.enable_tls ? {
        # Hybrid mode: agents download MongoDB binaries from packages.mongodb.org
        # (trusted CA) instead of from OM (self-signed). Avoids cert trust issues
        # in the agent launcher download step.
        "automation.versions.source" = "hybrid"
      } : {})
      applicationDatabase = merge({
        topology = "MultiCluster"
        version  = var.appdb_version
        # Cross-cluster routing: AppDB members talk via
        # <pod>-svc.mongodb.svc.cluster.local. Istio multi-primary handles
        # cross-network EDS via the east-west gateway. Requires istiod's
        # PILOT_NETWORK env (set in modules/istio-multicluster/per_cluster.tf)
        # so istiod knows its own network and generates remote endpoints.
        # The MongoDBOpsManager CRD does not expose duplicateServiceObjects.
        # DR topology: PRIMARY in AZ, 1 SECONDARY in AZ, 1 SECONDARY in TX,
        # 2 RO (votes=0, priority=0) in TX. Failure modes:
        #   - Lose TX → AZ majority survives (2 votes), PRIMARY stays in AZ
        #   - Lose AZ → operator (in TX) bumps TX RO members to votes=1,
        #     priority>0 to re-establish quorum + PRIMARY in TX
        clusterSpecList = [
          {
            clusterName = var.operator_cluster_name
            members     = var.tx_appdb_members
            memberConfig = [
              for i in range(var.tx_appdb_members) :
              i == 0 ? { priority = "1", votes = 1 } : { priority = "0", votes = 0 }
            ]
          },
          {
            clusterName = var.member_cluster_name
            members     = var.az_appdb_members
            memberConfig = [
              for i in range(var.az_appdb_members) :
              { priority = "5", votes = 1 }
            ]
          },
        ]
      }, var.enable_tls ? {
        security = {
          certsSecretPrefix = var.tls_cert_prefix
          tls               = { ca = "${var.om_name}-appdb-ca" }
        }
      } : {})
    }, var.enable_tls ? {
      security = {
        certsSecretPrefix = var.tls_cert_prefix
        tls               = { ca = "${var.om_name}-ca" }
      }
    } : {}, var.enable_backup ? {
      backup = {
        enabled = true
        headDB = {
          storage = var.backup_head_db_storage
        }
        fileSystemStores = [
          {
            name = "fs-nfs-backup"
          }
        ]
        snapshotSchedule = {
          snapshotIntervalHours      = var.backup_snapshot_interval_hours
          snapshotRetentionDays      = var.backup_snapshot_retention_days
          dailySnapshotRetentionDays = var.backup_snapshot_retention_days
          pointInTimeWindowHours     = var.backup_pit_window_hours
        }
        statefulSet = {
          spec = {
            template = {
              spec = {
                volumes = [{
                  name = "backup-nfs"
                  nfs = {
                    server = var.backup_nfs_server_tx
                    path   = var.backup_nfs_path_tx
                  }
                }]
                containers = [{
                  name = "mongodb-backup-daemon"
                  volumeMounts = [{
                    name      = "backup-nfs"
                    mountPath = "/mongodb-backup"
                  }]
                }]
              }
            }
          }
        }
      }
    } : {})
  }

  peer_authentication = {
    apiVersion = "security.istio.io/v1beta1"
    kind       = "PeerAuthentication"
    metadata = {
      name      = "mongodb-permissive"
      namespace = var.namespace
    }
    spec = { mtls = { mode = "PERMISSIVE" } }
  }

}

resource "kubernetes_secret" "admin" {
  provider = kubernetes.operator

  metadata {
    name      = local.admin_secret_name
    namespace = var.namespace
  }

  data = {
    Username  = var.om_admin_username
    Password  = var.om_admin_password
    FirstName = var.om_admin_first_name
    LastName  = var.om_admin_last_name
  }
}

resource "kubectl_manifest" "peer_auth_operator" {
  provider  = kubectl.operator
  yaml_body = yamlencode(local.peer_authentication)
}

resource "kubectl_manifest" "peer_auth_member" {
  provider  = kubectl.member
  yaml_body = yamlencode(local.peer_authentication)
}

resource "kubectl_manifest" "ops_manager" {
  provider         = kubectl.operator
  yaml_body        = yamlencode(local.ops_manager_cr)
  wait_for_rollout = false

  # Block until OM reaches Running so downstream modules (test_rs) can read
  # the MCK-managed admin API key Secret without racing its creation.
  wait_for {
    field {
      key   = "status.opsManager.phase"
      value = "Running"
    }
  }

  timeouts {
    create = "60m"
  }

  depends_on = [
    kubernetes_secret.admin,
    kubectl_manifest.peer_auth_operator,
    kubectl_manifest.peer_auth_member,
    kubernetes_secret.om_cert,
    kubernetes_secret.appdb_cert,
    kubernetes_config_map.appdb_ca,
  ]
}
