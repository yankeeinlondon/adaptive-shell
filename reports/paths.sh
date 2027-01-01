#!/usr/bin/env bash

if [ -z "${ADAPTIVE_SHELL:-}" ] || [[ "${ADAPTIVE_SHELL:-}" == "" ]]; then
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

# shellcheck source="../utils/color.sh"
source "${UTILS}/color.sh"
# shellcheck source="../utils/logging.sh"
source "${UTILS}/logging.sh"
# shellcheck source="../utils/color.sh"
source "${UTILS}/color.sh"
# shellcheck source="../utils/env.sh"
source "${UTILS}/env.sh"


# paths_for_env()
#
# Gather's the file paths which should be added to the PATH variable
# during the initialization of the user's shell.
#
# - each path will have a "name", "duplicate", and "path" property
# - the "duplicate" property is a boolean flag indicating whether
#   the
function paths_for_env() {
    local -a paths=()

    # Add real paths
    if dir_exists "${HOME}/bin"; then
        paths+=("User Binaries" "$(has_path "${HOME}/bin")" "${HOME}/bin")
    fi

    if dir_exists "/usr/local/bin"; then
        paths+=("/usr/local" "$(has_path "/usr/local/bin")" "/usr/local/bin")
    fi

    if is_mac && dir_exists "/opt/homebrew/bin"; then
        paths+=("Homebrew" "$(has_path "/opt/homebrew/bin")" "/opt/homebrew/bin")
    fi

    if dir_exists "${HOME}/.cargo/bin"; then
        paths+=("Cargo" "$(has_path "${HOME}/.cargo/bin")" "${HOME}/.cargo/bin")
    fi

    if dir_exists "${HOME}/.atuin/bin"; then
        paths+=("Atuin" "$(has_path "${HOME}/.atuin/bin")" "${HOME}/.atuin/bin")
    fi


    if dir_exists "${HOME}/.local/bin"; then
        paths+=(".local" "$(has_path "${HOME}/.local/bin")" "${HOME}/.local/bin")
    fi


    local bun_dir node_dir
    if bun_dir="$(bun_bin_dir)" && [ -d "${bun_dir}" ]; then
        paths+=("Bun" "$(has_path "${bun_dir}")" "${bun_dir}")
    fi

    if node_dir="$(linked_node_bin_dir)" && ! has_path "${node_dir}" > /dev/null; then
        paths+=("npm" "false" "${node_dir}")
    fi
    if node_dir="$(windows_node_bin_dir)" && [ -d "${node_dir}" ]; then
        paths+=("Node.js" "$(has_path "${node_dir}")" "${node_dir}")
    fi

    if [ -n "${LOCALAPPDATA:-}" ] && has_command "cygpath" && is_windows; then
        local winget_dir
        if winget_dir="$(cygpath -u "${LOCALAPPDATA}/Microsoft/WinGet/Links")" && [ -d "${winget_dir}" ]; then
            paths+=("WinGet Links" "$(has_path "${winget_dir}")" "${winget_dir}")
        fi
    fi

    if dir_exists "${HOME}/.nix-profile/bin"; then
        paths+=("Nix" "$(has_path "${HOME}/.nix-profile/bin")" "${HOME}/.nix-profile/bin")
    fi

    if dir_exists "${HOME}/.opencode/bin"; then
        paths+=("Opencode" "$(has_path "${HOME}/.opencode/bin")" "${HOME}/.opencode/bin")
    fi

    local IFS='|'
    echo "${paths[*]}"
}


# report_paths()
#
# Reports all paths which should be added to PATH variable during the
# initialization of the user's shell.
function report_paths() {
    setup_colors

    local paths_output
    paths_output=$(paths_for_env 2>/dev/null || true)

    if [[ -z "${paths_output}" ]]; then
        log "none"
        return 0
    fi

    # Enable word splitting for zsh
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        setopt local_options sh_word_split
    fi

    # Process pipe-separated triplets
    # NOTE: Cannot use 'path' as variable name - in zsh it's tied to PATH
    local name dup dir_path
    local count=0
    local IFS='|'

    for item in ${paths_output}; do
        case $count in
            0) name="$item"; count=1 ;;
            1) dup="$item"; count=2 ;;
            2)
                dir_path="$item"
                count=0
                if [[ "${dup}" == "true" ]]; then
                    log "- ${BOLD}${GREEN}${name}${RESET} ${ITALIC}as${RESET} ${BLUE}${dir_path}${RESET}"
                else
                    log "- ${BOLD}${GREEN}${name}${RESET} ${ITALIC}as${RESET} ${BLUE}${dir_path}${RESET}${YELLOW}*${RESET}"
                fi
                ;;
        esac
    done
}

# append_to_path()
#
# Appends detected paths to the PATH environment variable.
# Only adds paths that don't already exist in PATH (based on the duplicate flag).
# Preserves existing PATH entries and appends new paths at the end.
function append_to_path() {
    local paths_output
    paths_output=$(paths_for_env 2>/dev/null || true)

    if [[ -z "${paths_output}" ]]; then
        return 0
    fi

    # Enable word splitting for zsh (save and restore option state)
    local zsh_opts_set=0
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        if [[ ! -o sh_word_split ]]; then
            setopt sh_word_split
            zsh_opts_set=1
        fi
    fi

    # Process pipe-separated triplets: name, is_duplicate, dir_path
    # NOTE: Cannot use 'path' as variable name - in zsh, 'path' is tied to 'PATH'
    # and declaring 'local path' will empty PATH!
    local name dup dir_path
    local count=0
    local IFS='|'

    for item in ${paths_output}; do
        case $count in
            0) name="$item"; count=1 ;;
            1) dup="$item"; count=2 ;;
            2)
                dir_path="$item"
                count=0
                # Only append if not already in PATH (dup != "true")
                if [[ "${dup}" != "true" ]] && [[ -n "${dir_path}" ]]; then
                    export PATH="${PATH}:${dir_path}"
                fi
                ;;
        esac
    done

    # Restore zsh option state
    if [[ $zsh_opts_set -eq 1 ]]; then
        unsetopt sh_word_split
    fi
}

# Call the main function when script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    report_paths
    remove_colors
fi
