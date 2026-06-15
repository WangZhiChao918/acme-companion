#!/bin/bash

## Local validation test for the DNS provider configuration check.
## Runs purely against /app/functions.sh: no ACME server and no DNS API are involved.

image="$1"

# Capture the acme.sh version baked into the image so the expected doc URLs match it.
acmesh_version="$(docker run --rm "$image" bash -c 'echo "$ACMESH_VERSION"')"

# Case 1: Cloudflare with a complete API token credential set -> configuration complete.
docker run --rm "$image" bash -c \
  "source /app/functions.sh; check_dns_api_config 'global (acme-companion)' dns_cf CF_Token CF_Account_ID" 2>&1

# Case 2: Cloudflare missing CF_Email -> reports the missing variable and the alternate set.
docker run --rm "$image" bash -c \
  "source /app/functions.sh; check_dns_api_config 'global (acme-companion)' dns_cf CF_Key" 2>&1

# Case 3: Unknown provider -> not-in-known-list notice plus the provider documentation URL.
docker run --rm "$image" bash -c \
  "source /app/functions.sh; check_dns_api_config 'container abcdef123456' dns_madeup SOME_KEY" 2>&1

# Case 4: Credential supplied through the real environment (not the config map) -> complete.
docker run --rm -e DO_API_KEY=secret "$image" bash -c \
  "source /app/functions.sh; check_dns_api_config 'global (acme-companion)' dns_dgon" 2>&1

cat > "${GITHUB_WORKSPACE}/test/tests/dns_config_check/expected-std-out.txt" <<EOF
Info: [global (acme-companion)] DNS API 'dns_cf' configuration looks complete.
Warning: [global (acme-companion)] DNS API 'dns_cf' is missing required configuration variables.
         - required: CF_Token CF_Account_ID | missing: CF_Token CF_Account_ID
         - required: CF_Key CF_Email | missing: CF_Email
         Set the missing variable(s) inside ACMESH_DNS_API_CONFIG (or as environment variables).
         Provider documentation: https://github.com/acmesh-official/acme.sh/blob/${acmesh_version}/dnsapi/dns_cf.sh
         DNS providers list: https://github.com/acmesh-official/acme.sh/wiki/dnsapi
Info: [container abcdef123456] DNS API 'dns_madeup' is not in acme-companion's known providers list; skipping variable validation.
      Refer to its acme.sh documentation to confirm the required variables:
      https://github.com/acmesh-official/acme.sh/blob/${acmesh_version}/dnsapi/dns_madeup.sh
      https://github.com/acmesh-official/acme.sh/wiki/dnsapi
Info: [global (acme-companion)] DNS API 'dns_dgon' configuration looks complete.
EOF
