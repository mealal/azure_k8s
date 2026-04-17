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

# Read bootstrap outputs
SA=$(cd "$DIR/bootstrap" && terraform output -raw storage_account_name)
BACKEND="-backend-config=resource_group_name=rg-poc-tfstate -backend-config=storage_account_name=$SA -backend-config=container_name=tfstate"
SA_VAR="-var=tfstate_storage_account_name=$SA"
echo "Using storage account: $SA"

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
