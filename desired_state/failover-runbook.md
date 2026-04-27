# Failover Runbook — MongoDB Ops Manager on multi-region AKS

Step-by-step procedures for restoring full functionality after losing one of the two AKS clusters. Goal: **no data loss** (ReplicaSet data, Ops Manager application data, and backup snapshots) and **minimum downtime**.

---

## Topology recap

| Cluster | Region | Roles | AppDB members | test-rs members | Backup daemon |
|---|---|---|---|---|---|
| `poc-tx` (operator) | `southcentralus` | MCK operator, rsync daemon primary, NetApp volume (primary snapshot store) | 3 (1 SEC pri=1, 2 RO pri=0 v=0) | 3 (1 SEC pri=1, 2 RO pri=0 v=0) | 1 pod |
| `poc-az` (member) | `westus3` | rsync CronJob pulls TX snapshots, NetApp volume (rsync replica) | 2 (both pri=5 v=1, **PRIMARY lives here**) | 2 (both pri=5 v=1, **PRIMARY lives here**) | 1 pod |

**Voting summary (each RS):** 3 voters total — 1 in TX, 2 in AZ. Losing TX keeps quorum; losing AZ breaks it until reconfig.

---

## Pre-flight — common to both scenarios

Do these before touching anything:

```bash
# 1. Identify which cluster is lost and which survives
kubectl --kubeconfig /tmp/tx.kubeconfig get nodes    # if this fails → TX lost
kubectl --kubeconfig /tmp/az.kubeconfig get nodes    # if this fails → AZ lost

# 2. Get a shell on the SURVIVING cluster's operator/mongo pods
export KUBECONFIG=/tmp/<survivor>.kubeconfig

# 3. Snapshot the current MCK CRs so you can diff after changes
kubectl -n mongodb get mongodbopsmanager ops-manager -o yaml > /tmp/om-pre-dr.yaml
kubectl -n mongodb get mongodbmulticluster test-rs -o yaml > /tmp/testrs-pre-dr.yaml

# 4. Capture AppDB + test-rs rs.conf() for reference.
#    TLS is on by default — mongosh needs --tls and the AppDB CA. The CA is
#    mounted at /mongodb-automation/certs/ca-pem inside every AppDB pod.
PW=$(kubectl -n mongodb get secret ops-manager-db-om-password -o jsonpath='{.data.password}' | base64 -d)
kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-0-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mongodb-ops-manager -p "$PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval 'JSON.stringify(rs.conf(),null,2)' \
  > /tmp/appdb-rsconf-pre-dr.json

# 5. Capture OM backup state from Admin API
PUB=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.publicKey}' | base64 -d)
PRIV=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.privateKey}' | base64 -d)
OM=https://poc-om.trafficmanager.net
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/admin/backup/snapshot/fileSystemConfigs" > /tmp/fs-stores-pre-dr.json
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/admin/backup/oplog/mongoConfigs"       > /tmp/oplog-stores-pre-dr.json
```

Every **Checkpoint** in the procedures below produces one or more verification commands. **Do not proceed to the next stage until the checkpoint's expected output matches.**

---

# Scenario A — Lose AZ cluster (data cluster, operator survives)

**What you lost:** `poc-az` cluster + its 2 AppDB members + 2 test-rs members + 1 backup daemon + AZ NetApp volume (rsync replica) + AZ App Gateway.

**Immediate symptoms:**
- AppDB and test-rs go read-only (lost 2 of 3 voters → no quorum → no PRIMARY).
- Clients get `not writable primary` errors.
- OM UI still reachable via Traffic Manager (failover to TX App Gateway ~30s DNS TTL).
- Backup daemon in TX continues producing snapshots — PIT window shrinks until writes resume.

**Surviving operator:** MCK operator, backup daemon, and rsync primary all still in TX. This is the easier scenario.

## Stage A1 — Restore quorum & confirm backup daemon stays healthy

**Goal:** bring AppDB + test-rs back to writable state by promoting the surviving TX members to voting + primary-capable via a **force reconfig**.

### A1.1 Check current state

```bash
export KUBECONFIG=/tmp/tx.kubeconfig
kubectl -n mongodb get pods -l app=ops-manager-db-svc      # only TX pods visible
kubectl -n mongodb get pods -l app=test-rs-svc             # only TX pods visible

# AppDB: expect "not master and slaveOk=false" from any write, PRIMARY=null
PW=$(kubectl -n mongodb get secret ops-manager-db-om-password -o jsonpath='{.data.password}' | base64 -d)
kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-0-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mongodb-ops-manager -p "$PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval '
    var s = rs.status();
    print("state:", s.members.find(m => m.self).stateStr);
    print("primary:", s.members.filter(m => m.state === 1).map(m => m.name).join(",") || "NONE");
    print("reachable:", s.members.filter(m => m.health === 1).length + "/" + s.members.length);'
```

### A1.2 Force reconfig AppDB — promote TX members to voting + primary-capable

> MongoDB normally limits rs.reconfig to 1 voting-member change at a time. `force: true` bypasses this and is REQUIRED when quorum is lost. **Do not use force when quorum is healthy.**

```bash
# The mongodb-ops-manager app user has root on the AppDB but NOT replSetReconfig —
# use mms-automation-agent which MCK grants clusterManager. Also saves MCK from
# fighting our reconfig because the automation agent's changes are "expected".
AGENT_PW=$(kubectl -n mongodb get secret ops-manager-db-agent-password -o jsonpath='{.data.password}' | base64 -d)

kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-0-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mms-automation-agent -p "$AGENT_PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval '
    var cfg = rs.conf();
    // Remove AZ members entirely (names contain "db-1-")
    cfg.members = cfg.members.filter(m => m.host.indexOf("db-1-") === -1);
    // Promote all TX members to voting + primary-capable
    cfg.members.forEach(function(m) { m.priority = 5; m.votes = 1; });
    // Version bump is required for reconfig acceptance
    cfg.version = cfg.version + 1;
    rs.reconfig(cfg, {force: true});'
```

