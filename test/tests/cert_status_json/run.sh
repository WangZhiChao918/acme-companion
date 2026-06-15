#!/bin/bash

## Test for the cert_status --json output mode and the get_cert_info_json
## function it relies on (defined in functions.sh).
##
## The test generates two self-signed certificates with known properties
## (a long lived one and a soon to expire one), then checks that both the
## get_cert_info_json function and the cert_status --json command return the
## expected structured data. It also verifies that the default text output of
## cert_status is left unchanged.
##
## On success this script prints nothing: every assertion only emits output
## when it fails, which the test harness interprets as a failure.

if [[ -z $GITHUB_ACTIONS ]]; then
  le_container_name="$(basename "${0%/*}")_$(date "+%Y-%m-%d_%H.%M.%S")"
else
  le_container_name="$(basename "${0%/*}")"
fi
run_le_container "${1:?}" "$le_container_name"

# Paths of the two test certificates created inside the container.
valid_dir='/etc/nginx/certs/json-valid.example.com'
expiring_dir='/etc/nginx/certs/json-expiring.example.com'
valid_cert="$valid_dir/fullchain.pem"
expiring_cert="$expiring_dir/fullchain.pem"

# Cleanup function with EXIT trap
function cleanup {
  # Remove the certificates created by this test to avoid foiling following test(s).
  docker exec "$le_container_name" rm -rf "$valid_dir" "$expiring_dir" &> /dev/null
  # Stop the LE container
  docker stop "$le_container_name" > /dev/null
}
trap cleanup EXIT

# Wait for the companion container to be running before exec'ing into it.
timeout="$(( $(date +%s) + 60 ))"
until [[ "$(docker inspect -f '{{.State.Running}}' "$le_container_name" 2>/dev/null)" == "true" ]]; do
  if [[ "$(date +%s)" -gt "$timeout" ]]; then
    echo "The companion container did not start under one minute, timing out."
    exit 1
  fi
  sleep 0.2
done

# Track assertion failures. Any failure prints a message (making the harness
# fail the test) but we keep going so every problem is reported at once.
fails=0

# Run get_cert_info_json against a certificate path inside the container.
function get_info {
  docker exec "$le_container_name" bash -c "source /app/functions.sh; get_cert_info_json '${1:?}'"
}

# Evaluate a jq filter (raw output) against JSON passed on stdin, inside the container.
function jqr {
  docker exec -i "$le_container_name" jq -r "${1:?}"
}

function assert_eq {
  local actual="$1" expected="$2" msg="$3"
  if [[ "$actual" != "$expected" ]]; then
    echo "FAIL: $msg (expected '$expected', got '$actual')"
    fails=$(( fails + 1 ))
  fi
}

# Assert that an integer value is within an inclusive range.
function assert_range {
  local value="$1" min="$2" max="$3" msg="$4"
  if ! [[ "$value" =~ ^-?[0-9]+$ ]] || (( value < min || value > max )); then
    echo "FAIL: $msg (expected ${min}..${max}, got '$value')"
    fails=$(( fails + 1 ))
  fi
}

# Generate a long lived certificate (100 days) with a SAN holding two domains.
docker exec "$le_container_name" mkdir -p "$valid_dir"
docker exec "$le_container_name" bash -c \
  "openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout '$valid_dir/key.pem' -out '$valid_cert' -days 100 \
    -subj '/CN=json-valid.example.com' \
    -addext 'subjectAltName=DNS:json-valid.example.com,DNS:www.json-valid.example.com' \
    2> /dev/null"

# Generate a soon to expire certificate (10 days, below the 60 days default threshold).
docker exec "$le_container_name" mkdir -p "$expiring_dir"
docker exec "$le_container_name" bash -c \
  "openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout '$expiring_dir/key.pem' -out '$expiring_cert' -days 10 \
    -subj '/CN=json-expiring.example.com' \
    -addext 'subjectAltName=DNS:json-expiring.example.com' \
    2> /dev/null"

now="$(date +%s)"

### get_cert_info_json on the long lived certificate ###
valid_json="$(get_info "$valid_cert")"

if ! printf '%s' "$valid_json" | jqr 'type == "object"' | grep -q '^true$'; then
  echo "FAIL: get_cert_info_json did not return a JSON object for the long lived cert:"
  echo "$valid_json"
  fails=$(( fails + 1 ))
fi

assert_eq "$(printf '%s' "$valid_json" | jqr '.cert_path')" "$valid_cert" \
  "long lived cert: cert_path"
assert_eq "$(printf '%s' "$valid_json" | jqr '.subject')" 'json-valid.example.com' \
  "long lived cert: subject"
assert_eq "$(printf '%s' "$valid_json" | jqr '.issuer')" 'json-valid.example.com' \
  "long lived cert: issuer (self-signed CN)"
assert_eq "$(printf '%s' "$valid_json" | jqr '.domains | length')" '2' \
  "long lived cert: SAN domain count"
assert_eq "$(printf '%s' "$valid_json" | jqr '.domains | index("json-valid.example.com") != null')" 'true' \
  "long lived cert: domains include subject"
assert_eq "$(printf '%s' "$valid_json" | jqr '.domains | index("www.json-valid.example.com") != null')" 'true' \
  "long lived cert: domains include SAN entry"
assert_eq "$(printf '%s' "$valid_json" | jqr '.needs_renewal')" 'false' \
  "long lived cert: needs_renewal is false"
assert_eq "$(printf '%s' "$valid_json" | jqr '(.expiration | length) > 0')" 'true' \
  "long lived cert: expiration is not empty"
assert_eq "$(printf '%s' "$valid_json" | jqr ".expiration_timestamp > $now")" 'true' \
  "long lived cert: expiration_timestamp is in the future"
assert_range "$(printf '%s' "$valid_json" | jqr '.days_remaining')" 98 100 \
  "long lived cert: days_remaining is about 100"

### get_cert_info_json on the soon to expire certificate ###
expiring_json="$(get_info "$expiring_cert")"

assert_eq "$(printf '%s' "$expiring_json" | jqr '.subject')" 'json-expiring.example.com' \
  "expiring cert: subject"
assert_eq "$(printf '%s' "$expiring_json" | jqr '.needs_renewal')" 'true' \
  "expiring cert: needs_renewal is true"
assert_range "$(printf '%s' "$expiring_json" | jqr '.days_remaining')" 8 10 \
  "expiring cert: days_remaining is about 10"

### cert_status --json end to end ###
status_json="$(docker exec "$le_container_name" /app/cert_status --json)"

if ! printf '%s' "$status_json" | docker exec -i "$le_container_name" jq -e . > /dev/null 2>&1; then
  echo "FAIL: cert_status --json did not produce valid JSON:"
  echo "$status_json"
  fails=$(( fails + 1 ))
fi

assert_eq "$(printf '%s' "$status_json" | jqr 'type')" 'array' \
  "cert_status --json returns a JSON array"
assert_eq "$(printf '%s' "$status_json" | jqr "[.[].cert_path] | index(\"$valid_cert\") != null")" 'true' \
  "cert_status --json includes the long lived cert"
assert_eq "$(printf '%s' "$status_json" | jqr "[.[].cert_path] | index(\"$expiring_cert\") != null")" 'true' \
  "cert_status --json includes the expiring cert"
assert_eq "$(printf '%s' "$status_json" | jqr ".[] | select(.cert_path == \"$expiring_cert\") | .needs_renewal")" 'true' \
  "cert_status --json: expiring cert flagged for renewal"

### Default text output must remain unchanged ###
text_output="$(docker exec "$le_container_name" /app/cert_status)"

if ! grep -q '##### Certificate status #####' <<< "$text_output"; then
  echo "FAIL: default cert_status output is missing the text header:"
  echo "$text_output"
  fails=$(( fails + 1 ))
fi
if ! grep -q 'json-valid.example.com' <<< "$text_output"; then
  echo "FAIL: default cert_status output does not mention the long lived cert domain:"
  echo "$text_output"
  fails=$(( fails + 1 ))
fi

### An unknown argument must be rejected ###
if docker exec "$le_container_name" /app/cert_status --not-a-flag > /dev/null 2>&1; then
  echo "FAIL: cert_status accepted an unknown argument instead of exiting with an error."
  fails=$(( fails + 1 ))
fi

if [[ "$fails" -gt 0 ]]; then
  echo "$fails assertion(s) failed in cert_status_json test."
fi
