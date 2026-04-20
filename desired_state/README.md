# Multi-Region AKS + MongoDB Deployment Guide

Deploy a multi-region AKS platform with MongoDB Ops Manager, cross-cluster Istio service mesh, and Application Gateway + Traffic Manager from scratch.

## Prerequisites

| Tool | Min Version | Verify |
|------|-------------|--------|
| Terraform | 1.5.4 | `terraform version` |
| Azure CLI | 2.85 | `az version` |
| Helm | 3.13 | `helm version` |
| kubectl | 1.30 | `kubectl version --client` |
| openssl | 3.x | `openssl version` |
| python | 3.x | `python --version` |

All tools must be on PATH. On Windows with winget installs, see [Windows PATH workaround](#windows-path-workaround).

```bash
az login
az account set --subscription "<YOUR_SUBSCRIPTION_ID>"
```

## Architecture

```
                Traffic Manager (DNS failover)
               /                              \
      App Gateway TX                   App Gateway AZ
      (HTTPS :443)                     (HTTPS :443)
           |                                |
    Internal LB (10.50.x)          Internal LB (10.40.x)
           |                                |
      AKS Texas (TX)                AKS Arizona (AZ)
     southcentralus                    westus3
    +-----------------+          +-----------------+
    | MCK Operator    |          |                 |
    | OM Pod (1)      |          | OM Pod (1)      |
    | AppDB x3        |          | AppDB x2        |
    |   1 SEC, 2 RO   |          |   PRIMARY + SEC |
    | test-rs x3      |          | test-rs x2      |
    |   1 SEC, 2 RO   |          |   PRIMARY + SEC |
    | Istio (istiod)  |          | Istio (istiod)  |
    | EW Gateway      |          | EW Gateway      |
    +-----------------+          +-----------------+
           VNet Peering (allow_forwarded_traffic)
```

PRIMARY lives in AZ. If AZ goes down, TX operator promotes RO members.

HTTPS-only: no HTTP listeners, no direct OM IP access. All external access via Traffic Manager FQDN through Application Gateways.

## Deployment Order

```
Step 0: Generate Istio shared root CA (one-time, out-of-band)
Step 1: Bootstrap (one-time)
Step 2: Foundation AZ + Foundation TX (parallel)
Step 3: VNet Peering
Step 4: Multi-Region Dev Environment
```

> **Step 0 is a hard prerequisite for Step 4.** Istio multi-primary mTLS fails
> silently without a shared root CA. Generate it before the environment apply.

---

## Step 0: Generate Istio Shared CA (one-time)

Both clusters must share a root CA for Istio mTLS. Generate once and keep the `certs/` directory backed up.

```bash
mkdir -p modules/istio-multicluster/certs
cd modules/istio-multicluster/certs/

openssl genrsa -out root-key.pem 4096

# Use // prefix in Git Bash to prevent MSYS path mangling
openssl req -new -x509 -days 3650 -key root-key.pem \
  -out root-cert.pem -subj "//O=cluster.local"

cp root-cert.pem ca-cert.pem
cp root-key.pem  ca-key.pem
cp root-cert.pem cert-chain.pem
```

Verify five files exist: `root-key.pem`, `root-cert.pem`, `ca-cert.pem`, `ca-key.pem`, `cert-chain.pem`.

> The `certs/` directory is gitignored. Back it up securely.

---

## Step 1: Bootstrap

Creates the Azure Storage Account for Terraform remote state. Run once per subscription.

```bash
cd bootstrap/

terraform init
terraform apply -auto-approve
```

Capture the outputs (needed for all subsequent steps):

```bash
terraform output
```

Example output:
```
backend_init_args       = "-backend-config=\"resource_group_name=rg-poc-tfstate\" ..."
container_name          = "tfstate"
resource_group_name     = "rg-poc-tfstate"
storage_account_name    = "stpoctfstXXXXXX"
```

Save `resource_group_name`, `storage_account_name`, and `container_name`. Update the `terraform.tfvars` in each downstream stack with these values.

---

## Step 2: Foundations (run in parallel)

Creates Resource Groups, VNets, Subnets (AKS + App Gateway), Key Vaults, and Log Analytics in each region.

### Foundation AZ (Arizona / westus3)

```bash
cd foundation-az/

terraform init \
  -backend-config="resource_group_name=rg-poc-tfstate" \
  -backend-config="storage_account_name=stpoctfstXXXXXX" \
  -backend-config="container_name=tfstate"

terraform apply -auto-approve
```

### Foundation TX (Texas / southcentralus)

Run in a separate terminal (parallel):

```bash
cd foundation-tx/

terraform init \
  -backend-config="resource_group_name=rg-poc-tfstate" \
  -backend-config="storage_account_name=stpoctfstXXXXXX" \
  -backend-config="container_name=tfstate"

terraform apply -auto-approve
```

Both take ~2-3 minutes.

---

## Step 3: VNet Peering

Creates bidirectional VNet peering between AZ and TX with `allow_forwarded_traffic = true` (required for kubenet cross-cluster pod routing).

**Must wait for both foundations to complete before running.**

```bash
cd peering/

terraform init \
  -backend-config="resource_group_name=rg-poc-tfstate" \
  -backend-config="storage_account_name=stpoctfstXXXXXX" \
  -backend-config="container_name=tfstate"

terraform apply -auto-approve
```

Takes ~30 seconds.

---

## Step 4: Multi-Region Dev Environment

Deploys everything: AKS clusters, cross-cluster pod routes, Istio multi-primary, MongoDB operator, Ops Manager with AppDB, Application Gateways, Traffic Manager, and the test ReplicaSet with SCRAM auth.

**Before applying, set the required OM admin credentials** in `environments/multi-region-dev/terraform.tfvars`:

```hcl
om_admin_username = "your-admin@example.com"
om_admin_password = "YourStrongPw123!"   # min 12 chars, upper/lower/digit/special — validated by Terraform
```

These have no defaults. `terraform apply` fails at variable resolution if they are missing or fail validation.

```bash
cd environments/multi-region-dev/

terraform init \
  -backend-config="resource_group_name=rg-poc-tfstate" \
  -backend-config="storage_account_name=stpoctfstXXXXXX" \
  -backend-config="container_name=tfstate"

terraform apply -auto-approve
```

**Expected duration: 25-35 minutes.** The longest part is `wait_for status.opsManager.phase = Running` (OM bootstrap takes 8-15 min after AppDB RS forms).

### What happens during apply

| Phase | Duration | What |
|-------|----------|------|
| AKS clusters | ~5 min | Two AKS clusters (TX + AZ) in parallel, Network Contributor role on subnets |
| Provisioners | ~1 min | Kubeconfigs, RBAC |
| Istio | ~2 min | CRDs, istiod, east-west gateways, remote secrets, cacerts |
| MCK operator | ~1 min | Helm install, CA ConfigMap, operator CA patch, multi-cluster RBAC |
| Ops Manager CR | ~10 min | AppDB RS forms cross-cluster via Istio, OM bootstraps, `wait_for` blocks until Running |
| Internal LBs | ~3 min | Per-pod LoadBalancer services + 180s wait for Azure IP assignment |
| App Gateways | ~7 min | Two Application Gateways (HTTPS, self-signed CA backend trust) |
| Traffic Manager | ~1 min | DNS profile + endpoints pointing to App GW public IPs |
| test_rs | ~1 min | MongoDBMultiCluster CR + MongoDBUser (SCRAM) applied |

### Automated deploy script

Alternatively, use the deploy script which handles init + backend config + parallel foundations:

```bash
cd desired_state/
bash deploy.sh
```

---

## Validation

After `terraform apply` completes:

```bash
# Get kubeconfigs
az aks get-credentials -g rg-poc-tx -n aks-poc-tx --file /tmp/tx.kubeconfig --overwrite-existing
az aks get-credentials -g rg-poc-az -n aks-poc-az --file /tmp/az.kubeconfig --overwrite-existing
```

### Check deployment phases

```bash
export KUBECONFIG=/tmp/tx.kubeconfig
kubectl -n mongodb get opsmanagers,mongodbmulticluster
```

Expected:
```
NAME                    STATE (OPSMANAGER)   STATE (APPDB)
ops-manager             Running              Running

NAME      PHASE
test-rs   Running
```

### Verify DR topology

```bash
PW=$(kubectl -n mongodb get secret ops-manager-db-om-password \
  -o jsonpath='{.data.password}' | base64 -d)

kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- \
  mongosh --quiet -u mongodb-ops-manager -p "$PW" \
  --authenticationDatabase admin --eval '
    rs.conf().members.forEach(function(m) {
      print(m.host.split(".")[0] + " pri=" + m.priority + " v=" + m.votes)
    })'
```

Expected:
```
ops-manager-db-0-0-svc pri=1 v=1    # TX SECONDARY
ops-manager-db-0-1-svc pri=0 v=0    # TX RO
ops-manager-db-0-2-svc pri=0 v=0    # TX RO
ops-manager-db-1-0-svc pri=5 v=1    # AZ (PRIMARY candidate)
ops-manager-db-1-1-svc pri=5 v=1    # AZ (PRIMARY candidate)
```

PRIMARY should be one of the AZ members (pri=5).

### Verify cross-cluster connectivity via Istio

```bash
kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- \
  mongosh --quiet --host ops-manager-db-1-0-svc.mongodb.svc.cluster.local \
  --port 27017 --eval 'db.hello().ok'
```

Expected: `1`

### Access Ops Manager UI

Via Traffic Manager (HTTPS only):
```bash
terraform output traffic_manager_fqdn
# Open: https://poc-om.trafficmanager.net
```

Credentials: the values you set for `om_admin_username` / `om_admin_password` in `environments/multi-region-dev/terraform.tfvars` before apply.

> Direct OM pod IPs are not exposed. All external access goes through Application Gateway (HTTPS :443) → internal LB → OM pod (:8443).

---

## Tear Down

Destroy in reverse order:

```bash
cd environments/multi-region-dev/
terraform destroy -auto-approve    # ~15 min

cd ../../peering/
terraform destroy -auto-approve    # ~30 sec

# Foundations can be destroyed in parallel:
(cd ../foundation-az/ && terraform destroy -auto-approve) &
(cd ../foundation-tx/ && terraform destroy -auto-approve) &
wait
```

Bootstrap state storage (`rg-poc-tfstate`) is intentionally kept.

> **NetApp volumes are protected by `lifecycle { prevent_destroy = true }`.**
> The first `destroy` pass on the multi-region-dev stack will fail with
> `Instance cannot be destroyed` on `azurerm_netapp_volume.backup_tx[0]` /
> `backup_az[0]`. This is intentional — snapshots live on these volumes.
> To proceed, remove the `lifecycle` blocks from `environments/multi-region-dev/main.tf`,
> re-run `terraform destroy`, then restore the blocks in git.

---

## CIDR Plan

| Component | CIDR | Region |
|-----------|------|--------|
| AZ VNet | `10.40.0.0/16` | westus3 |
| AZ AKS Subnet | `10.40.0.0/22` | westus3 |
| AZ App GW Subnet | `10.40.5.0/24` | westus3 |
| AZ NetApp Subnet | `10.40.6.0/24` | westus3 |
| AZ Pod CIDR | `10.244.0.0/16` | westus3 |
| AZ Service CIDR | `10.0.0.0/16` | westus3 |
| TX VNet | `10.50.0.0/16` | southcentralus |
| TX AKS Subnet | `10.50.0.0/22` | southcentralus |
| TX App GW Subnet | `10.50.5.0/24` | southcentralus |
| TX NetApp Subnet | `10.50.6.0/24` | southcentralus |
| TX Pod CIDR | `10.245.0.0/16` | southcentralus |
| TX Service CIDR | `10.1.0.0/16` | southcentralus |

No overlaps. Pod CIDRs are routable cross-cluster via UDR + VNet peering with `allow_forwarded_traffic`.

---

## DR Topology

Both AppDB and test_rs use the same DR layout:

```
AZ (westus3)     — 2 voting members, priority 5  → PRIMARY lives here
TX (southcentral) — 1 voting member (priority 1) + 2 read-only (priority 0, votes 0)
```

Total voting members: 3 (AZ x2 + TX x1). Quorum = 2.

### Verify topology

```bash
export KUBECONFIG=/tmp/tx.kubeconfig

# AppDB
PW=$(kubectl -n mongodb get secret ops-manager-db-om-password \
  -o jsonpath='{.data.password}' | base64 -d)
kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- \
  mongosh --quiet -u mongodb-ops-manager -p "$PW" \
  --authenticationDatabase admin --eval '
    rs.conf().members.forEach(function(m) {
      print(m.host.split(".")[0] + " pri=" + m.priority + " v=" + m.votes)
    })'
```

Expected:
```
ops-manager-db-0-0-svc pri=1 v=1    # TX SECONDARY
ops-manager-db-0-1-svc pri=0 v=0    # TX RO
ops-manager-db-0-2-svc pri=0 v=0    # TX RO
ops-manager-db-1-0-svc pri=5 v=1    # AZ (PRIMARY candidate)
ops-manager-db-1-1-svc pri=5 v=1    # AZ (PRIMARY candidate)
```

---

## DR Failover

### Lose TX (operator cluster)

AZ has 2 voting members (majority of 3). PRIMARY stays in AZ. AppDB and test_rs continue serving. OM pods in AZ continue running.

**No action required** for data continuity. To restore full redundancy, rebuild TX infrastructure and re-apply Terraform.

### Lose AZ (data cluster)

TX has 1 voting member (no quorum). To recover:

**Step 1 — Promote TX RO members to voting (force reconfig):**

```bash
export KUBECONFIG=/tmp/tx.kubeconfig

# AppDB
AGENT_PW=$(kubectl -n mongodb get secret ops-manager-db-agent-password \
  -o jsonpath='{.data.password}' | base64 -d)

kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- \
  mongosh -u mms-automation-agent -p "$AGENT_PW" \
  --authenticationDatabase admin --eval '
    var cfg = rs.conf();
    cfg.members.forEach(function(m) {
      if (m.host.indexOf("db-0-") >= 0) {
        m.priority = 5; m.votes = 1;
      }
    });
    rs.reconfig(cfg, {force: true});'
```

This promotes all TX members to voting (priority 5, votes 1). MongoDB elects a new PRIMARY from TX. `force: true` bypasses the "max 1 voting change" safety rule — required because AZ members are unreachable and quorum is lost.

**Step 2 — Update Terraform to match:**

In `modules/mongodb/ops-manager/main.tf`, swap the AppDB priorities:
```hcl
# TX (now primary)
{ priority = "5", votes = 1 },
{ priority = "5", votes = 1 },
{ priority = "5", votes = 1 },

# AZ (down, will rejoin as secondary)
{ priority = "1", votes = 1 },
{ priority = "1", votes = 1 },
```

Apply: `terraform apply -target=module.ops_manager`

**Step 3 — When AZ recovers:**

AZ members rejoin as secondaries. To restore the original DR layout (PRIMARY in AZ), reverse the priorities in Terraform and apply. MongoDB's priority takeover will move PRIMARY back to AZ automatically.

### Changing votes on an existing RS

MongoDB limits replica set reconfiguration to **1 voting member change at a time** (without `force: true`). When changing priorities/votes via Terraform on an already-running RS, stage the changes:

**Stage 1** — Demote only 1 member:
```hcl
# TX: demote index 1 only
memberConfig = [
  { priority = "1", votes = 1 },   # keep voting
  { priority = "0", votes = 0 },   # demote
  { priority = "1", votes = 1 },   # keep voting (temporarily)
]
```
Apply and wait for `Running` status.

**Stage 2** — Demote the remaining member:
```hcl
# TX: final config
memberConfig = [
  { priority = "1", votes = 1 },   # SECONDARY
  { priority = "0", votes = 0 },   # RO
  { priority = "0", votes = 0 },   # RO
]
```
Apply and wait for `Running` status.

On a **fresh deploy from scratch**, this staging is not needed — the RS is initialized with the target config directly.

---

## TLS

TLS is enabled by default (`enable_tls = true` in `environments/multi-region-dev/main.tf`). Terraform generates all certificates automatically at apply time using the `tls` provider — no manual cert generation needed.

### What gets encrypted

- Ops Manager application (HTTPS on port 8443)
- AppDB replica set members (mongod-to-mongod TLS)
- test_rs replica set members (mongod-to-mongod TLS)
- Application Gateway frontend (HTTPS on port 443, PFX cert)
- Application Gateway to OM backend (HTTPS with trusted root CA)

### Certificate architecture

A single self-signed CA (RSA 4096, 10-year validity) is generated in the MCK operator module. Four leaf certificates are signed by this CA:

| Certificate | Secret name | SANs |
|-------------|-------------|------|
| OM application | `mongodb-ops-manager-cert` | `*.mongodb.svc.cluster.local` |
| AppDB | `mongodb-ops-manager-db-cert` | `*.mongodb.svc.cluster.local` |
| test_rs | `mongodb-test-rs-cert` | `*.mongodb.svc.cluster.local` |
| App GW frontend | (PFX, inline) | `*.trafficmanager.net`, `*.cloudapp.azure.com` |

CA ConfigMaps: `ops-manager-ca`, `ops-manager-appdb-ca`, `test-rs-ca` (all contain the same CA PEM).

The CA is also injected into the MCK operator deployment via `SSL_CERT_FILE` so the operator trusts OM's self-signed certificate.

Application Gateways use `trusted_root_certificate` with the CA PEM to validate backend OM pods.

### Agent binary download

With self-signed TLS, OM agents can't verify the OM server cert when downloading MongoDB binaries. The configuration sets `automation.versions.source = "hybrid"` so agents download binaries from `packages.mongodb.org` (trusted CA) instead of from OM.

### Certificate rotation

```bash
# Taint the CA to regenerate all certs on next apply
cd environments/multi-region-dev/
terraform taint 'module.mongodb_multicluster_operator.tls_self_signed_cert.ca[0]'
terraform apply
```

MCK performs a rolling restart when cert secrets are updated.

### Disabling TLS

Set `enable_tls = false` in `environments/multi-region-dev/main.tf` and re-apply. OM reverts to HTTP on port 8080.

---

## Backup

Point-in-time (PIT) backup is enabled by default (`enable_backup = true`). Terraform configures everything automatically via the MongoDBOpsManager CRD — no manual OM UI steps needed.

> **Region-pair limitation.** Azure NetApp Files cross-region replication is
> not supported between `southcentralus` and `westus3` — they are not a paired
> region set. This stack ships with an rsync daemon + CronJob over the Istio
> mesh as the workaround. If you change the region pair to a supported one
> (e.g. `southcentralus` ↔ `northcentralus`), replace rsync with native NetApp
> replication (see "Cross-region design" below).

### Architecture

```
TX (southcentralus)                       AZ (westus3)
┌──────────────────────┐                  ┌──────────────────────┐
│ Azure NetApp Files   │   rsync (10min)  │ Azure NetApp Files   │
│ NFS Volume (primary) │ ──────────────>  │ NFS Volume (replica) │
│ /mongodb-backup      │   via Istio mesh │ /mongodb-backup      │
│                      │                  │                      │
│ OM Pod (NFS mount)   │                  │ OM Pod (NFS mount)   │
│ Backup Daemon        │                  │                      │
│ rsync Daemon (873)   │                  │ rsync CronJob        │
└──────────────────────┘                  └──────────────────────┘
         ↑
    Oplog Store → AppDB (5-member multi-cluster RS)
```

### Components

- **Oplog store**: Configured via the OM Admin API to point at the existing AppDB. The `MongoDBOpsManager` CRD's `spec.backup.opLogStores[].mongodbResourceRef` only resolves a single-cluster `MongoDB` CRD, not `MongoDBMultiCluster`, so we can't reference AppDB declaratively — see [MCK CR status caveat](#mck-cr-status-caveat) below.
- **Snapshot store**: Azure NetApp Files NFS volume in TX, mounted on OM pod + backup daemon
- **AZ replica**: Separate NetApp NFS volume in AZ, kept in sync via rsync every 10 min
- **rsync daemon**: Deployment in TX exposing NFS data on port 873 (reachable from AZ via Istio)
- **rsync CronJob**: Runs in AZ every 10 min, pulls from TX rsync daemon, writes to AZ NFS
- **Snapshot schedule**: Defaults to daily snapshots, 7-day retention, 24-hour PIT window. Tunable via `backup_snapshot_interval_hours`, `backup_snapshot_retention_days`, `backup_pit_window_hours` in `terraform.tfvars`. Set via the OM Admin API, not the CRD.
- **Filesystem store + oplog store + test-rs backup enable + snapshot schedule**: all applied in a single `data.external` Terraform call (`environments/multi-region-dev/main.tf:enable_test_rs_backup`) that shells out to `modules/mongodb/ops-manager/scripts/configure_fs_store.sh`. Runs on every `terraform apply` (data sources with no state are re-read each time), so toggling variables re-pushes the config.
- **Backup daemon**: 1 pod in TX (operator cluster)

### Backup enablement sequencing

MCK registers a `MongoDBMultiCluster` CR's project with OM asynchronously — typically 30-90s after the CR is submitted, and the project's `backupConfig` entry appears only once the MCK agents have contacted OM. If the backup-enable script runs before both exist, it silently skips (leaves the project `INACTIVE` in OM).

To prevent that race, `kubectl_manifest.rs` in [modules/mongodb/multicluster-rs/main.tf](modules/mongodb/multicluster-rs/main.tf) uses a `wait_for { field { key = "status.phase" value = "Running" } }` block. By the time MCK marks the CR `Running`, the project and backupConfig are guaranteed to exist. The env-level `data.external.enable_test_rs_backup` has `depends_on = [module.test_rs]`, so it only runs after that gate passes. The script itself now fails loud (exit 1) if it somehow reaches OM before the project is registered — so a regression in the dependency chain fails the apply instead of silently leaving backup disabled.

### MCK CR status caveat

After a successful deploy, `kubectl -n mongodb get opsmanager ops-manager` will show:

```
STATE (BACKUP)   ...
Pending          "Oplog Store configuration is required for backup"
```

**This is cosmetic, not functional.** The MCK reconciler looks at `spec.backup.opLogStores[]` in the `MongoDBOpsManager` CR and complains when it's absent — but we deliberately don't set it, because `mongodbResourceRef` in that field can only point at a `MongoDB` CRD, and our AppDB is a `MongoDBMultiCluster`. The oplog store is instead created via the OM Admin API (see Components above) and is fully functional.

To confirm backup actually works, query OM directly:

```bash
export KUBECONFIG=/tmp/tx.kubeconfig
PUB=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.publicKey}' | base64 -d)
PRIV=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.privateKey}' | base64 -d)
OM=https://poc-om.trafficmanager.net

# Should return statusName: STARTED
PROJ=$(curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups" \
  | python -c "import sys,json;[print(g['id']) for g in json.load(sys.stdin)['results'] if g['name']=='test-rs']")
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups/$PROJ/backupConfigs" \
  | python -c "import sys,json;print('statusName:', json.load(sys.stdin)['results'][0]['statusName'])"
```

If that reports `statusName: STARTED`, backup is enabled regardless of what the `MongoDBOpsManager` CR status says.

### Cross-region design

Azure NetApp Files cross-region replication is not supported between southcentralus and westus3 (not a paired region). Instead, each region has its own NetApp NFS volume with rsync-based replication:

- **TX volume**: Primary, backup daemon writes snapshots here
- **AZ volume**: Replica, rsync pulls data from TX every 10 min via Istio service mesh
- Both OM pods mount their local NetApp volume at `/mongodb-backup` (per-cluster CRD `statefulSet` override)

For production with supported region pairs (e.g. southcentralus ↔ northcentralus):
- Replace rsync with native NetApp cross-region replication (10-min async, managed by Azure)
- Remove rsync daemon + CronJob

### Disabling backup

Set `enable_backup = false` in `environments/multi-region-dev/main.tf` and re-apply. NetApp Files resources, rsync infrastructure, and OM backup section are all removed.

---

## Customization

### Variables to change per environment

| Variable | File | Purpose |
|----------|------|---------|
| `subscription_id` | All `terraform.tfvars` | Target Azure subscription |
| `prefix` | All `terraform.tfvars` | Resource naming prefix |
| `location` / `region_short` | Foundation tfvars | Azure regions |
| `om_admin_username` | `environments/multi-region-dev/terraform.tfvars` | **Required** — OM admin email. No default. |
| `om_admin_password` | `environments/multi-region-dev/terraform.tfvars` | **Required** — OM admin password (min 12 chars, upper/lower/digit/special, validated). No default. |
| `node_size` | `environments/multi-region-dev/terraform.tfvars` | AKS VM SKU |
| `backup_netapp_volume_gb` | `environments/multi-region-dev/terraform.tfvars` | NFS backup volume size (GiB, default 100) |
| `backup_snapshot_interval_hours` | `environments/multi-region-dev/terraform.tfvars` | Hours between snapshots (default 24) |
| `backup_snapshot_retention_days` | `environments/multi-region-dev/terraform.tfvars` | Snapshot retention (default 7) |
| `backup_pit_window_hours` | `environments/multi-region-dev/terraform.tfvars` | Point-in-time restore window (default 24) |
| `om_memory` | `modules/mongodb/ops-manager/variables.tf` | OM pod memory (default 3Gi) |
| `om_version` | `modules/mongodb/ops-manager/variables.tf` | Ops Manager version |
| `appdb_version` | `modules/mongodb/ops-manager/variables.tf` | AppDB MongoDB version |
| `mongodb_version` | `modules/mongodb/multicluster-rs/variables.tf` | test_rs MongoDB version |

### Windows PATH workaround

On Windows with winget-installed tools, `terraform` and `helm` may not be on PATH in bash sessions.

**For deploy.sh**: Set environment variables before running:
```bash
export TERRAFORM_DIR="/c/Users/<you>/AppData/Local/Microsoft/WinGet/Packages/Hashicorp.Terraform_Microsoft.Winget.Source_8wekyb3d8bbwe"
export HELM_DIR="/c/Users/<you>/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"
bash deploy.sh
```

**For Terraform provisioners**: Set `helm_extra_path_dir` in `environments/multi-region-dev/terraform.tfvars`:
```hcl
helm_extra_path_dir = "/c/Users/<you>/AppData/Local/.../Helm.Helm_.../windows-amd64"
```

If `terraform` and `helm` are already on PATH (e.g., Linux, macOS, or added to system PATH), no configuration is needed.