### A1.3 Same reconfig for `test-rs`

> **Credential caveat for user-deployed MongoDBMultiCluster CRs.** Unlike the AppDB (which MCK provisions with a named automation agent secret `ops-manager-db-agent-password`), MCK does **not** expose a user-facing automation agent password for a user-deployed `MongoDBMultiCluster` resource. The default user created via the `MongoDBUser` CRD (`testuser` in this stack) has `readWriteAnyDatabase + clusterMonitor` but **not** `clusterManager`, so it cannot call `replSetReconfig` — you'll get `not authorized on admin to execute command`.
>
> You have two options before running the reconfig:
>
> 1. **Temporarily elevate the test user** via the OM API or directly in OM UI: add `clusterManager@admin` to the user's roles. After DR, remove the extra role.
> 2. **Create a dedicated DR admin user** up-front in a `MongoDBUser` CR with `clusterManager@admin`. Leave it in a `MongoDBUser` resource with `spec.passwordSecretKeyRef` pointing at a locked-down secret that only the DR operator can read.
>
> Then run the same force-reconfig pattern against the reachable TX pod (test-rs-0-0 through test-rs-0-2).

```bash
# After granting the clusterManager role to <dr-admin-user>:
DR_PW=$(kubectl -n mongodb get secret <dr-admin-user-password-secret> -o jsonpath='{.data.password}' | base64 -d)

kubectl -n mongodb exec test-rs-0-0 -c mongodb-enterprise-database -- \
  /var/lib/mongodb-mms-automation/mongosh-linux-x86_64-*/bin/mongosh --quiet \
  --host test-rs-0-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u <dr-admin-user> -p "$DR_PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem --eval '
    var cfg = rs.conf();
    cfg.members = cfg.members.filter(m => m.host.indexOf("test-rs-1-") === -1);
    cfg.members.forEach(function(m) { m.priority = 5; m.votes = 1; });
    cfg.version = cfg.version + 1;
    rs.reconfig(cfg, {force: true});'
```

### A1.4 Confirm backup daemon continues

```bash
kubectl -n mongodb get pod -l app=mongodb-backup-daemon
#  ops-manager-0-backup-daemon-0   2/2   Running   (TX daemon — alive)
kubectl -n mongodb logs ops-manager-0-backup-daemon-0 | tail -40
#  Look for: "Queueing backup" / "Snapshot taken for cluster …"

# Verify snapshot schedule is still active in OM
PUB=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.publicKey}' | base64 -d)
PRIV=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.privateKey}' | base64 -d)
OM=https://poc-om.trafficmanager.net
PROJ=$(curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups" \
  | python -c "import sys,json;[print(g['id']) for g in json.load(sys.stdin)['results'] if g['name']=='test-rs']")
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups/$PROJ/backupConfigs" \
  | python -c "import sys,json;d=json.load(sys.stdin);print('statusName:', d['results'][0]['statusName'])"
# Expect: statusName: STARTED
```

### ✅ Checkpoint A1

All of the following must be true:

- [ ] `rs.status()` on AppDB shows **one PRIMARY in TX** and all members `health: 1`.
- [ ] `rs.status()` on test-rs shows **one PRIMARY in TX** and all members `health: 1`.
- [ ] Application write test succeeds: `db.runCommand({insert:"dr_probe",documents:[{ts:new Date()}]})` returns `ok:1`.
- [ ] Backup daemon pod `2/2 Running`, `statusName: STARTED` for test-rs.
- [ ] OM UI reachable: `curl -sk https://poc-om.trafficmanager.net/ -o /dev/null -w '%{http_code}'` returns `200` or `303`.

---

## Stage A2 — Remove AZ from all MongoDB CRs & Istio mesh

**Goal:** make MCK's declarative state reflect the new topology so it stops trying to reconcile AZ pods (which will keep failing), and stop the Istio control plane from trying to reach the dead remote cluster.

### A2.1 Remove AZ from MongoDBOpsManager CR

