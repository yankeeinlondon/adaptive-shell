#!/usr/bin/env bash

# First-run host bootstrap.
#
# The first time `adaptive.sh` is sourced on a host it asks, in turn,
# whether to install:
#
#   1. the Starship prompt (and a config showing `user@host`)
#   2. switching a Bash login shell to zsh or upgrading Bash 3
#   3. the platform's build tools
#   4. Nala on Debian and Ubuntu, a set of core CLI utilities, then Rex on
#      Debian and Ubuntu
#   5. uv (Python package and project manager)
#   6. Node.js and npm, plus a separate offer for Bun
#   7. Rust (via rustup), `cargo-binstall`, then `just`
#   8. Neovim and Tree-sitter CLI
#   9. a set of AI agent CLIs (only when `curl` is available)
#  10. post-quantum SSH keys
#  11. the Rex server (only in a Rex session)
#  12. the mode of ~/.env
#  13. history suggestions
#
# Everything here is written for bash 3.2+ and runs in a bash child
# process -- `adaptive.sh` may be sourced from zsh, but the install logic
# never runs inside it.
#
# Every command that changes the host goes through `_bootstrap_exec` so
# tests can override that one function and record what would have run.

# Source guard - must be BEFORE path setup to prevent re-execution
[[ "${__BOOTSTRAP_SH_LOADED:-}" == "e737b19b" ]] && declare -f "adaptive_bootstrap_run" > /dev/null && return 0
__BOOTSTRAP_SH_LOADED="e737b19b"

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

# shellcheck source="./logging.sh"
source "${UTILS}/logging.sh"
# shellcheck source="./interactive.sh"
source "${UTILS}/interactive.sh"
# shellcheck source="./os.sh"
source "${UTILS}/os.sh"
# shellcheck source="./detection.sh"
source "${UTILS}/detection.sh"
# shellcheck source="./env.sh"
source "${UTILS}/env.sh"
# shellcheck source="./bootstrap-ssh.sh"
source "${UTILS}/bootstrap-ssh.sh"
# shellcheck source="./rex.sh"
source "${UTILS}/rex.sh"
# shellcheck source="./suggestions.sh"
source "${UTILS}/suggestions.sh"

# The core utilities offered by the bootstrap, in install order.
BOOTSTRAP_CORE_UTILS=(curl git wget fzf gh eza dust jq fx rg)

# The AI agent CLIs offered by the bootstrap, in install order.
BOOTSTRAP_AI_AGENTS=(claude codex opencode agy pi)

# Indents and wraps the questions `confirm` asks, like the report around them.
REPORT_PROMPT_INDENT=4

# Outcome tracking for the end-of-run summary.
BOOTSTRAP_INSTALLED=()
BOOTSTRAP_FAILED=()
# Manual follow-ups the bootstrap could not do itself.
BOOTSTRAP_TODO=()

# Package managers whose index has already been refreshed this run.
__BOOTSTRAP_REFRESHED=" "

# ---------------------------------------------------------------------------
# Host detection
# ---------------------------------------------------------------------------

# is_nixos
#
# Returns true when running on NixOS (not merely a host with Nix installed).
#
# ## Environment Variables
#
# - `ADAPTIVE_OS_RELEASE` -- path to the os-release file to inspect;
#   defaults to /etc/os-release (overridable for tests)
function is_nixos() {
    local -r os_release="${ADAPTIVE_OS_RELEASE:-/etc/os-release}"

    if [ -z "${ADAPTIVE_OS_RELEASE:-}" ] && [ -e /etc/NIXOS ]; then
        return 0
    fi
    if [ -r "${os_release}" ] && grep -qE '^ID="?nixos"?$' "${os_release}"; then
        return 0
    fi
    return 1
}

# host_pkg_manager
#
# Prints the name of the package manager the bootstrap installs with on
# this host: one of brew, port, apt, dnf, yum, pacman, apk, zypper, nix,
# winget, scoop or choco. Prints nothing (and returns 1) when none is
# found.
#
# ## Environment Variables
#
# - `ADAPTIVE_PKG_MANAGER` -- forces a specific manager
function host_pkg_manager() {
    if [ -n "${ADAPTIVE_PKG_MANAGER:-}" ]; then
        echo "${ADAPTIVE_PKG_MANAGER}"
        return 0
    fi

    local candidates=()
    if is_windows; then
        candidates=(winget scoop choco)
    elif is_mac; then
        candidates=(brew port)
    elif is_nixos; then
        candidates=(nix)
    else
        candidates=(apt dnf yum pacman apk zypper nix brew)
    fi

    local mgr probe
    for mgr in "${candidates[@]}"; do
        probe="${mgr}"
        case "${mgr}" in
            apt) probe="apt-get" ;;
            nix) probe="nix-env" ;;
        esac
        if has_command "${probe}"; then
            echo "${mgr}"
            return 0
        fi
    done

    return 1
}

# _bootstrap_exec <cmd> [args...]
#
# Runs a command that changes the host. Tests override this function to
# record calls instead of executing them.
function _bootstrap_exec() {
    "$@"
}

# _bootstrap_output <cmd> [args...]
#
# Runs a quick command and prints its output, stderr included, as dim text
# wrapped and indented under the current step. The output appears once the
# command ends, so do not use this for a command that prompts, shows progress
# or prints a link to open while it waits. It goes through a file because a
# server that the command starts could hold a pipe open.
function _bootstrap_output() {
    local output_file output_line rc=0
    output_file="$(mktemp "${TMPDIR:-/tmp}/adaptive-output.XXXXXX")" || {
        "$@"
        return
    }
    "$@" > "${output_file}" 2>&1 || rc=$?
    while IFS= read -r output_line || [ -n "${output_line}" ]; do
        output_line="${output_line%$'\r'}"
        [ -n "${output_line}" ] || continue
        # Not through `logc`, which would expand backslashes in the output
        printf '\033[2m%s\033[0m\n' "$(_bootstrap_wrap "      " "        " "${output_line}")" >&2
    done < "${output_file}"
    rm -f "${output_file}"
    return "${rc}"
}

# _bootstrap_privileged <cmd> [args...]
#
# Runs a command as root: directly when already root (or on Windows),
# through `sudo` otherwise.
function _bootstrap_privileged() {
    if is_windows || [ "$(id -u 2> /dev/null || echo 0)" -eq 0 ]; then
        _bootstrap_exec "$@"
    elif has_command "sudo"; then
        _bootstrap_exec sudo "$@"
    else
        log_report "    - {{RED}}ERROR:{{RESET}} root access is needed for {{BOLD}}$1{{RESET}} but {{BOLD}}sudo{{RESET}} is not installed"
        return 1
    fi
}

# _bootstrap_state_get <key>
#
# Prints a value that an earlier run recorded, or fails when there is none.
# `~/.adaptive-initialized` holds them as `key=value` lines; the file existing
# at all is what tells adaptive.sh that the first run is over.
function _bootstrap_state_get() {
    local -r state="${HOME}/.adaptive-initialized"
    [ -r "${state}" ] || return 1
    KEY="${1}=" awk '
        index($0, ENVIRON["KEY"]) == 1 { value = substr($0, length(ENVIRON["KEY"]) + 1); found = 1 }
        END { if (found) print value; exit !found }
    ' "${state}"
}

# _bootstrap_state_set <key> [value]
#
# Records a value for later runs, or removes the key when no value is given.
function _bootstrap_state_set() {
    local -r state="${HOME}/.adaptive-initialized"
    local others=""
    if [ -s "${state}" ]; then
        others="$(KEY="${1}=" awk 'index($0, ENVIRON["KEY"]) != 1' "${state}")" || return 1
    elif [ -z "${2:-}" ]; then
        return 0
    fi
    {
        [ -z "${others}" ] || printf '%s\n' "${others}"
        [ -z "${2:-}" ] || printf '%s=%s\n' "${1}" "${2}"
    } > "${state}"
}

# _bootstrap_refresh_path
#
# Prepends the directories the installers used here drop binaries into,
# so a freshly installed tool is found without starting a new shell.
function _bootstrap_refresh_path() {
    local -a dirs=(
        "${HOME}/.local/bin"
        "${HOME}/.cargo/bin"
        "${HOME}/.opencode/bin"
        "${HOME}/.nix-profile/bin"
        "/nix/var/nix/profiles/default/bin"
    )
    if is_mac; then
        dirs+=("/opt/homebrew/bin" "/usr/local/bin")
    fi
    if is_windows && [ -n "${LOCALAPPDATA:-}" ] && has_command "cygpath"; then
        local local_app_data
        local_app_data="$(cygpath -u "${LOCALAPPDATA}")"
        dirs+=(
            "${local_app_data}/Microsoft/WinGet/Links"
            "${local_app_data}/Programs/OpenAI/Codex/bin"
            "${local_app_data}/agy/bin"
            "${HOME}/scoop/shims"
        )
        if [ -n "${APPDATA:-}" ]; then
            dirs+=("$(cygpath -u "${APPDATA}")/npm")
        fi
    fi

    local dir bun_dir node_dir
    if bun_dir="$(bun_bin_dir)" && [ -n "${bun_dir}" ]; then
        dirs+=("${bun_dir}")
    fi
    if node_dir="$(windows_node_bin_dir)" && [ -n "${node_dir}" ]; then
        dirs+=("${node_dir}")
    fi

    if node_dir="$(linked_node_bin_dir)"; then
        case ":${PATH}:" in
            *":${node_dir}:"*) ;;
            *) PATH="${PATH}:${node_dir}" ;;
        esac
    fi

    for dir in "${dirs[@]}"; do
        if [ -d "${dir}" ]; then
            case ":${PATH}:" in
                *":${dir}:"*) ;;
                *) PATH="${dir}:${PATH}" ;;
            esac
        fi
    done
    export PATH
    use_adaptive_editor_paths
}

# ---------------------------------------------------------------------------
# Package specs
# ---------------------------------------------------------------------------

# spec_packages <manager> <spec> [<spec> ...]
#
# Given a list of `manager:package` specs, prints -- one per line, in
# order -- the package names that apply to `manager`.
function spec_packages() {
    local -r mgr="${1:?manager missing in call to spec_packages}"
    shift

    local spec
    for spec in "$@"; do
        if [[ "${spec%%:*}" == "${mgr}" ]]; then
            echo "${spec#*:}"
        fi
    done
}

# core_util_spec <tool>
#
# Prints the `manager:package` specs for one of the bootstrap's core
# utilities. `cargo:` entries are the fallback once Rust is installed.
function core_util_spec() {
    local -r tool="${1:?tool missing in call to core_util_spec}"
    local -a spec=()

    case "${tool}" in
        curl)
            spec=(brew:curl port:curl apt:curl dnf:curl yum:curl pacman:curl apk:curl zypper:curl nix:curl
                winget:cURL.cURL scoop:curl choco:curl)
            ;;
        git)
            spec=(brew:git port:git apt:git dnf:git yum:git pacman:git apk:git zypper:git nix:git
                winget:Git.Git scoop:git choco:git)
            ;;
        wget)
            spec=(brew:wget port:wget apt:wget dnf:wget2-wget dnf:wget yum:wget pacman:wget apk:wget zypper:wget nix:wget
                winget:JernejSimoncic.Wget scoop:wget choco:wget)
            ;;
        fzf)
            spec=(brew:fzf port:fzf apt:fzf dnf:fzf yum:fzf pacman:fzf apk:fzf zypper:fzf nix:fzf
                winget:junegunn.fzf scoop:fzf choco:fzf)
            ;;
        gh)
            spec=(brew:gh port:gh apt:gh dnf:gh yum:gh pacman:github-cli apk:github-cli zypper:gh nix:gh
                winget:GitHub.cli scoop:gh choco:gh)
            ;;
        eza)
            # `exa` is eza's unmaintained predecessor, still the only
            # option in older Debian/Ubuntu repos.
            spec=(brew:eza port:eza apt:eza apt:exa dnf:eza pacman:eza apk:eza zypper:eza nix:eza
                winget:eza-community.eza scoop:eza choco:eza cargo:eza)
            ;;
        dust)
            spec=(brew:dust port:dust apt:du-dust dnf:du-dust dnf:dust pacman:dust apk:dust zypper:dust nix:dust
                winget:bootandy.dust scoop:dust choco:dust cargo:du-dust)
            ;;
        jq)
            spec=(brew:jq port:jq apt:jq dnf:jq yum:jq pacman:jq apk:jq zypper:jq nix:jq
                winget:jqlang.jq scoop:jq choco:jq)
            ;;
        fx)
            spec=(brew:fx port:fx pacman:fx apk:fx nix:fx scoop:fx)
            ;;
        rg)
            spec=(brew:ripgrep port:ripgrep apt:ripgrep dnf:ripgrep yum:ripgrep pacman:ripgrep
                apk:ripgrep zypper:ripgrep nix:ripgrep winget:BurntSushi.ripgrep.MSVC
                scoop:ripgrep choco:ripgrep cargo:ripgrep)
            ;;
        *)
            return 1
            ;;
    esac

    printf '%s\n' "${spec[@]}"
}

# core_util_label <tool>
#
# Prints a short human-readable description of a core utility.
function core_util_label() {
    case "${1:-}" in
        eza) echo "eza (modern ls)" ;;
        dust) echo "dust (modern du)" ;;
        fzf) echo "fzf (fuzzy finder)" ;;
        gh) echo "gh (GitHub CLI)" ;;
        rg) echo "ripgrep (rg)" ;;
        build-tools) echo "build tools (C/C++ compiler, make)" ;;
        *) echo "${1:-}" ;;
    esac
}

# _mac_clt_installed
#
# Returns true when the Xcode Command Line Tools are installed.
function _mac_clt_installed() {
    xcode-select -p > /dev/null 2>&1
}

# _windows_msvc_installed
#
# Returns true when the MSVC C/C++ build tools are installed.
function _windows_msvc_installed() {
    local program_files vswhere
    program_files="$(printenv 'ProgramFiles(x86)' 2> /dev/null || true)"
    [ -n "${program_files}" ] || return 1
    if has_command "cygpath"; then
        program_files="$(cygpath -u "${program_files}")"
    fi
    vswhere="${program_files}/Microsoft Visual Studio/Installer/vswhere.exe"
    [ -x "${vswhere}" ] || return 1
    [ -n "$("${vswhere}" -latest -products '*' \
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 \
        -property installationPath 2> /dev/null | tr -d '\r')" ]
}

# build_tools_present
#
# Returns true when a working C toolchain is already installed.
function build_tools_present() {
    if is_mac; then
        _mac_clt_installed
    elif is_windows; then
        _windows_msvc_installed
    else
        has_command "cc" && has_command "make"
    fi
}

# core_util_present <tool>
#
# Returns true when the given core utility is already installed.
function core_util_present() {
    local -r tool="${1:?tool missing in call to core_util_present}"

    case "${tool}" in
        build-tools) build_tools_present ;;
        eza) has_command "eza" || has_command "exa" ;;
        git)
            has_command "git" || return 1
            # On macOS /usr/bin/git is a shim that only works once the
            # Command Line Tools are installed.
            if is_mac && [[ "$(command -v git)" == "/usr/bin/git" ]]; then
                _mac_clt_installed
            fi
            ;;
        *) has_command "${tool}" ;;
    esac
}

# missing_core_utils
#
# Prints, one per line, the core utilities not yet installed.
function missing_core_utils() {
    local tool
    for tool in "${BOOTSTRAP_CORE_UTILS[@]}"; do
        if ! core_util_present "${tool}"; then
            echo "${tool}"
        fi
    done
}

# ---------------------------------------------------------------------------
# Package installation
# ---------------------------------------------------------------------------

# pm_refresh <manager>
#
# Refreshes the package index of `manager` at most once per run. Fresh
# containers and cloud images ship with empty apt/apk indexes.
function pm_refresh() {
    local -r mgr="${1:?manager missing in call to pm_refresh}"

    case "${__BOOTSTRAP_REFRESHED}" in
        *" ${mgr} "*) return 0 ;;
    esac
    __BOOTSTRAP_REFRESHED="${__BOOTSTRAP_REFRESHED}${mgr} "

    case "${mgr}" in
        apt)
            if has_command "nala"; then
                _bootstrap_privileged nala update
            else
                _bootstrap_privileged apt-get update
            fi
            ;;
        apk) _bootstrap_privileged apk update ;;
        pacman) _bootstrap_privileged pacman -Sy --noconfirm ;;
        *) return 0 ;;
    esac
}

# _nix_profile_verb
#
# Prints the `nix profile` subcommand that adds a package: `add` on Nix
# 2.30+ (where `install` is a deprecated alias), `install` before that.
function _nix_profile_verb() {
    if nix --extra-experimental-features "nix-command flakes" profile add --help > /dev/null 2>&1; then
        echo "add"
    else
        echo "install"
    fi
}

# nix_install <pkg>
#
# Installs a nixpkgs package into the user's profile, using `nix profile`
# when the profile allows it and falling back to `nix-env`. Unfree
# packages (e.g. claude-code) are allowed.
#
# Note: on NixOS this is an imperative install; add the package to
# `configuration.nix` (or home-manager) to make it permanent.
function nix_install() {
    local -r pkg="${1:?package missing in call to nix_install}"

    if has_command "nix"; then
        if _bootstrap_exec env NIXPKGS_ALLOW_UNFREE=1 nix \
            --extra-experimental-features "nix-command flakes" \
            profile "$(_nix_profile_verb)" --impure "nixpkgs#${pkg}"; then
            return 0
        fi
    fi

    if has_command "nix-env"; then
        local channel
        for channel in nixos nixpkgs; do
            if _bootstrap_exec env NIXPKGS_ALLOW_UNFREE=1 nix-env -iA "${channel}.${pkg}"; then
                return 0
            fi
        done
    fi

    return 1
}

# pm_install <manager> <pkg>
#
# Installs one package with the named package manager, without prompting.
function pm_install() {
    local -r mgr="${1:?manager missing in call to pm_install}"
    local -r pkg="${2:?package missing in call to pm_install}"

    pm_refresh "${mgr}" || true

    case "${mgr}" in
        apt)
            if has_command "nala"; then
                _bootstrap_privileged nala install -y "${pkg}"
            else
                _bootstrap_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkg}"
            fi
            ;;
        dnf) _bootstrap_privileged dnf install -y "${pkg}" ;;
        yum) _bootstrap_privileged yum install -y "${pkg}" ;;
        pacman) _bootstrap_privileged pacman -S --needed --noconfirm "${pkg}" ;;
        apk) _bootstrap_privileged apk add "${pkg}" ;;
        zypper) _bootstrap_privileged zypper --non-interactive install "${pkg}" ;;
        brew) _bootstrap_exec brew install "${pkg}" ;;
        port) _bootstrap_privileged port -N install "${pkg}" ;;
        nix) nix_install "${pkg}" ;;
        winget)
            _bootstrap_exec winget install --exact --id "${pkg}" --silent \
                --accept-source-agreements --accept-package-agreements --disable-interactivity
            ;;
        scoop) _bootstrap_exec scoop install "${pkg}" ;;
        choco) _bootstrap_exec choco install -y "${pkg}" ;;
        *)
            log_report "    - {{RED}}ERROR:{{RESET}} unknown package manager {{BOLD}}${mgr}{{RESET}}"
            return 1
            ;;
    esac
}

