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

All tools must be on PATH. If `terraform` or `helm` are installed somewhere non-standard, either symlink them onto PATH or pass their directories via `TERRAFORM_DIR` / `HELM_DIR` to `deploy.sh`, and set `helm_extra_path_dir` in `environments/multi-region-dev/terraform.tfvars` so Terraform's local-exec provisioners can find `helm`.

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

PRIMARY lives in AZ (2 of 3 voters). Loss of AZ breaks quorum and requires a manual `rs.reconfig({force:true})` per [`failover-runbook.md`](failover-runbook.md) — the operator does **not** auto-promote TX members.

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

openssl req -new -x509 -days 3650 -key root-key.pem \
  -out root-cert.pem -subj "/O=cluster.local"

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

Save `resource_group_name`, `storage_account_name`, and `container_name`. These feed into two places:

- The `terraform init -backend-config=...` flags on every downstream stack (backend storage for state).
- `tfstate_storage_account_name` / `tfstate_resource_group_name` in `terraform.tfvars` of `peering/` and `environments/multi-region-dev/` (used by their `data.terraform_remote_state` blocks to read foundation outputs).

`deploy.sh` reads all three from `bootstrap/` output automatically, so manual edits are only needed if you apply stacks by hand.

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

**Expected duration: 35-50 minutes** on a green-field apply. The longest parts are `wait_for status.opsManager.phase = Running` (OM bootstrap, ~8-12 min), two Application Gateway creates (~7-8 min each in parallel), and the 5-min internal-LB wait.

### What happens during apply

| Phase | Duration | What |
|-------|----------|------|
| AKS clusters | ~5 min | Two AKS clusters (TX + AZ) in parallel, Network Contributor role on subnets |
| Provisioners | ~1 min | Kubeconfigs, RBAC |
| Istio | ~2 min | CRDs, istiod, east-west gateways, remote secrets, cacerts |
| MCK operator | ~1 min | Helm install, CA ConfigMap, operator CA patch, multi-cluster RBAC |
| Ops Manager CR | ~10 min | AppDB RS forms cross-cluster via Istio, OM bootstraps, `wait_for` blocks until Running |
| Internal LBs | ~5 min | Per-pod LoadBalancer services + 300s `time_sleep` before reading the IP (covers Azure's p99 IP-assignment delay after the service-controller's RBAC cache settles) |
| App Gateways | ~7-8 min each (parallel) | Two Application Gateways (HTTPS, self-signed CA backend trust) |
| Traffic Manager | ~1 min | DNS profile + endpoints pointing to App GW public IPs |
| test_rs | ~5 min | MongoDBMultiCluster CR + MongoDBUser (SCRAM) applied; `wait_for status.phase=Running` includes MCK reconcile + agent registration |
| test_sharded | ~10-15 min | MongoDB CRD with `type=ShardedCluster, topology=MultiCluster`; config server RS, then shards, then mongos all reach Running. Per-component TLS certs (config / mongos / per-shard) auto-generated by the ops-manager module's `sharded_clusters` input. |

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

> TLS is on by default, so `mongosh` needs `--tls --tlsCAFile` — the AppDB CA PEM is mounted inside every pod at `/mongodb-automation/certs/ca-pem`.

