#!/usr/bin/env bash
# Full deploy: foundations (parallel) → peering → multi-region-dev
# Run from desired_state/ directory after bootstrap is done.
set -euo pipefail

# Ensure terraform and helm are on PATH. If installed via winget on Windows,
# set TERRAFORM_DIR and HELM_DIR to their install locations.
if [ -n "${TERRAFORM_DIR:-}" ]; then export PATH="$TERRAFORM_DIR:$PATH"; fi
if [ -n "${HELM_DIR:-}" ]; then export PATH="$HELM_DIR:$PATH"; fi

if ! command -v terraform >/dev/null 2>&1; then
  echo "ERROR: terraform not found in PATH. Set TERRAFORM_DIR if installed via winget." >&2
  exit 1
fi
if ! command -v helm >/dev/null 2>&1; then
  echo "ERROR: helm not found in PATH. Set HELM_DIR if installed via winget." >&2
  exit 1
fi
DIR="$(cd "$(dirname "$0")" && pwd)"

# Pre-populate the helm repository cache that the Terraform helm provider
# reads. The provider uses the same local cache as the helm CLI; on a fresh
# shell session that cache may be empty, which makes helm_release fail with
# "no cached repo found". Running `helm repo add` + `update` fixes it.
echo "=== Ensuring helm repo cache is populated ==="
helm repo add mongodb https://mongodb.github.io/helm-charts >/dev/null 2>&1 || true
helm repo add istio   https://istio-release.storage.googleapis.com/charts >/dev/null 2>&1 || true
helm repo update >/dev/null

# Read bootstrap outputs (resource group, storage account, container are all
# dynamic — the bootstrap prefix may change and the storage account name has a
# random suffix).
SA=$(cd "$DIR/bootstrap" && terraform output -raw storage_account_name)
RG=$(cd "$DIR/bootstrap" && terraform output -raw resource_group_name)
CONTAINER=$(cd "$DIR/bootstrap" && terraform output -raw container_name)
BACKEND="-backend-config=resource_group_name=$RG -backend-config=storage_account_name=$SA -backend-config=container_name=$CONTAINER"
SA_VAR="-var=tfstate_storage_account_name=$SA -var=tfstate_resource_group_name=$RG -var=tfstate_container_name=$CONTAINER"
echo "Using storage: $RG/$SA/$CONTAINER"

echo ""
echo "=== Foundations (parallel) ==="
(cd "$DIR/foundation-az" && terraform init -reconfigure -no-color $BACKEND 2>&1 | tail -1 && terraform apply -auto-approve -no-color 2>&1 | tail -2) &
PID_AZ=$!
(cd "$DIR/foundation-tx" && terraform init -reconfigure -no-color $BACKEND 2>&1 | tail -1 && terraform apply -auto-approve -no-color 2>&1 | tail -2) &
PID_TX=$!
wait $PID_AZ $PID_TX
echo "Foundations done"

echo ""
echo "=== Peering ==="
cd "$DIR/peering"
terraform init -reconfigure -no-color $BACKEND 2>&1 | tail -1
terraform apply -auto-approve -no-color $SA_VAR 2>&1 | tail -2
echo "Peering done"

echo ""
echo "=== Multi-region-dev ==="
cd "$DIR/environments/multi-region-dev"
terraform init -reconfigure -upgrade -no-color $BACKEND 2>&1 | tail -1
terraform apply -auto-approve -no-color $SA_VAR

echo ""
echo "=== Deploy complete ==="
terraform output
