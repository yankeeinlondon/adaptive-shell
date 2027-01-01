#!/usr/bin/env bash

# Source guard - prevents re-execution when sourced multiple times. Add each new
# function that adaptive.sh calls, or shells that loaded an older version of this
# file will not get it when they source adaptive.sh again.
[[ -n "${__ENV_SH_LOADED:-}" ]] && declare -f "append_to_path" "use_adaptive_editor_paths" "repair_shell_var" "warn_archived_ssh_keys" "warn_exported_secrets" "linked_node_bin_dir" > /dev/null && return
__ENV_SH_LOADED=1

# append_to_path <path>
#
# Appends the path passed in to the PATH env variable
# and re-exports PATH
function append_to_path() {
    local -r new="${1:?No path passed into append_to_path()!}"
    local -r current="${PATH:-}"
    local -r newPath="${current};${new}"

    export PATH="${newPath}"
    echo "${newPath}"
}

# has_path()
#
# checks whether the passed in path already exists in $PATH
# variable
function has_path() {
    local -r find="${1:?no path passed into has_path()!}"

    if contains "${find}" "${PATH:- }"; then
        echo "true"
        return 0
    else
        echo "false"
        return 1
    fi
}

# bun_bin_dir
#
# Prints the directory used by Bun's standalone installer.
function bun_bin_dir() {
    local bun_home="${BUN_INSTALL:-${HOME}/.bun}"
    if has_command "cygpath" && is_windows; then
        bun_home="$(cygpath -u "${BUN_INSTALL:-${USERPROFILE:-${HOME}}/.bun}")" || return 1
    fi
    printf '%s/bin\n' "${bun_home}"
}

# linked_node_bin_dir
#
# A symlink to Node can leave npm's global tools beside the real binary
# outside PATH. Find them without starting npm on every shell startup.
function linked_node_bin_dir() {
    local node_bin target
    node_bin="$(command -v node)" || return 1
    [ -L "${node_bin}" ] && has_command readlink || return 1
    target="$(readlink "${node_bin}")" || return 1
    case "${target}" in
        /*) ;;
        *) target="${node_bin%/*}/${target}" ;;
    esac
    [ -x "${target%/*}/npm" ] || return 1
    (CDPATH='' cd -P "${target%/*}" && pwd)
}

# windows_node_bin_dir
#
# Prints the default Node.js MSI install directory for Git Bash.
function windows_node_bin_dir() {
    local -r program_files="${ProgramW6432:-${PROGRAMW6432:-${ProgramFiles:-${PROGRAMFILES:-}}}}"
    if [ -n "${program_files}" ] && is_windows && has_command "cygpath"; then
        cygpath -u "${program_files}/nodejs"
    fi
}

# adaptive_editor_install_dir
#
# Prints the directory containing Adaptive's managed editor tools.
function adaptive_editor_install_dir() {
    printf '%s\n' "${HOME}/.local/share/adaptive"
}

# repair_shell_var
#
# Turns $SHELL back into an absolute path when it holds a bare name such as
# `zsh`. OpenSSH, editors and other tools run commands through $SHELL and
# refuse a value that is not a path. Earlier versions of adaptive.sh caused
# this, so it repairs shells started before that fix. Works in Bash and zsh.
function repair_shell_var() {
    case "${SHELL:-}" in
        "" | /*) return 0 ;;
    esac
    local resolved=""
    if [ -n "${ZSH_VERSION:-}" ]; then
        resolved="$(whence -p "${SHELL}" 2> /dev/null)"
    else
        resolved="$(type -P "${SHELL}" 2> /dev/null)"
    fi
    if [ -z "${resolved}" ] || [ ! -x "${resolved}" ]; then
        return 1
    fi
    export SHELL="${resolved}"
}

# adaptive_ssh_shim_dir
#
# Prints the directory of links to the post-quantum OpenSSH tools. Its
# `source` file names the directory the links point into.
function adaptive_ssh_shim_dir() {
    printf '%s\n' "$(adaptive_editor_install_dir)/ssh/bin"
}

# archived_ssh_keys
#
# Prints the private RSA, elliptic-curve and experimental post-quantum keys in
# ~/.ssh that the bootstrap archived as `<key>_old`, `<key>_old2` and so on. Works in Bash and zsh.
function archived_ssh_keys() {
    [ -z "${ZSH_VERSION:-}" ] || setopt local_options null_glob
    local key
    for key in "${HOME}/.ssh/id_rsa_old"* "${HOME}/.ssh/id_ed25519_old"* "${HOME}/.ssh/id_ecdsa_old"* \
        "${HOME}/.ssh/id_mldsa44_ed25519_old"*; do
        [ -f "${key}" ] || continue
        # Leaves out public keys and certificates
        case "${key##*_old}" in
            *[!0-9]*) continue ;;
        esac
        printf '%s\n' "${key}"
    done
}

# warn_archived_ssh_keys
#
# Warns on stderr while archived SSH keys are still in ~/.ssh, since hosts that
# accept them can still be logged in to with them. Says nothing in a
# non-interactive shell, where output can break tools like scp.
function warn_archived_ssh_keys() {
    [[ "$-" == *i* ]] || return 0
    local key names=""
    while IFS= read -r key; do
        [ -z "${key}" ] || names="${names:+${names}, }${key##*/}"
    done <<< "$(archived_ssh_keys)"
    [ -n "${names}" ] || return 0
    logc "{{YELLOW}}⚠{{RESET}} archived SSH keys in ~/.ssh: {{BOLD}}${names}{{RESET}}"
    logc "    {{CYAN}}→{{RESET}} {{BOLD}}adaptive_bootstrap{{RESET}} checks your hosts and offers to delete them"
}