```bash
PW=$(kubectl -n mongodb get secret ops-manager-db-om-password \
  -o jsonpath='{.data.password}' | base64 -d)

kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- \
  mongosh --quiet \
    --host ops-manager-db-0-0-svc.mongodb.svc.cluster.local --port 27017 \
    -u mongodb-ops-manager -p "$PW" --authenticationDatabase admin \
    --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
    --eval '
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
  mongosh --quiet \
    --host ops-manager-db-1-0-svc.mongodb.svc.cluster.local --port 27017 \
    --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
    --eval 'db.hello().ok'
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

The bootstrap resource group (default `rg-${prefix}-tfstate`) is intentionally kept; destroy it explicitly with `cd bootstrap && terraform destroy` when you're done.

> **Two-step guard on NetApp volume destroy.**
>
> 1. **Terraform lifecycle guard.** Both `azurerm_netapp_volume.backup_tx[0]` and `backup_az[0]` have `lifecycle { prevent_destroy = true }`. The first `terraform destroy` fails with `Instance cannot be destroyed`. Remove the two `lifecycle` blocks in `environments/multi-region-dev/main.tf`, then re-run destroy (and restore the blocks in git afterwards).
>
> 2. **Azure feature flag.** Even after step 1, Azure itself rejects NetApp volume deletion with `deleting NetApp Volume is not allowed due to prevent_volume_destruction feature flag`. Force-delete via the CLI before re-running terraform destroy:
>    ```bash
>    az netappfiles volume delete -g rg-poc-tx --account-name anf-poc-tx \
>      --pool-name pool-backup-tx --name vol-backup-tx --yes --force-delete true
>    az netappfiles volume delete -g rg-poc-az --account-name anf-poc-az \
>      --pool-name pool-backup-az --name vol-backup-az --yes --force-delete true
>    ```
>    If `terraform destroy` still hangs on namespace finalizer deletion (we've seen this happen once the operator is gone), fall back to `az group delete -g rg-poc-az --yes` + `rg-poc-tx` — Terraform state becomes stale but the cloud-side cleanup is what you want.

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

## Sharded Cluster (test-sharded)

A second MongoDB workload, defined by `module.test_sharded` in [environments/multi-region-dev/main.tf](environments/multi-region-dev/main.tf), demonstrates the same TX/AZ DR topology applied to a **multi-cluster sharded cluster** (MCK CRD `MongoDB` with `type=ShardedCluster, topology=MultiCluster`). The module is at [modules/mongodb/multicluster-sharded/](modules/mongodb/multicluster-sharded/) and mirrors `multicluster-rs` — the only differences are the CR shape (separate `shard`, `configSrv`, `mongos` sections) and the cert layout (one cert per shard / config / mongos rather than one cert per RS).

The ops-manager module accepts a `sharded_clusters = [{ name, shard_count }]` input that auto-generates the per-component TLS secrets MCK requires:
- `<prefix>-<name>-config-cert` — config-server replica set
- `<prefix>-<name>-mongos-cert` — mongos pool
- `<prefix>-<name>-<i>-cert` — one per shard (`i = 0..shard_count-1`)

The default sizing is intentionally small (1 shard, TX=2/AZ=1 mongods per shard, config=2/1, mongos=1/1) to stay inside the POC node budget. Production sizing should bump shard count and restore the canonical TX=3 (1 SEC + 2 RO) / AZ=2 split — at which point you also need a larger AKS node pool.

### Node-pool requirement

> **Sharded clusters require ≥2 nodes per AKS pool.** A single 16 GiB `Standard_D4s_v4` node fits OM + AppDB + test-rs + MCK + Istio + the backup daemon, but adding even a minimal sharded cluster (config server + 1 shard + mongos = 4-5 more pods on the operator side) overruns the memory budget and pods land Pending with `Insufficient memory`.
>
> The env-level `node_count` is set to 1 by default to keep the basic POC cheap. Bump it to 2 (or move to a multi-node-pool layout with autoscaling) before enabling `module.test_sharded`. During this validation we scaled the node pool out-of-band with `az aks nodepool scale --node-count 2`, but a Terraform-driven `node_count = 2` is the right path for production.

### Validate

```bash
TUP=$(kubectl -n mongodb get secret test-sharded-test-user-password -o jsonpath='{.data.password}' | base64 -d)

# Connect through any mongos and write through to a shard
kubectl -n mongodb exec test-sharded-mongos-1-0 -c mongodb-enterprise-database -- \
  /var/lib/mongodb-mms-automation/mongosh-linux-x86_64-*/bin/mongosh --quiet \
  "mongodb://testuser:$TUP@test-sharded-mongos-1-0-svc.mongodb.svc.cluster.local:27017/admin?tls=true&tlsCAFile=/mongodb-automation/certs/ca-pem&authSource=admin&authMechanism=SCRAM-SHA-256" \
  --eval '
    print("server type:", db.serverStatus().process);
    var sh = db.getSiblingDB("admin").runCommand({listShards:1});
    print("shards:", sh.shards.length);
    sh.shards.forEach(s => print("  " + s._id + " hosts=" + s.host));
    var d = db.getSiblingDB("drprobe");
    print("inserted:", d.shardtest.insertOne({ts: new Date()}).insertedId.toString());'
