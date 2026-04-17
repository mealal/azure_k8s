#!/usr/bin/env bash
# Generates PKCS12 (PFX) from PEM cert+key passed via stdin JSON.
# Input:  {"cert":"<PEM>","key":"<PEM>"}
# Output: {"pfx":"<base64-encoded-pfx>"}
set -euo pipefail

if ! command -v openssl >/dev/null 2>&1; then
  echo '{"error":"openssl not found in PATH"}' >&2
  exit 1
fi

IN=$(cat)

# Find a working Python — skip Windows Store stubs that return exit code 49
PYTHON=""
for cmd in python python3; do
  if $cmd -c "pass" 2>/dev/null; then
    PYTHON="$cmd"
    break
  fi
done
if [ -z "$PYTHON" ]; then
  echo '{"error":"python not found in PATH"}' >&2
  exit 1
fi

CERT=$(printf '%s' "$IN" | $PYTHON -c "import sys,json; print(json.load(sys.stdin)['cert'])" 2>/dev/null || \
       { echo '{"error":"failed to parse cert from JSON"}' >&2; exit 1; })

KEY=$(printf '%s' "$IN" | $PYTHON -c "import sys,json; print(json.load(sys.stdin)['key'])" 2>/dev/null || \
      { echo '{"error":"failed to parse key from JSON"}' >&2; exit 1; })

TMPDIR=$(mktemp -d)
printf '%s\n' "$CERT" > "$TMPDIR/cert.pem"
printf '%s\n' "$KEY" > "$TMPDIR/key.pem"

PFX=$(openssl pkcs12 -export -passout pass: \
  -inkey "$TMPDIR/key.pem" \
  -in "$TMPDIR/cert.pem" 2>"$TMPDIR/err.log" | base64 -w0)

ERR=$(cat "$TMPDIR/err.log" 2>/dev/null || true)
rm -rf "$TMPDIR"

if [ -z "$PFX" ]; then
  echo "{\"error\":\"openssl pkcs12 export failed: $ERR\"}" >&2
  exit 1
fi

printf '{"pfx":"%s"}\n' "$PFX"