# cargo_install <crate>
#
# Installs a crate's binaries, preferring prebuilt ones via
# `cargo-binstall` and falling back to compiling with `cargo install`.
function cargo_install() {
    local -r crate="${1:?crate missing in call to cargo_install}"

    if has_command "cargo-binstall"; then
        _bootstrap_exec cargo binstall --no-confirm "${crate}" && return 0
    fi
    if has_command "cargo"; then
        _bootstrap_exec cargo install --locked "${crate}" && return 0
    fi
    return 1
}

# install_from_spec <label> <spec> [<spec> ...]
#
# Installs a tool from a list of `manager:package` specs: each package
# listed for the host's package manager is tried in order, and `cargo:`
# specs are the fallback when Rust is available.
function install_from_spec() {
    local -r label="${1:?label missing in call to install_from_spec}"
    shift

    local mgr pkg
    mgr="$(host_pkg_manager)" || mgr=""

    if [ -n "${mgr}" ]; then
        while IFS= read -r pkg; do
            [ -n "${pkg}" ] || continue
            log_report "    - installing {{BOLD}}{{BLUE}}${label}{{RESET}} {{DIM}}(${mgr}: ${pkg}){{RESET}}"
            if pm_install "${mgr}" "${pkg}" < /dev/null; then
                return 0
            fi
        done <<< "$(spec_packages "${mgr}" "$@")"
    fi

    while IFS= read -r pkg; do
        [ -n "${pkg}" ] || continue
        if has_command "cargo"; then
            log_report "    - installing {{BOLD}}{{BLUE}}${label}{{RESET}} {{DIM}}(cargo: ${pkg}){{RESET}}"
            if cargo_install "${pkg}" < /dev/null; then
                return 0
            fi
        fi
    done <<< "$(spec_packages "cargo" "$@")"

    return 1
}

# install_homebrew
#
# Installs Homebrew on macOS using the official installer.
function install_homebrew() {
    if has_command "brew"; then
        return 0
    fi
    log_report "    - installing {{BOLD}}{{BLUE}}Homebrew{{RESET}}"
    _run_remote_script "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh" bash || return 1
    local prefix
    for prefix in /opt/homebrew /usr/local; do
        if [ -x "${prefix}/bin/brew" ]; then
            eval "$("${prefix}/bin/brew" shellenv)"
            return 0
        fi
    done
    has_command "brew"
}

# install_build_tools_for_host
#
# Installs a C/C++ toolchain and make using the host's conventional
# meta-package: build-essential (Debian/Ubuntu), the development-tools
# group (Fedora/RHEL), base-devel (Arch), build-base (Alpine), the
# devel_basis pattern (openSUSE), the Xcode Command Line Tools (macOS),
# gcc/gnumake (NixOS) or the MSVC Build Tools (Windows).
function install_build_tools_for_host() {
    if build_tools_present; then
        return 0
    fi

    if is_mac; then
        log_report "    - requesting the {{BOLD}}{{BLUE}}Xcode Command Line Tools{{RESET}}"
        log_report "      {{DIM}}a macOS dialog will open; finish it, then open a new shell{{RESET}}"
        _bootstrap_exec xcode-select --install
        return $?
    fi

    if is_windows; then
        log_report "    - installing the {{BOLD}}{{BLUE}}MSVC Build Tools{{RESET}} {{DIM}}(a large download){{RESET}}"
        _bootstrap_exec winget install --exact --id Microsoft.VisualStudio.2022.BuildTools --silent \
            --accept-source-agreements --accept-package-agreements --disable-interactivity \
            --override "--wait --quiet --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
        return $?
    fi

    local mgr
    mgr="$(host_pkg_manager)" || mgr=""
    log_report "    - installing {{BOLD}}{{BLUE}}build tools{{RESET}} {{DIM}}(${mgr:-unknown}){{RESET}}"

    case "${mgr}" in
        apt) pm_install apt build-essential && pm_install apt pkg-config ;;
        dnf)
            pm_refresh dnf
            # dnf5 (Fedora 41+) spells it `group install development-tools`;
            # dnf4 (RHEL and older Fedora) uses `groupinstall`.
            _bootstrap_privileged dnf group install -y development-tools \
                || _bootstrap_privileged dnf groupinstall -y "Development Tools" \
                || true
            _bootstrap_privileged dnf install -y gcc gcc-c++ make pkgconf-pkg-config
            ;;
        yum)
            _bootstrap_privileged yum groupinstall -y "Development Tools" || true
            _bootstrap_privileged yum install -y gcc gcc-c++ make
            ;;
        pacman) pm_install pacman base-devel ;;
        apk) pm_install apk build-base ;;
        zypper) _bootstrap_privileged zypper --non-interactive install -t pattern devel_basis ;;
        nix) nix_install gcc && nix_install gnumake && nix_install pkg-config ;;
        *)
            log_report "    - {{RED}}ERROR:{{RESET}} no known way to install build tools on this host"
            return 1
            ;;
    esac
}

# _install_fx_release
#
# Installs the upstream fx binary in the user's PATH when the host package
# manager does not carry it.
function _install_fx_release() (
    has_command "curl" || return 1
    local platform arch suffix="" tmp
    local -r bin_dir="${HOME}/.local/bin"
    if is_windows; then
        platform=windows
        suffix=.exe
    elif is_mac; then
        platform=darwin
    elif is_linux; then
        platform=linux
    else
        return 1
    fi
    case "$(uname -m)" in
        x86_64|amd64) arch=amd64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) return 1 ;;
    esac

    log_report "    - installing {{BOLD}}{{BLUE}}fx{{RESET}} {{DIM}}(upstream binary){{RESET}}"
    _bootstrap_exec mkdir -p "${bin_dir}" || return 1
    tmp="$(mktemp "${bin_dir}/.fx.XXXXXX")" || return 1
    trap 'rm -f "${tmp}"' EXIT
    _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${tmp}" \
        "https://github.com/antonmedv/fx/releases/latest/download/fx_${platform}_${arch}${suffix}" &&
        _bootstrap_exec chmod +x "${tmp}" &&
        _bootstrap_exec mv -f "${tmp}" "${bin_dir}/fx${suffix}"
)

# install_core_util <tool>
#
# Installs one of the bootstrap's core utilities.
function install_core_util() {
    local -r tool="${1:?tool missing in call to install_core_util}"

    if core_util_present "${tool}"; then
        return 0
    fi

    if [[ "${tool}" == "build-tools" ]]; then
        install_build_tools_for_host
        return $?
    fi

    local -a spec=()
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] && spec+=("${line}")
    done <<< "$(core_util_spec "${tool}")"

    if ! install_from_spec "$(core_util_label "${tool}")" "${spec[@]}"; then
        [[ "${tool}" == "fx" ]] && _install_fx_release || return 1
    fi
    _bootstrap_refresh_path
    core_util_present "${tool}"
}

# install_core_utils [<tool> ...]
#
# Installs the given core utilities (default: every missing one) and
# records the outcome for the summary.
function install_core_utils() {
    local -a tools=("$@")
    if [ "${#tools[@]}" -eq 0 ]; then
        local line
        while IFS= read -r line; do
            [ -n "${line}" ] && tools+=("${line}")
        done <<< "$(missing_core_utils)"
    fi

    if is_mac && ! has_command "brew" && ! has_command "port"; then
        log_report "    - the core utilities are installed with {{BOLD}}Homebrew{{RESET}}, which is not installed"
        if confirm "Install Homebrew now?"; then
            install_homebrew || BOOTSTRAP_FAILED+=("Homebrew")
        fi
    fi

    local tool
    for tool in "${tools[@]}"; do
        if install_core_util "${tool}"; then
            BOOTSTRAP_INSTALLED+=("$(core_util_label "${tool}")")
        else
            log_report "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}$(core_util_label "${tool}"){{RESET}}"
            BOOTSTRAP_FAILED+=("$(core_util_label "${tool}")")
        fi
    done
}

# _bootstrap_clear_failure <label>
#
# Removes `label` from the failures recorded for the summary (used when a
# later step installs it after all).
function _bootstrap_clear_failure() {
    local -r label="${1:?label missing in call to _bootstrap_clear_failure}"
    local -a kept=()
    local item
    for item in ${BOOTSTRAP_FAILED[@]+"${BOOTSTRAP_FAILED[@]}"}; do
        [[ "${item}" == "${label}" ]] || kept+=("${item}")
    done
    BOOTSTRAP_FAILED=(${kept[@]+"${kept[@]}"})
}

# retry_core_utils_with_cargo
#
# Once Rust is available, retries failed installs for core utilities that
# have a crate.
function retry_core_utils_with_cargo() {
    has_command "cargo" || return 0

    local tool crate label
    for tool in eza dust rg; do
        core_util_present "${tool}" && continue
        label="$(core_util_label "${tool}")"
        printf '%s\n' "${BOOTSTRAP_FAILED[@]}" | grep -Fxq "${label}" || continue
        # shellcheck disable=SC2046 # word-splitting the spec list is intended
        crate="$(spec_packages cargo $(core_util_spec "${tool}") | head -n 1)"
        [ -n "${crate}" ] || continue
        log_report "    - retrying {{BOLD}}{{BLUE}}${label}{{RESET}} with cargo"
        if cargo_install "${crate}" < /dev/null && core_util_present "${tool}"; then
            BOOTSTRAP_INSTALLED+=("${label} (cargo)")
            _bootstrap_clear_failure "${label}"
        fi
    done
}

# ---------------------------------------------------------------------------
# Remote installers
# ---------------------------------------------------------------------------

# _run_remote_script <url> <interpreter> [args...]
#
# Downloads an installer script to a temp file and runs it with
# `interpreter`. Unlike `curl | sh` a failed download is detected, and the
# installer's stdin stays attached to the terminal.
function _run_remote_script() {
    local -r url="${1:?url missing in call to _run_remote_script}"
    local -r interpreter="${2:?interpreter missing in call to _run_remote_script}"
    shift 2

    if ! has_command "curl"; then
        log_report "    - {{RED}}ERROR:{{RESET}} {{BOLD}}curl{{RESET}} is needed to download ${url}"
        return 1
    fi

    local tmp rc
    tmp="$(mktemp "${TMPDIR:-/tmp}/adaptive-installer.XXXXXX")" || return 1
    if ! _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${tmp}" "${url}"; then
        log_report "    - {{RED}}ERROR:{{RESET}} failed to download ${url}"
        rm -f "${tmp}"
        return 1
    fi
    _bootstrap_exec "${interpreter}" "${tmp}" "$@"
    rc=$?
    rm -f "${tmp}"
    return ${rc}
}

# _run_powershell_installer <url>
#
# Runs a PowerShell installer script (`irm <url> | iex`) on Windows.
function _run_powershell_installer() {
    local -r url="${1:?url missing in call to _run_powershell_installer}"
    local ps="powershell.exe"
    has_command "powershell.exe" || ps="powershell"
    # stdin from /dev/null: PowerShell otherwise reads the shell's stdin.
    _bootstrap_exec "${ps}" -NoProfile -ExecutionPolicy Bypass -Command "irm ${url} | iex" < /dev/null
}

# install_uv_for_host
#
# Installs uv from nixpkgs on NixOS or into Adaptive's user binary directory
# with the standalone installer on other hosts.
function install_uv_for_host() {
    if is_nixos; then
        nix_install uv || return 1
    else
        local install_dir="${HOME}/.local/bin"
        if is_windows; then
            install_dir="$(cygpath -w "${install_dir}")" || return 1
            UV_INSTALL_DIR="${install_dir}" _run_powershell_installer "https://astral.sh/uv/install.ps1" || return 1
        else
            UV_INSTALL_DIR="${install_dir}" _run_remote_script "https://astral.sh/uv/install.sh" sh < /dev/null || return 1
        fi
    fi

    _bootstrap_refresh_path
    has_command "uv"
}

# install_node_and_npm_for_host
#
# Installs Node.js with the host package manager and adds npm separately
# on systems where the Node.js package does not bundle it.
function install_node_and_npm_for_host() {
    local -a bundled=(
        brew:node nix:nodejs winget:OpenJS.NodeJS.LTS scoop:nodejs-lts choco:nodejs-lts
    )
    if ! has_command "node"; then
        install_from_spec "Node.js" "${bundled[@]}" port:nodejs24 apt:nodejs dnf:nodejs \
            yum:nodejs pacman:nodejs apk:nodejs zypper:nodejs-default || return 1
        _bootstrap_refresh_path
        bundled=()
    fi
    if has_command "node" && ! has_command "npm"; then
        install_from_spec "npm" ${bundled[@]+"${bundled[@]}"} port:npm11 apt:npm dnf:npm \
            yum:npm pacman:npm apk:npm zypper:npm-default || return 1
        _bootstrap_refresh_path
    fi
    has_command "node" && has_command "npm"
}

# npm_install_global <npm install args...>
#
# Installs npm packages globally without prompting, as root when the global
# prefix belongs to root.
function npm_install_global() {
    if _npm_global_writable || is_windows; then
        _bootstrap_exec npm install -g "$@" < /dev/null
    else
        # sudo resets PATH, which can select the distro's older Node.js
        _bootstrap_privileged env "PATH=${PATH}" npm install -g "$@" < /dev/null
    fi
}

# _node_upgrade_supported
#
# Returns true when `n` can install Node.js here. It does not support Windows,
# and its Node.js builds do not run on NixOS or on musl systems like Alpine.
function _node_upgrade_supported() {
    if is_windows || is_nixos || [ "$(host_pkg_manager)" = apk ]; then
        return 1
    fi
    has_command "node" && has_command "npm"
}

# upgrade_node_to_24
#
# Makes Node.js 24 the default with `n`, since many distros still ship an older
# release. Returns true only when the active `node` is 24 or newer, and 2
# when Node.js 24 is installed but an older `node` comes first in PATH.
function upgrade_node_to_24() {
    _node_at_least 24 0 && return 0
    _node_24_shadowed && return 2

    log_report "    - upgrading {{BOLD}}{{BLUE}}Node.js{{RESET}} to version 24 {{DIM}}(n){{RESET}}"
    # n downloads Node.js with either of these
    if ! has_command "curl" && ! has_command "wget"; then
        install_core_util curl || return 1
    fi
    if ! has_command "n"; then
        npm_install_global n || return 1
        _bootstrap_refresh_path
        hash -r
    fi

    local n_bin
    n_bin="$(type -P n)" || n_bin="n"
    if [ -w "${N_PREFIX:-/usr/local}" ]; then
        _bootstrap_exec "${n_bin}" 24 < /dev/null || return 1
    else
        _bootstrap_privileged env "PATH=${PATH}" "N_PREFIX=${N_PREFIX:-/usr/local}" "${n_bin}" 24 < /dev/null || return 1
    fi
    hash -r

    _node_at_least 24 0 && return 0
    _node_24_shadowed && return 2
    log_report "    - {{YELLOW}}WARN:{{RESET}} {{BOLD}}n{{RESET}} finished, but ${N_PREFIX:-/usr/local}/bin/node is not Node.js 24"
    return 1
}

# _node_24_shadowed
#
# Returns true when `n` has installed Node.js 24 or newer but PATH selects an
# older `node` from another directory.
function _node_24_shadowed() {
    _node_at_least 24 0 && return 1
    _node_at_least 24 0 "${N_PREFIX:-/usr/local}/bin/node"
}

# _bootstrap_report_shadowed_node
#
# Names the directory whose older `node` hides the Node.js 24 from `n` and
# leaves a follow-up to reorder PATH.
function _bootstrap_report_shadowed_node() {
    local -r prefix_bin="${N_PREFIX:-/usr/local}/bin"
    local old_dir
    old_dir="$(type -P node 2> /dev/null)" || old_dir=""
    old_dir="${old_dir%/*}"
    [ -n "${old_dir}" ] || old_dir="the older node"
    log_report "    - {{BOLD}}Node.js 24{{RESET}} is installed in ${prefix_bin}"
    log_report "    - {{YELLOW}}WARN:{{RESET}} the older {{BOLD}}node{{RESET}} $(node --version 2> /dev/null) in ${old_dir} comes before ${prefix_bin} in PATH"
    BOOTSTRAP_TODO+=("put ${prefix_bin} {{ITALIC}}before{{NO_ITALIC}} ${old_dir} in PATH to use {{BOLD}}Node.js 24{{RESET}}")
}

# install_bun_for_host
#
# Installs Bun with its standalone installer or from nixpkgs on NixOS.
function install_bun_for_host() {
    log_report "    - installing {{BOLD}}{{BLUE}}Bun{{RESET}}"
    if is_nixos; then
        nix_install bun || return 1
    elif is_windows; then
        _run_powershell_installer "https://bun.sh/install.ps1" || return 1
    else
        has_command "curl" || install_core_util curl || return 1
        if ! has_command "unzip"; then
            install_from_spec "unzip" brew:unzip port:unzip apt:unzip dnf:unzip \
                yum:unzip pacman:unzip apk:unzip zypper:unzip nix:unzip || return 1
            _bootstrap_refresh_path
        fi
        _run_remote_script "https://bun.sh/install" bash < /dev/null || return 1
    fi
    _bootstrap_refresh_path
    has_command "bun"
}

# ---------------------------------------------------------------------------
# Rust
# ---------------------------------------------------------------------------

# install_rust_toolchain [--with-rustup]
#
# Installs Rust via rustup: the official rustup-init on macOS, Linux and
# Windows; rustup from nixpkgs on NixOS (rustup's own downloads are not
# patched for NixOS).
function install_rust_toolchain() {
    local -a init_args=(-y)
    if [ "${1:-}" = "--with-rustup" ]; then
        has_command "rustup" && return 0
        # A system Cargo may already be on PATH. Install a user toolchain
        # alongside it and let the caller select the new toolchain explicitly.
        local -x RUSTUP_INIT_SKIP_PATH_CHECK=yes
        init_args+=(--no-modify-path)
    elif has_command "cargo"; then
        return 0
    fi

    log_report "    - installing {{BOLD}}{{BLUE}}Rust{{RESET}} {{DIM}}(rustup, stable toolchain){{RESET}}"

    if is_nixos; then
        nix_install rustup || return 1
        _bootstrap_refresh_path
        _bootstrap_exec rustup default stable || return 1
    elif is_windows; then
        local arch="x86_64" tmp
        [[ "${PROCESSOR_ARCHITECTURE:-}" == "ARM64" ]] && arch="aarch64"
        tmp="$(mktemp -d "${TMPDIR:-/tmp}/rustup.XXXXXX")" || return 1
        _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${tmp}/rustup-init.exe" \
            "https://win.rustup.rs/${arch}" || return 1
        chmod +x "${tmp}/rustup-init.exe" 2> /dev/null || true
        _bootstrap_exec "${tmp}/rustup-init.exe" "${init_args[@]}" < /dev/null || return 1
        rm -rf "${tmp}"
    else
        _run_remote_script "https://sh.rustup.rs" sh "${init_args[@]}" < /dev/null || return 1
    fi

    _bootstrap_refresh_path
    has_command "cargo"
}

