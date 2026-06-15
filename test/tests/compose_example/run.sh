#!/bin/bash

# Shell tests for app/generate_compose_example
#
# Run standalone:
#   bash test/tests/compose_example/run.sh
#
# The script resolves the repo root automatically so it works from any cwd.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
GENERATOR="$REPO_ROOT/app/generate_compose_example"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  if echo "$haystack" | grep -qF -- "$needle"; then
    pass "$label"
  else
    fail "$label (expected output to contain: '$needle')"
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" label="$3"
  if echo "$haystack" | grep -qF -- "$needle"; then
    fail "$label (expected output NOT to contain: '$needle')"
  else
    pass "$label"
  fi
}

assert_exit_code() {
  local actual="$1" expected="$2" label="$3"
  if [[ "$actual" -eq "$expected" ]]; then
    pass "$label"
  else
    fail "$label (expected exit $expected, got $actual)"
  fi
}

echo "=== generate_compose_example tests ==="
echo ""

# -------------------------------------------------------
echo "[1] Default port (80)"
# -------------------------------------------------------
OUTPUT=$("$GENERATOR" --domain mysite.com --email me@mysite.com 2>&1)
RC=$?
assert_exit_code "$RC" 0 "exits 0"
assert_contains "$OUTPUT" "VIRTUAL_HOST=mysite.com" "VIRTUAL_HOST set"
assert_contains "$OUTPUT" "LETSENCRYPT_HOST=mysite.com" "LETSENCRYPT_HOST set"
assert_contains "$OUTPUT" 'DEFAULT_EMAIL=me@mysite.com' "DEFAULT_EMAIL set"
assert_contains "$OUTPUT" 'VIRTUAL_PORT=80' "default VIRTUAL_PORT is 80"
assert_contains "$OUTPUT" '"80"' 'expose contains "80"'
echo ""

# -------------------------------------------------------
echo "[2] Custom port"
# -------------------------------------------------------
OUTPUT=$("$GENERATOR" -d app.example.org -e admin@example.org -p 3000 2>&1)
RC=$?
assert_exit_code "$RC" 0 "exits 0"
assert_contains "$OUTPUT" "VIRTUAL_HOST=app.example.org" "VIRTUAL_HOST"
assert_contains "$OUTPUT" "LETSENCRYPT_HOST=app.example.org" "LETSENCRYPT_HOST"
assert_contains "$OUTPUT" "DEFAULT_EMAIL=admin@example.org" "DEFAULT_EMAIL"
assert_contains "$OUTPUT" 'VIRTUAL_PORT=3000' "VIRTUAL_PORT=3000"
assert_contains "$OUTPUT" '"3000"' 'expose "3000"'
echo ""

# -------------------------------------------------------
echo "[3] Short flags"
# -------------------------------------------------------
OUTPUT=$("$GENERATOR" -d s.tf -e a@b.co -p 8080 2>&1)
RC=$?
assert_exit_code "$RC" 0 "exits 0 with short flags"
assert_contains "$OUTPUT" "VIRTUAL_HOST=s.tf" "short flags: VIRTUAL_HOST"
assert_contains "$OUTPUT" "DEFAULT_EMAIL=a@b.co" "short flags: DEFAULT_EMAIL"
echo ""

# -------------------------------------------------------
echo "[4] Missing --domain"
# -------------------------------------------------------
OUTPUT=$("$GENERATOR" --email a@b.com 2>&1) || true
RC=$?
# Re-run to capture exit code properly
set +e
"$GENERATOR" --email a@b.com > /dev/null 2>&1
RC=$?
set -e
assert_exit_code "$RC" 1 "exits 1 when --domain missing"
echo ""

# -------------------------------------------------------
echo "[5] Missing --email"
# -------------------------------------------------------
set +e
OUTPUT=$("$GENERATOR" --domain foo.com 2>&1)
RC=$?
set -e
assert_exit_code "$RC" 1 "exits 1 when --email missing"
assert_contains "$OUTPUT" "Error: --email is required" "error message mentions --email"
echo ""

