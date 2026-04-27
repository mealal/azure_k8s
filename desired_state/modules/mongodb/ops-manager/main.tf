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
      # OM pod clusterSpecList. Each entry sets:
      #   - members: OM pod count in this region.
      #   - backup.members: backup daemon pod count in this region.
      #   - statefulSet: per-cluster OM pod override that mounts the region's
      #     NetApp volume at /mongodb-backup.
      # MCK 1.6.x has a nil-pointer panic in createBackupDaemonStatefulset's
      # WithStsOverride merge if we put backup.statefulSet per-cluster — so the
      # backup daemon STS override lives at top-level spec.backup.statefulSet
      # (below). Per-region routing is handled by a headless Service named
      # `backup-nfs` in each cluster (resources: kubernetes_service.backup_nfs_*)
      # whose EndpointSlice points at the local NetApp IP. Both regions use the
      # same NFS path `/mongodb-backup` (volume_path aligned on both volumes).
      clusterSpecList = [
        merge({
          clusterName = var.operator_cluster_name
          members     = var.tx_om_members
          backup      = { members = var.enable_backup ? var.tx_backup_members : 0 }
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
          backup      = { members = var.enable_backup ? var.az_backup_members : 0 }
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
      # Top-level backup config:
      #   - backup.statefulSet: mount spec applied to BOTH regions' daemons.
      #     The NFS server is a DNS name (`backup-nfs.mongodb.svc.cluster.local`)
      #     that resolves per-cluster via a headless Service + EndpointSlice
      #     (created below) pointing at the local NetApp IP. This is the
      #     workaround for the MCK 1.6.x per-cluster backup STS panic.
      #   - Both NetApp volumes use the same volume_path (/mongodb-backup) so
      #     a single `path` value works across regions.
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
                  persistentVolumeClaim = {
                    claimName = "backup-nfs"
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

# -----------------------------------------------------------------------------
# Per-cluster DNS alias for NFS server: `backup-nfs.mongodb.svc.cluster.local`
# resolves to the LOCAL NetApp IP in each cluster. Used by the backup daemon's
# top-level statefulSet override so a single NFS server name works across both
# regions without hitting MCK 1.6.x's per-cluster backup STS panic.
#
# Headless Service (clusterIP: None) + manually-managed EndpointSlice means
# DNS returns the EndpointSlice address directly (like an external-name-for-IP).
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# Per-cluster PV+PVC that wraps the local NetApp NFS volume. The PVC is named
# `backup-nfs` in both clusters so the top-level spec.backup.statefulSet can
# reference a single PVC name while each cluster binds it to its own NFS IP.
#
# Kubelet resolves the NFS mount target at the node level (not via cluster
# DNS), so a Service/EndpointSlice-based alias cannot work. A PV encodes the
# target IP directly, which is what kubelet needs.
# -----------------------------------------------------------------------------

resource "kubernetes_persistent_volume" "backup_nfs_operator" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name = "backup-nfs-tx"
  }
  spec {
    capacity = {
      storage = "100Gi"
    }
    access_modes                     = ["ReadWriteMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""
    persistent_volume_source {
      nfs {
        server    = var.backup_nfs_server_tx
        path      = var.backup_nfs_path_tx
        read_only = false
      }
    }
    claim_ref {
      name      = "backup-nfs"
      namespace = var.namespace
    }
  }
}

resource "kubernetes_persistent_volume_claim" "backup_nfs_operator" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "backup-nfs"
    namespace = var.namespace
  }
  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume.backup_nfs_operator[0].metadata[0].name
    resources {
      requests = {
        storage = "100Gi"
      }
    }
  }
  wait_until_bound = false
}

resource "kubernetes_persistent_volume" "backup_nfs_member" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.member

  metadata {
    name = "backup-nfs-az"
  }
  spec {
    capacity = {
      storage = "100Gi"
    }
    access_modes                     = ["ReadWriteMany"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = ""
    persistent_volume_source {
      nfs {
        server    = var.backup_nfs_server_az
        path      = var.backup_nfs_path_az
        read_only = false
      }
    }
    claim_ref {
      name      = "backup-nfs"
      namespace = var.namespace
    }
  }
}

resource "kubernetes_persistent_volume_claim" "backup_nfs_member" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.member

  metadata {
    name      = "backup-nfs"
    namespace = var.namespace
  }
  spec {
    access_modes       = ["ReadWriteMany"]
    storage_class_name = ""
    volume_name        = kubernetes_persistent_volume.backup_nfs_member[0].metadata[0].name
    resources {
      requests = {
        storage = "100Gi"
      }
    }
  }
  wait_until_bound = false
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
    kubernetes_persistent_volume_claim.backup_nfs_operator,
    kubernetes_persistent_volume_claim.backup_nfs_member,
  ]
}
