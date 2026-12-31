#!/usr/bin/env bash

# History suggestions: the rest of a command shown in grey while typing. zsh
# uses zsh-autosuggestions and Bash uses ble.sh. Works in Bash 3.2 and zsh.

# _suggestion_data_dirs
#
# Prints the `share` directories that package managers install into. Tests set
# ADAPTIVE_SUGGESTIONS_ROOT to keep the host's own directories out.
function _suggestion_data_dirs() {
    local -r root="${ADAPTIVE_SUGGESTIONS_ROOT:-}"
    printf '%s\n' \
        "${root}/opt/homebrew/share" \
        "${root}/usr/local/share" \
        "${root}/home/linuxbrew/.linuxbrew/share" \
        "${root}/opt/local/share" \
        "${root}/usr/share" \
        "${HOME}/.nix-profile/share" \
        "${root}/run/current-system/sw/share"
}

# zsh_suggestions_file
#
# Prints the path of the installed zsh-autosuggestions plugin, or fails.
function zsh_suggestions_file() {
    local -r name="zsh-autosuggestions"
    local data_dir plugin_dir
    for plugin_dir in "${HOME}/.zsh/${name}" "${HOME}/${name}"; do
        if [ -f "${plugin_dir}/${name}.zsh" ]; then
            printf '%s\n' "${plugin_dir}/${name}.zsh"
            return 0
        fi
    done
    while IFS= read -r data_dir; do
        # Arch and Alpine use the second form
        for plugin_dir in "${data_dir}/${name}" "${data_dir}/zsh/plugins/${name}"; do
            if [ -f "${plugin_dir}/${name}.zsh" ]; then
                printf '%s\n' "${plugin_dir}/${name}.zsh"
                return 0
            fi
        done
    done <<< "$(_suggestion_data_dirs)"
    return 1
}

# bash_suggestions_file
#
# Prints the path of the installed ble.sh, or fails.
function bash_suggestions_file() {
    local data_dir
    while IFS= read -r data_dir; do
        if [ -f "${data_dir}/blesh/ble.sh" ]; then
            printf '%s\n' "${data_dir}/blesh/ble.sh"
            return 0
        fi
    done <<< "${HOME}/.local/share
$(_suggestion_data_dirs)"
    return 1
}

# load_zsh_suggestions
#
# Loads zsh-autosuggestions into the calling zsh when it is installed and not
# loaded yet.
function load_zsh_suggestions() {
    [[ -n "${ZSH_VERSION:-}" && "$-" == *i* ]] || return 0
    ! typeset -f _zsh_autosuggest_start > /dev/null || return 0
    local plugin
    plugin="$(zsh_suggestions_file)" || return 0
    # shellcheck disable=SC1090
    source "${plugin}"
}

# bash_suggestions_to_load
#
# Prints the ble.sh that adaptive.sh should load, or fails. It replaces Bash's
# line editor, so it is only loaded after the user accepted it in the bootstrap,
# and only in an interactive Bash 4+ on a terminal. ble.sh must not be sourced
# in a function, so the caller does that.
function bash_suggestions_to_load() {
    [[ -n "${BASH_VERSION:-}" && -z "${BLE_VERSION:-}" ]] || return 1
    [ "${BASH_VERSINFO[0]}" -ge 4 ] && [ -f "${HOME}/.adaptive-suggestions" ] || return 1
    bash_suggestions_file
}
