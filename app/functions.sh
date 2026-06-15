#!/bin/bash

# Convert argument to lowercase (bash 4 only)
function lc {
	echo "${@,,}"
}

DEBUG="$(lc "${DEBUG:-}")"
if [[ "$DEBUG" == true ]]; then
  DEBUG=1 && export DEBUG
fi

function parse_true() {
	case "$1" in

		true | True | TRUE | 1)
		return 0
		;;

		*)
		return 1
		;;

	esac
}

[[ -z "${VHOST_DIR:-}" ]] && \
 declare -r VHOST_DIR=/etc/nginx/vhost.d
[[ -z "${START_HEADER:-}" ]] && \
 declare -r START_HEADER='## Start of configuration add by letsencrypt container'
[[ -z "${END_HEADER:-}" ]] && \
 declare -r END_HEADER='## End of configuration add by letsencrypt container'
[[ -z "${ACMESH_DNSAPI_WIKI_URL:-}" ]] && \
 declare -r ACMESH_DNSAPI_WIKI_URL='https://github.com/acmesh-official/acme.sh/wiki/dnsapi'

function check_nginx_proxy_container_run {
    local _nginx_proxy_container; _nginx_proxy_container=$(get_nginx_proxy_container)
    if [[ -n "$_nginx_proxy_container" ]]; then
        if [[ $(docker_api "/containers/${_nginx_proxy_container}/json" | jq -r '.State.Status') = "running" ]];then
            return 0
        else
            echo "$(date "+%Y/%m/%d %T") Error: nginx-proxy container ${_nginx_proxy_container} isn't running." >&2
            return 1
        fi
    else
        echo "$(date "+%Y/%m/%d %T") Error: could not get a nginx-proxy container ID." >&2
        return 1
fi
}

function ascending_wildcard_locations {
    # Given foo.bar.baz.example.com as argument, will output:
    # - *.bar.baz.example.com
    # - *.baz.example.com
    # - *.example.com
    local domain="${1:?}"
    local first_label
    tld_regex="^[[:alpha:]]+$"
    regex="^[^.]+\..+$"
    while [[ "$domain" =~ $regex ]]; do
      first_label="${domain%%.*}"
      domain="${domain/#"${first_label}."/}"
      if [[ "$domain" == "*" || "$domain" =~ $tld_regex ]]; then
        return
      else
        echo "*.${domain}"
      fi
    done
}

function descending_wildcard_locations {
    # Given foo.bar.baz.example.com as argument, will output:
    # - foo.bar.baz.example.*
    # - foo.bar.baz.*
    # - foo.bar.*
    # - foo.*
    local domain="${1:?}"
    local last_label
    regex="^.+\.[^.]+$"
    while [[ "$domain" =~ $regex ]]; do
      last_label="${domain##*.}"
      domain="${domain/%".${last_label}"/}"
      if [[ "$domain" == "*" ]]; then
        return
      else
        echo "${domain}.*"
      fi
    done
}

function enumerate_wildcard_locations {
    # Goes through ascending then descending wildcard locations for a given FQDN
    local domain="${1:?}"
    ascending_wildcard_locations "$domain"
    descending_wildcard_locations "$domain"
}

