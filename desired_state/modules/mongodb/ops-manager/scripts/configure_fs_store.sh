#!/usr/bin/env bash
# Automate all OM backup configuration:
#  1. Create filesystem snapshot store (backup daemon writes to NFS here)
#  2. Create oplog store pointing to AppDB (PIT backup)
#  3. Enable backup for the target project
#  4. Set snapshot schedule (interval + retention + PIT window)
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

# Step 3+4: Enable backup for target project + snapshot schedule.
#
# Caller is expected to gate this script on the MongoDBMultiCluster CR reaching
# status.phase=Running (module.test_rs kubectl_manifest.rs wait_for), so the
# project + backupConfig are already registered in OM by the time we get here.
if [ -n "$TARGET_PROJECT" ]; then
  set +e
  OM_GROUPS=$(cu "$OM_URL/api/public/v1.0/groups" 2>/dev/null)
  # Pass $TARGET_PROJECT via argv, not shell-expanded into the Python source —
  # prevents injection if a project name contains quotes, backslashes, or newlines.
  PROJ_ID=$(echo "$OM_GROUPS" | python -c "
import sys,json
try:
    target = sys.argv[1]
    d = json.load(sys.stdin)
    for g in d.get('results',[]):
        if g.get('name') == target:
            print(g['id'])
            break
except: pass
" "$TARGET_PROJECT")
  set -e

  if [ -n "$PROJ_ID" ]; then
    set +e
    CONFIGS=$(cu "$OM_URL/api/public/v1.0/groups/$PROJ_ID/backupConfigs" 2>/dev/null)
    CLUSTER_ID=$(echo "$CONFIGS" | python -c "
import sys,json
try:
    d = json.load(sys.stdin)
    if d.get('results'):
        print(d['results'][0].get('clusterId',''))
except: pass
")
    STATUS=$(echo "$CONFIGS" | python -c "
import sys,json
try:
    d = json.load(sys.stdin)
    if d.get('results'):
        print(d['results'][0].get('statusName','UNKNOWN'))
except: pass
")
    set -e
    STATUS=${STATUS:-UNKNOWN}

    if [ -n "$CLUSTER_ID" ]; then
      if [ "$STATUS" != "STARTED" ]; then
        CODE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X PATCH \
          "$OM_URL/api/public/v1.0/groups/$PROJ_ID/backupConfigs/$CLUSTER_ID" \
          -d '{"statusName":"STARTED"}' 2>/dev/null || echo "000")
        echo "Backup enable for $TARGET_PROJECT: HTTP $CODE" >&2
      else
        echo "Backup already STARTED for $TARGET_PROJECT" >&2
      fi

      # Step 4: Snapshot schedule
      CODE=$(cu -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -X PATCH \
        "$OM_URL/api/public/v1.0/groups/$PROJ_ID/backupConfigs/$CLUSTER_ID/snapshotSchedule" \
        -d "{\"snapshotIntervalHours\":$INTERVAL_H,\"snapshotRetentionDays\":$RETENTION_D,\"dailySnapshotRetentionDays\":$RETENTION_D,\"pointInTimeWindowHours\":$PIT_H}" 2>/dev/null || echo "000")
      echo "Snapshot schedule update: HTTP $CODE" >&2
    else
      echo "ERROR: no backupConfig in project $TARGET_PROJECT (gate dependency did not wait long enough?)" >&2
      exit 1
    fi
  else
    echo "ERROR: project $TARGET_PROJECT not registered in OM (gate dependency did not wait long enough?)" >&2
    exit 1
  fi
fi

printf '{"store_id":"%s"}\n' "$STORE_ID"