> Setting `az_*_members = 0` is NOT enough on its own — the AZ `clusterSpec` entry still exists in the rendered CR and MCK keeps trying to reconcile it via the member-list ConfigMap and kubeconfig secret (which you'll patch in A2.4). The cleanest sequence is: (1) drop the member counts, (2) `terraform apply` to re-render the CR without AZ clusterSpecs, (3) run A2.4. If you hit an immediate-failure deadlock, patch the live CR directly with `kubectl patch opsmanager ops-manager --type=merge` removing the `poc-az` clusterSpec entries — the runbook's original validation went through this path successfully.

Edit `desired_state/environments/multi-region-dev/main.tf`, inside `module "ops_manager"`:
```hcl
tx_om_members    = 1
az_om_members    = 0        # <-- was 1
tx_appdb_members = 3
az_appdb_members = 0        # <-- was 2
```

2. Force TX AppDB priorities in the module (so MCK doesn't fight your force reconfig). In `modules/mongodb/ops-manager/main.tf` under `applicationDatabase.clusterSpecList[0].memberConfig`, change the TX config to:
```hcl
memberConfig = [
  for i in range(var.tx_appdb_members) :
  { priority = "5", votes = 1 }   # was: i == 0 ? {pri=1,v=1} : {pri=0,v=0}
]
```

3. In the ops-manager module, drop the AZ backup daemon clusterSpec: set `az_backup_members = 0` in the env-level module call, or temporarily comment out the AZ entry in `spec.backup.clusterSpecList`.

4. `terraform apply` — MCK reconciles, AppDB + OM statefulset sizes shrink to 3 + 1 (TX only), backup daemon to 1 (TX only).

### A2.2 Remove AZ from MongoDBMultiCluster `test-rs` CR

Edit `desired_state/environments/multi-region-dev/main.tf` under `module "test_rs"`:
```hcl
tx_members = 3
az_members = 0       # was 2
```

And ensure the TX memberConfig is `pri=5 v=1` for all three (like AppDB).

### A2.3 Prune Istio from the mesh topology

Edit `desired_state/environments/multi-region-dev/main.tf` under `module "istio_multicluster"`:
- Remove the AZ cluster from `cluster_specs` (or guard it with a count).
- Delete the remote secret for AZ in the TX cluster so istiod stops trying to watch it:
```bash
kubectl -n istio-system delete secret istio-remote-secret-poc-az
```

### A2.4 Clean up stale Kubernetes objects

MCK holds the list of member clusters in **two places**, and BOTH must be updated or the operator keeps trying to watch AZ:

1. **`mongodb-kubernetes-operator-member-list` ConfigMap** — this is the authoritative list the operator reads at startup. Keys are cluster names, values are empty. Delete the AZ entry:

   ```bash
   kubectl -n mongodb patch cm mongodb-kubernetes-operator-member-list \
     --type=json -p='[{"op":"remove","path":"/data/poc-az"}]'
   ```

   Once this is done, MCK will log `"Member cluster poc-az ... Assuming the cluster is down. It will be ignored from reconciliation"` and the AppDB reconcile moves from `Failed` to `Pending` while agents re-converge.

2. **`mongodb-enterprise-operator-multi-cluster-kubeconfig` Secret** — a YAML kubeconfig with entries for every member cluster. If it still includes AZ after the ConfigMap patch, you'll see intermittent informer/watch errors (`Failed to watch *v1.Secret ... no such host`) in the operator log but reconciliation still succeeds. Clean it too for hygiene:

   ```bash
   kubectl -n mongodb get secret mongodb-enterprise-operator-multi-cluster-kubeconfig \
     -o jsonpath='{.data.kubeconfig}' | base64 -d > /tmp/mck.kubeconfig
   # Edit /tmp/mck.kubeconfig — delete the AZ cluster/user/context entries, then:
   kubectl -n mongodb create secret generic mongodb-enterprise-operator-multi-cluster-kubeconfig \
     --from-file=kubeconfig=/tmp/mck.kubeconfig --dry-run=client -o yaml \
     | kubectl apply -f -
   ```

3. **Restart the operator** so both changes take effect immediately:

   ```bash
   kubectl -n mongodb rollout restart deployment mongodb-kubernetes-operator
   ```

### ✅ Checkpoint A2

- [ ] `kubectl get mongodbopsmanager ops-manager -o yaml` shows only `poc-tx` in all `clusterSpecList[]` arrays.
- [ ] `kubectl get pods -n mongodb` — no pods with `-1-` in the name (AZ pods are `ops-manager-db-1-*`, `test-rs-1-*`, etc.).
- [ ] Operator logs clean: `kubectl -n mongodb logs deploy/mongodb-kubernetes-operator --since=5m | grep -i error` returns nothing about AZ.
- [ ] `istioctl remote-clusters` shows only TX.
- [ ] Application read/write still works against TX PRIMARY.
- [ ] Backup schedule still STARTED; most recent snapshot timestamp advances on the schedule (Admin API: `/api/public/v1.0/groups/$PROJ/snapshots`).

> **You are now running in a degraded single-region mode.** RTO from failure start to Checkpoint A2 is typically 10-20 minutes. Stay in this state as long as needed; Stage A3 restores HA.

---

## Stage A3 — Build new AZ cluster & restore HA

**Goal:** return to the original dual-region topology with PRIMARY back in AZ.

> **⚠️ Undo all A2.4 cleanups symmetrically.** If you removed AZ from the `mongodb-kubernetes-operator-member-list` ConfigMap AND from the `mongodb-enterprise-operator-multi-cluster-kubeconfig` Secret during A2.4, you must restore BOTH now. Restoring only the ConfigMap makes the operator **fatal-exit** on startup with `failed to create clientset map: failed to create client config: context "poc-az" does not exist`. Restore the kubeconfig secret first (or re-run the MCK Helm chart so it regenerates both), then restore the ConfigMap, then restart the operator.

### A3.1 Re-provision AZ infrastructure

Restore the Terraform to its original state (revert A2's commented-out AZ blocks) and `terraform apply`:

- `foundation-az` re-creates AZ VNet, Key Vault, Log Analytics, NetApp account/pool/**new volume** (Snapshot lifecycle `prevent_destroy = true`, so use `terraform apply -replace=...` only if you lost the state entirely).
- `peering` re-creates the TX↔AZ VNet peering.
- `environments/multi-region-dev` re-creates AKS-AZ, Istio east-west gateway in AZ, AZ App Gateway, Traffic Manager endpoint for AZ.

```bash
export TERRAFORM_DIR=/path/to/terraform
cd desired_state/foundation-az && terraform init -reconfigure $BACKEND && terraform apply -auto-approve
cd ../peering              && terraform apply -auto-approve
cd ../environments/multi-region-dev && terraform apply -auto-approve
```

Verify:
```bash
az aks get-credentials -g rg-poc-az -n aks-poc-az --file /tmp/az.kubeconfig --overwrite-existing
kubectl --kubeconfig /tmp/az.kubeconfig get nodes
istioctl --kubeconfig /tmp/tx.kubeconfig remote-clusters
# Expect: both poc-tx and poc-az listed
```

### A3.2 Re-add AZ to all MongoDB CRs

Revert A2.1 and A2.2 changes — restore the original values:
```hcl
az_om_members    = 1
az_appdb_members = 2
az_backup_members = 1
# test-rs:
az_members       = 2
```

Restore the AppDB memberConfig block to original (TX idx 0 = `{pri=1,v=1}`, rest `{pri=0,v=0}`; AZ all `{pri=5,v=1}`) **— but DO NOT apply this priority change in the same `terraform apply` as the member-addition.** Do it in two stages:

**A3.2a — Add members first, keep TX as PRIMARY:**

In `modules/mongodb/ops-manager/main.tf`, temporarily pin all AZ AppDB and all test-rs AZ members to `{priority = "1", votes = 1}` (voting but lower priority than current TX primaries). This lets them join as secondaries without triggering an election.

```bash
terraform apply
# Wait for status.phase=Running on both OM and test-rs CRs.
PW=$(kubectl -n mongodb get secret ops-manager-db-om-password -o jsonpath='{.data.password}' | base64 -d)
kubectl -n mongodb exec ops-manager-db-0-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-0-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mongodb-ops-manager -p "$PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval 'rs.status().members.forEach(m => print(m.name + " " + m.stateStr))'
# Expect 5 members; AZ members should show SECONDARY.
```

**A3.2b — Restore original priorities (AZ = primary):**

Revert the memberConfig to the original (TX idx 0 = `{pri=1,v=1}`, 1-2 = `{pri=0,v=0}`; AZ = `{pri=5,v=1}`) and `terraform apply`. MongoDB will do an automatic priority takeover and PRIMARY moves to AZ within ~10-30 seconds.

> **MCK doesn't always propagate memberConfig changes when only priorities/votes change.** During validation we saw the CR-level patch sit there for 10+ minutes without the live `rs.conf()` updating. If that happens:
>
> 1. Run a direct `rs.reconfig()` against the surviving PRIMARY using `mms-automation-agent` credentials, in stages of 1 voting-member change at a time (otherwise MongoDB rejects it without `force: true`).
> 2. After each stage, give MCK ~30s to push the change to the automation config so it doesn't fight you on the next stage.
> 3. If MCK still reverts the change, your CR's `memberConfig` is the source of truth; verify the CR really does have the priorities you want and force the operator to re-evaluate by `kubectl rollout restart deployment mongodb-kubernetes-operator`.

### A3.3 Rsync & backup continuity

The new AZ NetApp volume is empty. The rsync CronJob in AZ will auto-sync from the TX rsync daemon within 10 minutes. Force an immediate run to minimize exposure:

```bash
kubectl --kubeconfig /tmp/az.kubeconfig -n mongodb create job --from=cronjob/backup-rsync-pull rsync-initial-sync

# The rsync container finishes quickly. The pod stays in `1/2 NotReady` afterwards
# because the injected istio-proxy sidecar doesn't exit — this is a known Istio +
# Kubernetes Job limitation, not a rsync failure. Read the rsync container's log
# directly to confirm the transfer succeeded:
POD=$(kubectl --kubeconfig /tmp/az.kubeconfig -n mongodb get pod -l job-name=rsync-initial-sync \
        -o jsonpath='{.items[0].metadata.name}')
kubectl --kubeconfig /tmp/az.kubeconfig -n mongodb logs $POD -c rsync | tail
# Expect a final "sent … received … total size is … speedup is …" line.

# Optionally stop the hung istio-proxy sidecar so the job transitions to Complete:
kubectl --kubeconfig /tmp/az.kubeconfig -n mongodb exec $POD -c istio-proxy \
  -- pkill -SIGTERM pilot-agent || true
```

The AZ backup daemon (newly created by MCK) will see the rsync'd snapshots on its mount and continue producing new ones. No OM-side reconfig is needed — it reuses the existing `fs-nfs-backup` filesystem store definition.

### ✅ Checkpoint A3

- [ ] `rs.status()` on AppDB shows 5 members, PRIMARY in AZ (idx 1-0 or 1-1), 2 AZ SECONDARY-or-PRIMARY, 1 TX SECONDARY, 2 TX RO.
- [ ] `rs.status()` on test-rs matches original topology (1 PRI + 1 SEC in AZ, 1 SEC + 2 RO in TX).
- [ ] `kubectl -n mongodb get pods` shows OM pods in both regions, backup daemons in both regions, all 2/2 Running.
- [ ] `curl` against `https://poc-om.trafficmanager.net` returns 200/303 from EITHER region (test by toggling TM endpoint priority).
- [ ] New snapshot appears in AZ NetApp volume within the configured `backup_snapshot_interval_hours`.
- [ ] `rsync-initial-sync` job's rsync container log shows non-zero files transferred (see the `pkill pilot-agent` caveat above — the job itself may show `Running 1/2` due to the istio-proxy sidecar).

---

# Scenario B — Lose TX cluster (operator cluster + rsync primary)

**What you lost:** `poc-tx` cluster + MCK operator + 1 OM pod + 3 AppDB members + 3 test-rs members + 1 backup daemon + rsync daemon + TX NetApp volume (primary snapshot store) + TX App Gateway.

**Immediate symptoms:**
- AppDB: 2 of 3 voters survive (both in AZ) — **quorum holds**. PRIMARY already in AZ, writes keep flowing.
- test-rs: same — quorum holds, PRIMARY in AZ.
- OM UI: reachable via Traffic Manager after ~30s DNS TTL (routes to AZ App Gateway).
- Backup daemon in AZ is alive with rsync'd snapshots; no new rsync pulls (source is dead) but the daemon can serve restores from whatever arrived before TX died.
- No MCK operator → no reconciliation of any MongoDB* resources until we redeploy.

**The hard part:** the operator lived in TX. Without an operator, MCK CRs are "frozen" — pods keep running on cached state but no automatic healing.

> **⚠️ Critical prerequisite — replicate credential secrets to AZ BEFORE a TX loss happens.**
>
> MCK stores the OM admin API key, the AppDB app-user password, the AppDB automation-agent password, the OM admin login (username+password), and the AppDB keyfile **only in the operator cluster namespace** (`mongodb` namespace on TX). They are not automatically copied to AZ. If TX is already down when you need these credentials, recovery is blocked on reading them. The following recovery steps assume you have either:
>
> 1. A copy of `mongodb-ops-manager-admin-key`, `ops-manager-db-om-password`, `ops-manager-db-agent-password`, `ops-manager-admin-secret`, and `ops-manager-db-keyfile` stored in Key Vault / a secret broker that both regions can reach (recommended), OR
> 2. A Terraform-provisioned **replication mirror** that pushes these secrets into the AZ mongodb namespace on every apply (faster to implement, but tied to Terraform state), OR
> 3. The `terraform.tfvars` still accessible to an operator (you can at least log in to OM UI with `om_admin_username` / `om_admin_password` and create a fresh API key, then dump the replica-set keyfile from a surviving AZ AppDB pod's volume at `/mongodb-automation/authentication/keyfile`).
>
> Without at least one of these, Scenario B cannot proceed past B1.2 — you can observe that the cluster is writable (via any authenticated client that happens to hold cached credentials) but you cannot perform any administrative operation. **This stack does not currently ship option 1 or 2; it relies on option 3. Fix this before relying on the runbook in production.**

## Stage B1 — Verify quorum, PRIMARY, and backup daemon all survive

### B1.1 Quick health

```bash
export KUBECONFIG=/tmp/az.kubeconfig
kubectl get nodes
kubectl -n mongodb get pods
#  Expect: ops-manager-1-0, ops-manager-db-1-0, -1-1, test-rs-1-0, -1-1,
#          ops-manager-1-backup-daemon-0, backup-rsync-pull-*, and NO -0- prefixed pods.

# MCK operator pod is in the deployment `mongodb-kubernetes-operator` — it was in TX,
# so it's gone. Expect no pods for that deployment in AZ.
kubectl -n mongodb get deployment
```

### B1.2 Confirm AppDB & test-rs are writable

> **The `ops-manager-db-om-password` secret lives in TX — it is NOT in AZ.** Read it from your Key Vault/backup (see the prerequisite warning above), OR fall back to dumping the keyfile from a surviving AZ AppDB pod and connecting as a local user via localhost-exception (only works while auth is unlocked by the keyfile path). For the simplest B1 check, use any authenticated client that's holding cached credentials (e.g. an application pod) and run `rs.status()` through that connection. The example below assumes you've restored the password into a local variable.

```bash
# PW must come from your credential backup — it is not in AZ by default.
kubectl -n mongodb exec ops-manager-db-1-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-1-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mongodb-ops-manager -p "$PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval '
    var s = rs.status();
    print("state:", s.members.find(m => m.self).stateStr);
    print("primary:", s.members.filter(m => m.state === 1).map(m => m.name).join(",") || "NONE");
    print("reachable:", s.members.filter(m => m.health === 1).length + "/" + s.members.length);'
# Expect: primary = one of the AZ members, reachable = 2/5 (the 3 TX members show health:0).
```

### B1.3 Confirm backup daemon (AZ) is healthy and the most recent rsync'd snapshot is "recent enough"

```bash
kubectl -n mongodb logs ops-manager-1-backup-daemon-0 | tail -30
#  Look for "Opened filesystem store fs-nfs-backup at /mongodb-backup"

# Rsync replica freshness — snapshots older than (rsync_interval + test_rs_snapshot_interval) are the worst case.
kubectl -n mongodb exec ops-manager-1-backup-daemon-0 -c mongodb-backup-daemon -- \
  find /mongodb-backup -name '*.tar.gz' -printf '%T+ %p\n' | sort | tail -10
```

### B1.4 Flip backup-daemon assignment from TX to AZ

The TX daemon is labelled `PRIMARY` and the test-rs project's `tags=["PRIMARY"]`, so until you change one of them, OM keeps trying to schedule jobs on the (dead) TX daemon. Two equivalent options:

> **Wait for OM to be reachable first.** During validation we saw OM return HTTP 502 from Traffic Manager for ~10-15 minutes after stopping TX, while the AZ OM pod was crash-looping its readiness probe (it was waiting for the AppDB force-reconfig in B2.4 to settle so it could re-establish app-DB connectivity). Curl `https://poc-om.trafficmanager.net/` and look for HTTP 303 before attempting the API call below.
>
> **Project tags are an array.** OM may have other tags on the project (we saw `tags=["PRIMARY", "MONGODB"]` in validation — `MONGODB` is added automatically). The PATCH below replaces the entire array; if you need to preserve other tags, GET the project first and merge.

```bash
# Option A — flip the project tag to STANDBY (matches the AZ daemon's label).
PUB=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.publicKey}' | base64 -d)
PRIV=$(kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.data.privateKey}' | base64 -d)
OM=https://poc-om.trafficmanager.net
PROJ=$(curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups" | \
  python -c "import sys,json;[print(g['id']) for g in json.load(sys.stdin)['results'] if g['name']=='test-rs']")
# Inspect existing tags before overwriting:
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups/$PROJ" | \
  python -c "import sys,json;print('current tags:', json.load(sys.stdin).get('tags',[]))"
curl -sk --digest -u "$PUB:$PRIV" -H "Content-Type: application/json" -X PATCH \
  "$OM/api/public/v1.0/groups/$PROJ" -d '{"tags":["STANDBY"]}'
```

Option B (cleaner if TX is permanently lost): relabel the surviving AZ daemon to `PRIMARY` so future projects that get a `PRIMARY` tag continue to land on it.

```bash
# PUT the AZ daemon's full config back with labels=["PRIMARY"]
HOST="ops-manager-1-backup-daemon-0.ops-manager-1-backup-daemon-svc.mongodb.svc.cluster.local"
URL="$OM/api/public/v1.0/admin/backup/daemon/configs/$(python -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1],safe=''))" $HOST)/$(python -c 'import urllib.parse;print(urllib.parse.quote(\"/head/\",safe=\"\"))')"
BODY=$(curl -sk --digest -u "$PUB:$PRIV" "$URL" | python -c "import sys,json;d=json.load(sys.stdin);d['labels']=['PRIMARY'];print(json.dumps(d))")
curl -sk --digest -u "$PUB:$PRIV" -H "Content-Type: application/json" -X PUT "$URL" -d "$BODY"
```

After either change, OM picks the AZ daemon for new snapshots and the AZ NetApp volume becomes the active store.

### B1.5 Flip Traffic Manager to AZ-only priority (defensive)

If TX AppGW is also gone, TM will mark it unhealthy automatically within 30s. If you want deterministic control:
```bash
az network traffic-manager endpoint update --profile-name tm-poc-om --resource-group rg-poc-tx \
  --name tx --type azureEndpoints --priority 2 --endpoint-status Disabled
```

### ✅ Checkpoint B1

- [ ] `rs.status()` AppDB: PRIMARY in AZ, 2 reachable members (both AZ), 3 down (all TX).
- [ ] `rs.status()` test-rs: PRIMARY in AZ, 2 reachable, 3 down.
- [ ] Writes succeed on AZ PRIMARY: `db.runCommand({insert:"dr_probe", documents:[{ts:new Date()}]})` → `ok:1`.
- [ ] AZ backup daemon `2/2 Running`, recent snapshot file timestamps on the AZ NetApp volume.
- [ ] OM UI reachable from any internet host via `poc-om.trafficmanager.net`.

---

## Stage B2 — Redeploy operator to AZ with rotated credentials

**Goal:** stand up a brand-new MCK operator in AZ that controls the surviving AZ-only deployment. Crucially, **the new operator must use new SA tokens and a new OM admin API key** so that any zombie TX operator (if TX somehow comes back unmanaged) cannot control the cluster.

### B2.1 Seed + rotate the OM admin API key in AZ

MCK's `mongodb-ops-manager-admin-key` secret lived in the TX namespace and is now gone. Before standing up the new operator, restore a bootstrap copy of the secret into AZ so MCK can log into OM — then delete it so the new operator rotates it on first startup. (Per the prereq warning, the source-of-truth copy should come from Key Vault / a secret broker / a Terraform-replicated mirror.)

```bash
export KUBECONFIG=/tmp/az.kubeconfig

# 1) Seed from your out-of-band backup:
kubectl -n mongodb apply -f /path/to/mongodb-ops-manager-admin-key.backup.yaml

# 2) (Optional) Back up the current live copy before deletion in case you need to
#    roll back the new operator install.
kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o yaml > /tmp/old-om-admin-key-backup.yaml

# 3) Delete so the new operator creates a fresh key (and the old one becomes stale in OM).
kubectl -n mongodb delete secret mongodb-ops-manager-admin-key
```

### B2.2 Rotate MCK member service account tokens

The old TX operator's kubeconfig secret had SA tokens for the AZ member cluster. Those tokens are still valid until we delete the SA. Delete + recreate the SA + RBAC so any leftover credentials are invalidated.

```bash
# MCK's per-cluster SA for AppDB reconciliation (part of per_cluster setup)
kubectl -n mongodb delete serviceaccount mongodb-kubernetes-appdb || true
kubectl -n mongodb delete serviceaccount mongodb-kubernetes-database-pods || true
kubectl -n mongodb delete serviceaccount mongodb-kubernetes-ops-manager || true
# Helm upgrade will recreate them in B2.4 when the operator chart installs.
```

### B2.3 Update Terraform to pin operator to AZ

Edit `desired_state/environments/multi-region-dev/main.tf`:

1. In `module "mongodb_multicluster_operator"`, flip the provider mapping so the operator runs in AZ:
```hcl
module "mongodb_multicluster_operator" {
  providers = {
    kubernetes.operator = kubernetes.az   # was kubernetes.tx
    kubectl.operator    = kubectl.az       # was kubectl.tx
    kubernetes.member   = kubernetes.az    # single-cluster for now
    kubectl.member      = kubectl.az
  }
  operator_cluster_name = local.cluster_az  # was cluster_tx
  member_cluster_names  = [local.cluster_az]
}
```

2. In `module "ops_manager"`, same provider flip:
```hcl
providers = {
  kubernetes.operator = kubernetes.az
  kubernetes.member   = kubernetes.az
  kubectl.operator    = kubectl.az
  kubectl.member      = kubectl.az
}
operator_cluster_name = local.cluster_az
member_cluster_name   = local.cluster_az
tx_om_members         = 0
az_om_members         = 1
tx_appdb_members      = 0
az_appdb_members      = 2
tx_backup_members     = 0
az_backup_members     = 1
```

3. In `module "test_rs"`, same:
```hcl
tx_members = 0
az_members = 2
```

4. In `module "istio_multicluster"`, remove TX from cluster_specs (similar to A2.3 but reversed).

5. Comment out / remove the rsync daemon (it was in TX). Keep the AZ CronJob — it will fail when it can't reach the dead TX rsync daemon, but that's harmless. Optional: delete the CronJob until you rebuild TX.

6. Replace the NetApp references so the AZ volume is now the primary (not the rsync replica). This is a semantic change only — the volume itself stays put.

7. `terraform apply`. Because the operator is now in a fresh location:
   - Helm install in AZ provisions new SAs, new RBAC, new operator deployment.
   - MCK starts against OM (still reachable via TM), creates a NEW admin API key, stores it in the new `mongodb-ops-manager-admin-key` secret.
   - MCK reconciles all MongoDB CRs. Because their `clusterSpecList[]` now only mentions AZ, MCK leaves the dead TX pod references alone (they're not in spec) and manages AZ pods.

### B2.4 Remove dead TX members from AppDB & test-rs

MCK will not automatically remove replica set members that live in clusters it doesn't know about. We must force-reconfig the RSes to drop the dead TX members — same pattern as A1.2 but inverted:

```bash
# AGENT_PW must come from your credential backup (ops-manager-db-agent-password
# was a TX-only secret). Restore the secret into AZ first, OR source the password
# directly from your secret broker into the variable.
AGENT_PW=$(kubectl -n mongodb get secret ops-manager-db-agent-password -o jsonpath='{.data.password}' | base64 -d)

kubectl -n mongodb exec ops-manager-db-1-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-1-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mms-automation-agent -p "$AGENT_PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval '
    var cfg = rs.conf();
    cfg.members = cfg.members.filter(m => m.host.indexOf("db-0-") === -1);  // drop TX
    cfg.version = cfg.version + 1;
    rs.reconfig(cfg, {force: true});'
```

Do the same for test-rs (filter out `test-rs-0-`, using the DR admin user from A1.3 since a MongoDBMultiCluster CR does not have a user-facing automation-agent password).

### B2.5 Revoke old OM API keys

OM retains historical admin API keys. Log in to OM via the UI (`https://poc-om.trafficmanager.net`) with the admin credentials set in `terraform.tfvars`, go to **Admin → General → Users → (admin user) → API Keys**, and **delete** any key that is not the one MCK just created (the new one will have a "Last used" timestamp within the last few minutes).

### ✅ Checkpoint B2

- [ ] MCK operator pod running in AZ: `kubectl -n mongodb get pods -l app=mongodb-kubernetes-operator` shows 1 pod `2/2 Running`.
- [ ] `kubectl -n mongodb get secret mongodb-ops-manager-admin-key -o jsonpath='{.metadata.creationTimestamp}'` is timestamp from after the incident (proves rotation).
- [ ] `rs.status()` AppDB shows 2 members, both in AZ, one PRIMARY, health=1 for both.
- [ ] `rs.status()` test-rs shows 2 members, both AZ, one PRIMARY.
- [ ] OM admin UI shows exactly ONE API key for the admin user (plus any manually created user keys you intend to keep).
- [ ] Backup daemon `ops-manager-1-backup-daemon-0` still `2/2 Running`, logs show it is ACTIVE and producing new snapshots.
- [ ] Application writes succeed.

> **You are now running single-region in AZ.** RTO is typically 20-40 minutes from failure start to here. Backup is healthy but has a smaller retention footprint (only AZ NetApp volume, no cross-region copy). Stay in this state safely for hours or days while you rebuild TX.

---

## Stage B3 — Build new TX cluster & restore HA

**Goal:** return to dual-region topology with operator back in TX (original design) or, if you prefer, keep operator in AZ and promote TX to "member cluster" role. The steps below restore the **original** design (operator in TX).

### B3.1 Re-provision TX infrastructure

```bash
cd desired_state/foundation-tx          && terraform apply -auto-approve
cd ../peering                           && terraform apply -auto-approve
cd ../environments/multi-region-dev     && terraform apply -auto-approve
```

New TX resources: AKS, Istio istiod + east-west gateway, TX App Gateway, **new** TX NetApp volume (empty), rsync daemon.

### B3.2 Decide operator location

**Option 1 (recommended: move operator back to TX).** This reverts to the original design and keeps the rsync primary in TX.

1. Revert the provider mapping changes from B2.3 — set operator providers back to TX.
2. Before `terraform apply`, scale the old AZ operator deployment to 0 and rotate the OM admin key AGAIN (same procedure as B2.1) so the NEW operator in TX creates its own key. The AZ operator must not be running when the TX operator starts, otherwise two operators fight for the same API key.
3. `terraform apply`. MCK in TX takes over. Re-run `kubectl -n mongodb rollout restart deployment mongodb-kubernetes-operator` if needed.

**Option 2 (keep operator in AZ).** Simpler but breaks the "operator in TX" assumption in the README. Skip this sub-stage and go straight to B3.3, keeping the B2 provider mapping.

### B3.3 Re-add TX members to MongoDB CRs

Same pattern as A3.2 — stage 1 adds TX members as voting-but-low-priority, stage 2 restores original priorities.

**B3.3a** — In the OM module, restore `tx_om_members = 1`, `tx_appdb_members = 3`, `tx_backup_members = 1`, but set the TX AppDB memberConfig to `{priority = "1", votes = 1}` for all three (not `{pri=0,v=0}` yet — we need them to be willing to serve reads). In test-rs, same.

```bash
terraform apply
# Wait for phase=Running on OM + test-rs.
# All 5 AppDB + 5 test-rs members should appear, with AZ still PRIMARY.
```

**B3.3b** — Restore original memberConfig: TX idx 0 = `{pri=1,v=1}`, idx 1-2 = `{pri=0,v=0}`; AZ = `{pri=5,v=1}`. `terraform apply` again.

### B3.4 Rsync bootstrap

The new TX NetApp volume is empty. The new AZ volume has all the data. Reverse the rsync direction temporarily (AZ → TX) to seed TX:

```bash
# One-shot rsync AZ -> TX over the Istio mesh (the rsync daemon in the new TX is still empty,
# so start by bootstrapping TX from AZ using a throwaway job)
kubectl --kubeconfig /tmp/tx.kubeconfig -n mongodb create job tx-bootstrap-rsync --image=eeacms/rsync:2.3 -- \
  sh -c 'rsync -rltDvz --no-owner --no-group --omit-dir-times \
    rsync://backup-rsync-daemon.mongodb.svc.cluster.local/backup/ /mongodb-backup/'
# Wait for it to finish.
```

Once TX has the data, the normal rsync direction (TX→AZ daemon, AZ CronJob pulls) resumes on the next CronJob tick.

### B3.5 Verify full HA restored

Same as Checkpoint A3:

- [ ] All 5 AppDB members Running, PRIMARY back in AZ.
- [ ] All 5 test-rs members Running, PRIMARY back in AZ.
- [ ] Backup daemons Running in both regions.
- [ ] Snapshot on TX NetApp volume is newer than the TX bootstrap timestamp.
- [ ] OM reachable via TM from both App Gateways.

### ✅ Checkpoint B3

Full original topology restored:
- [ ] `kubectl -n mongodb get pods` shows identical layout to pre-failure.
- [ ] `rs.conf()` matches pre-failure `rs.conf()` (priorities, votes, member names).
- [ ] Latest snapshot exists on BOTH NetApp volumes.
- [ ] Application throughput back to baseline.

---

# Appendix

## A. Force-reconfig cheat sheet (AppDB)

Connect as `mms-automation-agent` (TLS is mandatory — AppDB runs with `enable_tls = true`):

```bash
kubectl -n mongodb exec ops-manager-db-<SURV>-0 -c mongod -- mongosh --quiet \
  --host ops-manager-db-<SURV>-0-svc.mongodb.svc.cluster.local --port 27017 \
  -u mms-automation-agent -p "$AGENT_PW" --authenticationDatabase admin \
  --tls --tlsCAFile /mongodb-automation/certs/ca-pem \
  --eval '...'
```

Body of the eval:

```js
var cfg = rs.conf();

// Drop members by host substring match
cfg.members = cfg.members.filter(m => m.host.indexOf("db-<LOST_CLUSTER_IDX>-") === -1);

// Promote survivors to voting + primary-capable
cfg.members.forEach(function(m) { m.priority = 5; m.votes = 1; });

// Bump version (REQUIRED)
cfg.version = cfg.version + 1;

// force: true is REQUIRED only when quorum is lost. Otherwise use {force: false}
// and change votes one member at a time.
rs.reconfig(cfg, {force: true});
```

`<SURV>` / `<LOST_CLUSTER_IDX>`:
- `<SURV>=0, <LOST>=1` if you lost AZ (pods are `ops-manager-db-0-*`, `test-rs-0-*`).
- `<SURV>=1, <LOST>=0` if you lost TX.

## B. Operator relocation checklist

When moving the MCK operator between clusters (Scenarios A2 / B2), the following always need attention:

1. **Helm chart** — install in the new cluster via `modules/mongodb/multicluster-operator`. Provider mapping controls which cluster it targets.
2. **Admin API key** — delete `mongodb-ops-manager-admin-key` before the new operator starts so it creates a fresh key on OM.
3. **Old API keys in OM** — log into OM UI after the new operator is up, revoke any historical keys under the admin user.
4. **Multi-cluster kubeconfig secret** — `mongodb-enterprise-operator-multi-cluster-kubeconfig` is regenerated by the operator based on `spec.clusterSpecList[]` contents. Force a refresh by rolling the operator deployment.
5. **Service accounts in member clusters** — `mongodb-kubernetes-appdb`, `mongodb-kubernetes-database-pods`, `mongodb-kubernetes-ops-manager` in the `mongodb` namespace. Delete + recreate via the Helm chart when rotating tokens.
6. **Istio remote secrets** — one per remote cluster, named `istio-remote-secret-<cluster>`. Delete the ones pointing at dead clusters.

## C. Backup integrity checks

After any failover, verify:

```bash
# List stored snapshots on the filesystem store.
kubectl -n mongodb exec <backup-daemon-pod> -c mongodb-backup-daemon -- \
  find /mongodb-backup -name '*.tar.gz' -printf '%T+ %s %p\n' | sort | tail -20

# OM's view of snapshots for the test-rs project
PROJ=$(curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups" \
  | python -c "import sys,json;[print(g['id']) for g in json.load(sys.stdin)['results'] if g['name']=='test-rs']")
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups/$PROJ/clusters" \
  | python -m json.tool
CLUSTER_UUID=...  # from above
curl -sk --digest -u "$PUB:$PRIV" "$OM/api/public/v1.0/groups/$PROJ/clusters/$CLUSTER_UUID/snapshots" \
  | python -m json.tool
```

If OM shows a snapshot UUID but the daemon can't find the file on `/mongodb-backup`, rsync lag or a dead daemon consumed/lost the file. Trigger a manual restore to a scratch cluster to validate.

## D. RTO / RPO summary

| Scenario | RTO to writable | RTO to full HA | RPO (replica-set data) | RPO (backup snapshots) |
|---|---|---|---|---|
| Lose AZ (data cluster) | 5-15 min (force reconfig) | 30-60 min (+ new AKS build) | 0 (TX has all data) | 0 (TX NetApp untouched) |
| Lose TX (operator cluster) | 0-5 min (AZ was already PRIMARY) | 60-90 min (+ operator redeploy + new AKS) | 0 (AZ has all data) | Up to `rsync_interval` (default 10 min) — any snapshots created in TX after the last rsync are lost |

**Always-on invariants:** AppDB data replicated to 3+ voting members. test-rs data replicated to 3+ voting members. Backup snapshots replicated via rsync (10-min lag) across regions.
