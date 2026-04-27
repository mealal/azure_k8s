#!/usr/bin/env bash
# Automate all OM backup configuration:
#  1. Create filesystem snapshot store (backup daemon writes to NFS here)
#  2. Create oplog store pointing to AppDB (PIT backup)
#  3. Pin backup-daemon assignment via labels (TX=primary, AZ=standby)
#  4. Enable backup for the target project + tag it with primary
#  5. Set snapshot schedule (interval + retention + PIT window)
#
# Why daemon labels (step 3): with two daemons + no labels, OM falls back to
# "first-registered wins all jobs" tiebreaking. That tiebreaker depends on
# pod-scheduling timing across the two clusters, which we don't control. If
# AZ wins, the rsync TX->AZ CronJob (with --delete) wipes the AZ snapshot
# because TX NFS is empty. Pinning solves both: assignment is stable, and
# rsync direction matches the active daemon. Failover during DR = flip the
# project's assignmentLabels to "standby".
set -euo pipefail

IN=$(cat)
get() { printf '%s' "$IN" | sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'; }

OM_URL=$(get om_url)
PUB=$(get pub_key)
PRIV=$(get priv_key)
STORE_ID=$(get store_id)
STORE_PATH=$(get store_path)
OPLOG_URI=$(get oplog_uri)
TARGET_PROJECT=$(get target_project)
INTERVAL_H=$(get snapshot_interval_hours)
RETENTION_D=$(get snapshot_retention_days)
PIT_H=$(get pit_window_hours)

INTERVAL_H=${INTERVAL_H:-24}
RETENTION_D=${RETENTION_D:-7}
PIT_H=${PIT_H:-24}

cu() { curl -sk --max-time 60 --digest -u "$PUB:$PRIV" "$@"; }

MAX_ATTEMPTS=30
SLEEP_SECS=10

# Wait for OM API ready
for i in $(seq 1 "$MAX_ATTEMPTS"); do
  CODE=$(cu -o /dev/null -w "%{http_code}" "$OM_URL/api/public/v1.0/admin/backup/snapshot/fileSystemConfigs" 2>/dev/null || echo "000")
  [ "$CODE" = "200" ] && break
  [ "$i" -eq "$MAX_ATTEMPTS" ] && { echo "ERROR: OM API not ready" >&2; exit 1; }
  sleep "$SLEEP_SECS"
done

# Step 1: Filesystem store
CODE=$(cu -o /dev/null -w "%{http_code}" "$OM_URL/api/public/v1.0/admin/backup/snapshot/fileSystemConfigs/$STORE_ID" 2>/dev/null || echo "000")
if [ "$CODE" = "404" ]; then
  CREATE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X POST \
    "$OM_URL/api/public/v1.0/admin/backup/snapshot/fileSystemConfigs" \
    -d "{\"id\":\"$STORE_ID\",\"storePath\":\"$STORE_PATH\",\"mmapv1CompressionSetting\":\"NONE\",\"wtCompressionSetting\":\"NONE\",\"assignmentEnabled\":true}" 2>/dev/null || echo "000")
  echo "FS store create: HTTP $CREATE" >&2
fi

# Step 2: Oplog store (AppDB)
if [ -n "$OPLOG_URI" ]; then
  CODE=$(cu -o /dev/null -w "%{http_code}" "$OM_URL/api/public/v1.0/admin/backup/oplog/mongoConfigs/oplog1" 2>/dev/null || echo "000")
  if [ "$CODE" = "404" ]; then
    CREATE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X POST \
      "$OM_URL/api/public/v1.0/admin/backup/oplog/mongoConfigs" \
      -d "{\"id\":\"oplog1\",\"uri\":\"$OPLOG_URI\",\"assignmentEnabled\":true}" 2>/dev/null || echo "000")
    echo "Oplog store create: HTTP $CREATE" >&2
  fi
fi

# Step 3: Pin daemon assignment via labels.
# Both backup daemons register with empty labels → OM tiebreaks on registration
# order, which is non-deterministic across deploys. Tag the TX daemon "primary"
# and the AZ daemon "standby" so future label-matching is explicit. The TARGET
# project's backupConfig (step 4 below) gets assignmentLabels=["primary"], so
# new jobs only land on TX.
#
# Hostname pattern is from MCK: "ops-manager-<idx>-backup-daemon-..." where
# idx 0 = operator (TX) cluster, idx 1 = member (AZ) cluster.
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

