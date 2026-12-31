#!/usr/bin/env bash

# Shell completions for the tools that the bootstrap offers. Works in Bash 3.2
# and zsh, and runs nothing until Tab is first pressed for a tool:
#
# - a tool that can print a completion script is asked for it once per shell
# - for the others, commands and options are read from their `--help`
#
# Nothing is written to disk, so an upgraded or reconfigured tool never gets
# outdated completions. Completions that a package or the user installed win.
#
# To add a tool, list it in ADAPTIVE_COMPLETION_TOOLS, add its generator to
# completion_script when it has one, and add completions/zsh/_<tool>.

ADAPTIVE_COMPLETION_TOOLS=(
    agy bun cargo cargo-binstall claude codex curl dust eza fx fzf gh git jq just
    nala npm opencode pi rex rg rustup starship tree-sitter uv uvx wget
)

# _completion_run <command> [args...]
#
# Runs a tool without input, colors or a pager, for at most ten seconds where
# `timeout` is available.
function _completion_run() {
    local -a limit
    limit=()
    ! has_command "timeout" || limit=(timeout 10)
    NO_COLOR=1 COLUMNS=200 PAGER=cat MANPAGER=cat GIT_PAGER=cat \
        command ${limit[@]+"${limit[@]}"} "$@" < /dev/null
}

# completion_script <bash|zsh> <tool>
#
# Prints the completion script that a tool generates for a shell. Fails when it
# has no generator, or an older version prints something else.
function completion_script() {
    local -r shell="${1:?no shell passed to completion_script()}"
    local -r tool="${2:?no tool passed to completion_script()}"
    local script=""
    {
        case "${tool}" in
            # bun takes the shell from SHELL rather than the argument
            bun) script="$(SHELL="/bin/${shell}" _completion_run bun completions "${shell}")" ;;
            cargo) script="$(_completion_run rustup completions "${shell}" cargo)" ;;
            cargo-binstall) script="$(_completion_run cargo-binstall --completions "${shell}")" ;;
            codex | rex) script="$(_completion_run "${tool}" completion "${shell}")" ;;
            fx) script="$(_completion_run fx --comp "${shell}")" ;;
            gh) script="$(_completion_run gh completion -s "${shell}")" ;;
            just) script="$(_completion_run just --completions "${shell}")" ;;
            npm) script="$(_completion_run npm completion)" ;;
            opencode)
                # Older versions would take the option for a project to open
                case "$(_completion_run opencode --help)" in
                    *--completions*) script="$(_completion_run opencode --completions "${shell}")" ;;
                    *) script="$(SHELL="/bin/${shell}" _completion_run opencode completion)" ;;
                esac
                ;;
            rg) script="$(_completion_run rg --generate "complete-${shell}")" ;;
            rustup | starship) script="$(_completion_run "${tool}" completions "${shell}")" ;;
            tree-sitter) script="$(_completion_run tree-sitter complete --shell "${shell}")" ;;
            uv) script="$(_completion_run uv generate-shell-completion "${shell}")" ;;
            uvx) script="$(_completion_run uvx --generate-shell-completion "${shell}")" ;;
            *) return 1 ;;
        esac
    } 2> /dev/null
    case "${shell}:${script}" in
        "zsh:#compdef"*) ;;
        # gh and rex generate scripts that only work with bash-completion loaded
        bash:*_get_comp_words_by_ref*) has_function "_get_comp_words_by_ref" || return 1 ;;
        # Some scripts only load another one
        bash:*complete\ * | bash:*COMPLETE=* | bash:*bash_completion*) ;;
        *) return 1 ;;
    esac
    printf '%s\n' "${script}"
}