# install_cargo_binstall [--existing-build-tools]
#
# Builds `cargo-binstall` with the updated stable Rust toolchain. A C
# compiler and linker are prerequisites. Bootstrap offers them separately.
function install_cargo_binstall() {
    if has_command "cargo-binstall"; then
        return 0
    fi
    has_command "cargo" || return 1

    if ! build_tools_present && ! is_windows; then
        if [ "${1:-}" = "--existing-build-tools" ]; then
            log_report "    - compiling {{BOLD}}cargo-binstall{{RESET}} requires the build tools"
            return 1
        fi
        log_report "    - {{DIM}}compiling cargo-binstall needs a C toolchain; installing build tools first{{RESET}}"
        install_build_tools_for_host || return 1
    fi

    if ! has_command "rustup"; then
        install_rust_toolchain --with-rustup || return 1
        has_command "rustup" || return 1
    fi
    log_report "    - updating stable Rust and Cargo"
    _bootstrap_exec rustup update stable --no-self-update < /dev/null || return 1
    log_report "    - installing {{BOLD}}{{BLUE}}cargo-binstall{{RESET}} with stable Cargo"
    _bootstrap_exec rustup run stable cargo install --locked cargo-binstall < /dev/null || return 1
    _bootstrap_refresh_path
    has_command "cargo-binstall"
}

# ---------------------------------------------------------------------------
# Neovim and related tools
# ---------------------------------------------------------------------------

# neovim_version <executable>
#
# Prints the Neovim version reported by the given executable.
function neovim_version() {
    local -r pattern='^v[0-9]+\.[0-9]+\.[0-9]+([-+][^[:space:]]+)?$'
    local output program version
    output="$(command "$1" --version 2> /dev/null)" || return 1
    IFS=' ' read -r program version _ <<< "${output}"
    [[ "${program}" == "NVIM" && "${version}" =~ ${pattern} ]] || return 1
    printf '%s\n' "${version}"
}

# _neovim_version_is_modern <version>
#
# Checks for Neovim 0.12.0 or later, including newer major versions.
function _neovim_version_is_modern() {
    local -r pattern='^v([0-9]+)\.([0-9]+)\.([0-9]+)(-[^+]+)?(\+.*)?$'
    [[ "$1" =~ ${pattern} ]] || return 1
    local -r major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
    (( 10#${major} > 0 || 10#${minor} > 12 )) && return 0
    (( 10#${minor} == 12 )) && { (( 10#${patch} > 0 )) || [ -z "${BASH_REMATCH[4]}" ]; }
}

# _extract_neovim_archive <archive> <directory>
#
# Extracts an upstream tarball or a Windows ZIP with host tools.
function _extract_neovim_archive() {
    local -r archive="$1" destination="$2"
    if [[ "${archive}" == *.tar.gz ]] && has_command "tar"; then
        _bootstrap_exec tar -xzf "${archive}" -C "${destination}"
    elif [[ "${archive}" == *.zip ]] && has_command "unzip"; then
        _bootstrap_exec unzip -q "${archive}" -d "${destination}"
    elif [[ "${archive}" == *.zip ]] && has_command "powershell.exe" && has_command "cygpath"; then
        local native_archive native_destination
        native_archive="$(cygpath -w "${archive}")" || return 1
        native_destination="$(cygpath -w "${destination}")" || return 1
        ADAPTIVE_NVIM_ARCHIVE="${native_archive}" ADAPTIVE_NVIM_DESTINATION="${native_destination}" \
            _bootstrap_exec powershell.exe -NoProfile -NonInteractive -Command \
            'Expand-Archive -LiteralPath $env:ADAPTIVE_NVIM_ARCHIVE -DestinationPath $env:ADAPTIVE_NVIM_DESTINATION -ErrorAction Stop'
    else
        log_report "    - could not find an extractor for the Neovim archive"
        return 1
    fi
}

# _install_neovim_distribution <source>
#
# Stages an upstream GitHub release or a native Nix build. It makes the
# new version active only after its own binary runs and meets the minimum.
function _install_neovim_distribution() (
    local -r source="$1" root="$(adaptive_editor_install_dir)/neovim"
    local stage bundle binary archive version
    local committed=0
    _bootstrap_exec mkdir -p "${root}" || return 1
    stage="$(mktemp -d "${root}/release.XXXXXX")" || return 1
    trap '[ "${committed}" -eq 1 ] || rm -rf -- "${stage}"' EXIT

    if [ "${source}" = "nix" ]; then
        bundle=nvim
        binary=nvim
        _bootstrap_exec nix --extra-experimental-features "nix-command flakes" build \
            nixpkgs#neovim --out-link "${stage}/${bundle}" < /dev/null || return 1
    else
        local arch extension
        case "$(uname -m)" in
            arm64|aarch64) arch=arm64 ;;
            x86_64|amd64) arch=x86_64 ;;
            *) log_report "    - no upstream Neovim archive for $(uname -m)"; return 1 ;;
        esac

        binary=nvim
        extension=tar.gz
        if is_windows; then
            bundle=nvim-win64
            [[ "${arch}" != arm64 && "${PROCESSOR_ARCHITECTURE:-}" != ARM64 ]] || bundle=nvim-win-arm64
            binary=nvim.exe
            extension=zip
        elif is_mac; then
            bundle="nvim-macos-${arch}"
        else
            bundle="nvim-linux-${arch}"
        fi

        archive="${stage}/${bundle}.${extension}"
        _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${archive}" \
            "https://github.com/${source}/releases/latest/download/${bundle}.${extension}" || return 1
        _extract_neovim_archive "${archive}" "${stage}" || return 1
        rm -f -- "${archive}"
    fi

    version="$(neovim_version "${stage}/${bundle}/bin/${binary}")" &&
        _neovim_version_is_modern "${version}" || return 1
    printf '%s\n' "${stage##*/}/${bundle}/bin" > "${stage}/active" || return 1
    _bootstrap_exec mv -f "${stage}/active" "${root}/active" || return 1
    committed=1
)

# install_modern_neovim
#
# Installs the latest stable upstream archive when possible. Uses native
# packages on NixOS and as a fallback on Alpine, and verifies PATH.
function install_modern_neovim() {
    if is_nixos; then
        has_command "nix" && _install_neovim_distribution nix || return 1
    elif { has_command "curl" || install_core_util curl; } && _install_neovim_distribution neovim/neovim; then
        :
    elif is_alpine && has_command "apk"; then
        pm_install apk neovim < /dev/null || return 1
    elif is_linux && has_command "curl"; then
        log_report "    - trying the Neovim build for older Linux libraries"
        _install_neovim_distribution neovim/neovim-releases || return 1
    else
        return 1
    fi

    _bootstrap_refresh_path
    local version
    version="$(neovim_version nvim)" && _neovim_version_is_modern "${version}" || return 1
    log_report "    - Neovim {{BOLD}}${version}{{RESET}} is on PATH"
}

# tree_sitter_version <executable>
#
# Prints the version reported by a Tree-sitter CLI executable.
function tree_sitter_version() {
    local -r pattern='^[0-9]+\.[0-9]+\.[0-9]+([-+][^[:space:]]+)?$'
    local output program version
    output="$(command "$1" --version 2> /dev/null)" || return 1
    IFS=' ' read -r program version _ <<< "${output}"
    [[ "${program}" == "tree-sitter" && "${version}" =~ ${pattern} ]] || return 1
    printf '%s\n' "${version}"
}

# _tree_sitter_version_is_supported <version>
#
# Checks the nvim-treesitter minimum CLI version of 0.26.1.
function _tree_sitter_version_is_supported() {
    local -r pattern='^([0-9]+)\.([0-9]+)\.([0-9]+)(-[^+]+)?(\+.*)?$'
    [[ "$1" =~ ${pattern} ]] || return 1
    local -r major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
    (( 10#${major} > 0 || 10#${minor} > 26 )) && return 0
    (( 10#${minor} == 26 && 10#${patch} >= 1 )) || return 1
    (( 10#${patch} > 1 )) || [ -z "${BASH_REMATCH[4]:-}" ]
}

# _install_tree_sitter_release
#
# Downloads and verifies the upstream CLI before installing it on PATH.
function _install_tree_sitter_release() (
    has_command "curl" && has_command "gzip" || return 1
    local platform arch machine binary=tree-sitter stage version
    local -r bin_dir="$(adaptive_editor_install_dir)/tree-sitter/bin"

    machine="$(uname -m)"
    if is_windows; then
        platform=windows
        binary=tree-sitter.exe
        [ "${PROCESSOR_ARCHITECTURE:-}" != ARM64 ] || machine=arm64
    elif is_mac; then
        platform=macos
    elif is_linux; then
        platform=linux
    else
        return 1
    fi
    case "${machine}" in
        aarch64|arm64) arch=arm64 ;;
        x86_64|amd64) arch=x64 ;;
        i?86) arch=x86 ;;
        armv7*) arch=arm ;;
        ppc64|powerpc64) arch=powerpc64 ;;
        *) return 1 ;;
    esac

    log_report "    - installing {{BOLD}}{{BLUE}}Tree-sitter CLI{{RESET}} {{DIM}}(upstream binary){{RESET}}"
    _bootstrap_exec mkdir -p "${bin_dir}" || return 1
    stage="$(mktemp -d "${bin_dir}/.release.XXXXXX")" || return 1
    trap 'rm -f -- "${stage}/download.gz" "${stage}/${binary}"; rmdir -- "${stage}"' EXIT
    _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${stage}/download.gz" \
        "https://github.com/tree-sitter/tree-sitter/releases/latest/download/tree-sitter-${platform}-${arch}.gz" || return 1
    _bootstrap_exec gzip -dc "${stage}/download.gz" > "${stage}/${binary}" || return 1
    _bootstrap_exec chmod +x "${stage}/${binary}" || return 1
    version="$(tree_sitter_version "${stage}/${binary}")" && _tree_sitter_version_is_supported "${version}" || return 1
    _bootstrap_exec mv -f "${stage}/${binary}" "${bin_dir}/${binary}"
)

# install_tree_sitter_for_host
#
# Prefers a native Nix package on NixOS and the upstream binary elsewhere.
function install_tree_sitter_for_host() {
    local version
    if is_nixos || ! _install_tree_sitter_release; then
        if install_from_spec "Tree-sitter CLI" brew:tree-sitter-cli port:tree-sitter-cli apt:tree-sitter-cli \
            pacman:tree-sitter-cli apk:tree-sitter-cli nix:tree-sitter scoop:tree-sitter; then
            _bootstrap_refresh_path
        fi
        if ! version="$(tree_sitter_version tree-sitter)" || ! _tree_sitter_version_is_supported "${version}"; then
            install_from_spec "Tree-sitter CLI" cargo:tree-sitter-cli || return 1
        fi
    fi

    _bootstrap_refresh_path
    version="$(tree_sitter_version tree-sitter)" && _tree_sitter_version_is_supported "${version}" || return 1
    log_report "    - Tree-sitter CLI {{BOLD}}${version}{{RESET}} is on PATH"
}

# tree_hugger_present
#
# Checks for the tree-hugger executable by its help text.
function tree_hugger_present() {
    has_command "hug" || return 1
    local help
    help="$(command hug --help 2> /dev/null)" || return 1
    [[ "${help}" == *"Tree Hugger diagnostics and symbol tooling"* ]]
}

# install_tree_hugger
#
# Builds the tagged tree-hugger CLI release from the upstream Git repository.
function install_tree_hugger() {
    if ! has_command "cargo"; then
        log_report "    - installing tree-hugger requires {{BOLD}}cargo{{RESET}} from the Rust step"
        return 1
    fi
    log_report "    - installing {{BOLD}}{{BLUE}}tree-hugger{{RESET}}"
    _bootstrap_exec cargo install --locked --root "$(adaptive_editor_install_dir)/tree-hugger" \
        --git https://github.com/yankeeinlondon/rusty-biscuit --tag tree-hugger-cli-v0.1.0 \
        tree-hugger-cli < /dev/null || return 1
    use_adaptive_editor_paths
    tree_hugger_present
}

# ---------------------------------------------------------------------------
# AI agents
# ---------------------------------------------------------------------------

# ai_agent_label <agent>
#
# Prints the display name of one of the bootstrap's AI agent CLIs.
function ai_agent_label() {
    case "${1:-}" in
        claude) echo "Claude Code" ;;
        codex) echo "Codex CLI" ;;
        opencode) echo "OpenCode" ;;
        agy) echo "Antigravity CLI" ;;
        pi) echo "Pi" ;;
        *) echo "${1:-}" ;;
    esac
}

# missing_ai_agents
#
# Prints, one per line, the AI agent CLIs (by command name) not yet
# installed.
function missing_ai_agents() {
    local agent
    for agent in "${BOOTSTRAP_AI_AGENTS[@]}"; do
        if ! has_command "${agent}"; then
            echo "${agent}"
        fi
    done
}

# ai_agent_nix_package <agent>
#
# Prints the nixpkgs attribute for an agent, or nothing when nixpkgs has
# no package for it.
function ai_agent_nix_package() {
    case "${1:-}" in
        claude) echo "claude-code" ;;
        codex) echo "codex" ;;
        opencode) echo "opencode" ;;
        pi) echo "pi-coding-agent" ;;
        *) return 1 ;;
    esac
}

# _nixos_runs_generic_binaries
#
# Returns true when this NixOS host can run generic (FHS, glibc) Linux
# binaries -- i.e. nix-ld has put a dynamic loader at the standard path.
function _nixos_runs_generic_binaries() {
    [ -e /lib64/ld-linux-x86-64.so.2 ] || [ -e /lib/ld-linux-aarch64.so.1 ]
}

# _node_at_least <major> <minor> [node_bin]
#
# Returns true when `node` is installed at version >= major.minor. Pass a
# path to check that binary instead of the one PATH selects.
function _node_at_least() {
    local -r want_major="${1:?}" want_minor="${2:?}" node_bin="${3:-node}"
    if [ "${node_bin}" = node ]; then
        has_command "node" || return 1
    else
        [ -x "${node_bin}" ] || return 1
    fi

    local version major minor
    version="$("${node_bin}" --version 2> /dev/null)" || return 1
    version="${version#v}"
    major="${version%%.*}"
    minor="${version#*.}"
    minor="${minor%%.*}"
    [[ "${major}" =~ ^[0-9]+$ && "${minor}" =~ ^[0-9]+$ ]] || return 1

    [ "${major}" -gt "${want_major}" ] \
        || { [ "${major}" -eq "${want_major}" ] && [ "${minor}" -ge "${want_minor}" ]; }
}

# _npm_global_writable
#
# Returns true when `npm install -g` can write without root.
function _npm_global_writable() {
    has_command "npm" || return 1
    local prefix
    prefix="$(npm prefix -g 2> /dev/null)" || return 1
    [ -n "${prefix}" ] && [ -w "${prefix}" ]
}

# install_ai_agent <agent>
#
# Installs one AI agent CLI with its official installer: the
# `curl | sh` script on macOS/Linux, the PowerShell script on Windows.
# NixOS prefers nixpkgs, since the installers download generic Linux
# binaries.
function install_ai_agent() {
    local -r agent="${1:?agent missing in call to install_ai_agent}"

    if has_command "${agent}"; then
        return 0
    fi

    log_report "    - installing {{BOLD}}{{BLUE}}$(ai_agent_label "${agent}"){{RESET}}"

    if is_nixos; then
        local nix_pkg
        if nix_pkg="$(ai_agent_nix_package "${agent}")" && nix_install "${nix_pkg}"; then
            _bootstrap_refresh_path
            has_command "${agent}" && return 0
        fi
        # The official installers download generic glibc binaries, which
        # NixOS can only run through nix-ld's loader.
        if ! _nixos_runs_generic_binaries; then
            log_report "    - {{YELLOW}}$(ai_agent_label "${agent}"){{RESET}} is not in nixpkgs, and its installer ships a generic Linux binary that NixOS cannot run without nix-ld"
            log_report "      Add {{BOLD}}programs.nix-ld.enable = true;{{RESET}} to configuration.nix, run {{BOLD}}nixos-rebuild switch{{RESET}}, then {{BOLD}}{{BLUE}}adaptive_bootstrap{{RESET}}."
            return 1
        fi
        log_report "      {{DIM}}not available from nixpkgs; using the official installer (nix-ld is enabled){{RESET}}"
    fi

    local rc=0
    case "${agent}" in
        claude)
            if is_windows; then
                _run_powershell_installer "https://claude.ai/install.ps1" || rc=$?
            else
                _run_remote_script "https://claude.ai/install.sh" bash < /dev/null || rc=$?
            fi
            ;;
        codex)
            if is_windows; then
                _run_powershell_installer "https://chatgpt.com/codex/install.ps1" || rc=$?
            else
                # Non-interactive skips the installer's closing "Start Codex
                # now?" -- an agent launched in the middle of setup.
                (
                    export CODEX_NON_INTERACTIVE=1
                    _run_remote_script "https://chatgpt.com/codex/install.sh" sh < /dev/null
                ) || rc=$?
            fi
            ;;
        opencode)
            if is_windows; then
                if has_command "npm"; then
                    _bootstrap_exec npm install -g opencode-ai || rc=$?
                elif has_command "scoop"; then
                    _bootstrap_exec scoop install opencode || rc=$?
                else
                    pm_install winget SST.opencode || rc=$?
                fi
            else
                _run_remote_script "https://opencode.ai/install" bash < /dev/null || rc=$?
            fi
            ;;
        agy)
            if is_windows; then
                _run_powershell_installer "https://antigravity.google/cli/install.ps1" || rc=$?
            else
                _run_remote_script "https://antigravity.google/cli/install.sh" bash < /dev/null || rc=$?
            fi
            ;;
        pi)
            # Pi's own installer asks questions on /dev/tty, where input
            # cannot be redirected, so only ever install it with npm.
            if ! has_command "npm" || ! _node_at_least 24 0; then
                log_report "      Pi needs {{BOLD}}Node.js 24{{RESET}} or newer and {{BOLD}}npm{{RESET}}. Run {{BOLD}}{{BLUE}}adaptive_bootstrap{{RESET}} again after installing them"
                return 1
            fi
            npm_install_global --ignore-scripts @earendil-works/pi-coding-agent || rc=$?
            ;;
        *)
            log_report "    - {{RED}}ERROR:{{RESET}} unknown AI agent {{BOLD}}${agent}{{RESET}}"
            return 1
            ;;
    esac

    [ "${rc}" -eq 0 ] || return "${rc}"
    _bootstrap_refresh_path
    if ! has_command "${agent}"; then
        log_report "      {{DIM}}installer finished; {{BOLD}}${agent}{{RESET}}{{DIM}} will be on PATH in a new shell{{RESET}}"
    fi
    return 0
}