```

Expected: `server type: mongos`, `shards: 1`, shard hosts spanning TX (`...-1-0`, `...-1-1`) and AZ (`...-0-0`).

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
  mongosh --quiet \
    --host ops-manager-db-0-0-svc.mongodb.svc.cluster.local --port 27017 \
    -u mongodb-ops-manager -p "$PW" --authenticationDatabase admin \
    --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
    --eval '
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

Full step-by-step procedures for restoring both the replica sets and the full dual-region topology after losing a cluster are in **[`failover-runbook.md`](failover-runbook.md)**. Two scenarios covered, each broken into three checkpointed stages:

- **Scenario A — lose AZ (data cluster, operator survives):** quorum is lost (AZ held 2 of 3 votes), AppDB + test-rs go read-only. Force-reconfig survivors → remove AZ from CRs → rebuild AZ cluster and rejoin.
- **Scenario B — lose TX (operator cluster):** quorum survives (AZ has 2 of 3 votes) so writes keep flowing. Verify backup daemon in AZ → redeploy operator to AZ with rotated SA tokens + OM admin key → rebuild TX and rejoin.

Both procedures target **no data loss** (RS data, OM application data) and minimize RPO for backup snapshots (bounded by the rsync interval, default 10 min).

Quick reference — the core force-reconfig pattern used in both scenarios:

```bash
# From any surviving AppDB pod, using the automation agent credentials
AGENT_PW=$(kubectl -n mongodb get secret ops-manager-db-agent-password -o jsonpath='{.data.password}' | base64 -d)
kubectl -n mongodb exec ops-manager-db-<SURV>-0 -c mongod -- mongosh --quiet \
  -u mms-automation-agent -p "$AGENT_PW" --authenticationDatabase admin --eval '
    var cfg = rs.conf();
    cfg.members = cfg.members.filter(m => m.host.indexOf("db-<LOST>-") === -1);
    cfg.members.forEach(function(m) { m.priority = 5; m.votes = 1; });
    cfg.version = cfg.version + 1;
    rs.reconfig(cfg, {force: true});'
# <SURV> = surviving cluster index (0 = TX, 1 = AZ); <LOST> = the lost one.
# force: true is required ONLY when quorum is lost. Do not use it otherwise.
```

See the runbook for the full sequence with verification checkpoints, Istio mesh pruning, MCK kubeconfig secret surgery, operator relocation and SA-token rotation, and the backup/rsync continuity checks.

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
# Force-replace the CA — all downstream leaf certs regenerate on the same apply.
# (`terraform taint` is deprecated; use -replace instead.)
cd environments/multi-region-dev/
terraform apply -replace='module.mongodb_multicluster_operator.tls_self_signed_cert.ca[0]'
```

MCK performs a rolling restart when cert secrets are updated.

### Disabling TLS

Set `enable_tls = false` in `environments/multi-region-dev/main.tf` and re-apply. OM reverts to HTTP on port 8080.

---

## Backup

Point-in-time (PIT) backup is enabled by default (`enable_backup = true`). Terraform configures everything automatically via the MongoDBOpsManager CRD — no manual OM UI steps needed.