function add_location_configuration {
    local domain="${1:-}"
    local wildcard_domain
    # If no domain was passed use default instead
    [[ -z "$domain" ]] && domain='default'

    # If the domain does not have an exact matching location file, test the possible
    # wildcard locations files. Use default is no location file is present at all.
    if [[ ! -f "${VHOST_DIR}/${domain}" ]]; then
      while read -r wildcard_domain; do
        if [[ -f "${VHOST_DIR}/${wildcard_domain}" ]]; then
          domain="$wildcard_domain"
          break
        fi
        domain='default'
      done <<< "$(enumerate_wildcard_locations "$domain")"
    fi

    if [[ -f "${VHOST_DIR}/${domain}" && -n $(sed -n "/$START_HEADER/,/$END_HEADER/p" "${VHOST_DIR}/${domain}") ]]; then
        # If the config file exist and already have the location configuration, end with exit code 0
        return 0
    else
        # Else write the location configuration to a temp file ...
        echo "$START_HEADER" > "${VHOST_DIR}/${domain}".new
        cat /app/nginx_location.conf >> "${VHOST_DIR}/${domain}".new
        echo "$END_HEADER" >> "${VHOST_DIR}/${domain}".new
        # ... append the existing file content to the temp one ...
        [[ -f "${VHOST_DIR}/${domain}" ]] && cat "${VHOST_DIR}/${domain}" >> "${VHOST_DIR}/${domain}".new
        # ... and copy the temp file to the old one (if the destination file is bind mounted, you can't change
        # its inode from within the container, so mv won't work and cp has to be used), then remove the temp file.
        cp -f "${VHOST_DIR}/${domain}".new "${VHOST_DIR}/${domain}" && rm -f "${VHOST_DIR}/${domain}".new
        return 1
    fi
}