# exported_secret_names <file>
#
# Prints the name of each variable containing TOKEN or API_KEY that the shell
# startup file exports, one per line. Commented-out lines are ignored, and
# values are never printed.
function exported_secret_names() {
    local -r file="${1:?no file passed to exported_secret_names()}"
    [ -r "${file}" ] || return 0
    awk '
        /^[[:space:]]*#/ { next }
        {
            line = " " $0
            while (match(line, /[[:space:];&|({](export|(declare|typeset)[[:space:]]+-[A-Za-z]*x[A-Za-z]*)[[:space:]]+/)) {
                line = substr(line, RSTART + RLENGTH)
                # the first name may have no value; later ones need "=" so
                # that words inside a value are not taken for names
                rest = line
                pattern = "^[A-Za-z_][A-Za-z0-9_]*"
                while (match(rest, pattern)) {
                    name = substr(rest, RSTART, RLENGTH)
                    gsub(/[[:space:]=]/, "", name)
                    if (name ~ /TOKEN|API_KEY/ && !seen[name]++) print name
                    rest = substr(rest, RSTART + RLENGTH)
                    pattern = "[[:space:]][A-Za-z_][A-Za-z0-9_]*="
                }
            }
        }
    ' "${file}"
}

# warn_exported_secrets
#
# Warns on stderr when ~/.zshrc or ~/.bashrc exports a variable whose name
# contains TOKEN or API_KEY, and suggests ~/.env, which adaptive.sh loads and
# exports. Says nothing in a non-interactive shell.
function warn_exported_secrets() {
    [[ "$-" == *i* ]] || return 0
    local file label name names found=0
    for file in "${ZDOTDIR:-${HOME}}/.zshrc" "${HOME}/.bashrc"; do
        names=""
        while IFS= read -r name; do
            [ -z "${name}" ] || names="${names:+${names}, }${name}"
        done <<< "$(exported_secret_names "${file}")"
        [ -n "${names}" ] || continue
        found=1
        label="${file#"${HOME}/"}"
        [ "${label}" = "${file}" ] || label="~/${label}"
        logc "- {{YELLOW}}WARN:{{RESET}} {{BOLD}}${label}{{RESET}} exports what look like secrets: ${names}"
    done
    [ "${found}" -eq 1 ] || return 0
    logc "  {{DIM}}move them to a private file such as {{RESET}}{{BOLD}}~/.env{{RESET}}{{DIM}} (mode 400), which adaptive.sh loads and exports{{RESET}}"
}

# use_adaptive_editor_paths
#
# Gives Adaptive's managed editor tools and the post-quantum OpenSSH links
# precedence over older binaries. Works in both the bootstrap child and the
# caller's shell.
function use_adaptive_editor_paths() {
    local -r root="$(adaptive_editor_install_dir)"
    local -r marker="${root}/neovim/active" release_pattern='^release\.[[:alnum:]]+/nvim[[:alnum:]_-]*/bin$'
    local hug_bin="${root}/tree-hugger/bin" tree_sitter_bin="${root}/tree-sitter/bin" nvim_bin="" relative_bin
    local ssh_bin ssh_source=""
    ssh_bin="$(adaptive_ssh_shim_dir)"
    if [ -r "${marker}" ] && IFS= read -r relative_bin < "${marker}" &&
        [[ "${relative_bin}" =~ ${release_pattern} ]]; then
        nvim_bin="${root}/neovim/${relative_bin}"
    fi
    [ -x "${hug_bin}/hug" ] || [ -x "${hug_bin}/hug.exe" ] || hug_bin=""
    [ -x "${tree_sitter_bin}/tree-sitter" ] || [ -x "${tree_sitter_bin}/tree-sitter.exe" ] || tree_sitter_bin=""
    [ -x "${nvim_bin}/nvim" ] || [ -x "${nvim_bin}/nvim.exe" ] || nvim_bin=""
    # The links are only used while the OpenSSH they point to is still installed
    if [ -r "${ssh_bin}/../source" ]; then
        IFS= read -r ssh_source < "${ssh_bin}/../source" || true
    fi
    if [ -z "${ssh_source}" ] || [ ! -x "${ssh_source}/ssh" ] || [ ! -x "${ssh_bin}/ssh" ]; then
        ssh_bin=""
    fi

    local bin_dir entry remaining
    for bin_dir in "${hug_bin}" "${tree_sitter_bin}" "${nvim_bin}" "${ssh_bin}"; do
        [ -n "${bin_dir}" ] || continue
        entry=":${bin_dir}:"
        remaining=":${PATH:-}:"
        while [[ "${remaining}" == *"${entry}"* ]]; do
            remaining="${remaining%%"${entry}"*}:${remaining#*"${entry}"}"
        done
        remaining="${remaining#:}"
        remaining="${remaining%:}"
        export PATH="${bin_dir}${remaining:+:${remaining}}"
    done
    hash -r 2> /dev/null || true
}

# CLI invocation handler - allows running script directly with a function name
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Set up paths for sourcing dependencies
    UTILS="$(builtin cd "$(dirname "${BASH_SOURCE[0]}")" > /dev/null && builtin pwd)"
    ROOT="${UTILS%"/utils"}"

    # shellcheck source="./detection.sh"
    source "${UTILS}/detection.sh"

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