# install_ai_agents [<agent> ...]
#
# Installs the given AI agents (default: every missing one) and records
# the outcome for the summary.
function install_ai_agents() {
    local -a agents=("$@")
    if [ "${#agents[@]}" -eq 0 ]; then
        local line
        while IFS= read -r line; do
            [ -n "${line}" ] && agents+=("${line}")
        done <<< "$(missing_ai_agents)"
    fi

    local agent
    for agent in "${agents[@]}"; do
        if install_ai_agent "${agent}"; then
            BOOTSTRAP_INSTALLED+=("$(ai_agent_label "${agent}")")
        else
            log_report "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}$(ai_agent_label "${agent}"){{RESET}}"
            BOOTSTRAP_FAILED+=("$(ai_agent_label "${agent}")")
        fi
    done
}

# ---------------------------------------------------------------------------
# Starship
# ---------------------------------------------------------------------------

# starship_config_path
#
# Prints the path Starship reads its config from.
function starship_config_path() {
    if [ -n "${STARSHIP_CONFIG:-}" ]; then
        echo "${STARSHIP_CONFIG}"
    else
        echo "${XDG_CONFIG_HOME:-${HOME}/.config}/starship.toml"
    fi
}

# _starship_identity_format <toml_string> [explicit|remove]
#
# Preserves an adjacent $username$hostname pair or a $all that includes both.
# Otherwise moves those modules to the front of the left prompt. Use
# "explicit" if the right prompt takes either module out of $all, and
# "remove" to clear their old positions on the right.
function _starship_identity_format() {
    printf '%s\n' "$1" | awk -v mode="${2:-}" '
        {
            original = original (NR > 1 ? "\n" : "") $0
            if (NR > 1) updated = updated "\n"
            rest = $0
            while (length(rest)) {
                if (match(rest, /^\\\\(\\\\|.)/)) {
                    token = substr(rest, 1, RLENGTH)
                } else if (match(rest, /^\$(\{[^}]+\}|[[:alnum:]_]+)/)) {
                    token = substr(rest, 1, RLENGTH)
                } else {
                    token = substr(rest, 1, 1)
                }
                name = token
                if (name ~ /^\$\{.*\}$/) name = "$" substr(name, 3, length(name) - 3)
                if (name == "$all") all = 1
                if (name == "$username" || name == "$hostname") {
                    count++
                    if (previous == "$username" && name == "$hostname") adjacent = 1
                } else {
                    updated = updated token
                }
                previous = name
                rest = substr(rest, length(token) + 1)
            }
            previous = ""
        }
        END {
            if (mode == "remove") {
                print updated
            } else if ((adjacent && count == 2) || (all && !count && mode != "explicit")) {
                print original
            } else {
                # A newline immediately after a TOML multiline opening quote
                # is trimmed when the prompt format is read.
                opening = substr(updated, 1, 4) == "\"\"\"\n" ? 4 : 1
                print substr(updated, 1, opening) "$username$hostname" substr(updated, opening + 1)
            }
        }'
}

# _starship_identity_styles <username_render> <hostname_render>
#
# Reports the styling and foreground colors of a rendered user@host pair.
function _starship_identity_styles() {
    printf '%s\n' "$1" "$2" | awk -v esc="$(printf '\033')" '
        function update_style(sgr,    n, parts, i, code) {
            n = split(sgr, parts, ";")
            for (i = 1; i <= n; i++) {
                code = parts[i] + 0
                if (code == 0 || code == 39) foreground = ""
                if (code == 0 || code == 22) bold = dim = 0
                if (code == 1) bold = 1
                if (code == 2) dim = 1
                if (code >= 30 && code <= 37) foreground = "indexed:" (code - 30)
                if (code >= 90 && code <= 97) foreground = "indexed:" (code - 90 + 8)
                if (code == 38 || code == 48 || code == 58) {
                    if (parts[i + 1] == 5) {
                        if (code == 38) foreground = "indexed:" parts[i + 2]
                        i += 2
                    } else if (parts[i + 1] == 2) {
                        if (code == 38) foreground = "rgb:" parts[i + 2] ";" parts[i + 3] ";" parts[i + 4]
                        i += 4
                    }
                }
            }
        }
        function style_color(color,    rgb) {
            if (color ~ /^indexed:/) return "fg:" substr(color, 9)
            if (color ~ /^rgb:/) {
                split(substr(color, 5), rgb, ";")
                return sprintf("#%02x%02x%02x", rgb[1], rgb[2], rgb[3])
            }
            return ""
        }
        {
            foreground = ""
            bold = dim = 0
            rest = $0
            while (length(rest)) {
                if (match(rest, "^" esc "\\[[0-9;]*m")) {
                    sgr_length = RLENGTH
                    update_style(substr(rest, 3, sgr_length - 3))
                    rest = substr(rest, sgr_length + 1)
                    continue
                }
                char = substr(rest, 1, 1)
                rest = substr(rest, 2)
                if (NR == 1) {
                    user_color = foreground
                    user_end = char
                    if (!bold || dim) user_needs_style = 1
                } else {
                    if (!at) {
                        if (char != "@") exit 1
                        host_color = foreground
                        at = 1
                    } else {
                        if (char ~ /[[:space:]]/) break
                        if (foreground != host_color) exit 1
                        host = 1
                    }
                    if (bold || !dim) host_needs_style = 1
                }
            }
        }
        END {
            if (NR != 2 || user_end == "" || user_end ~ /[[:space:]]/ || !host || user_color == host_color) exit 1
            if (user_needs_style || host_needs_style) {
                printf "restyle|%d|%s|%s\n", user_needs_style, style_color(user_color), style_color(host_color)
            } else {
                print "styled"
            }
        }'
}

