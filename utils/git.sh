#!/usr/bin/env bash

# Source guard - must be BEFORE path setup to prevent re-execution
[[ "${__GIT_SH_LOADED:-}" == "9d669474" ]] && declare -f "has_uncommitted_changes" > /dev/null && return 0
__GIT_SH_LOADED="9d669474"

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

# shellcheck source="./logging.sh"
source "${UTILS}/logging.sh"

function has_uncommitted_changes() {
    if ! git diff --quiet || ! git diff --cached --quiet; then
        debug "has_uncommitted_changes" "Repo is dirty (uncommitted changes present)"
        return 0
    else
        debug "has_uncommitted_changes" "Repo is clean (no uncommitted changes)"
        return 1
    fi
}

function has_unpushed_commits() {
    git fetch -q >/dev/null 2>/dev/null
    if [ "$(git rev-parse HEAD)" != "$(git rev-parse @{u})" ]; then
        debug "has_unpushed_commits" "Repo is dirty (local commits not pushed)"
        return 0
    else
        debug "has_unpushed_commits" "Repo is clean (no un-pushed commits)"
        return 1
    fi
}


function git_identity() {
    local name email key origin

    # shellcheck source="../utils/text.sh"
    source "${UTILS}/text.sh"
    # shellcheck source="../utils/link.sh"
    source "${UTILS}/link.sh"

    name="$(git config --get user.name 2>/dev/null || true)"
    email="$(git config --get user.email 2>/dev/null || true)"
    key="$(git config --get user.signingkey 2>/dev/null || true)"
    origin="$(git config --get remote.origin.url 2>/dev/null || true)"

    if is_empty_string "${origin}"; then
        origin=""
    else
        origin=" -> $(link_repo "${origin}")"
    fi


    echo "${name}<$(link_email "${email}")>, ${key}${origin}"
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