function add_standalone_configuration {
    local domain="${1:?}"
    if grep -q "server_name ${domain};" /etc/nginx/conf.d/*.conf; then
        # If the domain is already present in nginx's conf, use the location configuration.
        add_location_configuration "$domain"
    else
        # Else use the standalone configuration.
        cat > "/etc/nginx/conf.d/standalone-cert-$domain.conf" << EOF
server {
    server_name $domain;
    listen 80;
    access_log /var/log/nginx/access.log vhost;
    location ^~ /.well-known/acme-challenge/ {
        auth_basic off;
        auth_request off;
        allow all;
        root /usr/share/nginx/html;
        try_files \$uri =404;
        break;
    }
}
EOF
    fi
}

function remove_all_standalone_configurations {
    local old_shopt_options; old_shopt_options=$(shopt -p) # Backup shopt options
    shopt -s nullglob
    for file in "/etc/nginx/conf.d/standalone-cert-"*".conf"; do
      rm -f "$file"
    done
    eval "$old_shopt_options" # Restore shopt options
}

function remove_all_location_configurations {
    for file in "${VHOST_DIR}"/*; do
        [[ -e "$file" ]] || continue
        if [[ -n $(sed -n "/$START_HEADER/,/$END_HEADER/p" "$file") ]]; then
            sed "/$START_HEADER/,/$END_HEADER/d" "$file" > "$file".new
            cp -f "$file".new "$file" && rm -f "$file".new
        fi
    done
}

function check_cert_min_validity {
    # Check if a certificate ($1) is still valid for a given amount of time in seconds ($2).
    # Returns 0 if the certificate is still valid for this amount of time, 1 otherwise.
    local cert_path="$1"
    local min_validity="$(( $(date "+%s") + $2 ))"

    local cert_expiration
    cert_expiration="$(openssl x509 -noout -enddate -in "$cert_path" | cut -d "=" -f 2)"
    cert_expiration="$(date --utc --date "${cert_expiration% GMT}" "+%s")"

    [[ $cert_expiration -gt $min_validity ]] || return 1
}

function get_self_cid {
    local self_cid=""

    # Try the /proc files methods first then resort to the Docker API.
    if [[ -f /proc/1/cpuset ]]; then
        self_cid="$(grep -Eo -m 1 '[[:alnum:]]{64}' /proc/1/cpuset)"
    fi
    if [[ ( ${#self_cid} != 64 ) && ( -f /proc/self/cgroup ) ]]; then
        self_cid="$(grep -Eo -m 1 '[[:alnum:]]{64}' /proc/self/cgroup)"
    fi
    # cgroups v2
    if [[ ( ${#self_cid} != 64 ) && ( -f /proc/self/mountinfo ) ]]; then
        self_cid="$(grep '/userdata/hostname' /proc/self/mountinfo | grep -Eo -m 1 '[[:alnum:]]{64}')"
    fi
    if [[ ( ${#self_cid} != 64 ) ]]; then
        self_cid="$(docker_api "/containers/$(hostname)/json" | jq -r '.Id')"
    fi

    # If it's not 64 characters long, then it's probably not a container ID.
    if [[ ${#self_cid} == 64 ]]; then
        echo "$self_cid"
    else
        echo "$(date "+%Y/%m/%d %T"), Error: can't get my container ID !" >&2
        return 1
    fi
}

## Docker API
function docker_api {
    local scheme
    local curl_opts=(-s)
    local method=${2:-GET}
    # data to POST
    if [[ -n "${3:-}" ]]; then
        curl_opts+=(-d "$3")
    fi
    if [[ -z "$DOCKER_HOST" ]];then
        echo "Error DOCKER_HOST variable not set" >&2
        return 1
    fi
    if [[ $DOCKER_HOST == unix://* ]]; then
        curl_opts+=(--unix-socket "${DOCKER_HOST#unix://}")
        scheme='http://localhost'
    else
        scheme="http://${DOCKER_HOST#*://}"
    fi
    [[ $method = "POST" ]] && curl_opts+=(-H 'Content-Type: application/json')
    curl "${curl_opts[@]}" -X "${method}" "${scheme}$1"
}

function docker_exec {
    local id="${1?missing id}"
    local cmd="${2?missing command}"
    local data; data=$(printf '{ "AttachStdin": false, "AttachStdout": true, "AttachStderr": true, "Tty":false,"Cmd": %s }' "$cmd")
    exec_id=$(docker_api "/containers/$id/exec" "POST" "$data" | jq -r .Id)
    if [[ -n "$exec_id" && "$exec_id" != "null" ]]; then
        docker_api "/exec/${exec_id}/start" "POST" '{"Detach": false, "Tty":false}'
    else
        echo "$(date "+%Y/%m/%d %T"), Error: can't exec command ${cmd} in container ${id}. Check if the container is running." >&2
        return 1
    fi
}

function docker_restart {
    local id="${1?missing id}"
    docker_api "/containers/$id/restart" "POST"
}

function docker_kill {
    local id="${1?missing id}"
    local signal="${2?missing signal}"
    docker_api "/containers/$id/kill?signal=$signal" "POST"
}

function labeled_cid {
    docker_api "/containers/json" | jq -r '.[] | select(.Labels["'"$1"'"])|.Id'
}

function is_docker_gen_container {
    local id="${1?missing id}"
    if [[ $(docker_api "/containers/$id/json" | jq -r '.Config.Env[]' | grep -c -E '^DOCKER_GEN_VERSION=') = "1" ]]; then
        return 0
    else
        return 1
    fi
}

function get_docker_gen_container {
    # First try to get the docker-gen container ID from the container label.
    local legacy_docker_gen_cid; legacy_docker_gen_cid="$(labeled_cid com.github.jrcs.letsencrypt_nginx_proxy_companion.docker_gen)"
    local new_docker_gen_cid; new_docker_gen_cid="$(labeled_cid com.github.nginx-proxy.docker-gen)"
    local docker_gen_cid; docker_gen_cid="${new_docker_gen_cid:-$legacy_docker_gen_cid}"

    # If the labeled_cid function dit not return anything and the env var is set, use it.
    if [[ -z "$docker_gen_cid" ]] && [[ -n "${NGINX_DOCKER_GEN_CONTAINER:-}" ]]; then
        docker_gen_cid="$NGINX_DOCKER_GEN_CONTAINER"
    fi

    # If a container ID was found, output it. The function will return 1 otherwise.
    [[ -n "$docker_gen_cid" ]] && echo "$docker_gen_cid"
}

function get_nginx_proxy_container {
    local volumes_from
    # First try to get the nginx container ID from the container label.
    local legacy_nginx_cid; legacy_nginx_cid="$(labeled_cid com.github.jrcs.letsencrypt_nginx_proxy_companion.nginx_proxy)"
    local new_nginx_cid; new_nginx_cid="$(labeled_cid com.github.nginx-proxy.nginx)"
    local nginx_cid; nginx_cid="${new_nginx_cid:-$legacy_nginx_cid}"

    # If the labeled_cid function dit not return anything ...
    if [[ -z "${nginx_cid}" ]]; then
        # ... and the env var is set, use it ...
        if [[ -n "${NGINX_PROXY_CONTAINER:-}" ]]; then
            nginx_cid="$NGINX_PROXY_CONTAINER"
        # ... else try to get the container ID with the volumes_from method.
        elif [[ $(get_self_cid) ]]; then
            volumes_from=$(docker_api "/containers/$(get_self_cid)/json" | jq -r '.HostConfig.VolumesFrom[]' 2>/dev/null)
            for cid in $volumes_from; do
                cid="${cid%:*}" # Remove leading :ro or :rw set by remote docker-compose (thx anoopr)
                if [[ $(docker_api "/containers/$cid/json" | jq -r '.Config.Env[]' | grep -c -E '^NGINX_VERSION=') = "1" ]];then
                    nginx_cid="$cid"
                    break
                fi
            done
        fi
    fi

    # If a container ID was found, output it. The function will return 1 otherwise.
    [[ -n "$nginx_cid" ]] && echo "$nginx_cid"
}

## Nginx
function reload_nginx {
    local _docker_gen_container; _docker_gen_container=$(get_docker_gen_container)
    local _nginx_proxy_container; _nginx_proxy_container=$(get_nginx_proxy_container)

    if [[ -n "${_docker_gen_container:-}" ]]; then
        # Using docker-gen and nginx in separate container
        echo "Reloading nginx docker-gen (using separate container ${_docker_gen_container})..."
        docker_kill "${_docker_gen_container}" SIGHUP

        if [[ -n "${_nginx_proxy_container:-}" ]]; then
            # Reloading nginx in case only certificates had been renewed
            echo "Reloading nginx (using separate container ${_nginx_proxy_container})..."
            docker_kill "${_nginx_proxy_container}" SIGHUP
        fi
    else
        if [[ -n "${_nginx_proxy_container:-}" ]]; then
            echo "Reloading nginx proxy (${_nginx_proxy_container})..."
            docker_exec "${_nginx_proxy_container}" \
                '[ "sh", "-c", "/app/docker-entrypoint.sh /usr/local/bin/docker-gen /app/nginx.tmpl /etc/nginx/conf.d/default.conf; /usr/sbin/nginx -s reload" ]' \
                | sed -rn 's/^.*([0-9]{4}\/[0-9]{2}\/[0-9]{2}.*$)/\1/p'
            [[ ${PIPESTATUS[0]} -eq 1 ]] && echo "$(date "+%Y/%m/%d %T"), Error: can't reload nginx-proxy." >&2
        fi
    fi
}

function set_ownership_and_permissions {
  local path="${1:?}"
  # The default ownership is root:root, with 755 permissions for folders and 600 for private files.
  local user="${FILES_UID:-root}"
  local group="${FILES_GID:-$user}"
  local f_perms="${FILES_PERMS:-600}"
  local d_perms="${FOLDERS_PERMS:-755}"

  if [[ ! "$f_perms" =~ ^[0-7]{3,4}$ ]]; then
    echo "Warning : the provided files permission octal ($f_perms) is incorrect. Skipping ownership and permissions check."
    return 1
  fi
  if [[ ! "$d_perms" =~ ^[0-7]{3,4}$ ]]; then
    echo "Warning : the provided folders permission octal ($d_perms) is incorrect. Skipping ownership and permissions check."
    return 1
  fi

  [[ "$DEBUG" == 1 ]] && echo "Debug: checking $path ownership and permissions."

  # Find the user numeric ID if the FILES_UID environment variable isn't numeric.
  if [[ "$user" =~ ^[0-9]+$ ]]; then
    user_num="$user"
  # Check if this user exist inside the container
  elif id -u "$user" > /dev/null 2>&1; then
    # Convert the user name to numeric ID
    local user_num; user_num="$(id -u "$user")"
    [[ "$DEBUG" == 1 ]] && echo "Debug: numeric ID of user $user is $user_num."
  else
    echo "Warning: user $user not found in the container, please use a numeric user ID instead of a user name. Skipping ownership and permissions check."
    return 1
  fi

  # Find the group numeric ID if the FILES_GID environment variable isn't numeric.
  if [[ "$group" =~ ^[0-9]+$ ]]; then
    group_num="$group"
  # Check if this group exist inside the container
  elif getent group "$group" > /dev/null 2>&1; then
    # Convert the group name to numeric ID
    local group_num; group_num="$(getent group "$group" | awk -F ':' '{print $3}')"
    [[ "$DEBUG" == 1 ]] && echo "Debug: numeric ID of group $group is $group_num."
  else
    echo "Warning: group $group not found in the container, please use a numeric group ID instead of a group name. Skipping ownership and permissions check."
    return 1
  fi

  # Check and modify ownership if required.
  if [[ -e "$path" ]]; then
    if [[ "$(stat -c %u:%g "$path" )" != "$user_num:$group_num" ]]; then
      [[ "$DEBUG" == 1 ]] && echo "Debug: setting $path ownership to $user:$group."
      if [[ -L "$path" ]]; then
        chown -h "$user_num:$group_num" "$path"
      else
        chown "$user_num:$group_num" "$path"
      fi
    fi
    # If the path is a folder, check and modify permissions if required.
    if [[ -d "$path" ]]; then
      if [[ "$(stat -c %a "$path")" != "$d_perms" ]]; then
        [[ "$DEBUG" == 1 ]] && echo "Debug: setting $path permissions to $d_perms."
        chmod "$d_perms" "$path"
      fi
    # If the path is a file, check and modify permissions if required.
    elif [[ -f "$path" ]]; then
      # Use different permissions for private files (private keys and ACME account files) ...
      if [[ "$path" =~ ^.*(key\.pem|\.key)$ ]]; then
        if [[ "$(stat -c %a "$path")" != "$f_perms" ]]; then
          [[ "$DEBUG" == 1 ]] && echo "Debug: setting $path permissions to $f_perms."
          chmod "$f_perms" "$path"
        fi
      # ... and for public files (certificates, chains, fullchains, DH parameters).
      else
        if [[ "$(stat -c %a "$path")" != "644" ]]; then
          [[ "$DEBUG" == 1 ]] && echo "Debug: setting $path permissions to 644."
          chmod "644" "$path"
        fi
      fi
    fi
  else
    echo "Warning: $path does not exist. Skipping ownership and permissions check."
    return 1
  fi
}

function dns_provider_required_vars {
    # Echo the accepted credential sets for a given acme.sh DNS API (--dns value).
    # One set per line; variable names within a set are space separated.
    # A provider is satisfied when every variable of *any one* set is present.
    # No output means the provider is not part of the curated list (generic handling).
    local dns_api="${1:-}"
    case "$dns_api" in
        dns_cf)              echo 'CF_Token CF_Account_ID'; echo 'CF_Key CF_Email' ;;
        dns_aws)             echo 'AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY' ;;
        dns_gd)              echo 'GD_Key GD_Secret' ;;
        dns_azure)
            echo 'AZUREDNS_SUBSCRIPTIONID AZUREDNS_TENANTID AZUREDNS_APPID AZUREDNS_CLIENTSECRET'
            echo 'AZUREDNS_SUBSCRIPTIONID AZUREDNS_MANAGEDIDENTITY'
            ;;
        dns_dgon)            echo 'DO_API_KEY' ;;
        dns_namecheap)       echo 'NAMECHEAP_USERNAME NAMECHEAP_API_KEY NAMECHEAP_SOURCEIP' ;;
        dns_gandi_livedns)   echo 'GANDI_LIVEDNS_KEY' ;;
        dns_hetzner)         echo 'HETZNER_Token' ;;
        dns_desec)           echo 'DEDYN_TOKEN' ;;
        dns_linode_v4)       echo 'LINODE_V4_API_KEY' ;;
        dns_ovh)             echo 'OVH_AK OVH_AS OVH_CK' ;;
        dns_vultr)           echo 'VULTR_API_KEY' ;;
        dns_dnsimple)        echo 'DNSimple_OAUTH_TOKEN' ;;
        dns_he)              echo 'HE_Username HE_Password' ;;
        dns_duckdns)         echo 'DuckDNS_Token' ;;
        dns_cloudns)         echo 'CLOUDNS_AUTH_ID CLOUDNS_AUTH_PASSWORD' ;;
        *)                   ;;
    esac
}

function dns_provider_doc_url {
    # Echo the acme.sh dnsapi script URL for a provider, pinned to the bundled acme.sh version.
    local dns_api="${1:-}"
    echo "https://github.com/acmesh-official/acme.sh/blob/${ACMESH_VERSION:-master}/dnsapi/${dns_api}.sh"
}

function check_dns_api_config {
    # Validate that the required variables for a DNS provider are set, without contacting it.
    # Usage: check_dns_api_config <label> <dns_api> [provided_var...]
    # A variable counts as "set" if it is passed as an argument (i.e. present in the
    # ACMESH_DNS_API_CONFIG map) or exported and non-empty in the environment.
    # Returns 0 if the config looks complete (or the provider is unknown), 1 otherwise.
    local label="${1:?missing label argument}"
    local dns_api="${2:-}"
    shift $(( $# > 2 ? 2 : $# ))

    if [[ -z "$dns_api" ]]; then
        echo "Error: [$label] the DNS_API property is required for the DNS-01 challenge but is not set."
        echo "       See ${ACMESH_DNSAPI_WIKI_URL} for the list of supported DNS providers."
        return 1
    fi

    # Set of variables considered available (passed as arguments).
    local -A available=()
    local key
    for key in "$@"; do
        [[ -n "$key" ]] && available["$key"]=1
    done

    local provider_sets
    provider_sets="$(dns_provider_required_vars "$dns_api")"

    if [[ -z "$provider_sets" ]]; then
        echo "Info: [$label] DNS API '${dns_api}' is not in acme-companion's known providers list; skipping variable validation."
        echo "      Refer to its acme.sh documentation to confirm the required variables:"
        echo "      $(dns_provider_doc_url "$dns_api")"
        echo "      ${ACMESH_DNSAPI_WIKI_URL}"
        return 0
    fi

    # The provider is satisfied as soon as one accepted credential set is fully present.
    local set_line var satisfied='false'
    local -a set_vars missing_report=()
    while IFS= read -r set_line; do
        [[ -z "$set_line" ]] && continue
        read -ra set_vars <<< "$set_line"
        local -a set_missing=()
        for var in "${set_vars[@]}"; do
            if [[ -z "${available[$var]:-}" && -z "${!var:-}" ]]; then
                set_missing+=("$var")
            fi
        done
        if [[ ${#set_missing[@]} -eq 0 ]]; then
            satisfied='true'
            break
        fi
        missing_report+=("required: ${set_line} | missing: ${set_missing[*]}")
    done <<< "$provider_sets"

    if [[ "$satisfied" == 'true' ]]; then
        echo "Info: [$label] DNS API '${dns_api}' configuration looks complete."
        return 0
    fi

    echo "Warning: [$label] DNS API '${dns_api}' is missing required configuration variables."
    local report
    for report in "${missing_report[@]}"; do
        echo "         - ${report}"
    done
    echo "         Set the missing variable(s) inside ACMESH_DNS_API_CONFIG (or as environment variables)."
    echo "         Provider documentation: $(dns_provider_doc_url "$dns_api")"
    echo "         DNS providers list: ${ACMESH_DNSAPI_WIKI_URL}"
    return 1
}

function check_dns_api_configs {
    # Validate every DNS-01 provider configuration available locally.
    # mode: 'command' (default, prints a summary and returns non-zero on problems)
    #       'startup' (warn only, never returns non-zero so it can't block startup).
    local mode="${1:-command}"
    local problems=0
    local found_config='false'

    # The docker-gen generated data file declares the parsed associative arrays
    # DEFAULT_ACMESH_DNS_API_CONFIG and ACMESH_<cid>_DNS_API_CONFIG. It may not exist
    # yet during early startup (before docker-gen's first run).
    if [[ -f /app/letsencrypt_service_data ]]; then
        # shellcheck source=/dev/null
        source /app/letsencrypt_service_data
    fi

    # Global / default configuration set on the acme-companion container.
    if declare -p DEFAULT_ACMESH_DNS_API_CONFIG &>/dev/null; then
        found_config='true'
        local -n global_cfg=DEFAULT_ACMESH_DNS_API_CONFIG
        local -a global_keys=()
        local gkey
        for gkey in "${!global_cfg[@]}"; do
            [[ "$gkey" == "DNS_API" || "$gkey" == "DNS_SLEEP" ]] && continue
            global_keys+=("$gkey")
        done
        check_dns_api_config 'global (acme-companion)' "${global_cfg[DNS_API]:-}" "${global_keys[@]}" \
            || problems=$(( problems + 1 ))
    fi

    # Per proxied container configurations.
    local cfg_var
    while IFS= read -r cfg_var; do
        [[ -z "$cfg_var" ]] && continue
        found_config='true'
        local -n container_cfg="$cfg_var"
        local cid="${cfg_var#ACMESH_}"
        cid="${cid%_DNS_API_CONFIG}"
        local -a container_keys=()
        local ckey
        for ckey in "${!container_cfg[@]}"; do
            [[ "$ckey" == "DNS_API" || "$ckey" == "DNS_SLEEP" ]] && continue
            container_keys+=("$ckey")
        done
        check_dns_api_config "container ${cid}" "${container_cfg[DNS_API]:-}" "${container_keys[@]}" \
            || problems=$(( problems + 1 ))
    done < <(compgen -A variable | grep -E '^ACMESH_[0-9a-fA-F]+(_[0-9a-fA-F]+)?_DNS_API_CONFIG$' || true)

    if [[ "$found_config" == 'false' ]]; then
        if [[ "${ACME_CHALLENGE:-}" == "DNS-01" ]]; then
            if [[ -z "${ACMESH_DNS_API_CONFIG:-}" ]]; then
                echo "Warning: ACME_CHALLENGE is set to DNS-01 but no ACMESH_DNS_API_CONFIG was found."
                echo "         A DNS provider configuration is required to issue certificates with the DNS-01 challenge."
                echo "         See ${ACMESH_DNSAPI_WIKI_URL}"
                problems=$(( problems + 1 ))
            else
                echo "Info: ACMESH_DNS_API_CONFIG is set but the parsed configuration is not available yet."
                echo "      Run 'docker exec <acme-companion> check_dns_config' once the container has started for full validation."
            fi
        else
            echo "Info: no DNS-01 provider configuration found (ACMESH_DNS_API_CONFIG not set); nothing to check."
        fi
    fi

    if [[ "$mode" == 'command' ]]; then
        if (( problems > 0 )); then
            echo "Result: ${problems} DNS provider configuration issue(s) found."
            return 1
        fi
        echo "Result: all DNS provider configurations look complete."
        return 0
    fi

    # startup mode: warn only, never block container start.
    if (( problems > 0 )); then
        echo "Warning: DNS provider configuration check found ${problems} issue(s). Run 'docker exec <acme-companion> check_dns_config' for details."
    fi
    return 0
}