# _completion_parse_help <tool>
#
# Reads `--help` output and prints one line per command or option: `c` or `o`,
# the name, and the description, separated by tabs.
function _completion_parse_help() {
    LC_ALL=C awk -v tool="${1}" '
        function add(kind, name, text) {
            if ((kind, name) in seen) return
            seen[kind, name] = 1
            kinds[++count] = kind; names[count] = name; texts[count] = text
        }
        {
            gsub(/\033\[[0-9;]*m/, ""); gsub(/\r/, ""); gsub(/\t/, "        "); gsub(/│/, " ")
            boxed = gsub(/╭|╮|╰|╯|─/, "")
            line = $0
            sub(/ +$/, "", line)
            match(line, /^ */)
            indent = RLENGTH
            line = substr(line, indent + 1)
        }
        line == "" { next }
        line ~ /^-/ {
            # Wrapped descriptions can start with an option too
            if (indent > 10) next
            text = ""
            if (match(line, /   *[^ -]/)) {
                text = substr(line, RSTART); sub(/^ +/, "", text)
                line = substr(line, 1, RSTART - 1)
            }
            gsub(/\[no-\]/, "", line)
            first = count + 1
            parts = split(line, part, /[ ,|]+/)
            for (i = 1; i <= parts && part[i] ~ /^-/; i++) {
                sub(/[=<[(].*/, "", part[i]); sub(/\.+$/, "", part[i])
                if (part[i] ~ /^--?[A-Za-z0-9?][A-Za-z0-9_-]*$/) add("o", part[i], text)
            }
            waiting = (text == "")
            next
        }
        # Some tools put the description of an option on the next line
        waiting && indent > 0 {
            for (i = first; i <= count; i++) texts[i] = line
            waiting = 0
            next
        }
        { waiting = 0 }
        # Tools like rex group their commands under headings of their own
        line ~ /\[command\] \[flags\]$/ { grouped = 1 }
        indent == 0 || boxed {
            listing = (tolower(line) ~ /^( *|.* |sub)(sub)?commands?( \/.*)?:? *$/)
            if (grouped && line ~ /:$/ && tolower(line) !~ /usage|flags|options|arguments|examples/) listing = 1
            level = 0
            next
        }
        listing {
            if (!level) level = indent
            if (indent != level) next
            if (index(line, tool " ") == 1) line = substr(line, length(tool) + 2)
            text = ""
            if (match(line, /   */)) {
                text = substr(line, RSTART + RLENGTH)
                line = substr(line, 1, RSTART - 1)
            }
            parts = split(line, part, / +/)
            for (i = 1; i <= parts; i++) {
                more = sub(/,$/, "", part[i])
                sub(/:$/, "", part[i])
                aliases = split(part[i], alias_name, "|")
                for (j = 1; j <= aliases; j++)
                    if (alias_name[j] ~ /^[A-Za-z][A-Za-z0-9_:-]*$/) add("c", alias_name[j], text)
                if (!more) break
            }
        }
        END { for (i = 1; i <= count; i++) printf "%s\t%s\t%s\n", kinds[i], names[i], texts[i] }
    '
}

# _completion_read_help <tool> [subcommand...]
#
# Sets _ADAPTIVE_HELP to the parsed help of a tool or subcommand. Config, a
# login or the current project can change it, so it is only kept for 30 seconds
# and in the same directory.
function _completion_read_help() {
    local -r key="${PWD}:$*"
    if [ "${_ADAPTIVE_HELP_KEY:-}" = "${key}" ] && [ "$((SECONDS - _ADAPTIVE_HELP_TIME))" -lt 30 ]; then
        return 0
    fi
    case "$*" in
        # Their plain help leaves most of it out. agy prints its help to stderr.
        git) _ADAPTIVE_HELP="$( (_completion_run git help -a; _completion_run git --help) | _completion_parse_help git)" ;;
        curl) _ADAPTIVE_HELP="$(_completion_run curl --help all | _completion_parse_help curl)" ;;
        *) _ADAPTIVE_HELP="$(_completion_run "$@" --help 2>&1 | _completion_parse_help "$*")" ;;
    esac
    _ADAPTIVE_HELP_KEY="${key}"
    _ADAPTIVE_HELP_TIME="${SECONDS}"
}

# _completion_read_level <tool> [word...]
#
# Sets _ADAPTIVE_HELP for the subcommand that the words before the cursor lead
# to. Only words that the help lists as commands are run, with `--help`.
function _completion_read_level() {
    local -r tool="${1}"
    shift
    local -a level
    level=("${tool}")
    local word
    _completion_read_help "${tool}"
    # The help of a git command opens its manual; the others have no commands
    case "${tool}" in
        agy | claude | gh | nala | opencode | pi | rex) ;;
        *) return 0 ;;
    esac
    for word in "$@"; do
        case "${word}" in
            "" | -* | *[!A-Za-z0-9_:-]*) continue ;;
        esac
        case $'\n'"${_ADAPTIVE_HELP}" in
            *$'\nc\t'"${word}"$'\t'*) ;;
            *) continue ;;
        esac
        level+=("${word}")
        _completion_read_help "${level[@]}"
    done
}

# _adaptive_complete_help_bash <command> <current_word>
#
# Bash completion function that offers the commands and options in `--help`.
# Without a match, Bash completes file names.
function _adaptive_complete_help_bash() {
    local -r tool="${1##*/}" current="${2:-}"
    COMPREPLY=()
    [ "${COMP_CWORD}" -ge 1 ] || return 0
    _completion_read_level "${tool}" "${COMP_WORDS[@]:1:COMP_CWORD-1}"
    local kind="c" entry_kind name text
    [[ "${current}" != -* ]] || kind="o"
    while IFS=$'\t' read -r entry_kind name text; do
        [[ "${entry_kind}" = "${kind}" && "${name}" == "${current}"* ]] || continue
        COMPREPLY+=("${name}")
    done <<< "${_ADAPTIVE_HELP}"
}