> **Region-pair limitation.** Azure NetApp Files cross-region replication is not supported between `southcentralus` and `westus3`. This stack uses an rsync daemon + CronJob over the Istio mesh as the workaround — see [Cross-region design](#cross-region-design).

### Architecture

```
TX (southcentralus)                       AZ (westus3)
┌──────────────────────┐                  ┌──────────────────────┐
│ Azure NetApp Files   │   rsync (10min)  │ Azure NetApp Files   │
│ NFS Volume (primary) │ ──────────────>  │ NFS Volume (replica) │
│ /mongodb-backup      │   via Istio mesh │ /mongodb-backup      │
│                      │                  │                      │
│ OM Pod (NFS mount)   │                  │ OM Pod (NFS mount)   │
│ Backup Daemon (TX)   │                  │ Backup Daemon (AZ)   │
│ rsync Daemon (873)   │                  │ rsync CronJob        │
└──────────────────────┘                  └──────────────────────┘
         ↑
    Oplog Store → AppDB (5-member multi-cluster RS)
```

### Components

- **Oplog store**: Configured via the OM Admin API to point at the existing AppDB. The `MongoDBOpsManager` CRD's `spec.backup.opLogStores[].mongodbResourceRef` only resolves a single-cluster `MongoDB` CRD, not `MongoDBMultiCluster`, so we can't reference AppDB declaratively — see [MCK CR status caveat](#mck-cr-status-caveat) below.
- **Snapshot store**: one Azure NetApp Files NFS volume per region, mounted on that region's OM pod(s) and backup daemon pod(s). Both daemons advertise the same filesystem store (`fs-nfs-backup`, `/mongodb-backup`).
- **Daemon assignment (deterministic)**: the TX daemon is labelled `PRIMARY`, the AZ daemon is labelled `STANDBY`, and the test-rs project is tagged `PRIMARY`. OM only assigns backup jobs to a daemon whose label matches the project's tag, so all snapshots land on the TX NetApp volume. The labels are set by `scripts/configure_fs_store.sh` after OM startup. Without this pinning OM tiebreaks on daemon-registration order — a race condition between the two clusters' StatefulSet rollouts — and the rsync CronJob (TX→AZ, with `--delete`) actively wipes the AZ snapshot whenever AZ wins the race. Fail over to AZ during TX loss by flipping the project's `tags` to `STANDBY` (see [`failover-runbook.md`](failover-runbook.md)).
- **AZ replica**: AZ NetApp NFS volume kept in sync via rsync every 10 min from TX.
- **rsync daemon**: Deployment in TX exposing NFS data on port 873 (reachable from AZ via Istio).
- **rsync CronJob**: Runs in AZ every 10 min, pulls from TX rsync daemon, writes to AZ NFS.
- **Snapshot schedule**: Defaults to daily snapshots, 7-day retention, 24-hour PIT window. Tunable via `backup_snapshot_interval_hours`, `backup_snapshot_retention_days`, `backup_pit_window_hours` in `terraform.tfvars`. Set via the OM Admin API, not the CRD.
- **Filesystem store + oplog store + test-rs backup enable + snapshot schedule**: all applied in a single `data.external` Terraform call (`environments/multi-region-dev/main.tf:enable_test_rs_backup`) that shells out to `modules/mongodb/ops-manager/scripts/configure_fs_store.sh`. Runs on every `terraform apply` (data sources with no state are re-read each time), so toggling variables re-pushes the config.
- **Backup daemon (dual-region)**: One daemon pod per region by default. Configured via `spec.clusterSpecList[].backup.members` (count) and a top-level `spec.backup.statefulSet` that references a PVC named `backup-nfs`. Each cluster has its own `PersistentVolume` pointing at its local NetApp NFS IP, both bound to a PVC with the same name in the `mongodb` namespace — so the same CR spec works in both regions. Tunable via `tx_backup_members` / `az_backup_members` in the module. Running in both regions means backup jobs keep working after an operator-side failover: if TX is lost, the AZ daemon (in the remaining cluster) continues producing and serving snapshots from the rsync'd replica volume. See [`failover-runbook.md`](failover-runbook.md) for the full DR procedures.

  **Why PV+PVC and not direct NFS or per-cluster `backup.statefulSet`:** MCK 1.6.x has a nil-pointer panic in `createBackupDaemonStatefulset.WithStsOverride` when the backup daemon STS is set per-cluster under `spec.clusterSpecList[].backup.statefulSet`. So the daemon STS must live at top level, which means both daemons get the same spec. Using a direct NFS volume with a DNS name doesn't work either because the kubelet (not the pod) resolves the NFS server, and it uses the node's system resolver, not cluster DNS. A region-scoped PV + namespace-scoped PVC with the same name is the clean abstraction: the PVC name is identical across clusters, but each cluster binds it to a PV that encodes the correct local NFS IP. Both NetApp volumes use the same `volume_path` (`/mongodb-backup`) for the same reason.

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

The rsync daemon + CronJob pair substitutes for Azure NetApp Files native cross-region replication (unavailable for the `southcentralus`/`westus3` pair — see the region-pair limit callout above). Direction: TX writes, AZ pulls.

- **TX volume**: primary — backup daemon + OM pod mount it at `/mongodb-backup`, snapshots are written here.
- **AZ volume**: replica — AZ backup daemon + OM pod mount it at `/mongodb-backup` too, kept current by the CronJob (default: every 10 min, see `backup.tf`).
- **OM pod mount**: per-cluster `spec.clusterSpecList[i].statefulSet` override adds an inline NFS volume pointed at the local NetApp IP.
- **Backup daemon mount**: top-level `spec.backup.statefulSet` references a PVC named `backup-nfs`. Each cluster has its own PV wrapping its local NetApp IP, both bound to the shared-name PVC. (See the Components section above for why this split exists.)

For production with a supported region pair (e.g. `southcentralus` ↔ `northcentralus`):
- Replace rsync with native ANF cross-region replication (async, ~10-min RPO, Azure-managed).
- Delete `kubectl_manifest.rsync_daemon`, `rsync_service`, and `rsync_cronjob` resources in [modules/mongodb/ops-manager/backup.tf](modules/mongodb/ops-manager/backup.tf).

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

### Tool location overrides

If `terraform` or `helm` live outside the default `PATH` in the shell that runs `deploy.sh`, point the script at them:

```bash
export TERRAFORM_DIR=/path/to/terraform/bin   # directory containing terraform
export HELM_DIR=/path/to/helm/bin             # directory containing helm
bash deploy.sh
```

Terraform's in-module local-exec provisioners shell out to `helm` as well. If the child shell inherits a PATH that doesn't include `helm`, set `helm_extra_path_dir` in `environments/multi-region-dev/terraform.tfvars`:

```hcl
helm_extra_path_dir = "/path/to/helm/bin"
```

No override is needed when `terraform` and `helm` are already on the system PATH.