# _starship_identity_style <config> <effective_module_config>
#
# Checks that both modules are enabled in local and SSH shells and that
# their output joins at the @ sign with two distinct foreground colors.
function _starship_identity_style() (
    local -r config="$1" modules="$2"
    printf '%s\n' "${modules}" | awk '
        /^\[/ { section = $0 }
        section == "[username]" && /^show_always = true$/ { user_always = 1 }
        section == "[hostname]" && /^ssh_only = false$/ { local_host = 1 }
        (section == "[username]" || section == "[hostname]") &&
            (/^disabled = true$/ || /^detect_env_vars = \[[^]]/ || /^detect_env_vars = \[$/) { conditional = 1 }
        END { exit !(user_always && local_host && !conditional) }
    ' || return 1

    export STARSHIP_CONFIG="${config}" STARSHIP_SHELL=unknown
    unset SSH_CLIENT SSH_CONNECTION SSH_TTY NO_COLOR
    local username hostname
    username="$(command starship module username)" || return 1
    hostname="$(command starship module hostname)" || return 1
    _starship_identity_styles "${username}" "${hostname}"
)

# _starship_module_option <effective_module_config> <module> <key>
#
# Reads a style or single-line format from Starship's computed TOML.
function _starship_module_option() {
    printf '%s\n' "$1" | awk -v section="[$2]" -v key="$3" '
        /^\[/ { in_module = ($0 == section) }
        in_module && index($0, key " = \"") == 1 {
            sub(/^[^=]+ = "/, "")
            sub(/"$/, "")
            print
            exit
        }'
}

# _starship_base_style <style>
#
# Keeps the color and other style options while dropping intensity.
function _starship_base_style() {
    printf '%s\n' "$1" | awk '
        { for (i = 1; i <= NF; i++) {
            token = tolower($i)
            if (token == "none") exit
            if (token != "bold" && token != "dimmed") style = style (style == "" ? "" : " ") $i
        }}
        END { if (token != "none") print style }'
}

# _write_starship_identity <config> <new_format> <new_right_format>
#
# Edits a staged copy using Starship's TOML editor, then commits it once
# every change succeeds. Resolve symlinks so a linked dotfile stays linked.
function _write_starship_identity() (
    local config="$1"
    local -r layout="$2" right_layout="$3"
    local staged original
    if [ -L "${config}" ]; then
        config="$(realpath "${config}")" || return 1
    fi
    if [ ! -e "${config}" ]; then
        mkdir -p "$(dirname "${config}")" && _bootstrap_exec cp -n "${ROOT}/resources/starship.toml" "${config}"
        return
    fi

    staged="$(mktemp "${config}.adaptive.XXXXXX")" || return 1
    trap 'rm -f "${staged}"' EXIT
    cp -p "${config}" "${staged}" || return 1
    original="$(cksum < "${staged}")" || return 1
    export STARSHIP_CONFIG="${staged}"
    local key value
    while IFS='|' read -r key value; do
        [ -n "${key}" ] || continue
        _bootstrap_exec starship config "${key}" "${value}" < /dev/null || return 1
    done
    if [ -n "${layout}" ]; then
        _bootstrap_exec starship config format "${layout}" || return 1
    fi
    if [ -n "${right_layout}" ]; then
        _bootstrap_exec starship config right_format "${right_layout}" || return 1
    fi
    if [[ "$(cksum < "${config}")" != "${original}" ]]; then
        log_report "    - the Starship config changed during setup"
        return 1
    fi
    _bootstrap_exec mv -f "${staged}" "${config}"
)

# configure_starship_prompt
#
# Offers a bold username and dimmed @hostname, preserving the colors of an
# existing two-color prompt.
function configure_starship_prompt() {
    has_command "starship" || return 0
    local config layout right_layout modules
    local updated_layout="" updated_right="" mode=""
    local -r hostname_format='[@$hostname](dimmed $style)'
    local hostname_style=green hostname_suffix=' in '
    local identity_updates='username.show_always|true
username.disabled|false
username.detect_env_vars|[]
username.format|[$user]($style)
username.style_user|bold yellow
username.style_root|bold red
hostname.ssh_only|false
hostname.disabled|false
hostname.detect_env_vars|[]'
    config="$(starship_config_path)"

    if [ -f "${config}" ]; then
        layout="$(STARSHIP_CONFIG="${config}" command starship print-config format | sed -n '/^format = /,$p')" || return 1
        layout="${layout#format = }"
        if [ -z "${layout}" ]; then
            log_report "    - {{RED}}could not read the Starship prompt format{{RESET}}"
            return 1
        fi
        right_layout="$(STARSHIP_CONFIG="${config}" command starship print-config right_format | sed -n '/^right_format = /,$p')" || return 1
        right_layout="${right_layout#right_format = }"
        modules="$(STARSHIP_CONFIG="${config}" command starship print-config username hostname directory.format)" || return 1
        updated_right="$(_starship_identity_format "${right_layout}" remove)" || return 1
        if [[ "${right_layout}" != "${updated_right}" ]]; then
            mode=explicit
        else
            updated_right=""
        fi
        updated_layout="$(_starship_identity_format "${layout}" "${mode}")" || return 1
        if [[ "${layout}" == "${updated_layout}" ]]; then
            updated_layout=""
        fi
        if printf '%s\n' "${modules}" | awk '
            /^\[/ { section = $0 }
            section == "[directory]" && /^format = " / { found = 1 }
            END { exit !found }
        '; then
            hostname_suffix=""
        fi

        local styles
        if [[ -z "${updated_layout}" && -z "${updated_right}" ]] &&
            styles="$(_starship_identity_style "${config}" "${modules}")"; then
            if [[ "${styles}" == styled ]]; then
                log_report "    - the Starship prompt already shows a bold username and dimmed @hostname in two colors"
                return 0
            fi

            local user_needs_style user_color old_hostname_format
            IFS='|' read -r _ user_needs_style user_color hostname_style <<< "${styles}"
            old_hostname_format="$(_starship_module_option "${modules}" hostname format)"
            local -r hostname_suffix_pattern='\]\([^)]*\)([^[]*)$'
            if [[ "${old_hostname_format}" =~ ${hostname_suffix_pattern} ]]; then
                hostname_suffix="${BASH_REMATCH[1]}"
            fi
            case "${old_hostname_format}" in
                '[@$hostname]($style)'*|'[@](dimmed $style)[$hostname](bold $style)'*|"${hostname_format}"*)
                    hostname_style="$(_starship_base_style "$(_starship_module_option "${modules}" hostname style)")"
                    ;;
            esac

            identity_updates=""
            if [ "${user_needs_style}" -eq 1 ]; then
                if [[ "$(_starship_module_option "${modules}" username format)" == '[$user]($style)' ]]; then
                    local user_style root_style
                    user_style="$(_starship_base_style "$(_starship_module_option "${modules}" username style_user)")"
                    root_style="$(_starship_base_style "$(_starship_module_option "${modules}" username style_root)")"
                    identity_updates="username.style_user|bold${user_style:+ ${user_style}}
username.style_root|bold${root_style:+ ${root_style}}"
                else
                    identity_updates="username.format|[\$user](bold${user_color:+ ${user_color}})"
                fi
            fi
        fi
    fi

    if ! confirm "Show username@hostname in two colors, with a bold username and dimmed @hostname?"; then
        log_report "    - kept the current Starship prompt"
        return 0
    fi
    if _write_starship_identity "${config}" "${updated_layout}" "${updated_right}" <<EOF
${identity_updates}
hostname.style|${hostname_style}
hostname.format|${hostname_format}${hostname_suffix}
EOF
    then
        log_report "    - configured the Starship prompt with a bold username and dimmed @hostname in two colors"
    else
        log_report "    - {{RED}}could not configure the Starship prompt{{RESET}}"
        return 1
    fi
}

# install_starship_for_host
#
# Installs Starship: winget on Windows, nixpkgs on NixOS, otherwise
# `install_starship` from install.sh (brew or the official script).
function install_starship_for_host() {
    if has_command "starship"; then
        return 0
    fi

    if is_windows; then
        pm_install winget Starship.Starship || return 1
    elif is_nixos; then
        log_report "    - installing {{BOLD}}{{BLUE}}Starship{{RESET}} {{DIM}}(nixpkgs){{RESET}}"
        nix_install starship || return 1
    else
        # The script-based install needs curl. Install it here, where
        # privileges are handled, rather than letting install.sh try.
        if ! is_mac && ! has_command "curl"; then
            install_core_util curl || return 1
        fi
        # install.sh runs package managers through a global `${SUDO}`
        # that utils.sh normally sets.
        if [ -z "${SUDO+set}" ]; then
            if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi
        fi
        # shellcheck source="./install.sh"
        source "${UTILS}/install.sh"
        install_starship < /dev/null || return 1
    fi

    _bootstrap_refresh_path
    has_command "starship"
}

# ---------------------------------------------------------------------------
# Shell setup
# ---------------------------------------------------------------------------

# login_shell
#
# Prints the current user's login shell as recorded for the account
# (`dscl` on macOS, the passwd database elsewhere), falling back to
# `$SHELL`. Prints nothing and fails on Windows, which has no login shell
# to change.
function login_shell() {
    local -r user="${USER:-$(id -un 2> /dev/null)}"
    local sh=""

    if is_windows; then
        return 1
    fi

    if is_mac; then
        sh="$(dscl . -read "/Users/${user}" UserShell 2> /dev/null | awk '{print $2}')"
    elif has_command "getent"; then
        sh="$(getent passwd "${user}" 2> /dev/null | cut -d: -f7)"
    elif [ -r /etc/passwd ]; then
        sh="$(awk -F: -v u="${user}" '$1 == u { print $7 }' /etc/passwd)"
    fi
    [ -n "${sh}" ] || sh="${SHELL:-}"

    [ -n "${sh}" ] || return 1
    echo "${sh}"
}

# install_zsh_for_host
#
# Installs zsh with the host's package manager (macOS already ships
# /bin/zsh).
function install_zsh_for_host() {
    if has_command "zsh"; then
        return 0
    fi

    install_from_spec "zsh" brew:zsh port:zsh apt:zsh dnf:zsh yum:zsh pacman:zsh apk:zsh zypper:zsh nix:zsh \
        || return 1
    _bootstrap_refresh_path
    has_command "zsh"
}

# zsh_path
#
# Prints the absolute path of the zsh to use as a login shell: the
# system /bin/zsh on macOS; otherwise a zsh /etc/shells already lists
# (its canonical path -- on Fedora root's PATH finds /usr/sbin/zsh
# through the merged sbin, which is not); otherwise the one on PATH.
function zsh_path() {
    local -r shells_file="${ADAPTIVE_ETC_SHELLS:-/etc/shells}"

    if is_mac && [ -x /bin/zsh ]; then
        echo "/bin/zsh"
        return 0
    fi

    local listed
    if [ -r "${shells_file}" ]; then
        while IFS= read -r listed; do
            case "${listed}" in
                /*/zsh)
                    if [ -x "${listed}" ]; then
                        echo "${listed}"
                        return 0
                    fi
                    ;;
            esac
        done < "${shells_file}"
    fi

    command -v zsh 2> /dev/null
}

# _ensure_in_etc_shells <path>
#
# Adds `path` to /etc/shells when it is missing; `chsh` refuses shells
# that are not listed there.
function _ensure_in_etc_shells() {
    local -r shell_path="${1:?path missing in call to _ensure_in_etc_shells}"
    local -r shells_file="${ADAPTIVE_ETC_SHELLS:-/etc/shells}"

    if [ -r "${shells_file}" ] && grep -qxF "${shell_path}" "${shells_file}"; then
        return 0
    fi
    log_report "    - adding {{BLUE}}${shell_path}{{RESET}} to ${shells_file}"
    printf '%s\n' "${shell_path}" | _bootstrap_privileged tee -a "${shells_file}" > /dev/null
}

# set_login_shell <path>
#
# Changes the current user's login shell with `chsh`, or `usermod -s`
# where chsh is not installed (e.g. minimal Fedora images).
function set_login_shell() {
    local -r shell_path="${1:?path missing in call to set_login_shell}"
    local -r user="${USER:-$(id -un 2> /dev/null)}"

    if has_command "chsh"; then
        if is_mac || [ "$(id -u)" -eq 0 ] || ! has_command "sudo"; then
            # macOS (and a non-root user without sudo) authenticate with
            # the user's own password.
            _bootstrap_exec chsh -s "${shell_path}" "${user}"
        else
            _bootstrap_privileged chsh -s "${shell_path}" "${user}"
        fi
    elif has_command "usermod"; then
        _bootstrap_privileged usermod -s "${shell_path}" "${user}"
    else
        log_report "    - {{RED}}ERROR:{{RESET}} neither {{BOLD}}chsh{{RESET}} nor {{BOLD}}usermod{{RESET}} is available to change the login shell"
        return 1
    fi
}

# _zsh_history_settings
#
# Prints the .zshrc lines that keep a shared, de-duplicated history.
function _zsh_history_settings() {
    printf '%s\n' '# History: large, shared between sessions, without duplicates.'
    printf '%s\n' 'HISTFILE="${HISTFILE:-${HOME}/.zsh_history}"'
    printf '%s\n' 'HISTSIZE=50000'
    printf '%s\n' 'SAVEHIST=50000'
    printf '%s\n' 'setopt APPEND_HISTORY SHARE_HISTORY HIST_IGNORE_DUPS HIST_IGNORE_SPACE'
}

# configure_zsh_for_user
#
# Gives the user a ~/.zshrc (honoring ZDOTDIR) that keeps a shared,
# de-duplicated history and sources adaptive.sh -- which also keeps
# zsh's first-run `zsh-newuser-install` wizard from appearing.
#
# The settings live in a marked block; an existing ~/.zshrc that already
# sources adaptive.sh is left alone.
function configure_zsh_for_user() {
    local -r zshrc="${ZDOTDIR:-${HOME}}/.zshrc"
    local -r begin="# >>> adaptive-shell >>>"
    local adaptive="${ADAPTIVE_SHELL:-${ROOT}}/adaptive.sh"

    if [ -f "${zshrc}" ] && grep -qF "adaptive.sh" "${zshrc}"; then
        log_report "    - {{DIM}}${zshrc} already sources adaptive.sh; left unchanged{{RESET}}"
        return 0
    fi

    # Write the path relative to $HOME so the file survives a moved home.
    case "${adaptive}" in
        "${HOME}"/*) adaptive="\${HOME}${adaptive#"${HOME}"}" ;;
    esac

    mkdir -p "$(dirname "${zshrc}")" || return 1
    {
        [ -s "${zshrc}" ] && printf '\n'
        printf '%s\n' "${begin}"
        _zsh_history_settings
        printf '\n'
        printf 'source "%s"\n' "${adaptive}"
        printf '%s\n' "# <<< adaptive-shell <<<"
    } >> "${zshrc}" || return 1

    log_report "    - configured {{BLUE}}${zshrc}{{RESET}} to load adaptive-shell"
}

# _zsh_add_history_settings
#
# Appends the history settings to the user's .zshrc in a marked block.
function _zsh_add_history_settings() {
    local -r zshrc="${ZDOTDIR:-${HOME}}/.zshrc"
    {
        printf '\n%s\n' "# >>> adaptive-shell history >>>"
        _zsh_history_settings
        printf '%s\n' "# <<< adaptive-shell history <<<"
    } >> "${zshrc}" || return 1
    log_report "    - added history settings to {{BLUE}}${zshrc}{{RESET}} for new shells"
}

# _zsh_history_config
#
# Prints SAVEHIST and HISTFILE, one per line, as the user's own startup files
# leave them in an interactive zsh.
function _zsh_history_config() {
    env -u HISTFILE -u SAVEHIST zsh -ic 'print -r -- "adaptive-savehist=${SAVEHIST:-0}"
print -r -- "adaptive-histfile=${HISTFILE:-}"' < /dev/null 2> /dev/null |
        sed -n -e 's/^adaptive-savehist=//p' -e 's/^adaptive-histfile=//p'
}

# _bash_history_as_zsh <bash_history> <zsh_history>
#
# Prints the commands of the Bash history that the zsh history lacks, in the
# format of a zsh history file: timestamps become `: <time>:0;`, newlines in a
# command are escaped, and zsh's special bytes, which occur in UTF-8, are
# encoded.
function _bash_history_as_zsh() {
    # shellcheck disable=SC2016
    LC_ALL=C zsh -fc '
        setopt extendedglob no_multibyte
        meta=$'\''\x83'\'' last=$'\''\xa2'\''
        while IFS= read -r line || [[ -n "$line" ]]; do
            print -r -- "${line//(#m)[$meta-$last]/$meta${(#)$((#MATCH ^ 32))}}"
        done < "$1"
    ' _ "${1}" | LC_ALL=C awk -v existing="${2}" '
        function flush() {
            if (command != "" && !(command in known) && command != previous) {
                # a final backslash would join the next entry
                print (time == "" ? "" : ": " time ":0;") command (command ~ /\\$/ ? " " : "")
                previous = command
            }
            command = ""
        }
        BEGIN {
            while ((getline line < existing) > 0) {
                entry = entry line
                if (line ~ /\\$/) { entry = entry "\n"; continue }
                sub(/^: [0-9]+:[0-9]+;/, "", entry)
                sub(/\\ $/, "\\", entry)
                known[entry] = 1
                entry = ""
            }
        }
        # Bash only keeps multi-line commands whole in a file with timestamps
        NR == 1 { timed = /^#[0-9]+$/ }
        timed && /^#[0-9]+$/ { flush(); time = substr($0, 2); next }
        !timed { flush() }
        { command = (command == "" ? "" : command "\\\n") $0 }
        END { flush() }
    '
}

# copy_bash_history_to_zsh
#
# Copies the user's Bash history in front of their zsh history, and has zsh save
# its history when it does not yet. The Bash history is left as it is, and
# commands zsh already has are skipped, so running it again adds nothing twice.
function copy_bash_history_to_zsh() (
    source_file="${ADAPTIVE_BASH_HISTFILE:-${HOME}/.bash_history}"
    [ -s "${source_file}" ] || return 0

    { IFS= read -r save; IFS= read -r target; } <<< "$(_zsh_history_config)"
    if [ "${save:-0}" = 0 ]; then
        _zsh_add_history_settings || return 1
    fi
    target="${target:-${HOME}/.zsh_history}"

    umask 077
    mkdir -p "$(dirname "${target}")" || return 1
    tmp="$(mktemp "${target}.XXXXXX")" || return 1
    trap 'rm -f "${tmp}"' EXIT
    set -o pipefail
    _bash_history_as_zsh "${source_file}" "${target}" > "${tmp}" || return 1
    if [ ! -s "${tmp}" ]; then
        log_report "    - zsh already has your Bash history"
        return 0
    fi
    count="$(LC_ALL=C awk '!joined { n++ } { joined = /\\$/ } END { print n + 0 }' "${tmp}")"
    if [ -f "${target}" ]; then
        cat "${target}" >> "${tmp}" || return 1
    fi
    if [ -L "${target}" ]; then
        cat "${tmp}" > "${target}" || return 1
    else
        mv -f "${tmp}" "${target}" || return 1
    fi
    log_report "    - copied {{BOLD}}${count}{{RESET}} commands from your Bash history to {{BLUE}}${target}{{RESET}}"
)

# switch_to_zsh
#
# Installs zsh, configures it for the user, copies their Bash history and
# makes it their login shell. On NixOS the login shell is declared in configuration.nix, so
# that last part becomes a printed follow-up.
function switch_to_zsh() {
    if ! has_command "zsh"; then
        log_report "    - installing {{BOLD}}{{BLUE}}zsh{{RESET}}"
        if install_zsh_for_host; then
            BOOTSTRAP_INSTALLED+=("zsh")
        else
            BOOTSTRAP_FAILED+=("zsh")
            return 1
        fi
    fi

    if configure_zsh_for_user; then
        copy_bash_history_to_zsh || BOOTSTRAP_FAILED+=("Bash history copy")
    else
        BOOTSTRAP_FAILED+=("zsh config (.zshrc)")
    fi

    if is_nixos; then
        log_report "    - on NixOS the login shell is declared in {{BOLD}}configuration.nix{{RESET}}; add:"
        log_report "      {{BOLD}}programs.zsh.enable = true;{{RESET}}"
        log_report "      {{BOLD}}users.users.${USER:-<you>}.shell = pkgs.zsh;{{RESET}}"
        log_report "      then run {{BOLD}}sudo nixos-rebuild switch{{RESET}}"
        BOOTSTRAP_TODO+=("set zsh as the login shell in configuration.nix")
        return 0
    fi

    local shell_path
    shell_path="$(zsh_path)"
    if [ -z "${shell_path}" ]; then
        BOOTSTRAP_FAILED+=("login shell -> zsh")
        return 1
    fi

    if _ensure_in_etc_shells "${shell_path}" && set_login_shell "${shell_path}"; then
        BOOTSTRAP_INSTALLED+=("login shell -> zsh")
        log_report "    - login shell is now {{BOLD}}${shell_path}{{RESET}} {{DIM}}(from your next login; {{BOLD}}exec zsh{{RESET}}{{DIM}} starts it now){{RESET}}"
    else
        log_report "    - {{YELLOW}}WARN:{{RESET}} could not change the login shell; run {{BOLD}}chsh -s ${shell_path}{{RESET}} yourself"
        BOOTSTRAP_FAILED+=("login shell -> zsh")
        return 1
    fi
}

# bash_major_version <shell>
#
# Prints the major version of a Bash executable without loading startup files.
function bash_major_version() {
    BASH_ENV=/dev/null "${1:?Bash executable missing}" --noprofile --norc -c 'printf "%s\n" "${BASH_VERSINFO[0]}"'
}

# modern_bash_path [login_bash]
#
# Prints the first Bash 4+ executable, even when an older Bash precedes it on PATH.
function modern_bash_path() {
    local shell_path brew_prefix
    while IFS= read -r shell_path; do
        [[ "${shell_path}" == /* ]] && [ -x "${shell_path}" ] || continue
        if [ "$(bash_major_version "${shell_path}")" -ge 4 ] 2> /dev/null; then
            printf '%s\n' "${shell_path}"
            return 0
        fi
    done < <(
        printf '%s\n' "${1:-}"
        type -aP bash
        if is_mac; then
            printf '%s\n' /opt/local/bin/bash
            if has_command brew && brew_prefix="$(brew --prefix bash 2> /dev/null)"; then
                printf '%s/bin/bash\n' "${brew_prefix}"
            fi
        fi
    )
    return 1
}

# bootstrap_step_bash <running_version> <login_shell>
#
# Offers modern Bash when Bash 3 is the running or configured login shell.
function bootstrap_step_bash() {
    local -r running_version="${1:-}" current="${2:-}"
    local -r detected_version="${running_version:-${BASH_VERSION}}"
    local login_bash="" login_major="" shell_path question start_command

    if [[ "${current##*/}" == bash ]] && [ -x "${current}" ]; then
        login_bash="${current}"
        login_major="$(bash_major_version "${login_bash}")" || login_major=""
    fi

    if [ -n "${running_version}" ]; then
        log_report "    - running Bash ${running_version%%(*}"
    else
        log_report "    - bootstrap is using Bash ${BASH_VERSION%%(*}"
    fi
    if [ -n "${login_major}" ]; then
        log_report "    - login shell uses Bash major version ${login_major}"
    fi
    if is_windows; then
        log_report "    - Bash upgrades are managed by Git for Windows"
        return 0
    fi
    if [[ "${running_version}" != 3.* && "${login_major}" != 3 ]]; then
        if [ "${detected_version%%.*}" -ge 4 ]; then
            log_report "    - bash upgrade skipped; bash ${detected_version%%(*} is modern"
        else
            log_report "    - Bash upgrade skipped (requires Bash 3 as the running or login shell)"
        fi
        return 0
    fi

    shell_path="$(modern_bash_path "${login_bash}")" || shell_path=""
    if [ -z "${shell_path}" ]; then
        question="Bash 3 detected. Install Bash 4 or newer?"
        if [ "${login_major}" = 3 ]; then
            question="Bash 3 detected. Install Bash 4 or newer and use it as your login shell?"
        fi
        if ! confirm "${question}"; then
            log_report "    - Bash upgrade declined"
            return 0
        fi

        if is_mac && ! has_command brew && ! has_command port; then
            if ! confirm "Install Homebrew to install Bash?"; then
                log_report "    - Bash installation skipped because Homebrew setup was declined"
                return 0
            fi
            if ! install_homebrew; then
                BOOTSTRAP_FAILED+=("Homebrew")
                return 1
            fi
        fi

        if install_from_spec "Bash" brew:bash port:bash apt:bash dnf:bash yum:bash pacman:bash apk:bash zypper:bash nix:bashInteractive; then
            _bootstrap_refresh_path
            shell_path="$(modern_bash_path "${login_bash}")" || shell_path=""
        fi
        if [ -z "${shell_path}" ]; then
            log_report "    - {{YELLOW}}WARN:{{RESET}} could not find Bash 4 or newer after installation"
            BOOTSTRAP_FAILED+=("Bash")
            return 1
        fi
        BOOTSTRAP_INSTALLED+=("Bash")
    else
        log_report "    - modern Bash is already installed at ${shell_path}"
        if [ "${login_major}" = 3 ] && ! confirm "Bash 3 detected. Use ${shell_path} as your login shell?"; then
            log_report "    - Bash login shell upgrade declined"
            return 0
        fi
    fi

    printf -v start_command 'exec %q -l' "${shell_path}"
    log_report "    - start modern Bash in this terminal with {{BOLD}}${start_command}{{RESET}}"

    if [ "${login_major}" = 3 ] && [ "${shell_path}" != "${current}" ]; then
        if is_nixos; then
            log_report "    - set {{BOLD}}users.users.${USER:-<you>}.shell = pkgs.bashInteractive;{{RESET}} in configuration.nix, then run {{BOLD}}sudo nixos-rebuild switch{{RESET}}"
            BOOTSTRAP_TODO+=("set Bash as the login shell in configuration.nix")
        elif _ensure_in_etc_shells "${shell_path}" && set_login_shell "${shell_path}"; then
            log_report "    - your next login will use {{BOLD}}${shell_path}{{RESET}}"
            BOOTSTRAP_INSTALLED+=("login shell -> Bash")
        else
            log_report "    - {{YELLOW}}WARN:{{RESET}} could not set ${shell_path} as the login shell"
            BOOTSTRAP_FAILED+=("login shell -> Bash")
            return 1
        fi
    fi
}

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Rex on Debian and Ubuntu
# ---------------------------------------------------------------------------

# _rex_package_bin
#
# Prints the path of the `rex` binary that the APT package installs.
#
# ## Environment Variables
#
# - `ADAPTIVE_REX_BIN` -- overrides the path (for tests)
function _rex_package_bin() {
    echo "${ADAPTIVE_REX_BIN:-/usr/bin/rex}"
}

# _rex_package
#
# Prints which package named `rex` is installed: "rex" for the terminal
# multiplexer, or "other" for (R)?ex, the unrelated Perl automation tool that
# Debian and Ubuntu ship under the same name. Fails when neither is installed.
function _rex_package() {
    local info
    # shellcheck disable=SC2016 # dpkg-query expands these fields
    info="$(dpkg-query -W -f='${db:Status-Abbrev}|${Maintainer}' rex 2> /dev/null)" || return 1
    case "${info}" in
        ?i*"|"*[Ss]uperlogical*) echo "rex" ;;
        ?i*) echo "other" ;;
        *) return 1 ;;
    esac
}

# _rex_version <path>
#
# Prints the version of a Rex binary. Fails for any other program named rex,
# including the Perl one, which is a script and is never run.
function _rex_version() {
    local -r file="${1:?path missing in call to _rex_version}"
    local magic output
    [ -x "${file}" ] && [ -f "${file}" ] || return 1
    magic="$(head -c 2 "${file}" 2> /dev/null | tr -d '\0')"
    [ "${magic}" != "#!" ] || return 1
    output="$("${file}" version < /dev/null 2> /dev/null)" || return 1
    [[ "${output}" == "rex "[0-9]*"api: "* ]] || return 1
    output="${output%%$'\n'*}"
    echo "${output#rex }"
}

# _rex_unpackaged_copies
#
# Prints the path of each Rex binary that APT does not manage, one per line:
# those on PATH and those where Rex's install script puts them.
function _rex_unpackaged_copies() {
    local -r packaged="$(_rex_package_bin)"
    local -a seen=()
    local file other
    while IFS= read -r file; do
        [ -n "${file}" ] && [ -e "${file}" ] || continue
        [[ "${file}" -ef "${packaged}" ]] && continue
        for other in ${seen[@]+"${seen[@]}"}; do
            [[ "${file}" -ef "${other}" ]] && continue 2
        done
        _rex_version "${file}" > /dev/null || continue
        seen+=("${file}")
        echo "${file}"
    done <<< "$(printf '%s\n' "${HOME}/.local/bin/rex" /usr/local/bin/rex; type -aP rex 2> /dev/null)"
}

# _rex_channel <version>
#
# Prints the release channel a version came from. Rex refuses data written by
# a newer version, so a move must not fall back to an older channel.
function _rex_channel() {
    case "${1:-}" in
        *snapshot*) echo "snapshot" ;;
        *preview*) echo "preview" ;;
        *) echo "stable" ;;
    esac
}

# _rex_apt_install [channel]
#
# Adds the Rex repository and installs the package with Rex's own script. It
# also pins that repository above the unrelated `rex` package, which a plain
# `apt install rex` would pick. `apt upgrade` updates Rex from then on.
function _rex_apt_install() {
    local -r channel="${1:-stable}"
    log_report "    - installing {{BOLD}}{{BLUE}}Rex{{RESET}} {{DIM}}(apt, ${channel} channel){{RESET}}"
    _run_remote_script "https://pkgs.superlogical.com/rex/install.sh" sh --channel "${channel}" < /dev/null || return 1
    hash -r
    [ "$(_rex_package)" = "rex" ]
}

# _rex_systemd_running
#
# Returns true when systemd manages this host. Containers often have
# `systemctl` without a running systemd.
function _rex_systemd_running() {
    has_command "systemctl" && [ -d /run/systemd/system ]
}

# _rex_service_enabled
#
# Returns true when Rex already starts with the host, as this account's own
# server or as one of the system-wide services.
function _rex_service_enabled() {
    systemctl --user is-enabled --quiet rex.service rex.socket 2> /dev/null \
        || systemctl is-enabled --quiet rex.service rex.socket \
            rex-login-server.service rex-login-server.socket 2> /dev/null
}

# _bootstrap_offer_rex_service <rex_path>
#
# Offers to start this account's Rex server with the host. `rex server install`
# leaves a server that is already in use alone.
function _bootstrap_offer_rex_service() {
    local -r rex="${1:?rex path missing in call to _bootstrap_offer_rex_service}"
    # In a Rex session, bootstrap_step_rex asks this later
    ! is_rex || return 0
    if ! _rex_systemd_running; then
        log_report "    - {{DIM}}skipped the Rex service: systemd is not running on this host{{RESET}}"
        return 0
    fi
    if _rex_service_enabled; then
        log_report "    - {{BOLD}}Rex{{RESET}} is already set up to start with this host"
        return 0
    fi

    confirm "Set up Rex as a service that starts with this host?" || return 0
    # The socket alone would wait for a first connection before starting Rex
    if ! _bootstrap_output _bootstrap_exec "${rex}" server install < /dev/null \
        || ! _bootstrap_output _bootstrap_exec systemctl --user enable rex.service; then
        log_report "    - {{YELLOW}}WARN:{{RESET}} could not set up the {{BOLD}}Rex{{RESET}} service"
        BOOTSTRAP_FAILED+=("Rex service")
        return 0
    fi
    BOOTSTRAP_INSTALLED+=("Rex service")

    # Without the socket, another server is in use and this one has to wait
    if ! systemctl --user is-active --quiet rex.socket 2> /dev/null; then
        BOOTSTRAP_TODO+=("the Rex service takes over at the next boot, because a Rex server is already in use")
    elif ! _bootstrap_output _bootstrap_exec systemctl --user start rex.service; then
        log_report "    - {{YELLOW}}WARN:{{RESET}} the {{BOLD}}Rex{{RESET}} service did not start"
        BOOTSTRAP_FAILED+=("Rex service start")
    fi
}

