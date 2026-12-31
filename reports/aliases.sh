#!/usr/bin/env bash

if [ -z "${ADAPTIVE_SHELL:-}" ] || [[ "${ADAPTIVE_SHELL:-}" == "" ]]; then
    UTILS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ "${UTILS}" == *"/utils" ]]; then
        ROOT="${UTILS%"/utils"}"
    else
        ROOT="$UTILS"
    fi
else
    ROOT="${ADAPTIVE_SHELL}"
    UTILS="${ROOT}/utils"
fi

source "${ROOT}/utils.sh"
source "${UTILS}/color.sh"
source "${UTILS}/errors.sh"
allow_errors

# __eza [eza options] [paths...]
#
# Runs `eza` for the `ls`-style aliases. When stdin is a terminal, or
# `--stdin` is passed, the arguments go to `eza` unchanged.
#
# Otherwise eza (0.23.5 at least) reads the paths to list from stdin
# whenever no path is given. Under an agent or script, stdin is often a
# pipe that never closes, so `ls` hangs. In that case stdin is closed and
# `.` is added when no path was given. Option values are not counted as
# paths: required ones (`-L 3`, bundled `-lTL 3`, `--sort name`) and the
# optional words that follow `--icons`, `--hyperlink`, `--color`,
# `--classify`, `--color-scale` or `--absolute` (`always`, `auto`, `never`,
# `all`, `age`, `size`, `on`, `off`, `follow`). Everything after `--` is a
# path.
function __eza() {
    if [[ ! -t 0 && " $* " != *" --stdin "* ]]; then
        local arg
        local has_path=0
        # 0 = next arg is free, 1 = next arg is a required value,
        # 2 = next arg is a value only if it is one of the optional words,
        # 3 = options have ended, so next arg is a path
        local expect_value=0

        for arg in "$@"; do
            if [[ $expect_value -eq 3 ]]; then
                has_path=1
                break
            fi
            if [[ $expect_value -eq 1 ]]; then
                expect_value=0
                continue
            fi
            if [[ $expect_value -eq 2 ]]; then
                case "$arg" in
                    always|auto|never|all|age|size|on|off|follow)
                        continue
                        ;;
                esac
                expect_value=0
            fi
            case "$arg" in
                -L|--level|-w|--width|-I|--ignore-glob|-s|--sort|-t|--time|--time-style|--color-scale-mode|--colour-scale-mode)
                    expect_value=1
                    ;;
                -F|--classify|--color|--colour|--icons|--hyperlink|--color-scale|--colour-scale|--absolute)
                    expect_value=2
                    ;;
                --)
                    expect_value=3
                    ;;
                --*)
                    ;;
                -*[LwIst])
                    expect_value=1
                    ;;
                -*F)
                    expect_value=2
                    ;;
                -*)
                    ;;
                *)
                    has_path=1
                    ;;
            esac
        done

        if [[ $has_path -eq 0 ]]; then
            set -- "$@" .
        fi
        command eza "$@" </dev/null
    else
        command eza "$@"
    fi
}

function aliases_for_env() {
    local -a aliases=()

    if has_command "kubectl"; then
        aliases+=(
            "k" "kubectl"
        )
    fi

    if has_command "nvim"; then
        aliases+=(
            "v" "nvim"
        )
    fi

    if has_command "lazygit"; then
        aliases+=(
            "lg" "lazygit"
        )
    fi

    if has_command "batcat"; then
        aliases+=(
            "cat" "batcat"
        )
    fi

    if type "bat" &>/dev/null; then
        aliases+=(
            "cat" "bat"
        )
    fi

    if type "nala" &>/dev/null; then
        aliases+=(
            "apt" "nala"
        )
    fi

    if has_command "btop"; then
        aliases+=(
            "top" "btop"
        )
    elif has_command "htop"; then
        aliases+=(
            "top" "htop"
        )
    fi

    if has_command "python3"; then
        aliases+=(
            "python" "python3"
        )
    fi

    if has_command "eza"; then
        aliases+=(
            "ls" "__eza --icons=always --hyperlink --group"
            "la" "__eza -a --icons=always --hyperlink --group"
            "ll" "__eza -lhga --git --hyperlink --group"
            "ld" "__eza -lDga --git --hyperlink --group"
            "lt" "__eza -lTL 3 --icons=always --hyperlink --group"
        )
    elif has_command "exa"; then
        aliases+=(
            "ls" "exa --icons"
            "la" "exa --icons -a"
            "ll" "exa -lhga --git"
            "ld" "exa -lDga --git"
            "lt" "exa -lTL 3"
        )
    fi

    local IFS='|'
    local output="${aliases[*]}"

    echo "${output}"
}

# set_aliases
#
# Applies aliases determined by the environment so they're available in the
# current shell session.
function set_aliases() {
    local aliases_output
    aliases_output="$(aliases_for_env)"

    if [[ -z "${aliases_output}" ]]; then
        return 0
    fi

    # Enable word splitting for zsh
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        setopt local_options sh_word_split
    fi

    # Convert pipe-separated string to items
    local short target
    local toggle=0
    local IFS='|'

    for item in ${aliases_output}; do
        if [[ $toggle -eq 0 ]]; then
            short="$item"
            toggle=1
        else
            target="$item"
            toggle=0
            if [[ -n "${short}" && -n "${target}" ]]; then
                builtin alias "${short}=${target}"
            fi
        fi
    done
}

# complete_eza_aliases
#
# Gives `__eza` the zsh completions of `eza`, because zsh completes an alias
# such as `ls` as the command it expands to. File names are completed when
# `eza` has no completions installed. Does nothing outside zsh, without `eza`,
# or before `compinit` has run.
function complete_eza_aliases() {
    # one-shot when run as a prompt hook
    if has_function "add-zsh-hook"; then
        add-zsh-hook -d precmd complete_eza_aliases
    fi

    if ! is_zsh || ! has_command "eza" || ! has_function "compdef"; then
        return 0
    fi

    # shellcheck disable=SC2154
    if [[ -n "${_comps[eza]:-}" ]]; then
        compdef __eza=eza
    else
        compdef _files __eza
    fi
}

# schedule_eza_completions
#
# Runs `complete_eza_aliases` once, before the first prompt. A `compinit` later
# in the user's `.zshrc` discards earlier `compdef` calls, so it has to wait
# until the startup files are done.
function schedule_eza_completions() {
    if is_zsh && has_command "eza"; then
        autoload -Uz add-zsh-hook
        add-zsh-hook precmd complete_eza_aliases
    fi
}

# report_aliases
#
# Reports to screen the aliases which have been setup for the
# the system based on detected features.
function report_aliases() {
    setup_colors

    local aliases_output
    aliases_output=$(aliases_for_env)

    if [[ -z "${aliases_output}" ]]; then
        log "none"
        return 0
    fi

    # Enable word splitting for zsh
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        setopt local_options sh_word_split
    fi

    # Process pipe-separated pairs
    local short name
    local toggle=0
    local IFS='|'

    for item in ${aliases_output}; do
        if [[ $toggle -eq 0 ]]; then
            short="$item"
            toggle=1
        else
            name="$item"
            toggle=0
            log "- the alias ${BOLD}${GREEN}${short}${RESET} ${ITALIC}maps to${RESET} ${BLUE}${name}${RESET}"
        fi
    done
}

# Call the main function when script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    report_aliases
    remove_colors
fi