# -------------------------------------------------------
echo "[6] Invalid port (too high)"
# -------------------------------------------------------
set +e
OUTPUT=$("$GENERATOR" --domain foo.com --email a@b.com --port 70000 2>&1)
RC=$?
set -e
assert_exit_code "$RC" 1 "exits 1 for port > 65535"
assert_contains "$OUTPUT" "Error: --port must be a number between 1 and 65535" "port range error message"
echo ""

# -------------------------------------------------------
echo "[7] Invalid port (zero)"
# -------------------------------------------------------
set +e
OUTPUT=$("$GENERATOR" --domain foo.com --email a@b.com --port 0 2>&1)
RC=$?
set -e
assert_exit_code "$RC" 1 "exits 1 for port 0"
echo ""

# -------------------------------------------------------
echo "[8] Invalid port (non-numeric)"
# -------------------------------------------------------
set +e
OUTPUT=$("$GENERATOR" --domain foo.com --email a@b.com --port abc 2>&1)
RC=$?
set -e
assert_exit_code "$RC" 1 "exits 1 for non-numeric port"
echo ""

# -------------------------------------------------------
echo "[9] Unknown flag"
# -------------------------------------------------------
set +e
OUTPUT=$("$GENERATOR" --domain foo.com --email a@b.com --bogus 2>&1)
RC=$?
set -e
assert_exit_code "$RC" 1 "exits 1 for unknown flag"
assert_contains "$OUTPUT" "Error: unknown option: --bogus" "unknown option error"
echo ""

# -------------------------------------------------------
echo "[10] --help flag"
# -------------------------------------------------------
set +e
OUTPUT=$("$GENERATOR" --help 2>&1)
RC=$?
set -e
assert_exit_code "$RC" 0 "exits 0 for --help"
assert_contains "$OUTPUT" "Usage:" "help contains Usage"
assert_contains "$OUTPUT" "--domain" "help mentions --domain"
assert_contains "$OUTPUT" "--email" "help mentions --email"
assert_contains "$OUTPUT" "--port" "help mentions --port"
echo ""

# -------------------------------------------------------
echo "[11] YAML structure sanity"
# -------------------------------------------------------
OUTPUT=$("$GENERATOR" --domain y.ml --email z@y.ml --port 5000 2>&1)
assert_contains "$OUTPUT" "services:" "has services key"
assert_contains "$OUTPUT" "nginx-proxy:" "has nginx-proxy service"
assert_contains "$OUTPUT" "acme-companion:" "has acme-companion service"
assert_contains "$OUTPUT" "frontend:" "has frontend service"
assert_contains "$OUTPUT" "volumes:" "has volumes key"
assert_contains "$OUTPUT" "nginxproxy/nginx-proxy" "uses correct nginx-proxy image"
assert_contains "$OUTPUT" "nginxproxy/acme-companion" "uses correct acme-companion image"
assert_contains "$OUTPUT" "nginx:alpine" "uses nginx:alpine for frontend"
assert_contains "$OUTPUT" "volumes_from:" "acme-companion uses volumes_from"
assert_contains "$OUTPUT" "/var/run/docker.sock" "docker socket is mounted"
echo ""

# -------------------------------------------------------
echo "[12] Header comments include parameters"
# -------------------------------------------------------
OUTPUT=$("$GENERATOR" --domain hdr.io --email h@hdr.io --port 9090 2>&1)
assert_contains "$OUTPUT" "Domain : hdr.io" "header shows domain"
assert_contains "$OUTPUT" "Email  : h@hdr.io" "header shows email"
assert_contains "$OUTPUT" "Port   : 9090" "header shows port"
echo ""

# -------------------------------------------------------
echo "=== Results: $PASS passed, $FAIL failed ==="
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
