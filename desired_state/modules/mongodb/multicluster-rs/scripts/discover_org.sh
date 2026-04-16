#!/usr/bin/env bash
# Minimal external data source — returns the first OM org ID as JSON.
# Input (stdin, JSON): { om_url, pub_key, priv_key }
# Output (stdout, JSON): { "org_id": "<hex>" }

set -eu

IN=$(cat)
OM_URL=$(printf '%s' "$IN" | sed -n 's/.*"om_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
PUB=$(printf '%s' "$IN"    | sed -n 's/.*"pub_key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
PRIV=$(printf '%s' "$IN"   | sed -n 's/.*"priv_key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')

for i in $(seq 1 12); do
  ORG=$(curl -s --max-time 30 --digest -u "$PUB:$PRIV" "$OM_URL/api/public/v1.0/orgs" 2>/dev/null \
    | grep -oE '"id":"[a-f0-9]+"' | head -1 | cut -d'"' -f4 || true)
  if [ -n "$ORG" ]; then
    printf '{"org_id":"%s"}\n' "$ORG"
    exit 0
  fi
  sleep 10
done

echo "ERROR: could not discover OM org ID from $OM_URL after 2 minutes" >&2
exit 1
