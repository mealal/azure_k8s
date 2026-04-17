#!/usr/bin/env bash
# Discover the first OM organization ID via the OM REST API.
# Input (stdin, JSON): { om_url, pub_key, priv_key, tls_verify }
# Output (stdout, JSON): { "org_id": "<hex>" }
set -euo pipefail

if ! command -v curl >/dev/null 2>&1; then
  echo "ERROR: curl not found in PATH" >&2
  exit 1
fi

IN=$(cat)
OM_URL=$(printf '%s' "$IN"     | sed -n 's/.*"om_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
PUB=$(printf '%s' "$IN"       | sed -n 's/.*"pub_key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
PRIV=$(printf '%s' "$IN"      | sed -n 's/.*"priv_key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
TLS_VERIFY=$(printf '%s' "$IN" | sed -n 's/.*"tls_verify"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')

CURL_EXTRA=""
if [ "$TLS_VERIFY" = "false" ]; then
  CURL_EXTRA="--insecure"
fi

MAX_ATTEMPTS=18
SLEEP_SECS=10

for i in $(seq 1 "$MAX_ATTEMPTS"); do
  HTTP_CODE=$(curl -s -o /tmp/om_org_resp.json -w "%{http_code}" \
    --max-time 30 $CURL_EXTRA --digest -u "$PUB:$PRIV" \
    "$OM_URL/api/public/v1.0/orgs" 2>/dev/null || echo "000")

  if [ "$HTTP_CODE" = "200" ]; then
    ORG=$(grep -oE '"id":"[a-f0-9]+"' /tmp/om_org_resp.json | head -1 | cut -d'"' -f4 || true)
    if [ -n "$ORG" ]; then
      rm -f /tmp/om_org_resp.json
      printf '{"org_id":"%s"}\n' "$ORG"
      exit 0
    fi
  fi

  echo "Attempt $i/$MAX_ATTEMPTS: HTTP $HTTP_CODE from $OM_URL (retrying in ${SLEEP_SECS}s)" >&2
  sleep "$SLEEP_SECS"
done

rm -f /tmp/om_org_resp.json
echo "ERROR: could not discover OM org ID from $OM_URL after $MAX_ATTEMPTS attempts ($(($MAX_ATTEMPTS * $SLEEP_SECS))s)" >&2
exit 1
