#!/bin/bash
set -e

# shellcheck source=functions.sh
source /app/functions.sh

# ---------------------------------------------------------------------------
# Preflight check -- scan running Docker containers and report incomplete
# acme-companion / nginx-proxy web-frontend configuration.
#
# A container is considered a "web frontend" when it:
#   * has VIRTUAL_HOST or LETSENCRYPT_HOST set, OR
#   * exposes a common HTTP port (80, 443, 3000, 5000, 8000, 8080, 8443,
#     8888, 9000)
#
# Issues detected:
#   - missing VIRTUAL_HOST        (nginx-proxy cannot route to the container)
#   - missing LETSENCRYPT_HOST    (acme-companion will not request a cert)
#   - no exposed ports            (nginx-proxy has nothing to proxy to)
#   - VIRTUAL_PORT does not match any exposed port (routing will fail)
# ---------------------------------------------------------------------------

PREFLIGHT_LABEL=""
QUIET=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --label)  PREFLIGHT_LABEL="${2:?--label requires a value}"; shift 2 ;;
        --quiet|-q) QUIET=true; shift ;;
        --help|-h)
            cat <<EOF
Usage: preflight_check.sh [OPTIONS]

Scan running Docker containers and report incomplete acme-companion /
nginx-proxy web-frontend configuration.

Options:
  --label <label>   Only inspect containers carrying this label
  --quiet, -q       Only print containers that have issues
  --help, -h        Show this help message

Exit status:
  0   All inspected containers have correct configuration
  1   One or more containers have configuration issues
EOF
            exit 0
            ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

# ---------------------------------------------------------------------------
# Helpers (reuse docker_api / labeled_cid from functions.sh)
# ---------------------------------------------------------------------------

# Return running container IDs, optionally filtered by label.
function preflight_container_ids {
    if [[ -n "$PREFLIGHT_LABEL" ]]; then
        labeled_cid "$PREFLIGHT_LABEL"
    else
        docker_api "/containers/json" | jq -r '.[].Id'
    fi
}

# Read a single environment variable value from a container inspect JSON blob.
# Returns empty string when the variable is absent.
function _pf_env_val {
    local json="$1" name="$2"
    jq -r --arg n "$name" \
        '.Config.Env // []
         | map(select(startswith($n + "=")))
         | if length > 0 then .[0] | sub("^[^=]*="; "") else "" end' \
        <<< "$json"
}

# Collect exposed port numbers (without /tcp or /udp suffix), space-separated
# and sorted numerically.
function _pf_exposed_ports {
    local json="$1"
    jq -r '.Config.ExposedPorts // {} | keys[]' <<< "$json" \
        | sed 's|/.*||' | sort -nu | tr '\n' ' ' | sed 's/ *$//'
}

# Join an array of strings with ", ".
function _pf_join {
    local result=""
    for item in "$@"; do
        [[ -n "$result" ]] && result+=", "
        result+="$item"
    done
    printf '%s' "$result"
}

# ---------------------------------------------------------------------------
# Main check
# ---------------------------------------------------------------------------
function preflight_check {
    local exit_code=0
    local cids

    cids="$(preflight_container_ids)"

    if [[ -z "$cids" ]]; then
        [[ "$QUIET" == "false" ]] && echo "No matching running containers found."
        return 0
    fi

    # Skip our own container when running inside acme-companion.
    local self_cid=""
    self_cid="$(get_self_cid 2>/dev/null || true)"

    for cid in $cids; do
        # Skip our own container.
        [[ -n "$self_cid" && "$cid" == "$self_cid" ]] && continue

        local json
        json="$(docker_api "/containers/$cid/json")"

        local name
        name="$(jq -r '.Name' <<< "$json" | sed 's|^/||')"

        local virtual_host letsencrypt_host virtual_port exposed_ports
        virtual_host="$(_pf_env_val "$json" VIRTUAL_HOST)"
        letsencrypt_host="$(_pf_env_val "$json" LETSENCRYPT_HOST)"
        virtual_port="$(_pf_env_val "$json" VIRTUAL_PORT)"
        exposed_ports="$(_pf_exposed_ports "$json")"

        # ---- Decide whether this is a web-frontend container ----
        local is_web=false
        [[ -n "$virtual_host" || -n "$letsencrypt_host" ]] && is_web=true

        if [[ "$is_web" == "false" && -n "$exposed_ports" ]]; then
            for p in $exposed_ports; do
                case "$p" in
                    80|443|3000|5000|8000|8080|8443|8888|9000)
                        is_web=true; break ;;
                esac
            done
        fi

        [[ "$is_web" == "false" ]] && continue

        # ---- Collect issues ----
        local -a issues=()

        if [[ -z "$virtual_host" ]]; then
            issues+=("missing VIRTUAL_HOST")
        fi

        if [[ -z "$letsencrypt_host" ]]; then
            issues+=("missing LETSENCRYPT_HOST")
        fi

        if [[ -z "$exposed_ports" ]]; then
            issues+=("no exposed ports")
        fi

        if [[ -n "$virtual_port" && -n "$exposed_ports" ]]; then
            local port_match=false
            for p in $exposed_ports; do
                [[ "$p" == "$virtual_port" ]] && port_match=true && break
            done
            if [[ "$port_match" == "false" ]]; then
                issues+=("VIRTUAL_PORT=$virtual_port does not match exposed ports ($exposed_ports)")
            fi
        fi

        # ---- Report ----
        if [[ ${#issues[@]} -gt 0 ]]; then
            echo "WARN ${name} (${cid:0:12}): $(_pf_join "${issues[@]}")"
            exit_code=1
        elif [[ "$QUIET" == "false" ]]; then
            echo "OK   ${name} (${cid:0:12}): VIRTUAL_HOST=${virtual_host}, LETSENCRYPT_HOST=${letsencrypt_host}, VIRTUAL_PORT=${virtual_port:-auto}, exposed=${exposed_ports}"
        fi
    done

    return "$exit_code"
}

# Allow sourcing without executing (e.g. in unit tests).
if [[ "${1:-}" != "--source-only" ]]; then
    preflight_check "$@"
fi
