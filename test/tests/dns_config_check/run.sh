#!/bin/bash

## Test for DNS-01 configuration diagnostic (check_dns_config).
##
## This test validates the local configuration check script that verifies
## DNS provider environment variables. It does NOT call any external DNS API.

image="${1:?}"

# Helper: run check_dns_config inside the test image with given env vars.
# Usage: run_dns_check "KEY1=val1" "KEY2=val2" ...
# Captures stdout+stderr in $dns_check_output and exit code in $dns_check_rc.
function run_dns_check {
  local -a env_args=()
  for pair in "$@"; do
    env_args+=(--env "$pair")
  done

  # shellcheck disable=SC2016
  dns_check_output="$(docker run --rm \
    --entrypoint /bin/bash \
    "${env_args[@]}" \
    "$image" \
    -c 'source /app/functions.sh && source /app/check_dns_config --source-only && check_dns_config' 2>&1)"
  dns_check_rc=$?
}

# -----------------------------------------------------------------------
# Test 1: No ACMESH_DNS_API_CONFIG → should fail
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG="
if [[ $dns_check_rc -eq 0 ]]; then
  echo "Test 1 failed: expected non-zero exit code when ACMESH_DNS_API_CONFIG is not set."
fi
if ! grep -q "ACMESH_DNS_API_CONFIG is not set" <<< "$dns_check_output"; then
  echo "Test 1 failed: expected 'ACMESH_DNS_API_CONFIG is not set' in output."
fi

# -----------------------------------------------------------------------
# Test 2: Config set but DNS_API key is missing → should fail
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=CF_Key: somevalue"
if [[ $dns_check_rc -eq 0 ]]; then
  echo "Test 2 failed: expected non-zero exit code when DNS_API is missing."
fi
if ! grep -q "DNS_API property is missing" <<< "$dns_check_output"; then
  echo "Test 2 failed: expected 'DNS_API property is missing' in output."
fi

# -----------------------------------------------------------------------
# Test 3: dns_cf with missing CF_Key → should fail
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_cf
CF_Email: test@example.com"
if [[ $dns_check_rc -eq 0 ]]; then
  echo "Test 3 failed: expected non-zero exit code when CF_Key is missing for dns_cf."
fi
if ! grep -q "\[MISSING\] CF_Key" <<< "$dns_check_output"; then
  echo "Test 3 failed: expected '[MISSING] CF_Key' in output."
fi
if ! grep -q "\[OK\] CF_Email" <<< "$dns_check_output"; then
  echo "Test 3 failed: expected '[OK] CF_Email' in output."
fi

# -----------------------------------------------------------------------
# Test 4: dns_cf with all required vars → should pass
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_cf
CF_Key: mykey123
CF_Email: test@example.com"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 4 failed: expected exit code 0 when all dns_cf vars are set."
  echo "Output: $dns_check_output"
fi
if ! grep -q "Result: OK" <<< "$dns_check_output"; then
  echo "Test 4 failed: expected 'Result: OK' in output."
fi

# -----------------------------------------------------------------------
# Test 5: dns_cf with CF_Token (alternative credential group) → should pass
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_cf
CF_Token: mytoken123"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 5 failed: expected exit code 0 when CF_Token is set (alternative group)."
  echo "Output: $dns_check_output"
fi
if ! grep -q "\[OK\] CF_Token" <<< "$dns_check_output"; then
  echo "Test 5 failed: expected '[OK] CF_Token' in output."
fi

# -----------------------------------------------------------------------
# Test 6: Unknown provider → should succeed with warning
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_foobar"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 6 failed: expected exit code 0 for unknown provider (warning only)."
fi
if ! grep -q "not in the list of known DNS providers" <<< "$dns_check_output"; then
  echo "Test 6 failed: expected 'not in the list of known DNS providers' warning."
fi
if ! grep -q "dnsapi" <<< "$dns_check_output"; then
  echo "Test 6 failed: expected dnsapi documentation link in output."
fi

# -----------------------------------------------------------------------
# Test 7: Invalid DNS_SLEEP → should succeed with warning
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_hetzner
HETZNER_Token: tok123
DNS_SLEEP: notanumber"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 7 failed: expected exit code 0 with invalid DNS_SLEEP (warning only)."
fi
if ! grep -q "WARNING: expected a positive integer" <<< "$dns_check_output"; then
  echo "Test 7 failed: expected 'WARNING: expected a positive integer' for DNS_SLEEP."
fi

# -----------------------------------------------------------------------
# Test 8: Valid DNS_SLEEP → should pass without DNS_SLEEP warning
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_hetzner
HETZNER_Token: tok123
DNS_SLEEP: 600"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 8 failed: expected exit code 0 with valid DNS_SLEEP."
fi
if grep -q "WARNING" <<< "$dns_check_output"; then
  echo "Test 8 failed: did not expect DNS_SLEEP warning for valid integer."
fi
if ! grep -q "DNS_SLEEP: 600 (OK)" <<< "$dns_check_output"; then
  echo "Test 8 failed: expected 'DNS_SLEEP: 600 (OK)' in output."
fi

# -----------------------------------------------------------------------
# Test 9: dns_aws with all required vars → should pass
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_aws
AWS_ACCESS_KEY_ID: AKID123
AWS_SECRET_ACCESS_KEY: secret456"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 9 failed: expected exit code 0 when all dns_aws vars are set."
  echo "Output: $dns_check_output"
fi
if ! grep -q "dns_aws (Amazon Route 53)" <<< "$dns_check_output"; then
  echo "Test 9 failed: expected 'dns_aws (Amazon Route 53)' provider name."
fi

# -----------------------------------------------------------------------
# Test 10: Documentation link present in output → should always contain docs
# -----------------------------------------------------------------------
run_dns_check "ACMESH_DNS_API_CONFIG=DNS_API: dns_dgon
DO_API_KEY: mytoken"
if [[ $dns_check_rc -ne 0 ]]; then
  echo "Test 10 failed: expected exit code 0 for valid dns_dgon config."
fi
if ! grep -q "github.com/acmesh-official/acme.sh" <<< "$dns_check_output"; then
  echo "Test 10 failed: expected acme.sh documentation link in output."
fi
if ! grep -q "Let's-Encrypt-and-ACME.md" <<< "$dns_check_output"; then
  echo "Test 10 failed: expected reference to Let's-Encrypt-and-ACME.md in output."
fi
