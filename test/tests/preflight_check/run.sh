#!/bin/bash

## Preflight-check integration test.
##
## Spins up three containers that represent common mis-configuration
## scenarios and one correct container, then validates that the
## preflight_check.sh script reports the expected warnings.
##
##   1. missing-host     -- exposes port 80 but has no VIRTUAL_HOST / LETSENCRYPT_HOST
##   2. port-mismatch    -- VIRTUAL_PORT=8080 but only port 80 is exposed
##   3. correct          -- fully correct configuration
##
## The test passes (exit 0, no output) when all assertions hold.

set -e

label="com.github.nginx-proxy.acme-companion.preflight-test"

container_missing_host="preflight-missing-host"
container_port_mismatch="preflight-port-mismatch"
container_correct="preflight-correct"

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------
function cleanup {
    docker rm --force \
        "$container_missing_host" \
        "$container_port_mismatch" \
        "$container_correct" \
        &> /dev/null || true
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 1. Container that exposes port 80 (a common web port) but has neither
#    VIRTUAL_HOST nor LETSENCRYPT_HOST.
# ---------------------------------------------------------------------------
docker run --rm -d \
    --name "$container_missing_host" \
    --label "$label" \
    --expose 80 \
    nginx:alpine > /dev/null

# ---------------------------------------------------------------------------
# 2. Container with VIRTUAL_PORT set to 8080 while the only exposed port
#    is 80 -- a classic port-mismatch.
# ---------------------------------------------------------------------------
docker run --rm -d \
    --name "$container_port_mismatch" \
    --label "$label" \
    -e "VIRTUAL_HOST=mismatch.example.com" \
    -e "LETSENCRYPT_HOST=mismatch.example.com" \
    -e "VIRTUAL_PORT=8080" \
    --expose 80 \
    nginx:alpine > /dev/null

# ---------------------------------------------------------------------------
# 3. Correctly configured container -- should produce an OK line, not a WARN.
# ---------------------------------------------------------------------------
docker run --rm -d \
    --name "$container_correct" \
    --label "$label" \
    -e "VIRTUAL_HOST=correct.example.com" \
    -e "LETSENCRYPT_HOST=correct.example.com" \
    -e "VIRTUAL_PORT=80" \
    --expose 80 \
    nginx:alpine > /dev/null

# ---------------------------------------------------------------------------
# Run the preflight check (uses the acme-companion image, mounts Docker socket)
# ---------------------------------------------------------------------------
output="$(docker run --rm \
    -v /var/run/docker.sock:/var/run/docker.sock:ro \
    "$1" \
    /app/preflight_check.sh --label "$label" 2>&1)" || true

# ---------------------------------------------------------------------------
# Validate output
# ---------------------------------------------------------------------------
test_failed=0

# --- Scenario 1: missing host ---
if ! echo "$output" | grep -q "WARN ${container_missing_host}"; then
    echo "FAIL: expected WARN for container '$container_missing_host'"
    test_failed=1
fi

if ! echo "$output" | grep -q "missing VIRTUAL_HOST"; then
    echo "FAIL: expected 'missing VIRTUAL_HOST' in output"
    test_failed=1
fi

if ! echo "$output" | grep -q "missing LETSENCRYPT_HOST"; then
    echo "FAIL: expected 'missing LETSENCRYPT_HOST' in output"
    test_failed=1
fi

# --- Scenario 2: port mismatch ---
if ! echo "$output" | grep -q "WARN ${container_port_mismatch}"; then
    echo "FAIL: expected WARN for container '$container_port_mismatch'"
    test_failed=1
fi

if ! echo "$output" | grep -q "VIRTUAL_PORT=8080 does not match exposed ports"; then
    echo "FAIL: expected port-mismatch message for '$container_port_mismatch'"
    test_failed=1
fi

# --- Scenario 3: correct configuration ---
if echo "$output" | grep -q "WARN ${container_correct}"; then
    echo "FAIL: unexpected WARN for correctly configured container '$container_correct'"
    test_failed=1
fi

if ! echo "$output" | grep -q "OK.*${container_correct}"; then
    echo "FAIL: expected OK for container '$container_correct'"
    test_failed=1
fi

# --- Dump output on failure for debugging ---
if [[ "$test_failed" -ne 0 ]]; then
    echo ""
    echo "Preflight check output:"
    echo "-----------------------"
    echo "$output"
    echo "-----------------------"
    exit 1
fi

exit 0