# _rex_repoint_units <old_path> <new_path>
#
# Points the systemd units and drop-ins that name one Rex binary at another,
# keeping their other options. Covers this account's units and the system's.
function _rex_repoint_units() {
    local -r old="${1:?old path missing in call to _rex_repoint_units}"
    local -r new="${2:?new path missing in call to _rex_repoint_units}"
    local -r user_dir="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user"
    local -r system_dir="${ADAPTIVE_SYSTEMD_DIR:-/etc/systemd/system}"

    # Units may write the home directory as %h
    local pattern="(${old//./\\.})"
    if [[ "${old}" == "${HOME}/"* ]]; then
        local relative="${old#"${HOME}"}"
        pattern="(${old//./\\.}|%h${relative//./\\.})"
    fi
    # Leave neighbours like rex-open and rex.prev alone
    local -r before='(^|[^[:alnum:]_./%])' after='([^[:alnum:]_./-]|$)'

    local dir file changed
    for dir in "${user_dir}" "${system_dir}"; do
        changed=0
        for file in "${dir}"/*.service "${dir}"/*.service.d/*.conf; do
            [ -f "${file}" ] || continue
            grep -Eq "^[^#]*${before}${pattern}${after}" "${file}" 2> /dev/null || continue
            log_report "    - pointing {{BOLD}}${file}{{RESET}} at {{BOLD}}${new}{{RESET}}"
            local -a edit=(sed -E -i --follow-symlinks "s#${before}${pattern}${after}#\\1${new}\\3#g" "${file}")
            if [[ "${dir}" == "${system_dir}" ]]; then
                _bootstrap_privileged "${edit[@]}" || return 1
            else
                _bootstrap_exec "${edit[@]}" || return 1
            fi
            changed=1
        done
        if [ "${changed}" -eq 0 ] || ! _rex_systemd_running; then
            continue
        fi
        if [[ "${dir}" == "${system_dir}" ]]; then
            _bootstrap_privileged systemctl daemon-reload || return 1
            BOOTSTRAP_TODO+=("restart the system services that run Rex to use the apt version; this ends their sessions")
        else
            _bootstrap_exec systemctl --user daemon-reload || return 1
        fi
    done
}

# _rex_remove_copy <path>
#
# Removes a Rex binary and the `rex-open` link that its install script put
# beside it. A server still running from the binary keeps working.
function _rex_remove_copy() {
    local -r file="${1:?path missing in call to _rex_remove_copy}"
    local -r link="${file%/*}/rex-open"
    local -a targets=("${file}")
    if [ -L "${link}" ] && [[ "${link}" -ef "${file}" ]]; then
        targets+=("${link}")
    fi
    if [ -w "${file%/*}" ]; then
        _bootstrap_exec rm -f "${targets[@]}"
    else
        _bootstrap_privileged rm -f "${targets[@]}"
    fi
}

# _rex_restart_if_idle
#
# Moves this account's running service to the new binary. A restart ends every
# program in its sessions, so a server in use is left for the user to restart.
function _rex_restart_if_idle() {
    _rex_systemd_running || return 0
    systemctl --user is-active --quiet rex.service 2> /dev/null || return 0

    # Inside Rex, REX_SERVER can name another server than the service
    if _bootstrap_exec env -u REX_SERVER "$(_rex_package_bin)" server stop --if-idle < /dev/null 2> /dev/null; then
        _bootstrap_exec systemctl --user start rex.service
        return
    fi
    log_report "    - the {{BOLD}}Rex{{RESET}} service is in use, so it keeps running the old binary until it restarts"
    BOOTSTRAP_TODO+=("run 'systemctl --user restart rex.service' to finish moving Rex to apt; this ends the programs in your Rex sessions")
}

# _rex_move_to_apt <path> [<path> ...]
#
# Replaces the given Rex binaries with the APT package. The old ones are only
# removed once the package is installed and the services point at it.
function _rex_move_to_apt() {
    local -r packaged="$(_rex_package_bin)"
    local file
    if [ "$(_rex_package)" != "rex" ]; then
        _rex_apt_install "$(_rex_channel "$(_rex_version "$1")")" || return 1
    fi
    for file in "$@"; do
        _rex_repoint_units "${file}" "${packaged}" || return 1
        log_report "    - removing {{BOLD}}${file}{{RESET}}"
        _rex_remove_copy "${file}" || return 1
    done
    hash -r
    _rex_restart_if_idle
}

# _bootstrap_offer_rex
#
# On Debian and Ubuntu, offers to remove the unrelated Perl package named rex,
# then offers Rex as an APT package so that `apt upgrade`
# updates it, moves a copy installed another way, and offers to start it with
# the host.
function _bootstrap_offer_rex() {
    supports_nala || return 0
    # Rex has no package for other architectures
    case "$(uname -m)" in
        x86_64 | amd64 | aarch64 | arm64) ;;
        *) return 0 ;;
    esac
    # `su` and `sudo` shells often lack the path to the user's service manager
    if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
        local -x XDG_RUNTIME_DIR
        XDG_RUNTIME_DIR="/run/user/$(id -u)"
    fi

    local package file
    package="$(_rex_package)" || package=""
    if [ "${package}" = "other" ]; then
        # Both packages are named rex, so only one can be installed
        log_report "    - {{YELLOW}}WARN:{{RESET}} the installed {{BOLD}}rex{{RESET}} package is an unrelated Perl automation tool, not the Rex terminal multiplexer"
        confirm "Remove the Perl rex package?" || return 0
        if ! _bootstrap_privileged env DEBIAN_FRONTEND=noninteractive apt-get remove -y rex < /dev/null; then
            log_report "    - {{YELLOW}}WARN:{{RESET}} could not remove the Perl {{BOLD}}rex{{RESET}} package"
            BOOTSTRAP_FAILED+=("couldn't remove the Perl rex package")
            return 0
        fi
        hash -r
        BOOTSTRAP_INSTALLED+=("removed the Perl rex package")
        package=""
    fi

    local -a copies=()
    while IFS= read -r file; do
        [ -z "${file}" ] || copies+=("${file}")
    done <<< "$(_rex_unpackaged_copies)"

    if [ "${#copies[@]}" -eq 0 ]; then
        if [ "${package}" = "rex" ]; then
            log_report "    - {{BOLD}}Rex{{RESET}} is already installed with {{BOLD}}apt{{RESET}}"
        else
            confirm "Install Rex (terminal multiplexer)?" || return 0
            if ! _rex_apt_install; then
                log_report "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}Rex{{RESET}}"
                BOOTSTRAP_FAILED+=("Rex")
                return 0
            fi
            BOOTSTRAP_INSTALLED+=("Rex (apt)")
        fi
        _bootstrap_offer_rex_service "$(_rex_package_bin)"
        return 0
    fi

    if [ "${package}" = "rex" ]; then
        log_report "    - {{BOLD}}rex{{RESET}} is installed with {{BOLD}}apt{{RESET}}, but there is another copy outside it {{DIM}}($(_bootstrap_join "${copies[@]}")){{RESET}}"
    else
        log_report "    - {{BOLD}}rex{{RESET}} is installed on the system but not using the {{REVERSE}}apt{{NO_REVERSE}} package manager {{DIM}}($(_bootstrap_join "${copies[@]}")){{RESET}}"
    fi
    for file in "${copies[@]}"; do
        case "${file}" in
            "${HOME}/.local/bin/rex" | /usr/local/bin/rex) ;;
            *)
                # Nix, Homebrew or a custom build: deleting its file would break it
                log_report "    - {{DIM}}not moved: ${file} was not put there by Rex's install script{{RESET}}"
                BOOTSTRAP_TODO+=("uninstall ${file} with the tool that installed it, then run adaptive_bootstrap to get Rex from apt")
                _bootstrap_offer_rex_service "${copies[0]}"
                return 0
                ;;
        esac
    done

    if ! confirm "Move Rex to an apt install?"; then
        _bootstrap_offer_rex_service "${copies[0]}"
        return 0
    fi
    if ! _rex_move_to_apt "${copies[@]}"; then
        log_report "    - {{YELLOW}}WARN:{{RESET}} could not finish moving {{BOLD}}Rex{{RESET}} to apt"
        BOOTSTRAP_FAILED+=("Rex (move to apt)")
        return 0
    fi
    BOOTSTRAP_INSTALLED+=("Rex (moved to apt)")
    _bootstrap_offer_rex_service "$(_rex_package_bin)"
}

# ---------------------------------------------------------------------------

# Orchestration
# ---------------------------------------------------------------------------

# _bootstrap_join <item> [<item> ...]
#
# Prints the items joined with ", " (pure bash; no external tools).
function _bootstrap_join() {
    local joined="" item
    for item in "$@"; do
        joined="${joined:+${joined}, }${item}"
    done
    printf '%s' "${joined}"
}

# _bootstrap_highlight_paths <text>
#
# Prints the text with each absolute or home-relative path in reverse video,
# like inline code, so paths stand out in a follow-up. Punctuation after a
# path is left plain.
function _bootstrap_highlight_paths() {
    local word tail out=""
    set -f
    for word in ${1}; do
        case "${word}" in
            /?* | "~/"?*)
                tail="${word##*[!.,;:\)]}"
                word="{{REVERSE}}${word%"${tail}"}{{NO_REVERSE}}${tail}"
                ;;
        esac
        out="${out:+${out} }${word}"
    done
    set +f
    printf '%s' "${out}"
}

# Summary entries, each prefixed with the step that recorded it.
BOOTSTRAP_SUMMARY_CHANGED=()
BOOTSTRAP_SUMMARY_FAILED=()
BOOTSTRAP_SUMMARY_NEXT=()

# _bootstrap_wrap <first prefix> <next prefix> <text>
#
# Wraps bootstrap output to at most 80 columns, or fewer on a narrower
# terminal. Words stay whole, because people copy the paths and commands.
function _bootstrap_wrap() {
    wrap_text --max 80 --keep-words --first "${1}" --next "${2}" -- "${3}"
}

# _bootstrap_summary_text <changed|failed> <entry>
#
# Prints a summary entry as a phrase. Steps record most installs by name, so
# a bare name becomes "installed <name>" or "couldn't install <name>"; an entry
# that already starts with what happened is printed as it is.
function _bootstrap_summary_text() {
    local -r kind="${1}" entry="${2}"
    case "${entry}" in
        archived\ * | added\ * | created\ * | upgraded\ * | updated\ * | removed\ * | deleted\ * | \
            linked\ * | replaced\ * | restored\ * | set\ * | switched\ * | installed\ * | couldn\'t\ *)
            printf '%s\n' "${entry}"
            return 0
            ;;
    esac
    local what
    case "${entry}" in
        "login shell -> "*) what="set the login shell to ${entry#"login shell -> "}" ;;
        "Starship prompt") what="set up the Starship prompt" ;;
        "zsh config (.zshrc)") what="set up ~/.zshrc" ;;
        "zsh history") what="set up the zsh history" ;;
        "Bash history copy") what="copy the Bash history to zsh" ;;
        "Rex service") what="set up the Rex service" ;;
        "Rex service start") what="start the Rex service" ;;
        "Rex (move to apt)" | "Rex (moved to apt)") what="move Rex to apt" ;;
        "~/.env permissions") what="set ~/.env to mode 400" ;;
        "ble.sh preference") what="save the ble.sh preference" ;;
        *) what="install ${entry}" ;;
    esac
    if [ "${kind}" = failed ]; then
        printf "couldn't %s\n" "${what}"
    elif [ "${what#install }" != "${what}" ]; then
        printf 'installed %s\n' "${what#install }"
    elif [ "${what#move }" != "${what}" ]; then
        printf 'moved %s\n' "${what#move }"
    else
        printf '%s\n' "${what}"
    fi
}

# _bootstrap_run_step <name> <function> [args...]
#
# Runs one bootstrap step and files what it recorded in the summary under the
# step's name.
function _bootstrap_run_step() {
    local -r name="${1}"
    shift
    local -r installed="${#BOOTSTRAP_INSTALLED[@]}" failed="${#BOOTSTRAP_FAILED[@]}" todo="${#BOOTSTRAP_TODO[@]}"
    local rc=0 i
    "$@" || rc=$?
    for ((i = installed; i < ${#BOOTSTRAP_INSTALLED[@]}; i++)); do
        BOOTSTRAP_SUMMARY_CHANGED+=("$(_bootstrap_summary_entry "${name}" "$(_bootstrap_summary_text changed "${BOOTSTRAP_INSTALLED[${i}]}")")")
    done
    for ((i = failed; i < ${#BOOTSTRAP_FAILED[@]}; i++)); do
        BOOTSTRAP_SUMMARY_FAILED+=("$(_bootstrap_summary_entry "${name}" "$(_bootstrap_summary_text failed "${BOOTSTRAP_FAILED[${i}]}")")")
    done
    for ((i = todo; i < ${#BOOTSTRAP_TODO[@]}; i++)); do
        BOOTSTRAP_SUMMARY_NEXT+=("$(_bootstrap_summary_entry "${name}" "${BOOTSTRAP_TODO[${i}]}")")
    done
    return "${rc}"
}

# _bootstrap_summary_entry <step> <text>
#
# Prints a summary entry prefixed with its step, unless the text already names
# the step as a word, as in "installed Rust" from the Rust step.
function _bootstrap_summary_entry() {
    case " ${2} " in
        *" ${1} "*) printf '%s\n' "${2}" ;;
        *) printf '%s: %s\n' "${1}" "${2}" ;;
    esac
}

# _bootstrap_summary_block <mark> <title> [entry...]
#
# Prints one block of the summary: its mark and title, then each entry as a
# bullet wrapped to 80 columns. Prints nothing without entries.
function _bootstrap_summary_block() {
    local -r mark="${1}" title="${2}"
    shift 2
    [ "$#" -gt 0 ] || return 0
    local entry text
    text="    ${mark} ${title}"
    for entry in "$@"; do
        text="${text}"$'\n'"$(_bootstrap_wrap "        {{DIM}}•{{RESET}} " "          " "$(_bootstrap_highlight_paths "${entry}")")"
    done
    logc "${text}"
}

# _bootstrap_summary
#
# Prints the end-of-run summary: what changed, what failed and the follow-ups
# the steps asked for, each under the step that reported it. Returns non-zero
# when something failed.
function _bootstrap_summary() {
    log_report ""
    log_report "{{BOLD}}Summary{{RESET}} {{DIM}}· $(uname -n 2> /dev/null || hostname){{RESET}}"
    if [ "${#BOOTSTRAP_SUMMARY_CHANGED[@]}" -eq 0 ] && [ "${#BOOTSTRAP_SUMMARY_FAILED[@]}" -eq 0 ] \
        && [ "${#BOOTSTRAP_SUMMARY_NEXT[@]}" -eq 0 ]; then
        log_report "    {{GREEN}}✓{{RESET}} nothing needed changing"
        return 0
    fi
    _bootstrap_summary_block "{{GREEN}}✓{{RESET}}" "changed" ${BOOTSTRAP_SUMMARY_CHANGED[@]+"${BOOTSTRAP_SUMMARY_CHANGED[@]}"}
    _bootstrap_summary_block "{{RED}}✗{{RESET}}" "failed" ${BOOTSTRAP_SUMMARY_FAILED[@]+"${BOOTSTRAP_SUMMARY_FAILED[@]}"}
    _bootstrap_summary_block "{{CYAN}}→{{RESET}}" "next" ${BOOTSTRAP_SUMMARY_NEXT[@]+"${BOOTSTRAP_SUMMARY_NEXT[@]}"}
    [ "${#BOOTSTRAP_SUMMARY_FAILED[@]}" -eq 0 ]
}

# _bootstrap_list <item> [<item> ...]
#
# Logs each item as an indented bullet.
function _bootstrap_list() {
    local item
    for item in "$@"; do
        log_report "        {{DIM}}•{{RESET}} ${item}"
    done
}

# bootstrap_step_starship
#
# Step 1: offers to install Starship, then checks its prompt.
function bootstrap_step_starship() {
    log_report "\n{{BOLD}}1. Prompt{{RESET}}"
    if has_command "starship"; then
        log_report "    - {{BOLD}}starship{{RESET}} is already installed"
    else
        log_report "    - {{BOLD}}{{GREEN}}starship{{RESET}} -- the prompt this config expects -- is not installed"
        confirm "Install Starship?" || return 0
        if ! install_starship_for_host; then
            BOOTSTRAP_FAILED+=("Starship")
            return 0
        fi
        BOOTSTRAP_INSTALLED+=("Starship")
    fi

    configure_starship_prompt || BOOTSTRAP_FAILED+=("Starship prompt")
}

# bootstrap_step_shell [running_bash_version]
#
# Step 2: offers to switch a Bash login shell to zsh or upgrade Bash 3.
function bootstrap_step_shell() {
    log_report "\n{{BOLD}}2. Shell{{RESET}}"

    local current
    if ! current="$(login_shell)"; then
        log_report "    - {{DIM}}skipped: no login shell to change on this host{{RESET}}"
    else
        log_report "    - login shell is {{BOLD}}${current##*/}{{RESET}} {{DIM}}(${current}){{RESET}}"
        if [[ "${current##*/}" == bash ]] && confirm "Do you want to switch to zsh?"; then
            log_report "    - Bash upgrade skipped because you chose zsh"
            switch_to_zsh
            return
        fi
    fi
    bootstrap_step_bash "${1:-}" "${current}"
}

# bootstrap_step_build_tools
#
# Step 3: offers the host toolchain before utilities that may need it.
function bootstrap_step_build_tools() {
    log_report "\n{{BOLD}}3. Build tools{{RESET}}"
    if build_tools_present; then
        log_report "    - the build tools are already installed"
        return 0
    fi

    log_report "    - the build tools are missing"
    confirm "Install build tools?" || return 0
    if install_build_tools_for_host; then
        _bootstrap_refresh_path
        if build_tools_present; then
            BOOTSTRAP_INSTALLED+=("Build tools")
        elif is_mac; then
            BOOTSTRAP_TODO+=("finish installing Xcode Command Line Tools")
        else
            log_report "    - could not find the build tools after installation"
            BOOTSTRAP_FAILED+=("Build tools")
        fi
    else
        BOOTSTRAP_FAILED+=("Build tools")
    fi
}

# _bootstrap_offer_nala
#
# Offers the APT frontend on Debian and Ubuntu before installing other tools.
function _bootstrap_offer_nala() {
    supports_nala || return 0
    if has_command "nala"; then
        log_report "    - {{BOLD}}Nala{{RESET}} is already installed"
        return 0
    fi

    confirm "Install Nala (APT frontend)?" || return 0
    # shellcheck source="./install.sh"
    if source "${UTILS}/install.sh" && install_nala pm_install apt; then
        BOOTSTRAP_INSTALLED+=("Nala")
    else
        log_report "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}Nala{{RESET}} from the configured APT sources"
        BOOTSTRAP_FAILED+=("Nala")
    fi
}

# bootstrap_step_core_utils
#
# Step 4: offers to install the missing core utilities.
function bootstrap_step_core_utils() {
    log_report "\n{{BOLD}}4. Core utilities{{RESET}}"
    _bootstrap_offer_nala

    local -a missing=()
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] && missing+=("$(core_util_label "${line}")")
    done <<< "$(missing_core_utils)"

    if [ "${#missing[@]}" -eq 0 ]; then
        log_report "    - all core utilities are already installed"
        return 0
    fi

    log_report "    - not yet installed:"
    _bootstrap_list "${missing[@]}"
    if confirm "Install them?"; then
        install_core_utils
    fi
}

