#!/bin/bash
#
# Unit test for app/generate_compose_example.
#
# Self-contained and Docker-free: it runs the generator with various inputs
# and asserts on its stdout/stderr and exit status. Run it directly with:
#
#   bash test/unit/generate_compose_example.sh

set -u

dir="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
script="$dir/../../app/generate_compose_example"

failures=0
checks=0

# assert_contains <haystack> <needle> <description>
assert_contains() {
  checks=$((checks + 1))
  if [[ "$1" != *"$2"* ]]; then
    failures=$((failures + 1))
    echo "FAIL: $3"
    echo "      expected output to contain: $2"
  fi
}

# assert_status <expected> <actual> <description>
assert_status() {
  checks=$((checks + 1))
  if [[ "$1" != "$2" ]]; then
    failures=$((failures + 1))
    echo "FAIL: $3"
    echo "      expected exit status $1 but got $2"
  fi
}

# Sanity: the generator must exist.
if [[ ! -f "$script" ]]; then
  echo "FAIL: generator not found at $script"
  exit 1
fi

# --- Case 1: full valid invocation -----------------------------------------
output="$(bash "$script" -d example.com -e admin@example.com -p 8080 2>&1)"
status=$?
assert_status 0 "$status" "full invocation exits 0"
assert_contains "$output" "VIRTUAL_HOST=example.com"        "frontend VIRTUAL_HOST is set"
assert_contains "$output" "VIRTUAL_PORT=8080"               "frontend VIRTUAL_PORT matches -p"
assert_contains "$output" "LETSENCRYPT_HOST=example.com"    "frontend LETSENCRYPT_HOST is set"
assert_contains "$output" "DEFAULT_EMAIL=admin@example.com" "acme DEFAULT_EMAIL is set"
assert_contains "$output" 'expose:'                         "frontend exposes a port"
assert_contains "$output" '- "8080"'                        "frontend exposes the requested port"
assert_contains "$output" "image: nginxproxy/nginx-proxy"      "nginx-proxy service present"
assert_contains "$output" "image: nginxproxy/acme-companion"   "acme-companion service present"
assert_contains "$output" "volumes_from"                    "acme-companion reuses nginx-proxy volumes"
assert_contains "$output" "certs:/etc/nginx/certs:rw"       "acme-companion mounts certs read-write"
assert_contains "$output" "certs:/etc/nginx/certs:ro"       "nginx-proxy mounts certs read-only"

# --- Case 2: default port --------------------------------------------------
output="$(bash "$script" -d site.test -e me@site.test 2>&1)"
status=$?
assert_status 0 "$status" "invocation without -p exits 0"
assert_contains "$output" "VIRTUAL_PORT=80" "port defaults to 80"

# --- Case 3: long flags ----------------------------------------------------
output="$(bash "$script" --domain app.example --email ops@app.example --port 3000 2>&1)"
status=$?
assert_status 0 "$status" "long flags exit 0"
assert_contains "$output" "VIRTUAL_HOST=app.example" "long --domain honored"
assert_contains "$output" "VIRTUAL_PORT=3000"        "long --port honored"

# --- Case 4: missing email -------------------------------------------------
output="$(bash "$script" -d example.com 2>&1)"
status=$?
assert_status 1 "$status" "missing email exits 1"
assert_contains "$output" "email is required" "missing email reports a clear error"

# --- Case 5: missing domain ------------------------------------------------
output="$(bash "$script" -e a@b.c 2>&1)"
status=$?
assert_status 1 "$status" "missing domain exits 1"
assert_contains "$output" "domain is required" "missing domain reports a clear error"

# --- Case 6: non-numeric port ----------------------------------------------
output="$(bash "$script" -d a.b -e a@b.c -p abc 2>&1)"
status=$?
assert_status 1 "$status" "non-numeric port exits 1"
assert_contains "$output" "port must be an integer" "non-numeric port reports a clear error"

# --- Case 7: out-of-range port ---------------------------------------------
output="$(bash "$script" -d a.b -e a@b.c -p 70000 2>&1)"
status=$?
assert_status 1 "$status" "out-of-range port exits 1"

# --- Case 8: unknown argument ----------------------------------------------
output="$(bash "$script" --bogus 2>&1)"
status=$?
assert_status 1 "$status" "unknown argument exits 1"
assert_contains "$output" "unknown argument" "unknown argument reports a clear error"

# --- Case 9: help ----------------------------------------------------------
output="$(bash "$script" -h 2>&1)"
status=$?
assert_status 0 "$status" "help exits 0"
assert_contains "$output" "Usage:" "help prints usage"

# --- Summary ---------------------------------------------------------------
if [[ "$failures" -gt 0 ]]; then
  echo "$failures of $checks checks failed."
  exit 1
fi
echo "All $checks checks passed."
