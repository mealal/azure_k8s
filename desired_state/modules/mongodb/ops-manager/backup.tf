# =============================================================================
# Filesystem store configuration via OM Admin API.
#
# The CRD's fileSystemStores creates the store entry name, but the storePath
# must be set via the Admin API (CRD doesn't expose this field).
# =============================================================================

data "kubernetes_secret" "om_admin_key" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "mongodb-${var.om_name}-admin-key"
    namespace = var.namespace
  }

  depends_on = [kubectl_manifest.ops_manager]
}

data "kubernetes_secret" "appdb_password" {
  count    = var.enable_backup ? 1 : 0
  provider = kubernetes.operator

  metadata {
    name      = "${var.om_name}-db-om-password"
    namespace = var.namespace
  }

  depends_on = [kubectl_manifest.ops_manager]
}

locals {
  appdb_members = join(",", [
    for i in range(var.tx_appdb_members) :
    "${var.om_name}-db-0-${i}-svc.${var.namespace}.svc.cluster.local:27017"
  ])
  az_appdb_members = join(",", [
    for i in range(var.az_appdb_members) :
    "${var.om_name}-db-1-${i}-svc.${var.namespace}.svc.cluster.local:27017"
  ])
  # tlsAllowInvalidCertificates=true is required here because the AppDB uses a
  # self-signed CA that MCK manages internally. OM's Admin API /oplog/mongoConfigs
  # endpoint stores the URI verbatim and the backup daemon's Mongo driver doesn't
  # read tlsCAFile from the connection string the way mongosh does — the AppDB CA
  # isn't in the daemon pod's system trust store. Traffic stays inside the mongodb
  # namespace on the Istio mesh (mTLS PERMISSIVE), so MITM risk is constrained to
  # in-cluster attackers. For production, import the AppDB CA into the OM pod's
  # trust store or use a CA chained to a trusted root.
  oplog_uri = "mongodb://mongodb-ops-manager:${urlencode(try(data.kubernetes_secret.appdb_password[0].data["password"], ""))}@${local.appdb_members},${local.az_appdb_members}/?authSource=admin&ssl=true&tlsAllowInvalidCertificates=true"
}

# Backup config exposed via module outputs — called from env level after App GWs deployed.

# =============================================================================
# Backup infrastructure: rsync daemon (TX) + CronJob (AZ)
#
# Each region has its own Azure NetApp Files NFS volume mounted at
# /mongodb-backup on the OM pod. TX is the primary (backup daemon writes
# here). AZ is a replica kept in sync via rsync over Istio service mesh.
#
# rsync daemon in TX exposes TX NFS data on port 873.
# CronJob in AZ pulls from TX rsync daemon every 10 min, writes to AZ NFS.
# =============================================================================

# --- TX: rsync daemon (exposes NFS data over rsync protocol) ---

resource "kubectl_manifest" "rsync_daemon" {
  count    = var.enable_backup ? 1 : 0
  provider = kubectl.operator

  yaml_body = yamlencode({
    apiVersion = "apps/v1"
    kind       = "Deployment"
    metadata = {
      name      = "backup-rsync-daemon"
      namespace = var.namespace
    }
    spec = {
      replicas = 1
      selector = { matchLabels = { app = "backup-rsync-daemon" } }
      template = {
        metadata = { labels = { app = "backup-rsync-daemon" } }
        spec = {
          containers = [{
            name  = "rsyncd"
            image = "eeacms/rsync:2.3"
            securityContext = {
              runAsUser  = 2000
              runAsGroup = 0
              capabilities = {
                add = ["SETGID", "SETUID"]
              }
            }
            command = ["sh", "-c", <<-EOT
              cat > /tmp/rsyncd.conf <<'CONF'
              use chroot = no
              munge symlinks = no
              [backup]
              path = /mongodb-backup
              read only = yes
              CONF
              rsync --daemon --no-detach --config=/tmp/rsyncd.conf --port=8730
            EOT
            ]
            ports = [{ containerPort = 8730 }]
            volumeMounts = [{
              name      = "backup-nfs"
              mountPath = "/mongodb-backup"
              readOnly  = true
            }]
          }]
          volumes = [{
            name = "backup-nfs"
            nfs = {
              server = var.backup_nfs_server_tx
              path   = var.backup_nfs_path_tx
            }
          }]
        }
      }
    }
  })

  depends_on = [kubectl_manifest.ops_manager]
}

resource "kubectl_manifest" "rsync_service" {
  count    = var.enable_backup ? 1 : 0
  provider = kubectl.operator

  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Service"
    metadata = {
      name      = "backup-rsync-daemon"
      namespace = var.namespace
    }
    spec = {
      selector = { app = "backup-rsync-daemon" }
      ports    = [{ port = 873, targetPort = 8730 }]
    }
  })
}

# --- AZ: rsync CronJob pulls from TX every 10 min, writes to AZ NFS ---

resource "kubectl_manifest" "rsync_cronjob" {
  count    = var.enable_backup ? 1 : 0
  provider = kubectl.member

  yaml_body = yamlencode({
    apiVersion = "batch/v1"
    kind       = "CronJob"
    metadata = {
      name      = "backup-rsync-pull"
      namespace = var.namespace
    }
    spec = {
      schedule                   = "*/10 * * * *"
      concurrencyPolicy          = "Forbid"
      successfulJobsHistoryLimit = 1
      failedJobsHistoryLimit     = 3
      jobTemplate = {
        spec = {
          template = {
            spec = {
              restartPolicy = "OnFailure"
              containers = [{
                name  = "rsync"
                image = "eeacms/rsync:2.3"
                securityContext = {
                  runAsUser  = 2000
                  runAsGroup = 0
                }
                command = ["sh", "-c", "rsync -rltDvz --delete --no-owner --no-group --omit-dir-times rsync://backup-rsync-daemon.${var.namespace}.svc.cluster.local/backup/ /mongodb-backup/"]
                volumeMounts = [{
                  name      = "backup-nfs"
                  mountPath = "/mongodb-backup"
                }]
              }]
              volumes = [{
                name = "backup-nfs"
                nfs = {
                  server = var.backup_nfs_server_az
                  path   = var.backup_nfs_path_az
                }
              }]
            }
          }
        }
      }
    }
  })

  depends_on = [kubectl_manifest.ops_manager]
}
