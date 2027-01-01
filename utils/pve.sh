#!/usr/bin/env bash

# FOR Proxmox containers (LXC and VM)
# The `proxmox.sh` file is for Proxmox Hosts

# Source guard - must be BEFORE path setup to prevent re-execution
[[ "${__PVE_SH_LOADED:-}" == "768c4167" ]] && declare -f "pve_api_get" > /dev/null && return 0
__PVE_SH_LOADED="768c4167"

if [ -z "${ADAPTIVE_SHELL}" ] || [[ "${ADAPTIVE_SHELL}" == "" ]]; then
    UTILS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ "${UTILS}" == *"/utils" ]];then
        ROOT="${UTILS%"/utils"}"
    else
        ROOT="$UTILS"
    fi
else
    ROOT="${ADAPTIVE_SHELL}"
    UTILS="${ROOT}/utils"
fi


source "${UTILS}/typeof.sh"
source "${UTILS}/detection.sh"
source "${UTILS}/filesystem.sh"
source "${UTILS}/network.sh"
source "${UTILS}/logging.sh"
source "${UTILS}/proxmox-api.sh"

# Exit codes
EXIT_OK=0
EXIT_CONFIG=1
EXIT_FALSE=1
EXIT_API=2
EXIT_NOTFOUND=3



# Proxmox API Port
PROXMOX_API_PORT="${PROXMOX_API_PORT:-${PVE_API_PORT:-8006}}"
# Kept for callers that source this script.
# shellcheck disable=SC2034
API_BASE="${PVE_API_BASE}"

# pve_api_get <path> [filter] [host]
#
# Wrapper for pve_endpoint for backward compatibility.
function pve_api_get() {
    local -r api_path="${1:?pve_api_get requires an API path}"
    local -r filter="${2:-none}"
    local -r host="${3:-}"

    pve_endpoint "${api_path}" "${filter}" "${host}"
}

# has_pve_api_key
#
# Checks whether a Proxmox VE API key is available.
# Returns 0 if found, 1 if not.
#
# Checks in order:
# 1. PVE_API_KEY environment variable
# 2. Mounted config file in containers/VMs at ~/.config/pve/api-key
function has_pve_api_key() {
    # Check environment variable first (fastest)
    if not_empty "${PVE_API_KEY}"; then
        return ${EXIT_OK}
    fi

    # Check for mounted config in containers/VMs
    if is_lxc || is_vm; then
        if file_exists "${HOME}/.config/pve/api-key"; then
            return ${EXIT_OK}
        fi
    fi

    return ${EXIT_FALSE}
}










# about_container
#
# Displays information about the current container environment.
function about_container() {
    local message

    if is_lxc; then
        if is_pve_lxc; then
            message="{{BOLD}}Proxmox LXC{{RESET}} container"
        else
            message="{{BOLD}}LXC{{RESET}} container"
        fi
    elif is_kvm_vm; then
        if is_pve_vm; then
            message="{{BOLD}}Proxmox VM{{RESET}}"
        else
            message="{{BOLD}}KVM/QEMU VM{{RESET}}"
        fi
    else
        # shellcheck disable=SC2086
        return ${EXIT_FALSE}
    fi

    logc "${message}"
}


# _pve_local_macs
#
# List readable non-loopback interface addresses from the local Linux namespace.
function _pve_local_macs() (
    [[ -d /sys/class/net ]] || return 1
    if is_zsh; then
        setopt null_glob
    fi

    local address_file mac
    for address_file in /sys/class/net/*/address; do
        [[ "$address_file" == */lo/address || ! -r "$address_file" ]] && continue
        if IFS= read -r mac < "$address_file"; then
            printf '%s\n' "$mac"
        fi
    done
)

# _pve_guest_mac_matches <host> <token> <type> <location-json>
#
# Check local interface addresses against the running guest's current config.
function _pve_guest_mac_matches() {
    local -r api_host="$1" token="$2" guest_type="$3" location="$4"
    local macs config_path config

    macs="$(_pve_local_macs)" && [[ -n "$macs" ]] || return 1
    config_path="$(jq -r '"/nodes/\(.node)/\(.type)/\(.vmid)/config?current=1"' <<< "$location")" || return 1
    config="$(_pve_http_get "$api_host" "$PROXMOX_API_PORT" "$config_path" "$token")" || return 1

    jq -e --arg macs "$macs" --arg guest_type "$guest_type" '
        def configured_mac:
            if $guest_type == "lxc" then
                select(startswith("hwaddr=")) | ltrimstr("hwaddr=")
            else
                # QEMU netN properties encode the MAC as macaddr= or a NIC model alias.
                capture("^[^=]+=(?<mac>([0-9a-f]{2}:){5}[0-9a-f]{2})$").mac
            end;
        ($macs | ascii_downcase | split("\n")) as $local
        | any(.data | to_entries[] | select(.key | test("^net[0-9]+$"))
            | .value | strings | ascii_downcase | split(",")[] | configured_mac;
            . as $mac | ($local | index($mac)) != null)
    ' <<< "$config" >/dev/null
}