# bootstrap_step_uv
#
# Step 5: offers to install uv when it is missing.
function bootstrap_step_uv() {
    log_report "\n{{BOLD}}5. Python package manager{{RESET}}"

    if has_command "uv"; then
        log_report "    - {{BOLD}}uv{{RESET}} is already installed"
        return 0
    fi

    if confirm "Install uv?"; then
        if install_uv_for_host; then
            BOOTSTRAP_INSTALLED+=("uv")
        else
            BOOTSTRAP_FAILED+=("uv")
        fi
    fi
}

# bootstrap_offer_node_and_npm
#
# Offers to install whichever of Node.js and npm are missing and records
# each outcome so a partial installation is visible in the summary.
function bootstrap_offer_node_and_npm() {
    local -a missing=()
    local had_node=0
    has_command "node" || missing+=(node)
    has_command "npm" || missing+=(npm)
    has_command "node" && had_node=1
    if [ "${#missing[@]}" -eq 0 ]; then
        log_report "    - {{BOLD}}Node.js{{RESET}} and {{BOLD}}npm{{RESET}} are already installed"
        _bootstrap_offer_node_24
        return 0
    fi

    local label
    case "${missing[*]}" in
        "node npm") label="Node.js and npm" ;;
        node) label="Node.js" ;;
        npm) label="npm" ;;
    esac
    log_report "    - {{BOLD}}${label}{{RESET}} missing"
    confirm "Install ${label}?" || return 0

    install_node_and_npm_for_host || true
    local tool
    for tool in "${missing[@]}"; do
        label="${tool}"
        [[ "${tool}" != node ]] || label="Node.js"
        if has_command "${tool}"; then
            BOOTSTRAP_INSTALLED+=("${label}")
        else
            BOOTSTRAP_FAILED+=("${label}")
        fi
    done

    # Accepting a fresh Node.js covers the version too. One that was already
    # here is the user's own, so ask before replacing it.
    if [ "${had_node}" -eq 1 ]; then
        _bootstrap_offer_node_24
    else
        _bootstrap_upgrade_node
    fi
}

# _bootstrap_offer_node_24
#
# Offers Node.js 24 when the installed version is older.
function _bootstrap_offer_node_24() {
    if ! _node_upgrade_supported || _node_at_least 24 0; then
        return 0
    fi
    if _node_24_shadowed; then
        _bootstrap_report_shadowed_node
        return 0
    fi
    log_report "    - {{YELLOW}}Node.js $(node --version 2> /dev/null) is older than v24{{RESET}}"
    confirm "Upgrade to Node.js 24?" || return 0
    _bootstrap_upgrade_node
}

# _bootstrap_upgrade_node
#
# Upgrades an older Node.js to version 24 and records the outcome. A Node.js
# 24 that an older `node` hides in PATH becomes a follow-up, not a failure.
function _bootstrap_upgrade_node() {
    if ! _node_upgrade_supported || _node_at_least 24 0; then
        return 0
    fi
    if _node_24_shadowed; then
        _bootstrap_report_shadowed_node
        return 0
    fi
    local rc=0
    upgrade_node_to_24 || rc=$?
    case "${rc}" in
        0) BOOTSTRAP_INSTALLED+=("Node.js 24") ;;
        2)
            BOOTSTRAP_INSTALLED+=("Node.js 24")
            _bootstrap_report_shadowed_node
            ;;
        *) BOOTSTRAP_FAILED+=("Node.js 24") ;;
    esac
}

# bootstrap_step_javascript
#
# Step 6: checks Node.js and npm together, moves Node.js to version 24, and
# offers Bun separately.
function bootstrap_step_javascript() {
    log_report "\n{{BOLD}}6. JavaScript{{RESET}}"
    bootstrap_offer_node_and_npm

    if has_command "bun"; then
        log_report "    - {{BOLD}}Bun{{RESET}} is already installed"
        return 0
    fi

    log_report "    - {{BOLD}}Bun{{RESET}} is missing"
    if confirm "Install Bun?"; then
        if install_bun_for_host; then
            BOOTSTRAP_INSTALLED+=("Bun")
        else
            BOOTSTRAP_FAILED+=("Bun")
        fi
    fi
}

# bootstrap_step_rust
#
# Step 7: offers to install Rust and cargo-binstall.
function bootstrap_step_rust() {
    log_report "\n{{BOLD}}7. Rust and just{{RESET}}"

    if has_command "cargo" && has_command "cargo-binstall"; then
        log_report "    - {{BOLD}}Rust{{RESET}} and {{BOLD}}cargo-binstall{{RESET}} are already installed"
        retry_core_utils_with_cargo
        return 0
    fi

    local question="Install Rust (rustup) and cargo-binstall?"
    if has_command "cargo"; then
        log_report "    - {{BOLD}}Rust{{RESET}} is installed but {{BOLD}}cargo-binstall{{RESET}} is not"
        log_report "    - installing cargo-binstall also updates stable Rust and Cargo"
        question="Install cargo-binstall?"
    fi

    confirm "${question}" || return 0

    if ! has_command "cargo"; then
        if install_rust_toolchain; then
            BOOTSTRAP_INSTALLED+=("Rust")
        else
            BOOTSTRAP_FAILED+=("Rust")
            return 1
        fi
    fi

    if install_cargo_binstall --existing-build-tools; then
        BOOTSTRAP_INSTALLED+=("cargo-binstall")
    else
        BOOTSTRAP_FAILED+=("cargo-binstall")
    fi

    retry_core_utils_with_cargo
}

# install_just_for_host
#
# Prefers cargo-binstall when available, then the host package manager and
# the official installer for a prebuilt binary.
function install_just_for_host() {
    has_command "just" && return 0

    if has_command "cargo" && has_command "cargo-binstall"; then
        log_report "    - installing {{BOLD}}{{BLUE}}just{{RESET}} {{DIM}}(cargo-binstall){{RESET}}"
        if _bootstrap_exec cargo binstall --no-confirm just < /dev/null; then
            _bootstrap_refresh_path
            has_command "just" && return 0
        fi
    fi

    if install_from_spec "just" brew:just port:just apt:just dnf:just yum:just pacman:just \
        apk:just zypper:just nix:just winget:Casey.Just scoop:just choco:just; then
        _bootstrap_refresh_path
        has_command "just" && return 0
    fi

    log_report "    - installing {{BOLD}}{{BLUE}}just{{RESET}} {{DIM}}(official installer){{RESET}}"
    _run_remote_script "https://just.systems/install.sh" bash --to "${HOME}/.local/bin" < /dev/null || return 1
    _bootstrap_refresh_path
    has_command "just"
}

# _bootstrap_offer_just
#
# Offers just once Rust setup has finished and records the outcome.
function _bootstrap_offer_just() {
    if has_command "just"; then
        log_report "    - {{BOLD}}just{{RESET}} is already installed"
        return 0
    fi

    confirm "Install just (command runner)?" || return 0
    if install_just_for_host; then
        BOOTSTRAP_INSTALLED+=("just")
    else
        log_report "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}just{{RESET}}"
        BOOTSTRAP_FAILED+=("just")
    fi
}

# bootstrap_step_neovim
#
# Step 8: offers a current Neovim and Tree-sitter CLI.
function bootstrap_step_neovim() {
    log_report "\n{{BOLD}}8. Neovim{{RESET}}"
    local version="" question needs_nvim=0 needs_tree_sitter=0
    if ! has_command "nvim"; then
        log_report "    - {{BOLD}}Neovim{{RESET}} is missing"
        needs_nvim=1
    elif ! version="$(neovim_version nvim)"; then
        log_report "    - {{YELLOW}}could not determine the current Neovim version{{RESET}}"
        needs_nvim=1
    elif _neovim_version_is_modern "${version}"; then
        log_report "    - Neovim {{BOLD}}${version}{{RESET}} is already installed"
    else
        log_report "    - {{YELLOW}}Neovim ${version} is older than v0.12.0{{RESET}}"
        needs_nvim=1
    fi

    if ! has_command "tree-sitter"; then
        log_report "    - {{BOLD}}Tree-sitter CLI{{RESET}} is missing"
        needs_tree_sitter=1
    elif ! version="$(tree_sitter_version tree-sitter)"; then
        log_report "    - {{YELLOW}}could not determine the current Tree-sitter CLI version{{RESET}}"
        needs_tree_sitter=1
    elif _tree_sitter_version_is_supported "${version}"; then
        log_report "    - Tree-sitter CLI {{BOLD}}${version}{{RESET}} is already installed"
    else
        log_report "    - {{YELLOW}}Tree-sitter CLI ${version} is older than 0.26.1{{RESET}}"
        needs_tree_sitter=1
    fi

    case "${needs_nvim}${needs_tree_sitter}" in
        00) return 0 ;;
        01) question="Install Tree-sitter CLI for Neovim?" ;;
        10) question="Install the latest stable Neovim?" ;;
        11) question="Install the latest stable Neovim and Tree-sitter CLI?" ;;
    esac
    confirm "${question}" || return 0

    if [ "${needs_nvim}" -eq 1 ]; then
        if install_modern_neovim; then
            BOOTSTRAP_INSTALLED+=("Neovim")
        else
            log_report "    - could not activate Neovim v0.12.0 or later"
            BOOTSTRAP_FAILED+=("Neovim")
        fi
    fi
    if [ "${needs_tree_sitter}" -eq 1 ]; then
        if install_tree_sitter_for_host; then
            BOOTSTRAP_INSTALLED+=("Tree-sitter CLI")
        else
            log_report "    - could not activate Tree-sitter CLI 0.26.1 or later"
            BOOTSTRAP_FAILED+=("Tree-sitter CLI")
        fi
    fi
}

# _install_luacheck_release
#
# Installs the upstream luacheck binary in the user's PATH when the host
# package manager does not carry it (e.g. Fedora). Upstream only publishes
# x86_64 builds for Linux and Windows.
function _install_luacheck_release() (
    has_command "curl" || return 1
    local suffix="" tmp
    local -r bin_dir="${HOME}/.local/bin"
    if is_windows; then
        suffix=.exe
    elif ! is_linux; then
        return 1
    fi
    case "$(uname -m)" in
        x86_64|amd64) ;;
        *) return 1 ;;
    esac

    log_report "    - installing {{BOLD}}{{BLUE}}luacheck{{RESET}} {{DIM}}(upstream binary){{RESET}}"
    _bootstrap_exec mkdir -p "${bin_dir}" || return 1
    tmp="$(mktemp "${bin_dir}/.luacheck.XXXXXX")" || return 1
    trap 'rm -f "${tmp}"' EXIT
    # Run it before installing: the build may need a newer C library
    _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${tmp}" \
        "https://github.com/lunarmodules/luacheck/releases/latest/download/luacheck${suffix}" &&
        _bootstrap_exec chmod +x "${tmp}" &&
        _bootstrap_exec "${tmp}" --version > /dev/null &&
        _bootstrap_exec mv -f "${tmp}" "${bin_dir}/luacheck${suffix}"
)

# install_luacheck_for_host
#
# Prefers the host package manager and falls back to the upstream binary.
function install_luacheck_for_host() {
    has_command "luacheck" && return 0

    if install_from_spec "luacheck" brew:luacheck apt:lua-check pacman:luacheck apk:luacheck \
        nix:lua51Packages.luacheck scoop:luacheck; then
        _bootstrap_refresh_path
        has_command "luacheck" && return 0
    fi

    _install_luacheck_release || return 1
    _bootstrap_refresh_path
    has_command "luacheck"
}

# _bootstrap_offer_luacheck
#
# Offers the Lua linter used on the Neovim config and records the outcome.
function _bootstrap_offer_luacheck() {
    if has_command "luacheck"; then
        log_report "    - {{BOLD}}luacheck{{RESET}} is already installed"
        return 0
    fi

    confirm "Install luacheck (Lua linter)?" || return 0
    if install_luacheck_for_host; then
        BOOTSTRAP_INSTALLED+=("luacheck")
    else
        log_report "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}luacheck{{RESET}}"
        BOOTSTRAP_FAILED+=("luacheck")
    fi
}

# bootstrap_step_ai_agents
#
# Step 9: offers to install the missing AI agent CLIs. Skipped when
# `curl` is not installed.
function bootstrap_step_ai_agents() {
    log_report "\n{{BOLD}}9. AI agents{{RESET}}"

    if ! has_command "curl"; then
        log_report "    - {{DIM}}skipped: the agent installers need {{BOLD}}curl{{RESET}}{{DIM}}, which is not installed{{RESET}}"
        return 0
    fi

    local -a missing=()
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] && missing+=("$(ai_agent_label "${line}") {{DIM}}(${line}){{RESET}}")
    done <<< "$(missing_ai_agents)"

    if [ "${#missing[@]}" -eq 0 ]; then
        log_report "    - all AI agent CLIs are already installed"
        return 0
    fi

    log_report "    - not yet installed:"
    _bootstrap_list "${missing[@]}"
    if confirm "Install the AI agent CLIs?"; then
        install_ai_agents
    fi
}

# ---------------------------------------------------------------------------
# Rex server
# ---------------------------------------------------------------------------

# _rex_node_name
#
# Prints the Tailscale name for this host's Rex server, `{hostname}-rex`, as a
# DNS label of at most 63 characters.
function _rex_node_name() {
    local name
    name="$(uname -n 2> /dev/null || hostname)"
    name="$(printf '%s' "${name%%.*}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -cs 'a-z0-9-' '-')"
    name="${name:0:59}"
    while [[ "${name}" == -* ]]; do name="${name#-}"; done
    while [[ "${name}" == *- ]]; do name="${name%-}"; done
    printf '%s\n' "${name:-host}-rex"
}

# install_rex_for_host
#
# Installs Rex so that the host's package manager keeps it up to date. On Linux
# the official installer registers Rex's package repository with apt, dnf, yum,
# zypper, pacman or apk, and only installs a bare binary where none of them can.
# The `rex` package in the distributions' own repositories is another program.
function install_rex_for_host() {
    rex_installed && return 0

    local mgr
    mgr="$(host_pkg_manager)" || mgr=""
    if is_mac; then
        if [ "${mgr}" != "brew" ]; then
            _ssh_next "install Homebrew, or download Rex from https://superlogical.com/rex/download"
            return 1
        fi
        _ssh_note "installing {{BOLD}}{{BLUE}}Rex{{RESET}} {{DIM}}(brew: rex-app){{RESET}}"
        _bootstrap_exec brew install --cask rex-app < /dev/null || return 1
    elif is_windows; then
        if [ "${mgr}" != "winget" ]; then
            _ssh_next "install winget, or download Rex from https://superlogical.com/rex/download"
            return 1
        fi
        _ssh_note "installing {{BOLD}}{{BLUE}}Rex{{RESET}} {{DIM}}(winget: Superlogical.RexServer.Preview){{RESET}}"
        # Fails when the source was already added
        _bootstrap_exec winget source add --name rex --arg https://pkgs.superlogical.com/rex/winget \
            --type Microsoft.Rest --explicit --accept-source-agreements < /dev/null || true
        _bootstrap_exec winget install --exact --id Superlogical.RexServer.Preview --source rex --silent \
            --accept-source-agreements --accept-package-agreements --disable-interactivity < /dev/null || return 1
    elif [ "${mgr}" = "nix" ]; then
        _ssh_note "installing {{BOLD}}{{BLUE}}Rex{{RESET}} {{DIM}}(nix flake){{RESET}}"
        _bootstrap_exec nix --extra-experimental-features "nix-command flakes" profile "$(_nix_profile_verb)" \
            "https://pkgs.superlogical.com/rex/nix/stable.tar.gz" < /dev/null || return 1
    else
        _ssh_note "installing {{BOLD}}{{BLUE}}Rex{{RESET}} {{DIM}}(${mgr:-official installer}, from Rex's package repository){{RESET}}"
        _run_remote_script "https://pkgs.superlogical.com/rex/install.sh" sh < /dev/null || return 1
    fi

    _bootstrap_refresh_path
    hash -r 2> /dev/null || true
    rex_installed
}

# _rex_persist_tailscale <node>
#
# Makes the systemd user service start the Rex server with Tailscale on, using
# a drop-in that adds the flags to the command the service already runs.
function _rex_persist_tailscale() {
    local -r node="${1:?node missing in call to _rex_persist_tailscale}"
    local -r dir="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/rex.service.d"
    local command tmp rc=0
    command="$(_rex_service_command user)"
    [ -n "${command}" ] || return 1
    _rex_command_has_tailscale "${command}" && return 0

    command="${command} --tailscale"
    case "${command}" in
        *--tailscale-hostname*) ;;
        *) command="${command} --tailscale-hostname ${node}" ;;
    esac
    tmp="$(mktemp "${TMPDIR:-/tmp}/adaptive-rex.XXXXXX")" || return 1
    # The empty ExecStart clears the packaged command
    printf '[Service]\nExecStart=\nExecStart=%s\n' "${command}" > "${tmp}"
    _bootstrap_exec mkdir -p "${dir}" &&
        _bootstrap_exec cp "${tmp}" "${dir}/zz-adaptive-tailscale.conf" &&
        _bootstrap_exec chmod 644 "${dir}/zz-adaptive-tailscale.conf" || rc=1
    rm -f "${tmp}"
    return "${rc}"
}

# _rex_join_tailnet <node>
#
# Turns Tailscale on in the running Rex server, without a restart that would
# end its sessions, and makes sure the node is called `node`.
function _rex_join_tailnet() {
    local -r node="${1:?node missing in call to _rex_join_tailnet}"
    local name="" attempt
    if ! _bootstrap_exec rex server tailscale on --hostname "${node}" < /dev/null; then
        _ssh_next "turn Tailscale on for Rex with: rex server tailscale on --hostname ${node}"
        return 0
    fi
    # A node that has signed in before needs a moment to connect
    for attempt in 1 2 3 4 5; do
        name="$(_rex_tailscale_name)" && break
        [ "${attempt}" -eq 5 ] || sleep "${ADAPTIVE_REX_POLL_SECONDS:-1}"
    done
    if [ -z "${name}" ]; then
        _ssh_next "sign the Rex node ${node} in to Tailscale with: rex server tailscale login"
    elif [ "${name%%.*}" != "${node}" ] &&
        ! _bootstrap_exec rex server tailscale rename "${node}" < /dev/null; then
        _ssh_next "rename the Rex node with: rex server tailscale rename ${node}"
    fi
}

# _bootstrap_report_rex_mac
#
# Warns when the Rex server would not start with this Mac. The Rex app runs the
# server on macOS and only its user can change that, so nothing is offered.
function _bootstrap_report_rex_mac() {
    local rc=0
    rex_app_opens_at_login || rc=$?
    case "${rc}" in
        0) _ssh_ok "Rex opens at login, which starts its server" ;;
        1)
            _ssh_warn "Rex does not open at login, so its server does not start with this Mac; only you can turn this on"
            _ssh_next "turn on {{BOLD}}Open Rex at login{{RESET}} in the settings of the Rex app"
            ;;
        *)
            _ssh_warn "couldn't check whether Rex opens at login, which starts its server; only you can turn this on"
            _ssh_next "make sure {{BOLD}}Open Rex at login{{RESET}} is on in the settings of the Rex app"
            ;;
    esac

    if runs_rex_server_with_tailscale && ! _rex_app_enables_tailscale; then
        _ssh_warn "Rex's Tailscale node is on, but goes off when the server stops; only you can change this"
        _ssh_next "turn Tailscale on in the settings of the Rex app"
    fi
}

