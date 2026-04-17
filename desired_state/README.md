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
Step 1: Bootstrap (one-time)
Step 2: Foundation AZ + Foundation TX (parallel)
Step 3: VNet Peering
Step 4: Multi-Region Dev Environment
```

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

Credentials: `admin@mongodb.local` / `Admin1234!`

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

---

## CIDR Plan

| Component | CIDR | Region |
|-----------|------|--------|
| AZ VNet | `10.40.0.0/16` | westus3 |
| AZ AKS Subnet | `10.40.0.0/22` | westus3 |
| AZ App GW Subnet | `10.40.5.0/24` | westus3 |
| AZ Pod CIDR | `10.244.0.0/16` | westus3 |
| AZ Service CIDR | `10.0.0.0/16` | westus3 |
| TX VNet | `10.50.0.0/16` | southcentralus |
| TX AKS Subnet | `10.50.0.0/22` | southcentralus |
| TX App GW Subnet | `10.50.5.0/24` | southcentralus |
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

## Customization

### Variables to change per environment

| Variable | File | Purpose |
|----------|------|---------|
| `subscription_id` | All `terraform.tfvars` | Target Azure subscription |
| `prefix` | All `terraform.tfvars` | Resource naming prefix |
| `location` / `region_short` | Foundation tfvars | Azure regions |
| `node_size` | `environments/multi-region-dev/terraform.tfvars` | AKS VM SKU |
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