# _pve_guest_location [type] [verbose] [verify-mac]
#
# Return the unique Proxmox inventory match for the local hostname as JSON.
# When verify-mac is true, require a running guest with a matching local interface.
function _pve_guest_location() {
    local -r guest_type="${1:-}" verbose="${2:-false}" verify_mac="${3:-false}"
    local token guest_hostname api_host result matches='' location
    local -a candidates

    if ! has_command jq || ! has_command curl; then
        printf '%s\n' 'Proxmox guest lookup requires curl and jq.' >&2
        return "$EXIT_CONFIG"
    fi
    if ! token="$(get_pve_api_key)"; then
        printf '%s\n' 'Set PVE_API_TOKEN or configure ~/.config/pve/api-key.env.' >&2
        return "$EXIT_CONFIG"
    fi
    if ! guest_hostname="$(hostname)" || [[ -z "$guest_hostname" ]]; then
        printf '%s\n' 'Could not determine the local hostname.' >&2
        return "$EXIT_CONFIG"
    fi

    candidates=( "${PROXMOX_HOST:-}" "${PROXMOX_FALLBACK:-}" )
    if [[ -z "${PROXMOX_HOST:-}${PROXMOX_FALLBACK:-}" ]]; then
        candidates=( pve.home pve.local pve )
    fi
    for api_host in "${candidates[@]}"; do
        [[ -n "$api_host" ]] || continue
        if result="$(_pve_http_get "$api_host" "$PROXMOX_API_PORT" '/cluster/resources?type=vm' "$token")" &&
            matches="$(jq -ce --arg hostname "$guest_hostname" --arg guest_type "$guest_type" \
                --argjson verify_mac "$verify_mac" '
                def matches_hostname:
                    (.name == $hostname) or (.type == "lxc" and (.name | strings
                        | (split(".")[0] == $hostname or . == ($hostname | split(".")[0]))));
                .data | arrays
                | [.[] | objects
                    | select(.type == "lxc" or .type == "qemu")
                    | select($guest_type == "" or .type == $guest_type)
                    | select(matches_hostname)
                    | select(($verify_mac | not) or .status == "running")
                    | select(.node | strings | test("^[A-Za-z0-9][A-Za-z0-9._-]*$"))
                    | select(.vmid | numbers | . > 0 and . == floor)
                    | {hostname: $hostname, node, vmid, type}]
            ' <<< "$result" 2>/dev/null)"; then
            break
        fi
    done
    if [[ -z "$matches" ]]; then
        printf '%s\n' 'Could not query Proxmox guest inventory. Check PROXMOX_HOST and the API token.' >&2
        return "$EXIT_API"
    fi

    case "$(jq length <<< "$matches")" in
        0)
            printf 'No Proxmox guest matched hostname %s.\n' "$guest_hostname" >&2
            if [[ "$verbose" == true ]]; then
                jq -r '.data[] | "  \(.name) (\(.type)) on \(.node)"' <<< "$result" >&2
            fi
            return "$EXIT_NOTFOUND"
            ;;
        1) ;;
        *)
            printf 'Multiple Proxmox guests matched hostname %s.\n' "$guest_hostname" >&2
            return "$EXIT_NOTFOUND"
            ;;
    esac

    location="$(jq -c '.[0]' <<< "$matches")" || return "$EXIT_API"
    if [[ "$verify_mac" == true ]] && ! _pve_guest_mac_matches "$api_host" "$token" "$guest_type" "$location"; then
        return "$EXIT_NOTFOUND"
    fi
    printf '%s\n' "$location"
}

# whereami [-q|--quiet] [-j|--json] [-v|--verbose]
#
# Find the current guest in Proxmox inventory and report its node and VMID.
function whereami() {
    local quiet=false json=false verbose=false guest_type='' location

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -q|--quiet) quiet=true ;;
            -j|--json) json=true ;;
            -v|--verbose) verbose=true ;;
            -h|--help)
                printf '%s\n' \
                    'Usage: whereami [-q|--quiet] [-j|--json] [-v|--verbose]' \
                    '  --quiet    Print node:vmid' \
                    '  --json     Print hostname, node, vmid, and type as JSON' \
                    '  --verbose  List visible guests when the hostname does not match'
                return 0
                ;;
            *)
                printf 'Unknown whereami option: %s\n' "$1" >&2
                return "$EXIT_CONFIG"
                ;;
        esac
        shift
    done

    if is_lxc; then
        guest_type=lxc
    elif is_kvm_vm; then
        guest_type=qemu
    fi
    location="$(_pve_guest_location "$guest_type" "$verbose")" || return $?

    if [[ "$json" == true ]]; then
        printf '%s\n' "$location"
    elif [[ "$quiet" == true ]]; then
        # jq ends lines with CRLF on Windows
        jq -r '"\(.node):\(.vmid)"' <<< "$location" | tr -d '\r'
    else
        jq -r '"Hostname:  \(.hostname)\nNode:      \(.node)\nVMID:      \(.vmid)\nType:      \(.type)"' <<< "$location" | tr -d '\r'
    fi
}

# CLI invocation handler - allows running script directly with a function name
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Set up paths for sourcing dependencies
    UTILS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    ROOT="${UTILS%"/utils"}"

    cmd="${1:-}"
    shift 2>/dev/null || true

    if [[ -z "$cmd" || "$cmd" == "--help" || "$cmd" == "-h" ]]; then
        script_name="$(basename "${BASH_SOURCE[0]}")"
        echo "Usage: $script_name <function> [args...]"
        echo ""
        echo "Available functions:"
        # List all functions that don't start with _
        declare -F | awk '{print $3}' | grep -v '^_' | sort | sed 's/^/  /'
        exit 0
    fi

    # Check if function exists and call it
    if declare -f "$cmd" > /dev/null 2>&1; then
        "$cmd" "$@"
    else
        echo "Error: Unknown function '$cmd'" >&2
        echo "Run '$(basename "${BASH_SOURCE[0]}") --help' for available functions" >&2
        exit 1
    fi
fi
