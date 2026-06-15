#!/bin/bash

## Test for the preflight check helper (check_container_proxy_config).
##
## Spins up three plain nginx containers covering the three configuration
## states, then runs check_container_proxy_config from inside the companion
## image (which has access to the Docker socket) and asserts its output and
## return code. No ACME CA (Pebble/Boulder) is required.

missing_host='preflight-missing-host'
port_mismatch='preflight-port-mismatch'
correct='preflight-correct'

image="$1"

# Cleanup function with EXIT trap
function cleanup {
  docker rm --force \
    "$missing_host" \
    "$port_mismatch" \
    "$correct" \
    &> /dev/null
}
trap cleanup EXIT

# nginx:alpine exposes TCP port 80 only.

# 1. Missing VIRTUAL_HOST: only LETSENCRYPT_HOST is set.
docker run --rm -d \
  --name "$missing_host" \
  -e "LETSENCRYPT_HOST=missing.example.test" \
  --label com.github.nginx-proxy.acme-companion.test-suite \
  nginx:alpine > /dev/null

# 2. Port mismatch: VIRTUAL_PORT points to a port that is not exposed (80 is).
docker run --rm -d \
  --name "$port_mismatch" \
  -e "VIRTUAL_HOST=port.example.test" \
  -e "LETSENCRYPT_HOST=port.example.test" \
  -e "VIRTUAL_PORT=8080" \
  --label com.github.nginx-proxy.acme-companion.test-suite \
  nginx:alpine > /dev/null

# 3. Correct configuration: VIRTUAL_HOST + LETSENCRYPT_HOST, port 80 exposed,
#    no VIRTUAL_PORT.
docker run --rm -d \
  --name "$correct" \
  -e "VIRTUAL_HOST=ok.example.test" \
  -e "LETSENCRYPT_HOST=ok.example.test" \
  --label com.github.nginx-proxy.acme-companion.test-suite \
  nginx:alpine > /dev/null

# Run check_container_proxy_config inside the companion image against the
# target container, printing the issues followed by a final "rc=<code>" line.
# The entrypoint is bypassed so only the function output is captured.
function run_check {
  local target="$1"
  docker run --rm \
    -v /var/run/docker.sock:/var/run/docker.sock:ro \
    --entrypoint bash \
    "$image" \
    -c "source /app/functions.sh; check_container_proxy_config '$target'; echo \"rc=\$?\""
}

result=0

# Scenario 1: missing host -> expect a VIRTUAL_HOST issue and rc=1.
out="$(run_check "$missing_host")"
if ! grep -q 'VIRTUAL_HOST' <<< "$out" || ! grep -qx 'rc=1' <<< "$out"; then
  echo "FAIL (missing host): expected a VIRTUAL_HOST issue and rc=1, got:"
  echo "$out"
  result=1
fi

# Scenario 2: port mismatch -> expect a VIRTUAL_PORT issue and rc=1.
out="$(run_check "$port_mismatch")"
if ! grep -q 'VIRTUAL_PORT' <<< "$out" || ! grep -qx 'rc=1' <<< "$out"; then
  echo "FAIL (port mismatch): expected a VIRTUAL_PORT issue and rc=1, got:"
  echo "$out"
  result=1
fi

# Scenario 3: correct config -> expect no issues and rc=0.
out="$(run_check "$correct")"
reported_issues="$(grep -v '^rc=' <<< "$out")"
if [[ -n "$reported_issues" ]] || ! grep -qx 'rc=0' <<< "$out"; then
  echo "FAIL (correct config): expected no issues and rc=0, got:"
  echo "$out"
  result=1
fi

exit "$result"