# configure_rex_server [node]
#
# Sets the Rex server up to start with the machine, with a Tailscale node when
# a name for it is given. Returns 2 when a follow-up is left to the user, which
# is always the case on macOS.
function configure_rex_server() {
    local -r node="${1:-}"
    local service
    service="$(_rex_service)" || service=""

    if is_windows; then
        # Registers a service, which needs an administrator and asks for the
        # account's password
        if [ -n "${node}" ]; then
            _bootstrap_exec rex server install -- --tailscale --tailscale-hostname "${node}" || return 1
            _rex_join_tailnet "${node}"
        else
            _bootstrap_exec rex server install || return 1
        fi
        return 0
    fi
    if is_mac; then
        _bootstrap_report_rex_mac
        return 2
    fi
    if ! has_command "systemctl"; then
        if ! has_command "rc-update"; then
            _ssh_next "start the Rex server at boot with: rex server start (this host has neither systemd nor OpenRC)"
            return 2
        fi
        _bootstrap_privileged rc-update add rex default || return 1
        _bootstrap_privileged rc-service rex start || return 1
        [ -z "${node}" ] ||
            _ssh_next "add --tailscale --tailscale-hostname ${node} to the server flags of the OpenRC service rex"
        return 0
    fi
    if [ "${service}" = "system" ]; then
        # A shared server may have other users; only enable it
        _bootstrap_privileged systemctl enable rex.service || return 1
        if [ -n "${node}" ] && ! _rex_command_has_tailscale "$(_rex_service_command system)"; then
            _ssh_next "add --tailscale --tailscale-hostname ${node} to ExecStart with: systemctl edit rex.service"
            return 2
        fi
        return 0
    fi

    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    _bootstrap_output _bootstrap_exec rex server install < /dev/null || return 1
    _rex_lingers || _bootstrap_privileged loginctl enable-linger "$(id -un)" || return 1
    _bootstrap_exec systemctl --user daemon-reload || return 1
    if [ -n "${node}" ]; then
        _rex_persist_tailscale "${node}" || return 1
        _bootstrap_exec systemctl --user daemon-reload || return 1
    fi
    # `rex server install` only enables the socket
    _bootstrap_output _bootstrap_exec systemctl --user enable rex.service || return 1
    # Leaves a server that is already running, and its sessions, alone
    _bootstrap_output _bootstrap_exec rex server start < /dev/null || return 1
    [ -z "${node}" ] || _rex_join_tailnet "${node}"
}

# _bootstrap_setup_rex [node]
#
# Configures the Rex server and records the outcome.
function _bootstrap_setup_rex() {
    local rc=0
    configure_rex_server "${1:-}" || rc=$?
    [ "${rc}" -ne 2 ] || return 0
    if [ "${rc}" -eq 0 ] && rex_server_starts_with_machine; then
        _ssh_ok "the Rex server now starts with the machine"
        BOOTSTRAP_INSTALLED+=("set the Rex server to start with the machine")
    else
        _ssh_fail "couldn't set the Rex server to start with the machine"
        BOOTSTRAP_FAILED+=("couldn't set the Rex server to start with the machine")
    fi
}

# bootstrap_step_rex
#
# Step 11: in a Rex session, offers to install the Rex server or to make an
# installed one start with the machine. On macOS, only installing is offered.
function bootstrap_step_rex() {
    log_report "\n{{BOLD}}11. Rex{{RESET}}"
    if ! is_rex; then
        _ssh_note "skipped: this is not a Rex session"
        return 0
    fi
    local node="" name
    if node="$(_rex_running_tailscale_name)"; then
        _ssh_note "the Rex server is on the tailnet as ${node}"
        node="${node%%.*}"
    elif [ "$?" = 1 ]; then
        _ssh_note "the Rex server is not on the tailnet"
    elif runs_rex_server || { is_mac && rex_installed; }; then
        _ssh_note "the Rex server's tailnet status is unknown"
    fi

    # The app can run while `rex` is not on PATH
    if is_mac && { rex_installed || runs_rex_server; }; then
        _bootstrap_report_rex_mac
        return 0
    fi
    if rex_server_starts_with_machine; then
        _ssh_ok "the Rex server starts with the machine"
        return 0
    fi

    if ! runs_rex_server; then
        _ssh_warn "this is a Rex session, but the host does not run the Rex server"
        if is_nixos; then
            _ssh_next "add the Rex flake and services.rex.enable to /etc/nixos/configuration.nix to run the Rex server"
            return 0
        fi
        confirm "Install the Rex server?" || return 0
        if ! is_mac; then
            name="$(_rex_node_name)"
            ! confirm "Give it its own Tailscale node, ${name}?" || node="${name}"
        fi
        if ! install_rex_for_host; then
            _ssh_fail "couldn't install Rex"
            BOOTSTRAP_FAILED+=("couldn't install Rex")
            return 0
        fi
        _bootstrap_setup_rex "${node}"
        return 0
    fi

    _ssh_warn "Rex is installed but not set up to start with the machine"
    if is_nixos; then
        _ssh_next "set services.rex.enable in /etc/nixos/configuration.nix to start the Rex server at boot"
        return 0
    fi
    confirm "Start the Rex server with the machine?" || return 0
    if [ -z "${node}" ] && [ -d "${XDG_STATE_HOME:-${HOME}/.local/state}/rex/tsnet" ]; then
        # Tailscale was on before, and went off when the server last stopped
        name="$(_rex_node_name)"
        ! confirm "Turn its Tailscale node back on as ${name}?" || node="${name}"
    fi
    _bootstrap_setup_rex "${node}"
}

# _stores_file_modes <dir>
#
# Tests whether the filesystem of the directory keeps POSIX modes, using a
# temporary file. FAT, exFAT and Windows drives mounted in WSL often do not.
function _stores_file_modes() {
    local probe rc=1
    probe="$(mktemp "${1}/.adaptive-mode.XXXXXX" 2> /dev/null)" || return 1
    if chmod 400 "${probe}" 2> /dev/null && [ -n "$(find "${probe}" -perm 400)" ] &&
        chmod 600 "${probe}" 2> /dev/null && [ -n "$(find "${probe}" -perm 600)" ]; then
        rc=0
    fi
    rm -f "${probe}"
    return "${rc}"
}

# bootstrap_step_env_file
#
# Step 11: offers to set ~/.env, which often holds tokens, to mode 400. A
# symlink is followed to the file that holds the content. Skipped where the
# filesystem does not keep POSIX modes.
function bootstrap_step_env_file() {
    log_report "\n{{BOLD}}12. Environment file{{RESET}}"
    local -r env_file="${HOME}/.env"
    if [ ! -f "${env_file}" ]; then
        log_report "    - {{DIM}}there is no ~/.env file{{RESET}}"
        return 0
    fi
    if is_windows; then
        log_report "    - {{DIM}}skipped: Git Bash cannot store the mode of ~/.env{{RESET}}"
        return 0
    fi
    if [ -n "$(find -L "${env_file}" -perm 400)" ]; then
        log_report "    - {{BOLD}}~/.env{{RESET}} is only readable by you (mode 400)"
        return 0
    fi
    if [ ! -O "${env_file}" ]; then
        log_report "    - {{YELLOW}}~/.env{{RESET}} is not mode 400 and belongs to another user"
        BOOTSTRAP_TODO+=("ask the owner of ~/.env to set it to mode 400, or replace it with your own copy")
        return 0
    fi

    local target="${env_file}" link hops=0
    while [ -L "${target}" ] && [ "${hops}" -lt 20 ]; do
        link="$(readlink "${target}")" || break
        case "${link}" in
            /*) target="${link}" ;;
            *) target="$(dirname "${target}")/${link}" ;;
        esac
        hops=$((hops + 1))
    done
    if ! _stores_file_modes "$(dirname "${target}")"; then
        log_report "    - {{DIM}}skipped: the filesystem of ~/.env does not store POSIX modes{{RESET}}"
        return 0
    fi

    log_report "    - {{YELLOW}}~/.env{{RESET}} often holds tokens and API keys, but is not mode 400 (readable only by you)"
    if ! confirm "Set ~/.env to mode 400?"; then
        return 0
    fi
    if _bootstrap_exec chmod 400 "${env_file}"; then
        log_report "    - set {{BOLD}}~/.env{{RESET}} to mode 400"
    else
        BOOTSTRAP_FAILED+=("~/.env permissions")
    fi
}

# _startup_file_mentions <extended_regex> <file> [<file> ...]
#
# Tests whether a startup file has a line that matches and is not a comment.
function _startup_file_mentions() {
    local -r pattern="${1:?pattern missing in call to _startup_file_mentions}"
    shift
    local file
    for file in "$@"; do
        if [ -r "${file}" ] && grep -v '^[[:space:]]*#' "${file}" | grep -qE "${pattern}"; then
            return 0
        fi
    done
    return 1
}

# install_zsh_suggestions
#
# Installs zsh-autosuggestions with the host's package manager, or clones it
# into ~/.zsh where no package is available.
function install_zsh_suggestions() {
    local -r name="zsh-autosuggestions"
    if install_from_spec "${name}" "brew:${name}" "port:${name}" "apt:${name}" "dnf:${name}" "pacman:${name}" \
        "apk:${name}" "zypper:${name}" "nix:${name}" && zsh_suggestions_file > /dev/null; then
        return 0
    fi
    if ! has_command "git"; then
        log_report "    - {{RED}}ERROR:{{RESET}} {{BOLD}}git{{RESET}} is needed to install ${name}"
        return 1
    fi
    log_report "    - cloning {{BOLD}}{{BLUE}}${name}{{RESET}} into ~/.zsh"
    _bootstrap_exec git clone --quiet --depth 1 "https://github.com/zsh-users/${name}" "${HOME}/.zsh/${name}" &&
        zsh_suggestions_file > /dev/null
}

# _extract_tar_xz <archive> <dir>
#
# Extracts an xz archive, installing xz if tar needs it. Windows has its own
# tar, which may read xz where Git Bash's cannot.
function _extract_tar_xz() {
    tar -xJf "${1}" -C "${2}" 2> /dev/null && return 0
    if is_windows; then
        "$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe" -xf "$(cygpath -w "${1}")" -C "$(cygpath -w "${2}")"
        return
    fi
    ! has_command "xz" || return 1
    install_from_spec "xz" brew:xz port:xz apt:xz-utils dnf:xz yum:xz pacman:xz apk:xz zypper:xz nix:xz || return 1
    _bootstrap_refresh_path
    tar -xJf "${1}" -C "${2}"
}

# install_bash_suggestions
#
# Installs ble.sh into ~/.local/share/blesh from the upstream nightly build,
# which is the version its authors recommend. The last stable release is from
# 2023.
function install_bash_suggestions() (
    url="https://github.com/akinomyoga/ble.sh/releases/download/nightly/ble-nightly.tar.xz"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/adaptive-blesh.XXXXXX")" || return 1
    trap 'rm -rf "${tmp}"' EXIT
    log_report "    - installing {{BOLD}}{{BLUE}}ble.sh{{RESET}} into ~/.local/share/blesh"
    if has_command "curl"; then
        _bootstrap_exec curl -fsSL "${url}" -o "${tmp}/ble.tar.xz" || return 1
    elif has_command "wget"; then
        _bootstrap_exec wget -qO "${tmp}/ble.tar.xz" "${url}" || return 1
    else
        log_report "    - {{RED}}ERROR:{{RESET}} {{BOLD}}curl{{RESET}} or {{BOLD}}wget{{RESET}} is needed to install ble.sh"
        return 1
    fi
    _extract_tar_xz "${tmp}/ble.tar.xz" "${tmp}" || return 1
    _bootstrap_exec bash "${tmp}/ble-nightly/ble.sh" --install "${HOME}/.local/share" > /dev/null || return 1
    bash_suggestions_file > /dev/null
)

# _bootstrap_offer_zsh_history
#
# Offers to save zsh's history when the calling zsh does not, because
# suggestions come from it. Other callers cannot tell, so they are not asked.
function _bootstrap_offer_zsh_history() {
    local -r zshrc="${ZDOTDIR:-${HOME}}/.zshrc"
    [ "${ADAPTIVE_ZSH_SAVEHIST:-}" = 0 ] || return 0
    # Already set, but the calling shell started before that
    ! _startup_file_mentions 'SAVEHIST=' "${zshrc}" || return 0

    log_report "    - zsh does not save its history, so it can only suggest commands from the current session"
    confirm "Save zsh history in ~/.zsh_history?" || return 0
    _zsh_add_history_settings || BOOTSTRAP_FAILED+=("zsh history")
}

# bootstrap_step_suggestions [running_bash_version]
#
# Step 12: offers history suggestions, shown in grey while typing. An empty
# version means the caller runs zsh. zsh, as the caller or login shell, gets
# zsh-autosuggestions, and Bash gets ble.sh.
function bootstrap_step_suggestions() {
    log_report "\n{{BOLD}}13. History suggestions{{RESET}}"
    local -r version="${1:-}"
    local current
    current="$(login_shell)" || current=""

    if [ -z "${version}" ] || [ "${current##*/}" = zsh ]; then
        if zsh_suggestions_file > /dev/null ||
            _startup_file_mentions 'autosuggestions' "${ZDOTDIR:-${HOME}}/.zshrc" "${ZDOTDIR:-${HOME}}/.zpreztorc"; then
            log_report "    - {{BOLD}}zsh-autosuggestions{{RESET}} is already installed"
        else
            log_report "    - {{BOLD}}{{GREEN}}zsh-autosuggestions{{RESET}} suggests commands from your history in grey as you type"
            confirm "Install zsh-autosuggestions?" || return 0
            if ! install_zsh_suggestions; then
                BOOTSTRAP_FAILED+=("zsh-autosuggestions")
                return 0
            fi
            BOOTSTRAP_INSTALLED+=("zsh-autosuggestions")
            log_report "    - press {{BOLD}}Right arrow{{RESET}} to accept a suggestion"
        fi
        _bootstrap_offer_zsh_history
        return 0
    fi

    if _startup_file_mentions 'ble\.sh|blesh' "${HOME}/.bashrc" "${HOME}/.bash_profile"; then
        log_report "    - {{BOLD}}ble.sh{{RESET}} is already set up in your Bash startup files"
        return 0
    fi
    if [ "${version%%.*}" -lt 4 ]; then
        log_report "    - {{DIM}}skipped: suggestions need Bash 4 or newer, and this is ${version}{{RESET}}"
        return 0
    fi
    local installed=0
    ! bash_suggestions_file > /dev/null || installed=1
    if [ "${installed}" -eq 1 ] && [ -f "${HOME}/.adaptive-suggestions" ]; then
        log_report "    - {{BOLD}}ble.sh{{RESET}} is already installed"
        return 0
    fi

    log_report "    - {{BOLD}}{{GREEN}}ble.sh{{RESET}} suggests commands from your history in grey as you type"
    log_report "      {{DIM}}it replaces Bash's line editor, and also adds syntax highlighting and completion menus{{RESET}}"
    if [ "${installed}" -eq 1 ]; then
        confirm "Load the installed ble.sh in Bash?" || return 0
    else
        confirm "Install ble.sh?" || return 0
        if ! install_bash_suggestions; then
            BOOTSTRAP_FAILED+=("ble.sh")
            return 0
        fi
        BOOTSTRAP_INSTALLED+=("ble.sh")
    fi
    if : > "${HOME}/.adaptive-suggestions"; then
        log_report "    - start a new shell to use it, then press {{BOLD}}Right arrow{{RESET}} to accept a suggestion"
    else
        BOOTSTRAP_FAILED+=("ble.sh preference")
    fi
}

# adaptive_bootstrap_run [running_bash_version]
#
# Runs the interactive first-run setup for Starship, the login shell,
# build tools, core utilities, Rex, uv, JavaScript, Rust, just, Neovim, Tree-sitter CLI,
# AI agents, post-quantum SSH, the Rex server, ~/.env and history suggestions.
# Returns non-zero when a requested step fails.
function adaptive_bootstrap_run() {
    local where
    # ssh and the installers run commands through $SHELL
    repair_shell_var || true
    where="$(os)"
    if is_windows; then
        where="windows"
    elif is_linux; then
        where="${where} → $(distro)"
    fi

    log_report ""
    log_report "{{BOLD}}Host setup{{RESET}} for {{BOLD}}{{BLUE}}$(uname -n 2> /dev/null || hostname){{RESET}} {{DIM}}(${where}; package manager: $(host_pkg_manager || echo none)){{RESET}}"

    _bootstrap_refresh_path

    _bootstrap_run_step "Prompt" bootstrap_step_starship
    _bootstrap_run_step "Shell" bootstrap_step_shell "${1-${BASH_VERSION}}"
    _bootstrap_run_step "Build tools" bootstrap_step_build_tools
    _bootstrap_run_step "Core utilities" bootstrap_step_core_utils
    _bootstrap_run_step "Rex" _bootstrap_offer_rex
    _bootstrap_run_step "Python" bootstrap_step_uv
    _bootstrap_run_step "JavaScript" bootstrap_step_javascript
    _bootstrap_run_step "Rust" bootstrap_step_rust
    _bootstrap_run_step "just" _bootstrap_offer_just
    _bootstrap_run_step "Neovim" bootstrap_step_neovim
    _bootstrap_run_step "Neovim" _bootstrap_offer_luacheck
    _bootstrap_run_step "AI agents" bootstrap_step_ai_agents
    _bootstrap_run_step "SSH" bootstrap_step_pq_ssh
    _bootstrap_run_step "Rex" bootstrap_step_rex
    _bootstrap_run_step "Environment file" bootstrap_step_env_file
    _bootstrap_run_step "Suggestions" bootstrap_step_suggestions "${1-${BASH_VERSION}}"

    _bootstrap_summary
    [ "${#BOOTSTRAP_FAILED[@]}" -eq 0 ]
}

# CLI invocation handler - allows running script directly with a function name
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    cmd="${1:-}"
    shift 2> /dev/null || true

    if [[ -z "$cmd" || "$cmd" == "--help" || "$cmd" == "-h" ]]; then
        script_name="$(basename "${BASH_SOURCE[0]}")"
        echo "Usage: $script_name <function> [args...]"
        echo ""
        echo "Available functions:"
        declare -F | awk '{print $3}' | grep -v '^_' | sort | sed 's/^/  /'
        exit 0
    fi

    if declare -f "$cmd" > /dev/null 2>&1; then
        "$cmd" "$@"
    else
        echo "Error: Unknown function '$cmd'" >&2
        echo "Run '$(basename "${BASH_SOURCE[0]}") --help' for available functions" >&2
        exit 1
    fi
fi