# Wait for both daemons to register (MCK's StatefulSet rollout can lag the OM
# CR phase=Running by a couple minutes).
DAEMONS_MAX=30
DAEMONS_SLEEP=10
for i in $(seq 1 "$DAEMONS_MAX"); do
  cu "$OM_URL/api/public/v1.0/admin/backup/daemon/configs" > "$TMPDIR/daemons.json" 2>/dev/null || true
  COUNT=$(python -c "
import json, sys
try:
    print(len(json.load(open(sys.argv[1])).get('results', [])))
except Exception:
    print(0)
" "$TMPDIR/daemons.json" 2>/dev/null || echo 0)
  [ "${COUNT:-0}" -ge 2 ] && break
  echo "Waiting for both backup daemons to register with OM ($i/$DAEMONS_MAX, count=${COUNT:-0})" >&2
  sleep "$DAEMONS_SLEEP"
done

# Compute desired-state JSON for each daemon and emit one record per line.
# Each record is <url-encoded-path>\t<base64-encoded-body>. Base64 avoids any
# JSON-vs-shell-quoting pitfalls and the lack of file-IO sidesteps Windows path
# differences (os.path.join uses backslashes, curl @file gets mangled, etc).
python -c "
import json, sys, urllib.parse, base64
d = json.load(open(sys.argv[1]))
for r in d.get('results', []):
    host = r['machine']['machine']
    # OM normalizes group.tags to uppercase, so match daemon labels in caps too.
    if '-0-backup-daemon-' in host:
        r['labels'] = ['PRIMARY']
    elif '-1-backup-daemon-' in host:
        r['labels'] = ['STANDBY']
    else:
        continue
    body_b64 = base64.b64encode(json.dumps(r).encode('utf-8')).decode('ascii')
    url_path = (
        urllib.parse.quote(host, safe='') + '/' +
        urllib.parse.quote(r['machine']['headRootDirectory'], safe='')
    )
    print(url_path + '\t' + body_b64)
" "$TMPDIR/daemons.json" > "$TMPDIR/daemon-puts.tsv"

while IFS=$'\t' read -r url_path body_b64; do
  url_path=${url_path%$'\r'}
  body_b64=${body_b64%$'\r'}
  BODY=$(echo "$body_b64" | base64 -d)
  CODE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X PUT \
    "$OM_URL/api/public/v1.0/admin/backup/daemon/configs/$url_path" \
    -d "$BODY" || echo "000")
  echo "Daemon label PUT: HTTP $CODE  ${url_path%%/*}" >&2
  case "$CODE" in 2*) ;; *) echo "ERROR: daemon label PUT failed with HTTP $CODE" >&2; exit 1 ;; esac
done < "$TMPDIR/daemon-puts.tsv"

# Step 4+5: Enable backup for target project + snapshot schedule.
#
# Caller is expected to gate this script on the MongoDBMultiCluster CR reaching
# status.phase=Running (module.test_rs kubectl_manifest.rs wait_for), so the
# project + backupConfig are already registered in OM by the time we get here.
if [ -n "$TARGET_PROJECT" ]; then
  OM_GROUPS=$(cu "$OM_URL/api/public/v1.0/groups" || echo "")
  if [ -z "$OM_GROUPS" ]; then
    echo "ERROR: failed to list OM groups" >&2
    exit 1
  fi
  # Pass $TARGET_PROJECT via argv, not shell-expanded into the Python source —
  # prevents injection if a project name contains quotes, backslashes, or newlines.
  PROJ_ID=$(echo "$OM_GROUPS" | python -c "
import sys, json
target = sys.argv[1]
d = json.load(sys.stdin)
for g in d.get('results', []):
    if g.get('name') == target:
        print(g['id'])
        break
" "$TARGET_PROJECT")

  if [ -z "$PROJ_ID" ]; then
    echo "ERROR: project $TARGET_PROJECT not registered in OM (gate dependency did not wait long enough?)" >&2
    exit 1
  fi

  CONFIGS=$(cu "$OM_URL/api/public/v1.0/groups/$PROJ_ID/backupConfigs" || echo "")
  if [ -z "$CONFIGS" ]; then
    echo "ERROR: failed to read backupConfigs for project $TARGET_PROJECT" >&2
    exit 1
  fi
  CLUSTER_ID=$(echo "$CONFIGS" | python -c "
import sys, json
d = json.load(sys.stdin)
if d.get('results'):
    print(d['results'][0].get('clusterId', ''))
")
  STATUS=$(echo "$CONFIGS" | python -c "
import sys, json
d = json.load(sys.stdin)
if d.get('results'):
    print(d['results'][0].get('statusName', 'UNKNOWN'))
")
  STATUS=${STATUS:-UNKNOWN}

  if [ -z "$CLUSTER_ID" ]; then
    echo "ERROR: no backupConfig in project $TARGET_PROJECT (gate dependency did not wait long enough?)" >&2
    exit 1
  fi

  if [ "$STATUS" != "STARTED" ]; then
    CODE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X PATCH \
      "$OM_URL/api/public/v1.0/groups/$PROJ_ID/backupConfigs/$CLUSTER_ID" \
      -d '{"statusName":"STARTED"}' || echo "000")
    echo "Backup enable for $TARGET_PROJECT: HTTP $CODE" >&2
    case "$CODE" in 2*) ;; *) echo "ERROR: backup enable failed with HTTP $CODE" >&2; exit 1 ;; esac
  else
    echo "Backup already STARTED for $TARGET_PROJECT" >&2
  fi

  # Assignment-label binding lives on the PROJECT (group), not on the
  # backupConfig. PATCH /groups/{id} with tags=["primary"] matches the
  # TX daemon's labels=["primary"] from step 3 → OM only schedules backup
  # jobs for this project on the TX daemon. AZ daemon stays a hot standby.
  CODE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X PATCH \
    "$OM_URL/api/public/v1.0/groups/$PROJ_ID" \
    -d '{"tags":["primary"]}' || echo "000")
  echo "Project tags=[primary] for $TARGET_PROJECT: HTTP $CODE" >&2
  case "$CODE" in 2*) ;; *) echo "ERROR: project tags patch failed with HTTP $CODE" >&2; exit 1 ;; esac

  # Step 5: Snapshot schedule
  CODE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X PATCH \
    "$OM_URL/api/public/v1.0/groups/$PROJ_ID/backupConfigs/$CLUSTER_ID/snapshotSchedule" \
    -d "{\"snapshotIntervalHours\":$INTERVAL_H,\"snapshotRetentionDays\":$RETENTION_D,\"dailySnapshotRetentionDays\":$RETENTION_D,\"pointInTimeWindowHours\":$PIT_H}" || echo "000")
  echo "Snapshot schedule update: HTTP $CODE" >&2
  case "$CODE" in 2*) ;; *) echo "ERROR: snapshot schedule update failed with HTTP $CODE" >&2; exit 1 ;; esac
fi

printf '{"store_id":"%s"}\n' "$STORE_ID"
