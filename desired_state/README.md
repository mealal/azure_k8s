# Multi-Region AKS + MongoDB Deployment Guide

Deploy a multi-region AKS platform with MongoDB Ops Manager, cross-cluster Istio service mesh, and Azure Front Door from scratch.

## Prerequisites

| Tool | Min Version | Verify |
|------|-------------|--------|
| Terraform | 1.5.4 | `terraform version` |
| Azure CLI | 2.85 | `az version` |
| Helm | 3.13 | `helm version` |
| kubectl | 1.30 | `kubectl version --client` |

```bash
az login
az account set --subscription "<YOUR_SUBSCRIPTION_ID>"
```

## Architecture

```
                    Azure Front Door
                   /                \
          AKS Texas (TX)       AKS Arizona (AZ)
         southcentralus           westus3
        +-----------------+  +-----------------+
        | MCK Operator    |  |                 |
        | OM Pod (1)      |  | OM Pod (1)      |
        | AppDB x3        |  | AppDB x2        |
        |   1 SEC, 2 RO   |  |   PRIMARY + SEC |
        | test-rs x3      |  | test-rs x2      |
        |   1 SEC, 2 RO   |  |   PRIMARY + SEC |
        | Istio (istiod)  |  | Istio (istiod)  |
        | EW Gateway      |  | EW Gateway      |
        +-----------------+  +-----------------+
               VNet Peering (allow_forwarded_traffic)
```

PRIMARY lives in AZ. If AZ goes down, TX operator promotes RO members.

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

Creates Resource Groups, VNets, Subnets, Key Vaults, and Log Analytics in each region.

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

Deploys everything: AKS clusters, cross-cluster pod routes, Istio multi-primary, MongoDB operator, Ops Manager with AppDB, Front Door, and the test ReplicaSet.

```bash
cd environments/multi-region-dev/

terraform init \
  -backend-config="resource_group_name=rg-poc-tfstate" \
  -backend-config="storage_account_name=stpoctfstXXXXXX" \
  -backend-config="container_name=tfstate"

terraform apply -auto-approve
```

**Expected duration: 30-45 minutes.** The longest part is `wait_for status.opsManager.phase = Running` (OM bootstrap takes 15-25 min after AppDB RS forms).

### What happens during apply

| Phase | Duration | What |
|-------|----------|------|
| AKS clusters | ~8 min | Two AKS clusters (TX + AZ) in parallel |
| Pod routing | ~1 min | UDR routes for cross-cluster pod CIDRs |
| Provisioners | ~2 min | Kubeconfigs, RBAC |
| Istio | ~3 min | CRDs, istiod, east-west gateways, remote secrets, cacerts |
| MCK operator | ~2 min | Helm install, multi-cluster RBAC, namespace setup |
| Ops Manager CR | ~20 min | AppDB RS forms cross-cluster via Istio, OM bootstraps, `wait_for` blocks until Running |
| Front Door | ~2 min | CDN profile, origins, endpoint |
| test_rs | ~1 min | MongoDBMultiCluster CR applied |

---

## Validation

After `terraform apply` completes:

```bash
# Get kubeconfigs
az aks get-credentials -g rg-poc-tx -n aks-poc-tx --file /tmp/tx.kubeconfig --overwrite-existing
az aks get-credentials -g rg-poc-dev -n aks-poc-az --file /tmp/az.kubeconfig --overwrite-existing
```

### Check deployment phases

```bash
export KUBECONFIG=/tmp/tx.kubeconfig
kubectl -n mongodb get om,mdbmc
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

Via cluster LoadBalancer IPs (direct):
```bash
# Get LB IPs from kubectl
export KUBECONFIG=/tmp/tx.kubeconfig
kubectl -n mongodb get svc ops-manager-svc-ext -o jsonpath='{.status.loadBalancer.ingress[0].ip}'
# Open: http://<IP>:8080
```

Via Azure Front Door (port 80, Front Door proxies to backend :8080):
```bash
terraform output frontdoor_hostname
# Open: http://<hostname>
```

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
| AZ Pod CIDR | `10.244.0.0/16` | westus3 |
| AZ Service CIDR | `10.0.0.0/16` | westus3 |
| TX VNet | `10.50.0.0/16` | southcentralus |
| TX AKS Subnet | `10.50.0.0/22` | southcentralus |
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

Total voting members: 3 (AZ×2 + TX×1). Quorum = 2.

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

## Customization

### Variables to change per environment

| Variable | File | Purpose |
|----------|------|---------|
| `subscription_id` | All `terraform.tfvars` | Target Azure subscription |
| `prefix` | All `terraform.tfvars` | Resource naming prefix |
| `location` / `region_short` | Foundation tfvars | Azure regions |
| `node_size` | `environments/multi-region-dev/terraform.tfvars` | AKS VM SKU |
| `om_memory` | `modules/mongodb/ops-manager/variables.tf` | OM pod memory (default 8Gi) |
| `om_version` | `modules/mongodb/ops-manager/variables.tf` | Ops Manager version |
| `appdb_version` | `modules/mongodb/ops-manager/variables.tf` | AppDB MongoDB version |
| `mongodb_version` | `modules/mongodb/multicluster-rs/variables.tf` | test_rs MongoDB version |

### Windows PATH workaround

If Helm is installed via winget, update `helm_extra_path_dir` in `environments/multi-region-dev/terraform.tfvars` to point to your Helm binary directory.
