#!/bin/bash

## Test for the acme.sh pre/post hooks and the companion ACME_NOTIFY_HOOK.

# The hook commands dump the environment to a file. This both creates a marker file
# (proving the hook ran) and lets us assert the ACME_HOOK_* context variables the
# companion injects into the hook environment.
default_pre_hook_file="/tmp/default_prehook"
default_pre_hook_command="printenv > $default_pre_hook_file"
default_post_hook_file="/tmp/default_posthook"
default_post_hook_command="printenv > $default_post_hook_file"
default_notify_hook_file="/tmp/default_notify_env"
default_notify_hook_command="printenv > $default_notify_hook_file"

percontainer_pre_hook_file="/tmp/percontainer_prehook"
percontainer_pre_hook_command="printenv > $percontainer_pre_hook_file"
percontainer_post_hook_file="/tmp/percontainer_posthook"
percontainer_post_hook_command="printenv > $percontainer_post_hook_file"
percontainer_notify_hook_file="/tmp/percontainer_notify_env"
percontainer_notify_hook_command="printenv > $percontainer_notify_hook_file"

if [[ -z $GITHUB_ACTIONS ]]; then
  le_container_name="$(basename "${0%/*}")_$(date "+%Y-%m-%d_%H.%M.%S")"
else
  le_container_name="$(basename "${0%/*}")"
fi
run_le_container "${1:?}" "$le_container_name" \
  --cli-args "--env ACME_PRE_HOOK=$default_pre_hook_command" \
  --cli-args "--env ACME_POST_HOOK=$default_post_hook_command" \
  --cli-args "--env ACME_NOTIFY_HOOK=$default_notify_hook_command"

# Create the $domains array from comma separated domains in TEST_DOMAINS.
IFS=',' read -r -a domains <<< "$TEST_DOMAINS"

# Cleanup function with EXIT trap
function cleanup {
  # Remove the Nginx containers silently.
  docker rm --force "${domains[0]}" &> /dev/null
  docker rm --force "${domains[1]}" &> /dev/null
  # Cleanup the files created by this run of the test to avoid foiling following test(s).
  docker exec "$le_container_name" /app/cleanup_test_artifacts
  # Stop the LE container
  docker stop "$le_container_name" > /dev/null
}
trap cleanup EXIT

container_email="contact@${domains[0]}"

# Run an nginx container for ${domains[0]} with LETSENCRYPT_EMAIL set.
# This certificate relies on the default (companion-level) hooks.
run_nginx_container --hosts "${domains[0]}" \
  --cli-args "--env LETSENCRYPT_EMAIL=${container_email}"

# Run an nginx container for ${domains[1]} with LETSENCRYPT_EMAIL and per-container
# ACME_PRE_HOOK, ACME_POST_HOOK and ACME_NOTIFY_HOOK set.
run_nginx_container --hosts "${domains[1]}" \
  --cli-args "--env LETSENCRYPT_EMAIL=${container_email}" \
  --cli-args "--env ACME_PRE_HOOK=$percontainer_pre_hook_command" \
  --cli-args "--env ACME_POST_HOOK=$percontainer_post_hook_command" \
  --cli-args "--env ACME_NOTIFY_HOOK=$percontainer_notify_hook_command"

# Wait for a symlink at /etc/nginx/certs/${domains[0]}.crt
wait_for_symlink "${domains[0]}" "$le_container_name"

acme_pre_hook_key="Le_PreHook="
acme_post_hook_key="Le_PostHook="
acme_base64_start="'__ACME_BASE64__START_"
acme_base64_end="__ACME_BASE64__END_'"

# Check if the default command is deliverd properly in /etc/acme.sh
if docker exec "$le_container_name" [[ ! -d "/etc/acme.sh/$container_email" ]]; then
  echo "The /etc/acme.sh/$container_email folder does not exist."
elif docker exec "$le_container_name" [[ ! -d "/etc/acme.sh/$container_email/${domains[0]}" ]]; then
  echo "The /etc/acme.sh/$container_email/${domains[0]} folder does not exist."
elif docker exec "$le_container_name" [[ ! -f "/etc/acme.sh/$container_email/${domains[0]}/${domains[0]}.conf" ]]; then
  echo "The /etc/acme.sh/$container_email/${domains[0]}/${domains[0]}.conf file does not exist."
fi

default_pre_hook_command_base64="${acme_pre_hook_key}${acme_base64_start}$(echo -n "$default_pre_hook_command" | base64)${acme_base64_end}"
default_post_hook_command_base64="${acme_post_hook_key}${acme_base64_start}$(echo -n "$default_post_hook_command" | base64)${acme_base64_end}"

default_acme_pre_hook="$(docker exec "$le_container_name" grep "$acme_pre_hook_key" "/etc/acme.sh/$container_email/${domains[0]}/${domains[0]}.conf")"
default_acme_post_hook="$(docker exec "$le_container_name" grep "$acme_post_hook_key" "/etc/acme.sh/$container_email/${domains[0]}/${domains[0]}.conf")"

if [[ "$default_pre_hook_command_base64" != "$default_acme_pre_hook" ]]; then
  echo "Default prehook command not saved properly"
fi
if [[ "$default_post_hook_command_base64" != "$default_acme_post_hook" ]]; then
  echo "Default posthook command not saved properly"
fi


# Check if the default action is performed
if docker exec "$le_container_name" [[ ! -f "$default_pre_hook_file" ]]; then
  echo "Default prehook action failed"
fi
if docker exec "$le_container_name" [[ ! -f "$default_post_hook_file" ]]; then
  echo "Default posthook action failed"
fi

# Check that the companion injected the ACME_HOOK_* context into the acme.sh pre-hook
# environment, while the outcome (ACME_HOOK_ACTION) is not yet resolved at pre-hook time.
if ! docker exec "$le_container_name" test -f "$default_pre_hook_file"; then
  echo "Default pre-hook environment dump ($default_pre_hook_file) does not exist."
else
  docker exec "$le_container_name" grep -q "^ACME_HOOK_DOMAINS=${domains[0]}$" "$default_pre_hook_file" \
    || echo "ACME_HOOK_DOMAINS was not injected into the default pre-hook environment."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_CERT_DIR=/etc/nginx/certs/${domains[0]}$" "$default_pre_hook_file" \
    || echo "ACME_HOOK_CERT_DIR was not injected into the default pre-hook environment."
  if docker exec "$le_container_name" grep -q "^ACME_HOOK_ACTION=issued$" "$default_pre_hook_file"; then
    echo "ACME_HOOK_ACTION should not be resolved to an outcome in the pre-hook environment."
  fi
fi

# Check the companion notify hook ran for ${domains[0]} (default hook) and received the
# full context including the action and exit code.
if ! docker exec "$le_container_name" test -f "$default_notify_hook_file"; then
  echo "Default notify hook action failed ($default_notify_hook_file does not exist)."
else
  docker exec "$le_container_name" grep -q "^ACME_HOOK_ACTION=issued$" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_ACTION is not 'issued'."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_EXIT_CODE=0$" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_EXIT_CODE is not 0."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_ERROR=$" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_ERROR should be empty on success."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_DOMAINS=${domains[0]}$" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_DOMAINS does not match ${domains[0]}."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_CA_URI=http" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_CA_URI is missing or malformed."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_CERT_DIR=/etc/nginx/certs/${domains[0]}$" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_CERT_DIR does not match."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_FULLCHAIN_FILE=/etc/nginx/certs/${domains[0]}/fullchain.pem$" "$default_notify_hook_file" \
    || echo "Default notify hook: ACME_HOOK_FULLCHAIN_FILE does not match."
fi

# Wait for a symlink at /etc/nginx/certs/${domains[1]}.crt
wait_for_symlink "${domains[1]}" "$le_container_name"

# Check if the per-container command is deliverd properly in /etc/acme.sh
if docker exec "$le_container_name" [[ ! -d "/etc/acme.sh/$container_email/${domains[1]}" ]]; then
  echo "The /etc/acme.sh/$container_email/${domains[1]} folder does not exist."
elif docker exec "$le_container_name" [[ ! -f "/etc/acme.sh/$container_email/${domains[1]}/${domains[1]}.conf" ]]; then
  echo "The /etc/acme.sh/$container_email/${domains[1]}/${domains[1]}.conf file does not exist."
fi

percontainer_pre_hook_command_base64="${acme_pre_hook_key}${acme_base64_start}$(echo -n "$percontainer_pre_hook_command" | base64)${acme_base64_end}"
percontainer_post_hook_command_base64="${acme_post_hook_key}${acme_base64_start}$(echo -n "$percontainer_post_hook_command" | base64)${acme_base64_end}"

percontainer_acme_pre_hook="$(docker exec "$le_container_name" grep "$acme_pre_hook_key" "/etc/acme.sh/$container_email/${domains[1]}/${domains[1]}.conf")"
percontainer_acme_post_hook="$(docker exec "$le_container_name" grep "$acme_post_hook_key" "/etc/acme.sh/$container_email/${domains[1]}/${domains[1]}.conf")"

if [[ "$percontainer_pre_hook_command_base64" != "$percontainer_acme_pre_hook" ]]; then
  echo "Per-container prehook command not saved properly"
fi
if [[ "$percontainer_post_hook_command_base64" != "$percontainer_acme_post_hook" ]]; then
  echo "Per-container posthook command not saved properly"
fi


# Check if the percontainer action is performed
if docker exec "$le_container_name" [[ ! -f "$percontainer_pre_hook_file" ]]; then
  echo "Per-container prehook action failed"
fi
if docker exec "$le_container_name" [[ ! -f "$percontainer_post_hook_file" ]]; then
  echo "Per-container posthook action failed"
fi

# Check the per-container notify hook ran for ${domains[1]} and received the context,
# confirming the per-container ACME_NOTIFY_HOOK takes precedence over the default one.
if ! docker exec "$le_container_name" test -f "$percontainer_notify_hook_file"; then
  echo "Per-container notify hook action failed ($percontainer_notify_hook_file does not exist)."
else
  docker exec "$le_container_name" grep -q "^ACME_HOOK_ACTION=issued$" "$percontainer_notify_hook_file" \
    || echo "Per-container notify hook: ACME_HOOK_ACTION is not 'issued'."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_EXIT_CODE=0$" "$percontainer_notify_hook_file" \
    || echo "Per-container notify hook: ACME_HOOK_EXIT_CODE is not 0."
  docker exec "$le_container_name" grep -q "^ACME_HOOK_DOMAINS=${domains[1]}$" "$percontainer_notify_hook_file" \
    || echo "Per-container notify hook: ACME_HOOK_DOMAINS does not match ${domains[1]}."
fi
