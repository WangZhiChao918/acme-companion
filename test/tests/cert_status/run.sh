#!/bin/bash

## Test for cert_status output modes (text and --json).

if [[ -z $GITHUB_ACTIONS ]]; then
  le_container_name="$(basename "${0%/*}")_$(date "+%Y-%m-%d_%H.%M.%S")"
else
  le_container_name="$(basename "${0%/*}")"
fi
run_le_container "${1:?}" "$le_container_name"

# Create the $domains array from comma separated domains in TEST_DOMAINS.
IFS=',' read -r -a domains <<< "$TEST_DOMAINS"

# Cleanup function with EXIT trap
function cleanup {
  # Remove any remaining Nginx container(s) silently.
  for domain in "${domains[@]}"; do
    docker rm --force "$domain" &> /dev/null
  done
  # Cleanup the files created by this run of the test to avoid foiling following test(s).
  docker exec "$le_container_name" /app/cleanup_test_artifacts
  # Stop the LE container
  docker stop "$le_container_name" > /dev/null
}
trap cleanup EXIT

# Run a separate nginx container for the first domain.
run_nginx_container --hosts "${domains[0]}"

# Wait for the certificate symlink to appear.
wait_for_symlink "${domains[0]}" "$le_container_name" "./${domains[0]}/fullchain.pem"

###############################################################################
# 1. Verify default text output
###############################################################################
text_output="$(docker exec "$le_container_name" /app/cert_status)"

if ! grep -q 'Certificate status' <<< "$text_output"; then
  echo "cert_status text output missing header."
fi

if ! grep -q "${domains[0]}" <<< "$text_output"; then
  echo "cert_status text output missing domain ${domains[0]}."
fi

###############################################################################
# 2. Verify --json output structure and values
###############################################################################
json_output="$(docker exec "$le_container_name" /app/cert_status --json)"

# Validate that the output is valid JSON.
if ! echo "$json_output" | jq empty 2>/dev/null; then
  echo "cert_status --json output is not valid JSON."
  echo "$json_output"
  exit 1
fi

# Must be a non-empty array.
entry_count="$(echo "$json_output" | jq 'length')"
if [[ "$entry_count" -eq 0 ]]; then
  echo "cert_status --json returned an empty array."
  exit 1
fi

# Find the entry whose domains array contains the test domain.
test_domain="${domains[0]}"
entry="$(echo "$json_output" | jq --arg d "$test_domain" '.[] | select(.domains[] == $d)' | head -n 50)"

if [[ -z "$entry" ]]; then
  echo "cert_status --json: no entry found for domain $test_domain."
  echo "$json_output"
  exit 1
fi

# Required fields must be present.
for field in domains cert_path expiry remaining_days issuer needs_renewal status; do
  if ! echo "$entry" | jq -e "has(\"$field\")" >/dev/null 2>&1; then
    echo "cert_status --json: missing field '$field' for $test_domain."
  fi
done

# `domains` must be an array containing the test domain.
if ! echo "$entry" | jq -e '.domains | type == "array"' >/dev/null 2>&1; then
  echo "cert_status --json: 'domains' is not an array."
fi

if ! echo "$entry" | jq -e --arg d "$test_domain" '.domains | index($d) != null' >/dev/null 2>&1; then
  echo "cert_status --json: 'domains' does not contain $test_domain."
fi

# `cert_path` must be a non-empty string ending with fullchain.pem.
cert_path="$(echo "$entry" | jq -r '.cert_path')"
if [[ -z "$cert_path" ]] || [[ "$cert_path" != *fullchain.pem ]]; then
  echo "cert_status --json: unexpected cert_path '$cert_path'."
fi

# `remaining_days` must be a positive integer for a freshly issued certificate.
remaining_days="$(echo "$entry" | jq -r '.remaining_days')"
if [[ "$remaining_days" -le 0 ]] 2>/dev/null; then
  echo "cert_status --json: remaining_days ($remaining_days) should be positive for a fresh cert."
fi

# `needs_renewal` must be false for a freshly issued certificate (default 60-day threshold).
needs_renewal="$(echo "$entry" | jq -r '.needs_renewal')"
if [[ "$needs_renewal" != "false" ]]; then
  echo "cert_status --json: needs_renewal should be false for a fresh cert (got $needs_renewal)."
fi

# `status` must be "valid".
status="$(echo "$entry" | jq -r '.status')"
if [[ "$status" != "valid" ]]; then
  echo "cert_status --json: status should be 'valid' (got '$status')."
fi

# `issuer` must be a non-empty string.
issuer="$(echo "$entry" | jq -r '.issuer')"
if [[ -z "$issuer" ]] || [[ "$issuer" == "null" ]]; then
  echo "cert_status --json: issuer is empty or null."
fi

###############################################################################
# 3. Verify --json works with no certificates (empty certs directory)
###############################################################################
# Remove the certificate directory temporarily to test empty output.
docker exec "$le_container_name" bash -c "
  mv /etc/nginx/certs/${domains[0]} /tmp/_cert_backup && \
  rm -f /etc/nginx/certs/${domains[0]}.crt /etc/nginx/certs/${domains[0]}.key
"

empty_json="$(docker exec "$le_container_name" /app/cert_status --json)"
if [[ "$empty_json" != "[]" ]]; then
  echo "cert_status --json: expected '[]' when no certs, got: $empty_json"
fi

# Restore the certificate directory.
docker exec "$le_container_name" bash -c "
  mv /tmp/_cert_backup /etc/nginx/certs/${domains[0]} && \
  cd /etc/nginx/certs && ln -sf ./${domains[0]}/fullchain.pem ./${domains[0]}.crt && \
  ln -sf ./${domains[0]}/key.pem ./${domains[0]}.key
"

###############################################################################
# 4. Verify --json respects ACME_RENEW_AFTER threshold
###############################################################################
# Re-run with a very large renewal threshold so that needs_renewal becomes true.
renew_json="$(docker exec "$le_container_name" env ACME_RENEW_AFTER=9999 /app/cert_status --json)"
renew_entry="$(echo "$renew_json" | jq --arg d "$test_domain" '.[] | select(.domains[] == $d)' | head -n 50)"
renew_flag="$(echo "$renew_entry" | jq -r '.needs_renewal')"

if [[ "$renew_flag" != "true" ]]; then
  echo "cert_status --json: needs_renewal should be true with ACME_RENEW_AFTER=9999 (got $renew_flag)."
fi

# Stop the Nginx container silently.
docker stop "${domains[0]}" > /dev/null