# _adaptive_complete_bash <command>
#
# Bash completion function that stands in for a tool until Tab is first pressed.
# It replaces itself with the host's completions, the tool's own script or its
# help, in that order, and has Bash try again. Bash 3 cannot try again, so there
# the first Tab completes file names.
function _adaptive_complete_bash() {
    local -r command_name="${1}" tool="${1##*/}"
    local script
    complete -r "${command_name}" 2> /dev/null
    complete -r "${tool}" 2> /dev/null

    # bash-completion 2.12 renamed its loader
    if has_function "_comp_load"; then
        _comp_load "${tool}" > /dev/null 2>&1
    elif has_function "__load_completion"; then
        __load_completion "${tool}" > /dev/null 2>&1
    fi
    if ! complete -p "${tool}" > /dev/null 2>&1 && script="$(completion_script bash "${tool}")"; then
        eval "${script}" 2> /dev/null
    fi
    complete -p "${tool}" > /dev/null 2>&1 \
        || complete -o bashdefault -o default -F _adaptive_complete_help_bash "${tool}"
    return 124
}

# _adaptive_complete_help_zsh <tool>
#
# zsh completion function that offers the commands and options in `--help`, with
# their descriptions, and file names when none match.
function _adaptive_complete_help_zsh() {
    # shellcheck disable=SC2154 # zsh sets `words` and `CURRENT`
    _completion_read_level "${1}" "${words[@]:1:$((CURRENT - 2))}"
    local -a found
    found=()
    local kind="c" entry_kind name text
    [[ "${PREFIX:-}" != -* ]] || kind="o"
    while IFS=$'\t' read -r entry_kind name text; do
        [[ "${entry_kind}" = "${kind}" ]] || continue
        # _describe splits the name from the description at the first colon
        name="${name//:/\\:}"
        found+=("${name}${text:+:${text}}")
    done <<< "${_ADAPTIVE_HELP}"
    if [ "${#found[@]}" -gt 0 ]; then
        if [ "${kind}" = "o" ]; then
            _describe -o "option" found && return 0
        else
            _describe "command" found && return 0
        fi
    fi
    _default
}

# _adaptive_define_zsh_function <name> <body>
#
# Defines a zsh function the way `autoload -Uz` does: comments are allowed and
# the user's aliases are not expanded.
function _adaptive_define_zsh_function() {
    setopt localoptions interactivecomments noaliases
    # shellcheck disable=SC2034 # `functions` is a special zsh array
    functions[${1}]="${2}"
}

# _adaptive_complete_zsh <tool> [args...]
#
# Called by the stubs in completions/zsh on the first Tab for a tool. Replaces
# the stub `_<tool>` with the tool's own script or its help, then runs it.
function _adaptive_complete_zsh() {
    local -r tool="${1}"
    shift
    if ! has_command "${tool}"; then
        _default
        return
    fi
    local script
    if script="$(completion_script zsh "${tool}")"; then
        _adaptive_define_zsh_function "_${tool}" "${script}" 2> /dev/null
    else
        _adaptive_define_zsh_function "_${tool}" "_adaptive_complete_help_zsh ${tool}"
    fi
    "_${tool}" "$@"
}

# add_tool_completions
#
# Registers the completions of the tools that the bootstrap offers. In zsh this
# has to run before `compinit`, which finds the stubs in completions/zsh.
function add_tool_completions() {
    # adaptive.sh used to write these on every start. `_uv` held the
    # completions of rustup.
    local -r old="${HOME}/.completions"
    if [ -f "${old}/_uv" ] || [ -f "${old}/_rustup" ] || [ -f "${old}/_cargo" ]; then
        command rm -f "${old}/_uv" "${old}/_rustup" "${old}/_cargo"
    fi

    if is_zsh; then
        local -r stubs="${ADAPTIVE_SHELL}/completions/zsh"
        # compinit asks about directories that belong to another user
        [ -O "${stubs}" ] || return 0
        # Last, so that the same completion in any other directory wins
        case ":${FPATH}:" in
            *":${stubs}:"*) ;;
            *) fpath+=("${stubs}") ;;
        esac
    elif is_bash && [[ "$-" == *i* ]]; then
        local tool
        for tool in "${ADAPTIVE_COMPLETION_TOOLS[@]}"; do
            has_command "${tool}" || continue
            complete -p "${tool}" > /dev/null 2>&1 \
                || complete -o bashdefault -o default -F _adaptive_complete_bash "${tool}"
        done
    fi
}

# load_fzf_keys
#
# Loads fzf's keys (Ctrl+R for history, Ctrl+T for files, Alt+C for directories)
# and its `**` completion. Run it before atuin, which then keeps Ctrl+R.
function load_fzf_keys() {
    has_command "fzf" || return 0
    # ble.sh replaces Bash's line editor and has its own version of these
    if is_bash && [ -n "${BLE_VERSION:-}" ]; then
        ble-import -d integration/fzf-completion
        ble-import -d integration/fzf-key-bindings
        return 0
    fi
    local shell script file
    shell="bash"
    ! is_zsh || shell="zsh"
    if script="$(_completion_run fzf "--${shell}" 2> /dev/null)" && [ -n "${script}" ]; then
        eval "${script}"
        return 0
    fi
    # Before 0.48 the scripts were separate files; this is where Debian has them
    for file in completion key-bindings; do
        file="/usr/share/doc/fzf/examples/${file}.${shell}"
        # shellcheck disable=SC1090
        [ ! -r "${file}" ] || source "${file}"
    done
}
