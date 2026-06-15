#!/bin/bash

## Test for the hooks of acme.sh with context environment variables

# Default hooks: dump env vars and create marker files
default_pre_hook_file="/tmp/default_prehook"
default_pre_hook_env="/tmp/default_prehook_env"
default_pre_hook_command="env | grep ^ACME_ | sort > $default_pre_hook_env && touch $default_pre_hook_file"
default_post_hook_file="/tmp/default_posthook"
default_post_hook_env="/tmp/default_posthook_env"
default_post_hook_command="env | grep ^ACME_ | sort > $default_post_hook_env && touch $default_post_hook_file"

# Per-container hooks: dump env vars and create marker files
percontainer_pre_hook_file="/tmp/percontainer_prehook"
percontainer_pre_hook_env="/tmp/percontainer_prehook_env"
percontainer_pre_hook_command="env | grep ^ACME_ | sort > $percontainer_pre_hook_env && touch $percontainer_pre_hook_file"
percontainer_post_hook_file="/tmp/percontainer_posthook"
percontainer_post_hook_env="/tmp/percontainer_posthook_env"
percontainer_post_hook_command="env | grep ^ACME_ | sort > $percontainer_post_hook_env && touch $percontainer_post_hook_file"

if [[ -z $GITHUB_ACTIONS ]]; then
  le_container_name="$(basename "${0%/*}")_$(date "+%Y-%m-%d_%H.%M.%S")"
else
  le_container_name="$(basename "${0%/*}")"
fi
run_le_container "${1:?}" "$le_container_name" \
  --cli-args "--env ACME_PRE_HOOK=$default_pre_hook_command" \
  --cli-args "--env ACME_POST_HOOK=$default_post_hook_command"

# Create the $domains array from comma separated domains in TEST_DOMAINS.
IFS=',' read -r -a domains <<< "$TEST_DOMAINS"

# Cleanup function with EXIT trap
function cleanup {
  # Remove the Nginx container silently.
  docker rm --force "${domains[0]}" &> /dev/null
  docker rm --force "${domains[1]}" &> /dev/null
  # Cleanup the files created by this run of the test to avoid foiling following test(s).
  docker exec "$le_container_name" /app/cleanup_test_artifacts
  # Stop the LE container
  docker stop "$le_container_name" > /dev/null
}
trap cleanup EXIT

container_email="contact@${domains[0]}"

# Run an nginx container for ${domains[0]} with LETSENCRYPT_EMAIL set (uses default hooks).
run_nginx_container --hosts "${domains[0]}" \
  --cli-args "--env LETSENCRYPT_EMAIL=${container_email}"

# Run an nginx container for ${domains[1]} with LETSENCRYPT_EMAIL, ACME_PRE_HOOK and ACME_POST_HOOK set.
run_nginx_container --hosts "${domains[1]}" \
  --cli-args "--env LETSENCRYPT_EMAIL=${container_email}" \
  --cli-args "--env ACME_PRE_HOOK=$percontainer_pre_hook_command" \
  --cli-args "--env ACME_POST_HOOK=$percontainer_post_hook_command"

# Wait for a symlink at /etc/nginx/certs/${domains[0]}.crt
wait_for_symlink "${domains[0]}" "$le_container_name"

# --- Default hooks tests (domains[0]) ---

# Check if the default pre-hook action was performed
if docker exec "$le_container_name" [[ ! -f "$default_pre_hook_file" ]]; then
  echo "Default prehook action failed"
fi

# Check if the default post-hook action was performed
if docker exec "$le_container_name" [[ ! -f "$default_post_hook_file" ]]; then
  echo "Default posthook action failed"
fi

# Verify default pre-hook env vars
if docker exec "$le_container_name" [[ ! -f "$default_pre_hook_env" ]]; then
  echo "Default prehook env file was not created"
else
  default_pre_env="$(docker exec "$le_container_name" cat "$default_pre_hook_env")"

  if ! echo "$default_pre_env" | grep -q "^ACME_DOMAINS=.*${domains[0]}"; then
    echo "Default prehook ACME_DOMAINS does not contain ${domains[0]}"
  fi
  if ! echo "$default_pre_env" | grep -q "^ACME_BASE_DOMAIN=${domains[0]}"; then
    echo "Default prehook ACME_BASE_DOMAIN is not ${domains[0]}"
  fi
  if ! echo "$default_pre_env" | grep -q "^ACME_CERT_PATH="; then
    echo "Default prehook ACME_CERT_PATH is not set"
  fi
  if ! echo "$default_pre_env" | grep -q "^ACME_CA_URI="; then
    echo "Default prehook ACME_CA_URI is not set"
  fi
  if ! echo "$default_pre_env" | grep -q "^ACME_RENEW_ACTION=issue"; then
    echo "Default prehook ACME_RENEW_ACTION is not 'issue'"
  fi
  if ! echo "$default_pre_env" | grep -q "^ACME_EXIT_CODE=$"; then
    echo "Default prehook ACME_EXIT_CODE should be empty"
  fi
fi

# Verify default post-hook env vars
if docker exec "$le_container_name" [[ ! -f "$default_post_hook_env" ]]; then
  echo "Default posthook env file was not created"
else
  default_post_env="$(docker exec "$le_container_name" cat "$default_post_hook_env")"

  if ! echo "$default_post_env" | grep -q "^ACME_DOMAINS=.*${domains[0]}"; then
    echo "Default posthook ACME_DOMAINS does not contain ${domains[0]}"
  fi
  if ! echo "$default_post_env" | grep -q "^ACME_BASE_DOMAIN=${domains[0]}"; then
    echo "Default posthook ACME_BASE_DOMAIN is not ${domains[0]}"
  fi
  if ! echo "$default_post_env" | grep -q "^ACME_CERT_PATH="; then
    echo "Default posthook ACME_CERT_PATH is not set"
  fi
  if ! echo "$default_post_env" | grep -q "^ACME_CA_URI="; then
    echo "Default posthook ACME_CA_URI is not set"
  fi
  if ! echo "$default_post_env" | grep -q "^ACME_RENEW_ACTION=issue"; then
    echo "Default posthook ACME_RENEW_ACTION is not 'issue'"
  fi
  if ! echo "$default_post_env" | grep -q "^ACME_EXIT_CODE=0"; then
    echo "Default posthook ACME_EXIT_CODE is not '0'"
  fi
  if ! echo "$default_post_env" | grep -q "^ACME_ERROR_REASON=$"; then
    echo "Default posthook ACME_ERROR_REASON should be empty on success"
  fi
fi

# Wait for a symlink at /etc/nginx/certs/${domains[1]}.crt
wait_for_symlink "${domains[1]}" "$le_container_name"

# --- Per-container hooks tests (domains[1]) ---

# Check if the per-container pre-hook action was performed
if docker exec "$le_container_name" [[ ! -f "$percontainer_pre_hook_file" ]]; then
  echo "Per-container prehook action failed"
fi

# Check if the per-container post-hook action was performed
if docker exec "$le_container_name" [[ ! -f "$percontainer_post_hook_file" ]]; then
  echo "Per-container posthook action failed"
fi

# Verify per-container pre-hook env vars
if docker exec "$le_container_name" [[ ! -f "$percontainer_pre_hook_env" ]]; then
  echo "Per-container prehook env file was not created"
else
  pc_pre_env="$(docker exec "$le_container_name" cat "$percontainer_pre_hook_env")"

  if ! echo "$pc_pre_env" | grep -q "^ACME_DOMAINS=.*${domains[1]}"; then
    echo "Per-container prehook ACME_DOMAINS does not contain ${domains[1]}"
  fi
  if ! echo "$pc_pre_env" | grep -q "^ACME_BASE_DOMAIN=${domains[1]}"; then
    echo "Per-container prehook ACME_BASE_DOMAIN is not ${domains[1]}"
  fi
  if ! echo "$pc_pre_env" | grep -q "^ACME_CERT_PATH="; then
    echo "Per-container prehook ACME_CERT_PATH is not set"
  fi
  if ! echo "$pc_pre_env" | grep -q "^ACME_CA_URI="; then
    echo "Per-container prehook ACME_CA_URI is not set"
  fi
  if ! echo "$pc_pre_env" | grep -q "^ACME_RENEW_ACTION=issue"; then
    echo "Per-container prehook ACME_RENEW_ACTION is not 'issue'"
  fi
  if ! echo "$pc_pre_env" | grep -q "^ACME_EXIT_CODE=$"; then
    echo "Per-container prehook ACME_EXIT_CODE should be empty"
  fi
fi

# Verify per-container post-hook env vars
if docker exec "$le_container_name" [[ ! -f "$percontainer_post_hook_env" ]]; then
  echo "Per-container posthook env file was not created"
else
  pc_post_env="$(docker exec "$le_container_name" cat "$percontainer_post_hook_env")"

  if ! echo "$pc_post_env" | grep -q "^ACME_DOMAINS=.*${domains[1]}"; then
    echo "Per-container posthook ACME_DOMAINS does not contain ${domains[1]}"
  fi
  if ! echo "$pc_post_env" | grep -q "^ACME_BASE_DOMAIN=${domains[1]}"; then
    echo "Per-container posthook ACME_BASE_DOMAIN is not ${domains[1]}"
  fi
  if ! echo "$pc_post_env" | grep -q "^ACME_CERT_PATH="; then
    echo "Per-container posthook ACME_CERT_PATH is not set"
  fi
  if ! echo "$pc_post_env" | grep -q "^ACME_CA_URI="; then
    echo "Per-container posthook ACME_CA_URI is not set"
  fi
  if ! echo "$pc_post_env" | grep -q "^ACME_RENEW_ACTION=issue"; then
    echo "Per-container posthook ACME_RENEW_ACTION is not 'issue'"
  fi
  if ! echo "$pc_post_env" | grep -q "^ACME_EXIT_CODE=0"; then
    echo "Per-container posthook ACME_EXIT_CODE is not '0'"
  fi
  if ! echo "$pc_post_env" | grep -q "^ACME_ERROR_REASON=$"; then
    echo "Per-container posthook ACME_ERROR_REASON should be empty on success"
  fi
fi
