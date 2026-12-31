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
#
# Everything here is written for bash 3.2+ and runs in a bash child
# process -- `adaptive.sh` may be sourced from zsh, but the install logic
# never runs inside it.
#
# Every command that changes the host goes through `_bootstrap_exec` so
# tests can override that one function and record what would have run.

# Source guard - must be BEFORE path setup to prevent re-execution
[[ -n "${__BOOTSTRAP_SH_LOADED:-}" ]] && declare -f "adaptive_bootstrap_run" > /dev/null && return
__BOOTSTRAP_SH_LOADED=1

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
# shellcheck source="./suggestions.sh"
source "${UTILS}/suggestions.sh"

# The core utilities offered by the bootstrap, in install order.
BOOTSTRAP_CORE_UTILS=(curl git wget fzf gh eza dust jq fx rg)

# The AI agent CLIs offered by the bootstrap, in install order.
BOOTSTRAP_AI_AGENTS=(claude codex opencode agy pi)

# Outcome tracking for the end-of-run summary.
BOOTSTRAP_INSTALLED=()
BOOTSTRAP_FAILED=()
BOOTSTRAP_SSH_DIAGNOSTICS=()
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
        logc "    - {{RED}}ERROR:{{RESET}} root access is needed for {{BOLD}}$1{{RESET}} but {{BOLD}}sudo{{RESET}} is not installed"
        return 1
    fi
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
            logc "    - {{RED}}ERROR:{{RESET}} unknown package manager {{BOLD}}${mgr}{{RESET}}"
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
            logc "    - installing {{BOLD}}{{BLUE}}${label}{{RESET}} {{DIM}}(${mgr}: ${pkg}){{RESET}}"
            if pm_install "${mgr}" "${pkg}" < /dev/null; then
                return 0
            fi
        done <<< "$(spec_packages "${mgr}" "$@")"
    fi

    while IFS= read -r pkg; do
        [ -n "${pkg}" ] || continue
        if has_command "cargo"; then
            logc "    - installing {{BOLD}}{{BLUE}}${label}{{RESET}} {{DIM}}(cargo: ${pkg}){{RESET}}"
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
    logc "    - installing {{BOLD}}{{BLUE}}Homebrew{{RESET}}"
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
        logc "    - requesting the {{BOLD}}{{BLUE}}Xcode Command Line Tools{{RESET}}"
        logc "      {{DIM}}a macOS dialog will open; finish it, then open a new shell{{RESET}}"
        _bootstrap_exec xcode-select --install
        return $?
    fi

    if is_windows; then
        logc "    - installing the {{BOLD}}{{BLUE}}MSVC Build Tools{{RESET}} {{DIM}}(a large download){{RESET}}"
        _bootstrap_exec winget install --exact --id Microsoft.VisualStudio.2022.BuildTools --silent \
            --accept-source-agreements --accept-package-agreements --disable-interactivity \
            --override "--wait --quiet --norestart --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
        return $?
    fi

    local mgr
    mgr="$(host_pkg_manager)" || mgr=""
    logc "    - installing {{BOLD}}{{BLUE}}build tools{{RESET}} {{DIM}}(${mgr:-unknown}){{RESET}}"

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
            logc "    - {{RED}}ERROR:{{RESET}} no known way to install build tools on this host"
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

    logc "    - installing {{BOLD}}{{BLUE}}fx{{RESET}} {{DIM}}(upstream binary){{RESET}}"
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
        logc "    - the core utilities are installed with {{BOLD}}Homebrew{{RESET}}, which is not installed"
        if confirm "Install Homebrew now?"; then
            install_homebrew || BOOTSTRAP_FAILED+=("Homebrew")
        fi
    fi

    local tool
    for tool in "${tools[@]}"; do
        if install_core_util "${tool}"; then
            BOOTSTRAP_INSTALLED+=("$(core_util_label "${tool}")")
        else
            logc "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}$(core_util_label "${tool}"){{RESET}}"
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
        logc "    - retrying {{BOLD}}{{BLUE}}${label}{{RESET}} with cargo"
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
        logc "    - {{RED}}ERROR:{{RESET}} {{BOLD}}curl{{RESET}} is needed to download ${url}"
        return 1
    fi

    local tmp rc
    tmp="$(mktemp "${TMPDIR:-/tmp}/adaptive-installer.XXXXXX")" || return 1
    if ! _bootstrap_exec curl --proto '=https' --tlsv1.2 -fsSL -o "${tmp}" "${url}"; then
        logc "    - {{RED}}ERROR:{{RESET}} failed to download ${url}"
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

    logc "    - upgrading {{BOLD}}{{BLUE}}Node.js{{RESET}} to version 24 {{DIM}}(n){{RESET}}"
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
    logc "    - {{YELLOW}}WARN:{{RESET}} {{BOLD}}n{{RESET}} finished, but ${N_PREFIX:-/usr/local}/bin/node is not Node.js 24"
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
    logc "    - {{BOLD}}Node.js 24{{RESET}} is installed in ${prefix_bin}"
    logc "    - {{YELLOW}}WARN:{{RESET}} the older {{BOLD}}node{{RESET}} $(node --version 2> /dev/null) in ${old_dir} comes before ${prefix_bin} in PATH"
    BOOTSTRAP_TODO+=("put ${prefix_bin} {{ITALIC}}before{{NO_ITALIC}} ${old_dir} in PATH to use {{BOLD}}Node.js 24{{RESET}}")
}

# install_bun_for_host
#
# Installs Bun with its standalone installer or from nixpkgs on NixOS.
function install_bun_for_host() {
    logc "    - installing {{BOLD}}{{BLUE}}Bun{{RESET}}"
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

    logc "    - installing {{BOLD}}{{BLUE}}Rust{{RESET}} {{DIM}}(rustup, stable toolchain){{RESET}}"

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
            logc "    - compiling {{BOLD}}cargo-binstall{{RESET}} requires the build tools"
            return 1
        fi
        logc "    - {{DIM}}compiling cargo-binstall needs a C toolchain; installing build tools first{{RESET}}"
        install_build_tools_for_host || return 1
    fi

    if ! has_command "rustup"; then
        install_rust_toolchain --with-rustup || return 1
        has_command "rustup" || return 1
    fi
    logc "    - updating stable Rust and Cargo"
    _bootstrap_exec rustup update stable --no-self-update < /dev/null || return 1
    logc "    - installing {{BOLD}}{{BLUE}}cargo-binstall{{RESET}} with stable Cargo"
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
        logc "    - could not find an extractor for the Neovim archive"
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
            *) logc "    - no upstream Neovim archive for $(uname -m)"; return 1 ;;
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
        logc "    - trying the Neovim build for older Linux libraries"
        _install_neovim_distribution neovim/neovim-releases || return 1
    else
        return 1
    fi

    _bootstrap_refresh_path
    local version
    version="$(neovim_version nvim)" && _neovim_version_is_modern "${version}" || return 1
    logc "    - Neovim {{BOLD}}${version}{{RESET}} is on PATH"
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

    logc "    - installing {{BOLD}}{{BLUE}}Tree-sitter CLI{{RESET}} {{DIM}}(upstream binary){{RESET}}"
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
    logc "    - Tree-sitter CLI {{BOLD}}${version}{{RESET}} is on PATH"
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
        logc "    - installing tree-hugger requires {{BOLD}}cargo{{RESET}} from the Rust step"
        return 1
    fi
    logc "    - installing {{BOLD}}{{BLUE}}tree-hugger{{RESET}}"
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

    logc "    - installing {{BOLD}}{{BLUE}}$(ai_agent_label "${agent}"){{RESET}}"

    if is_nixos; then
        local nix_pkg
        if nix_pkg="$(ai_agent_nix_package "${agent}")" && nix_install "${nix_pkg}"; then
            _bootstrap_refresh_path
            has_command "${agent}" && return 0
        fi
        # The official installers download generic glibc binaries, which
        # NixOS can only run through nix-ld's loader.
        if ! _nixos_runs_generic_binaries; then
            logc "  {{YELLOW}}$(ai_agent_label "${agent}"){{RESET}} is not in nixpkgs, and its installer ships a generic Linux binary"
            logc "      that NixOS cannot run without nix-ld. Add {{BOLD}}programs.nix-ld.enable = true;{{RESET}} to"
            logc "      configuration.nix, run {{BOLD}}nixos-rebuild switch{{RESET}}, then {{BOLD}}{{BLUE}}adaptive_bootstrap{{RESET}}."
            return 1
        fi
        logc "      {{DIM}}not available from nixpkgs; using the official installer (nix-ld is enabled){{RESET}}"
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
                logc "      Pi needs {{BOLD}}Node.js 24{{RESET}} or newer and {{BOLD}}npm{{RESET}}. Run {{BOLD}}{{BLUE}}adaptive_bootstrap{{RESET}} again after installing them"
                return 1
            fi
            npm_install_global --ignore-scripts @earendil-works/pi-coding-agent || rc=$?
            ;;
        *)
            logc "    - {{RED}}ERROR:{{RESET}} unknown AI agent {{BOLD}}${agent}{{RESET}}"
            return 1
            ;;
    esac

    [ "${rc}" -eq 0 ] || return "${rc}"
    _bootstrap_refresh_path
    if ! has_command "${agent}"; then
        logc "      {{DIM}}installer finished; {{BOLD}}${agent}{{RESET}}{{DIM}} will be on PATH in a new shell{{RESET}}"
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
            logc "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}$(ai_agent_label "${agent}"){{RESET}}"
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
        logc "    - the Starship config changed during setup"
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
            logc "    - {{RED}}could not read the Starship prompt format{{RESET}}"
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
                logc "    - the Starship prompt already shows a bold username and dimmed @hostname in two colors"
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
        logc "    - kept the current Starship prompt"
        return 0
    fi
    if _write_starship_identity "${config}" "${updated_layout}" "${updated_right}" <<EOF
${identity_updates}
hostname.style|${hostname_style}
hostname.format|${hostname_format}${hostname_suffix}
EOF
    then
        logc "    - configured the Starship prompt with a bold username and dimmed @hostname in two colors"
    else
        logc "    - {{RED}}could not configure the Starship prompt{{RESET}}"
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
        logc "    - installing {{BOLD}}{{BLUE}}Starship{{RESET}} {{DIM}}(nixpkgs){{RESET}}"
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
    logc "    - adding {{BLUE}}${shell_path}{{RESET}} to ${shells_file}"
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
        logc "    - {{RED}}ERROR:{{RESET}} neither {{BOLD}}chsh{{RESET}} nor {{BOLD}}usermod{{RESET}} is available to change the login shell"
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
        logc "    - {{DIM}}${zshrc} already sources adaptive.sh; left unchanged{{RESET}}"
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

    logc "    - configured {{BLUE}}${zshrc}{{RESET}} to load adaptive-shell"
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
    logc "    - added history settings to {{BLUE}}${zshrc}{{RESET}} for new shells"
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
        logc "    - zsh already has your Bash history"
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
    logc "    - copied {{BOLD}}${count}{{RESET}} commands from your Bash history to {{BLUE}}${target}{{RESET}}"
)

# switch_to_zsh
#
# Installs zsh, configures it for the user, copies their Bash history and
# makes it their login shell. On NixOS the login shell is declared in configuration.nix, so
# that last part becomes a printed follow-up.
function switch_to_zsh() {
    if ! has_command "zsh"; then
        logc "    - installing {{BOLD}}{{BLUE}}zsh{{RESET}}"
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
        logc "    - on NixOS the login shell is declared in {{BOLD}}configuration.nix{{RESET}}; add:"
        logc "      {{BOLD}}programs.zsh.enable = true;{{RESET}}"
        logc "      {{BOLD}}users.users.${USER:-<you>}.shell = pkgs.zsh;{{RESET}}"
        logc "      then run {{BOLD}}sudo nixos-rebuild switch{{RESET}}"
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
        logc "    - login shell is now {{BOLD}}${shell_path}{{RESET}} {{DIM}}(from your next login; {{BOLD}}exec zsh{{RESET}}{{DIM}} starts it now){{RESET}}"
    else
        logc "    - {{YELLOW}}WARN:{{RESET}} could not change the login shell; run {{BOLD}}chsh -s ${shell_path}{{RESET}} yourself"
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
        logc "    - running Bash ${running_version%%(*}"
    else
        logc "    - bootstrap is using Bash ${BASH_VERSION%%(*}"
    fi
    if [ -n "${login_major}" ]; then
        logc "    - login shell uses Bash major version ${login_major}"
    fi
    if is_windows; then
        logc "    - Bash upgrades are managed by Git for Windows"
        return 0
    fi
    if [[ "${running_version}" != 3.* && "${login_major}" != 3 ]]; then
        if [ "${detected_version%%.*}" -ge 4 ]; then
            logc "    - bash upgrade skipped; bash ${detected_version%%(*} is modern"
        else
            logc "    - Bash upgrade skipped (requires Bash 3 as the running or login shell)"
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
            logc "    - Bash upgrade declined"
            return 0
        fi

        if is_mac && ! has_command brew && ! has_command port; then
            if ! confirm "Install Homebrew to install Bash?"; then
                logc "    - Bash installation skipped because Homebrew setup was declined"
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
            logc "    - {{YELLOW}}WARN:{{RESET}} could not find Bash 4 or newer after installation"
            BOOTSTRAP_FAILED+=("Bash")
            return 1
        fi
        BOOTSTRAP_INSTALLED+=("Bash")
    else
        logc "    - modern Bash is already installed at ${shell_path}"
        if [ "${login_major}" = 3 ] && ! confirm "Bash 3 detected. Use ${shell_path} as your login shell?"; then
            logc "    - Bash login shell upgrade declined"
            return 0
        fi
    fi

    printf -v start_command 'exec %q -l' "${shell_path}"
    logc "    - start modern Bash in this terminal with {{BOLD}}${start_command}{{RESET}}"

    if [ "${login_major}" = 3 ] && [ "${shell_path}" != "${current}" ]; then
        if is_nixos; then
            logc "    - set {{BOLD}}users.users.${USER:-<you>}.shell = pkgs.bashInteractive;{{RESET}} in configuration.nix, then run {{BOLD}}sudo nixos-rebuild switch{{RESET}}"
            BOOTSTRAP_TODO+=("set Bash as the login shell in configuration.nix")
        elif _ensure_in_etc_shells "${shell_path}" && set_login_shell "${shell_path}"; then
            logc "    - your next login will use {{BOLD}}${shell_path}{{RESET}}"
            BOOTSTRAP_INSTALLED+=("login shell -> Bash")
        else
            logc "    - {{YELLOW}}WARN:{{RESET}} could not set ${shell_path} as the login shell"
            BOOTSTRAP_FAILED+=("login shell -> Bash")
            return 1
        fi
    fi
}

# ---------------------------------------------------------------------------
# Post-quantum SSH
# ---------------------------------------------------------------------------

# pq_ssh_supported
#
# Returns true when the active OpenSSH supports the final hybrid ML-DSA-44 +
# Ed25519 key type, which arrived in OpenSSH 10.6. The experimental
# `@openssh.com` type of 10.4 and 10.5 is not compatible with it.
function pq_ssh_supported() {
    has_command "ssh" || return 1
    ssh -Q key 2> /dev/null | grep -Eq $'^ssh-mldsa44-ed25519\r?$'
}

# _pq_ssh_experimental_key <private key>
#
# Returns true when a key has the experimental type of OpenSSH 10.4 and 10.5,
# which OpenSSH 10.6 cannot use.
function _pq_ssh_experimental_key() {
    local key_type
    [ -r "${1}.pub" ] || return 1
    read -r key_type _ < "${1}.pub" || return 1
    [ "${key_type}" = 'ssh-mldsa44-ed25519@openssh.com' ]
}

# _pq_ssh_sshd_names_experimental
#
# Returns true when the SSH server's settings name the experimental key type.
# OpenSSH 10.6 does not know that name, and sshd refuses to start on a name it
# does not know, so upgrading would lock out a remote host.
function _pq_ssh_sshd_names_experimental() {
    local -r dir="${ADAPTIVE_SSH_DIR:-/etc/ssh}"
    local file
    local -a search=(sh -c 'grep -qsE "^[^#]*ssh-mldsa44-ed25519@openssh[.]com" "$1/sshd_config" "$1"/sshd_config.d/*.conf' sh "${dir}")
    for file in "${dir}/sshd_config" "${dir}/sshd_config.d" "${dir}"/sshd_config.d/*.conf; do
        # Fedora only lets root read these
        if [ -e "${file}" ] && [ ! -r "${file}" ]; then
            _bootstrap_privileged "${search[@]}"
            return
        fi
    done
    "${search[@]}"
}

# _PQ_SSH_TOOLS
#
# The OpenSSH client tools that must all come from the same post-quantum build.
_PQ_SSH_TOOLS=(ssh ssh-keygen ssh-add ssh-agent scp sftp ssh-keyscan)

# _pq_ssh_dir_supported <dir>
#
# Returns true when the `ssh` in a directory supports post-quantum keys.
function _pq_ssh_dir_supported() {
    local -r dir="${1:?directory missing in call to _pq_ssh_dir_supported}"
    [ -x "${dir}/ssh" ] || return 1
    "${dir}/ssh" -Q key 2> /dev/null < /dev/null | grep -Eq $'^ssh-mldsa44-ed25519\r?$'
}

# _pq_ssh_version <dir>
#
# Prints the OpenSSH version of the `ssh` in a directory, or nothing.
function _pq_ssh_version() {
    local version
    [ -x "${1}/ssh" ] || return 0
    version="$("${1}/ssh" -V 2>&1 < /dev/null)" || return 0
    version="${version%%,*}"
    printf '%s\n' "${version%% *}"
}

# _pq_ssh_extra_dirs
#
# Prints the places an OpenSSH upgrade usually lands, which may be missing from
# PATH or listed after the system's own copy.
function _pq_ssh_extra_dirs() {
    if is_mac; then
        # Homebrew's opt link survives upgrades even when the formula is unlinked
        printf '%s\n' /opt/homebrew/bin /opt/homebrew/opt/openssh/bin /usr/local/bin /usr/local/opt/openssh/bin /opt/local/bin
    elif is_windows; then
        local -r program_files="${ProgramW6432:-${PROGRAMW6432:-${ProgramFiles:-${PROGRAMFILES:-}}}}"
        if [ -n "${program_files}" ] && has_command "cygpath"; then
            cygpath -u "${program_files}/OpenSSH"
            cygpath -u "${program_files}/Git/usr/bin"
        fi
        printf '%s\n' "$(adaptive_editor_install_dir)/ssh/portable-git/usr/bin" "${HOME}/scoop/apps/openssh/current" /usr/bin
    else
        printf '%s\n' /home/linuxbrew/.linuxbrew/bin /home/linuxbrew/.linuxbrew/opt/openssh/bin \
            "${HOME}/.linuxbrew/bin" /usr/local/bin /usr/bin
    fi
}

# _pq_ssh_tool_count <dir>
#
# Prints how many of the OpenSSH client tools a directory holds.
function _pq_ssh_tool_count() {
    local tool count=0
    for tool in "${_PQ_SSH_TOOLS[@]}"; do
        [ -x "${1}/${tool}" ] && count=$((count + 1))
    done
    echo "${count}"
}

# _pq_ssh_install_dir <dir>
#
# Prints the directory holding the full OpenSSH install that `dir/ssh` belongs
# to. A hand-made link such as ~/.local/bin/ssh often covers only some tools,
# so the symlink chain is followed to the first directory with the most of
# them. Directory links like Homebrew's `opt` are kept, as they survive upgrades.
function _pq_ssh_install_dir() {
    local -r dir="${1:?directory missing in call to _pq_ssh_install_dir}"
    local item="${dir}/ssh" target best="${dir}" best_count count hops=0
    best_count="$(_pq_ssh_tool_count "${dir}")"
    while [ -L "${item}" ] && [ "${hops}" -lt 16 ]; do
        target="$(readlink "${item}" 2> /dev/null)" || break
        case "${target}" in
            /*) ;;
            *) target="${item%/*}/${target}" ;;
        esac
        item="$(cd "${target%/*}" 2> /dev/null && pwd)/${target##*/}" || break
        hops=$((hops + 1))
        count="$(_pq_ssh_tool_count "${item%/*}")"
        if [ "${count}" -gt "${best_count}" ]; then
            best="${item%/*}"
            best_count="${count}"
        fi
    done
    # /usr/bin belongs to whichever Git Bash installation is running. Store
    # the physical Windows path so wrappers also work from another Git Bash.
    if is_windows && has_command "cygpath"; then
        best="$(cygpath -am "${best}")" || return 1
    fi
    printf '%s\n' "${best}"
}

# _pq_ssh_capable_dir
#
# Prints the first directory, in PATH order and then the usual install
# locations, whose OpenSSH supports post-quantum keys. Adaptive's own links are
# skipped so they are always rebuilt from a real install.
function _pq_ssh_capable_dir() {
    local -r shim_dir="$(adaptive_ssh_shim_dir)"
    local dir
    local -a dirs=()
    local IFS=':'
    for dir in ${PATH}; do
        dirs+=("${dir}")
    done
    IFS=$'\n'
    for dir in $(_pq_ssh_extra_dirs); do
        dirs+=("${dir}")
    done
    unset IFS

    for dir in "${dirs[@]}"; do
        if [ -z "${dir}" ] || [ "${dir}" = "${shim_dir}" ]; then
            continue
        fi
        if _pq_ssh_dir_supported "${dir}"; then
            _pq_ssh_install_dir "${dir}"
            return 0
        fi
    done
    return 1
}

# _pq_ssh_shadowed <dir>
#
# Prints `tool<TAB>path` for every OpenSSH tool in `dir` that is not the copy
# found first on PATH. The path is empty when the tool is not on PATH at all.
# Adaptive's links to `dir` count as `dir`'s own tools.
function _pq_ssh_shadowed() {
    local -r dir="${1:?directory missing in call to _pq_ssh_shadowed}"
    local -r shim_dir="$(adaptive_ssh_shim_dir)"
    local tool active linked=""
    if [ -r "${shim_dir}/../source" ]; then
        IFS= read -r linked < "${shim_dir}/../source" || linked=""
    fi
    hash -r
    for tool in "${_PQ_SSH_TOOLS[@]}"; do
        [ -x "${dir}/${tool}" ] || continue
        active="$(type -P "${tool}")" || active=""
        if [ -n "${active}" ]; then
            [ "${active}" -ef "${dir}/${tool}" ] && continue
            [ "${active%/*}" = "${shim_dir}" ] && [ "${linked}" = "${dir}" ] && continue
        fi
        printf '%s\t%s\n' "${tool}" "${active}"
    done
}

# _pq_ssh_link_tools <dir>
#
# Links Adaptive's SSH directory to the OpenSSH tools in `dir` and puts it first
# on PATH. Windows gets wrapper scripts, because Git Bash copies a symlinked
# program instead of linking it.
function _pq_ssh_link_tools() {
    local -r dir="${1:?directory missing in call to _pq_ssh_link_tools}"
    local -r shim_dir="$(adaptive_ssh_shim_dir)"
    local tool
    mkdir -p "${shim_dir}" || return 1
    for tool in "${_PQ_SSH_TOOLS[@]}"; do
        rm -f "${shim_dir}/${tool}"
        [ -x "${dir}/${tool}" ] || continue
        if is_windows; then
            printf '#!/usr/bin/env bash\nexec %q "$@"\n' "${dir}/${tool}" > "${shim_dir}/${tool}" \
                && chmod 755 "${shim_dir}/${tool}" || return 1
        else
            ln -s "${dir}/${tool}" "${shim_dir}/${tool}" || return 1
        fi
    done
    printf '%s\n' "${dir}" > "${shim_dir}/../source" || return 1
    use_adaptive_editor_paths
}

# _pq_ssh_describe <path>
#
# Prints a path with the OpenSSH version found beside it.
function _pq_ssh_describe() {
    local -r active="${1}"
    local version
    if [ -z "${active}" ]; then
        printf '%s\n' "not on PATH"
        return 0
    fi
    version="$(_pq_ssh_version "${active%/*}")"
    if [ -n "${version}" ]; then
        printf '%s\n' "${active} {{DIM}}(${version}){{RESET}}"
    else
        printf '%s\n' "${active}"
    fi
}

# _pq_ssh_check_config <ssh executable>
#
# Checks the effective client config without opening an SSH connection.
function _pq_ssh_check_config() {
    local diagnostic
    if diagnostic="$("$1" -G -T -- git@github.com 2>&1 > /dev/null < /dev/null)"; then
        return 0
    fi
    logc "    - {{YELLOW}}WARN:{{RESET}} $1 could not resolve the SSH client configuration"
    printf '%s\n' "${diagnostic}" >&2
    BOOTSTRAP_FAILED+=("SSH client configuration")
    BOOTSTRAP_SSH_DIAGNOSTICS+=("${diagnostic}")
    BOOTSTRAP_TODO+=("fix the SSH configuration reported by $1 -G -T git@github.com, then rerun adaptive_bootstrap")
    if is_mac && grep -qi 'bad configuration option: usekeychain' <<< "${diagnostic}"; then
        BOOTSTRAP_TODO+=("add 'IgnoreUnknown UseKeychain' before the first UseKeychain directive")
    fi
    return 1
}

# bootstrap_pq_ssh_precedence [--yes]
#
# Checks that the OpenSSH tools found first on PATH are a build that supports
# post-quantum keys, when one is installed anywhere. Otherwise offers to give
# that build precedence; `--yes` does so without asking. Returns non-zero only
# when the fix was tried and failed.
function bootstrap_pq_ssh_precedence() {
    local -r assume_yes="${1:-}"
    local dir shadowed tool active version
    local -a lines=()
    dir="$(_pq_ssh_capable_dir)" || return 0
    shadowed="$(_pq_ssh_shadowed "${dir}")"
    [ -n "${shadowed}" ] || return 0
    version="$(_pq_ssh_version "${dir}")"
    if [ -n "${version}" ]; then
        version=" {{DIM}}(${version}){{RESET}}"
    fi

    while IFS=$'\t' read -r tool active; do
        lines+=("{{BOLD}}${tool}{{RESET}} → $(_pq_ssh_describe "${active}")")
    done <<< "${shadowed}"
    logc "    - {{YELLOW}}WARN:{{RESET}} post-quantum OpenSSH is installed in {{BOLD}}${dir}{{RESET}}${version}, but these commands run another copy:"
    _bootstrap_list "${lines[@]}"

    if [ "${assume_yes}" != "--yes" ] && ! confirm "Run the SSH tools from ${dir} first?"; then
        BOOTSTRAP_TODO+=("put ${dir} before older OpenSSH copies in PATH")
        return 0
    fi

    _pq_ssh_check_config "${dir}/ssh" || return 1
    if _pq_ssh_link_tools "${dir}" && [ -z "$(_pq_ssh_shadowed "${dir}")" ]; then
        logc "    - linked the post-quantum SSH tools into {{BOLD}}$(adaptive_ssh_shim_dir){{RESET}}, which now comes first on PATH"
        BOOTSTRAP_INSTALLED+=("post-quantum SSH tools on PATH")
        if is_windows; then
            BOOTSTRAP_TODO+=("make Git use it: git config --global core.sshCommand \"$(cygpath -m "${dir}/ssh.exe" 2> /dev/null || echo "${dir}/ssh")\"")
        fi
        return 0
    fi
    logc "    - {{YELLOW}}WARN:{{RESET}} could not put the post-quantum SSH tools first on PATH"
    BOOTSTRAP_FAILED+=("post-quantum SSH tools on PATH")
    return 1
}

# _pq_ssh_command_path <command line>
#
# Prints the program of a command line such as git's `core.sshCommand`,
# allowing for a quoted path with spaces, as a path Bash can test.
function _pq_ssh_command_path() {
    local program="${1}"
    case "${program}" in
        \"*) program="${program#\"}"; program="${program%%\"*}" ;;
        \'*) program="${program#\'}"; program="${program%%\'*}" ;;
        *) program="${program%% *}" ;;
    esac
    if is_windows && has_command "cygpath"; then
        program="$(cygpath -u "${program}")"
    fi
    printf '%s\n' "${program}"
}

# bootstrap_pq_ssh_side_channels
#
# Reports older OpenSSH copies that PATH does not choose: git's configured SSH
# command and, on macOS, the ssh-agent Apple starts for every login session.
function bootstrap_pq_ssh_side_channels() {
    local setting value program
    if has_command "git"; then
        for setting in GIT_SSH_COMMAND GIT_SSH core.sshCommand; do
            case "${setting}" in
                GIT_SSH_COMMAND) value="${GIT_SSH_COMMAND:-}" ;;
                GIT_SSH) value="${GIT_SSH:-}" ;;
                *) value="$(git config --global --get core.sshCommand 2> /dev/null)" || value="" ;;
            esac
            [ -n "${value}" ] || continue
            if [ "${setting}" = GIT_SSH ]; then
                # GIT_SSH names a program, never a command line
                program="$(_pq_ssh_command_path "\"${value}\"")"
            else
                program="$(_pq_ssh_command_path "${value}")"
            fi
            # A bare name follows PATH, which the precedence check already covers
            [[ "${program}" == */* ]] || break
            if [ -x "${program}" ] && ! _pq_ssh_dir_supported "${program%/*}"; then
                logc "    - {{YELLOW}}WARN:{{RESET}} git uses {{BOLD}}${program}{{RESET}} from {{BOLD}}${setting}{{RESET}}, which does not support post-quantum keys"
                BOOTSTRAP_TODO+=("point ${setting} at a post-quantum ssh")
            fi
            # Git only uses the first of these that is set
            break
        done
    fi

    if is_mac && [[ "${SSH_AUTH_SOCK:-}" == */com.apple.launchd.*/Listeners ]] \
        && pq_ssh_supported && ! _pq_ssh_dir_supported /usr/bin; then
        logc "    - {{YELLOW}}WARN:{{RESET}} the ssh-agent macOS starts is Apple's older OpenSSH, so {{BOLD}}ssh-add{{RESET}} cannot load post-quantum keys into it"
        BOOTSTRAP_TODO+=("run the post-quantum ssh-agent instead of Apple's (e.g. eval \"\$(ssh-agent -s)\" at login)")
    fi
}

# _pq_ssh_sshd_command
#
# Prints the command line of the SSH service, starting with the path to sshd.
# An override can run another build than the packaged one, such as one in /opt.
# Fails when systemd does not have such a service.
function _pq_ssh_sshd_command() {
    has_command "systemctl" || return 1
    local unit line
    for unit in ssh sshd; do
        line="$(systemctl show -p ExecStart "${unit}.service" 2> /dev/null)" || continue
        # ExecStart={ path=/usr/sbin/sshd ; argv[]=/usr/sbin/sshd -D ; ignore_errors=no ; ... }
        [[ "${line}" == *"argv[]="* ]] || continue
        line="${line#*"argv[]="}"
        line="${line%%" ;"*}"
        if [[ "${line%% *}" == */sshd ]] && [ -x "${line%% *}" ]; then
            printf '%s\n' "${line}"
            return 0
        fi
    done
    return 1
}

# _pq_ssh_sshd_args
#
# Prints the options of the SSH service that change its settings, one word per
# line: `-h` host keys, `-f` config files and `-o` settings.
function _pq_ssh_sshd_args() {
    local command word option=""
    command="$(_pq_ssh_sshd_command)" || return 0
    while IFS= read -r word; do
        if [ -n "${option}" ]; then
            printf '%s\n%s\n' "${option}" "${word}"
            option=""
            continue
        fi
        case "${word}" in
            -h | -f | -o) option="${word}" ;;
        esac
    done <<< "$(printf '%s' "${command}" | tr -s ' ' '\n')"
}

# _pq_ssh_sshd
#
# Prints the path to an SSH server the bootstrap can manage, preferring the one
# its service runs. Fails on macOS and NixOS, where the OS or its configuration
# owns the server.
function _pq_ssh_sshd() {
    if ! is_linux || is_nixos; then
        return 1
    fi
    local candidate
    if candidate="$(_pq_ssh_sshd_command)"; then
        echo "${candidate%% *}"
        return 0
    fi
    # sshd lives in sbin, which is often missing from a regular user's PATH
    for candidate in /usr/sbin/sshd /usr/local/sbin/sshd /usr/bin/sshd; do
        if [ -x "${candidate}" ]; then
            echo "${candidate}"
            return 0
        fi
    done
    return 1
}

# _pq_ssh_backports_suite
#
# Prints the backports suite to install OpenSSH from on Debian 13, whose own
# release predates the key type. Fails on every other host.
function _pq_ssh_backports_suite() {
    local -r os_release="${ADAPTIVE_OS_RELEASE:-/etc/os-release}"
    grep -qE '^ID="?debian"?$' "${os_release}" 2> /dev/null || return 1
    grep -qE '^VERSION_CODENAME="?trixie"?$' "${os_release}" || return 1
    echo "trixie-backports"
}

# _pq_ssh_apt_upgrade
#
# Upgrades the OpenSSH packages with APT, enabling Debian backports if needed.
function _pq_ssh_apt_upgrade() {
    local -r apt_dir="${ADAPTIVE_APT_DIR:-/etc/apt}"
    local -a packages=(openssh-client) target=()
    local suite
    if _pq_ssh_sshd > /dev/null; then
        packages+=(openssh-server)
    fi

    if suite="$(_pq_ssh_backports_suite)"; then
        if ! grep -rqsE "^[^#]*${suite}" "${apt_dir}/sources.list" "${apt_dir}/sources.list.d"; then
            logc "    - enabling {{BOLD}}${suite}{{RESET}} for a newer OpenSSH"
            printf '%s\n' "Types: deb" "URIs: https://deb.debian.org/debian" "Suites: ${suite}" "Components: main" \
                "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg" \
                | _bootstrap_privileged tee "${apt_dir}/sources.list.d/adaptive-${suite}.sources" > /dev/null || return 1
        fi
        target=(-t "${suite}")
    fi

    # An earlier step may have refreshed the index before backports existed
    _bootstrap_privileged apt-get update || return 1
    # --no-remove and --force-confold keep a remote host reachable: never drop
    # a package to satisfy the upgrade or replace a customized sshd_config.
    _bootstrap_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove \
        -o Dpkg::Options::=--force-confold ${target[@]+"${target[@]}"} "${packages[@]}" < /dev/null
}

# _pq_ssh_upgrade
#
# Upgrades OpenSSH and returns true only when the result supports the key type.
# Returns 2 when the install worked but the package sources are still too old.
function _pq_ssh_upgrade() {
    local mgr
    mgr="$(host_pkg_manager)" || mgr=""
    logc "    - upgrading {{BOLD}}{{BLUE}}OpenSSH{{RESET}} {{DIM}}(${mgr:-no package manager}){{RESET}}"

    case "${mgr}" in
        apt) _pq_ssh_apt_upgrade ;;
        apk)
            local pkg="openssh-client"
            _pq_ssh_sshd > /dev/null && pkg="openssh"
            pm_refresh apk || true
            _bootstrap_privileged apk add --upgrade "${pkg}"
            ;;
        dnf|yum)
            pm_install "${mgr}" openssh-clients && {
                ! _pq_ssh_sshd > /dev/null || pm_install "${mgr}" openssh-server
            }
            ;;
        brew|port|zypper|nix) pm_install "${mgr}" openssh ;;
        *) return 1 ;;
    esac || return 1

    _bootstrap_refresh_path
    hash -r
    # The upgrade often lands behind the system's own copy, as Homebrew's
    # does behind Apple's /usr/bin on macOS
    bootstrap_pq_ssh_precedence --yes || return 1
    pq_ssh_supported || return 2

    _pq_ssh_check_config ssh
}

# _pq_ssh_can_upgrade
#
# Returns true when the bootstrap can safely upgrade OpenSSH by itself. Arch is
# excluded because upgrading one package there can leave sshd unable to start.
function _pq_ssh_can_upgrade() {
    # Git for Windows owns its bundled OpenSSH. Upgrade Git outside its running
    # Bash process, or install a newer client alongside it.
    is_windows && return 1
    case "$(host_pkg_manager)" in
        apt|apk|dnf|yum|brew|port|zypper|nix) return 0 ;;
        *) return 1 ;;
    esac
}

# _pq_ssh_host_key
#
# Prints the path to the SSH server's post-quantum host key. When the service
# names its host keys itself, this is the one among them, if any.
function _pq_ssh_host_key() {
    local -r default="${ADAPTIVE_SSH_DIR:-/etc/ssh}/ssh_host_mldsa44_ed25519_key"
    local word option=""
    while IFS= read -r word; do
        if [ "${option}" = -h ] && _pq_ssh_key_type "${word}" > /dev/null 2>&1; then
            echo "${word}"
            return 0
        fi
        option="${word}"
    done <<< "$(_pq_ssh_sshd_args)"
    echo "${default}"
}

# _pq_ssh_host_key_unlisted
#
# Returns true when the SSH service names its host keys itself and has no
# post-quantum key among them, so creating the default one would not help.
function _pq_ssh_host_key_unlisted() {
    local -r args=$'\n'"$(_pq_ssh_sshd_args)"$'\n'
    [[ "${args}" == *$'\n-h\n'* ]] && [[ "${args}" != *$'\n-h\n'"$(_pq_ssh_host_key)"$'\n'* ]]
}

# _ssh_key_bits <key>
#
# Prints the size of an SSH key in bits, or 0 when it cannot be read.
function _ssh_key_bits() {
    local info
    info="$(ssh-keygen -lf "${1:?key missing in call to _ssh_key_bits}" 2> /dev/null < /dev/null)" || info=""
    info="${info%% *}"
    echo "${info:-0}"
}

# _ssh_rename_key <from> <to>
#
# Renames a private key along with its public key and certificate.
function _ssh_rename_key() {
    local -r from="${1:?source missing in call to _ssh_rename_key}"
    local -r to="${2:?target missing in call to _ssh_rename_key}"
    local suffix
    for suffix in "" .pub -cert.pub; do
        [ -e "${from}${suffix}" ] || continue
        _bootstrap_exec mv "${from}${suffix}" "${to}${suffix}" || return 1
    done
}

# _pq_ssh_archive_name <key>
#
# Prints the first unused archive name for a key: `<key>_old`, then
# `<key>_old2` and so on, so a key archived earlier is never overwritten.
function _pq_ssh_archive_name() {
    local -r key="${1:?key missing in call to _pq_ssh_archive_name}"
    local old="${key}_old" n=1
    while [ -e "${old}" ] || [ -e "${old}.pub" ]; do
        n=$((n + 1))
        old="${key}_old${n}"
    done
    printf '%s\n' "${old}"
}

# _pq_ssh_archived_key <key>
#
# Prints the most recent archive of a key (`<key>_old`, then `<key>_old2` and
# so on), or fails when the key was never archived.
function _pq_ssh_archived_key() {
    local -r base="${1:?key missing in call to _pq_ssh_archived_key}_old"
    local found="" n=2
    [ -f "${base}" ] && found="${base}"
    while [ -f "${base}${n}" ]; do
        found="${base}${n}"
        n=$((n + 1))
    done
    [ -n "${found}" ] || return 1
    printf '%s\n' "${found}"
}

# _pq_ssh_superseded_keys
#
# Prints the default elliptic-curve identities, which the post-quantum key
# replaces. Hardware-backed `_sk` keys and keys under other names are not listed.
function _pq_ssh_superseded_keys() {
    local key
    for key in "${HOME}/.ssh/id_ecdsa" "${HOME}/.ssh/id_ed25519"; do
        if [ -e "${key}" ] || [ -e "${key}.pub" ]; then
            printf '%s\n' "${key}"
        fi
    done
}

# _pq_ssh_archive_key <key>
#
# Archives a key pair under its next free `_old` name and records the outcome.
function _pq_ssh_archive_key() {
    local -r key="${1:?key missing in call to _pq_ssh_archive_key}"
    local old
    old="$(_pq_ssh_archive_name "${key}")"
    logc "    - archiving {{BOLD}}${key##*/}{{RESET}} as {{BOLD}}${old##*/}{{RESET}}"
    if _ssh_rename_key "${key}" "${old}"; then
        BOOTSTRAP_INSTALLED+=("${key##*/} archived as ${old##*/}")
    else
        BOOTSTRAP_FAILED+=("archiving ${key##*/}")
        return 1
    fi
}

# _pq_ssh_staged_rsa_dir
#
# Prints the directory where an earlier bootstrap staged a replacement RSA key
# beside the active one. Nothing stages keys there any more.
function _pq_ssh_staged_rsa_dir() {
    printf '%s\n' "${HOME}/.ssh/adaptive-rsa-4096"
}

# _pq_ssh_remove_staged_rsa
#
# Removes the staged RSA key left by an earlier bootstrap. Only the files that
# bootstrap wrote are deleted, so a directory holding anything else survives.
function _pq_ssh_remove_staged_rsa() {
    local -r dir="$(_pq_ssh_staged_rsa_dir)"
    [ -d "${dir}" ] || return 0
    logc "    - removing the staged RSA key in {{BOLD}}${dir}{{RESET}}"
    if ! _bootstrap_exec rm -f "${dir}/id_rsa" "${dir}/id_rsa.pub" "${dir}/verified" \
        || ! _bootstrap_exec rmdir "${dir}"; then
        BOOTSTRAP_FAILED+=("staged RSA key removal")
        return 1
    fi
}

# _pq_ssh_create_rsa_key
#
# Creates an RSA 4096 key at `id_rsa`. A smaller existing key is archived
# first, and restored if the new key cannot be created.
function _pq_ssh_create_rsa_key() {
    local -r key="${HOME}/.ssh/id_rsa" label="RSA 4096 SSH key"
    local old=""
    if [ -e "${key}" ] || [ -e "${key}.pub" ]; then
        old="$(_pq_ssh_archive_name "${key}")"
        logc "    - archiving the existing {{BOLD}}id_rsa{{RESET}} as {{BOLD}}${old##*/}{{RESET}}"
        if ! _ssh_rename_key "${key}" "${old}"; then
            BOOTSTRAP_FAILED+=("${label}")
            return 1
        fi
    fi

    if ! _pq_ssh_create_key "${label}" "${key}" -t rsa -b 4096; then
        if [ -n "${old}" ] && [ ! -e "${key}" ]; then
            logc "    - restoring the previous {{BOLD}}id_rsa{{RESET}}"
            _ssh_rename_key "${old}" "${key}"
        fi
        return 1
    fi

    if [ -n "${old}" ]; then
        BOOTSTRAP_INSTALLED+=("id_rsa archived as ${old##*/}")
    fi
    BOOTSTRAP_TODO+=("add ${key}.pub to hosts without post-quantum support, like GitHub")
}

# _ssh_is_private_key <file>
#
# Returns true when a file's content is a private key, whatever its name.
function _ssh_is_private_key() {
    head -n 1 "${1}" 2> /dev/null | grep -q -- '^-----BEGIN .*PRIVATE KEY-----'
}

# _ssh_private_files
#
# Prints the files in ~/.ssh, other than keys, that only their owner should
# read or write: the client config with the files it includes from there, and
# the lists of keys and hosts.
function _ssh_private_files() {
    local -r dir="${HOME}/.ssh"
    local file
    for file in authorized_keys authorized_keys2 known_hosts known_hosts2 known_hosts.old environment; do
        printf '%s\n' "${dir}/${file}"
    done
    while IFS= read -r file; do
        case "${file}" in
            *.pub | */../*) ;;
            "${dir}/"*) printf '%s\n' "${file}" ;;
        esac
    done < <(_pq_ssh_config_files)
}

# _ssh_protect_files
#
# Gives the files in ~/.ssh the modes OpenSSH expects: 400 for private keys,
# which are recognized by content, and 600 for the files of
# `_ssh_private_files`, unless they are already 400. Symlinks, public keys,
# other files and files owned by someone else are left alone.
function _ssh_protect_files() {
    # Git Bash cannot store these modes, so every run would try again
    is_windows && return 0

    local file keys=0 files=0 failed=0
    for file in "${HOME}/.ssh/"*; do
        if [ ! -f "${file}" ] || [ -L "${file}" ] || [ ! -O "${file}" ]; then
            continue
        fi
        _ssh_is_private_key "${file}" || continue
        [ -n "$(find "${file}" ! -perm 400)" ] || continue
        if _bootstrap_exec chmod 400 "${file}"; then
            keys=$((keys + 1))
        else
            failed=1
        fi
    done
    while IFS= read -r file; do
        if [ ! -f "${file}" ] || [ -L "${file}" ] || [ ! -O "${file}" ]; then
            continue
        fi
        ! _ssh_is_private_key "${file}" || continue
        [ -n "$(find "${file}" ! -perm 600 ! -perm 400)" ] || continue
        if _bootstrap_exec chmod 600 "${file}"; then
            files=$((files + 1))
        else
            failed=1
        fi
    done <<< "$(_ssh_private_files)"

    if [ "${keys}" -gt 0 ]; then
        logc "    - set {{BOLD}}${keys}{{RESET}} private SSH key(s) to mode 400"
    fi
    if [ "${files}" -gt 0 ]; then
        logc "    - set {{BOLD}}${files}{{RESET}} other private file(s) in ~/.ssh to mode 600"
    fi
    if [ "${failed}" -eq 1 ]; then
        BOOTSTRAP_FAILED+=("SSH file permissions")
    fi
}

# _pq_ssh_create_key <label> <path> <ssh-keygen args...>
#
# Creates a key for this user. ssh-keygen asks for the passphrase itself.
function _pq_ssh_create_key() {
    local -r label="${1:?label missing in call to _pq_ssh_create_key}"
    local -r key="${2:?path missing in call to _pq_ssh_create_key}"
    shift 2
    if [ ! -d "${HOME}/.ssh" ]; then
        mkdir -p "${HOME}/.ssh" && chmod 700 "${HOME}/.ssh"
    fi
    logc "    - creating {{BOLD}}${key##*/}{{RESET}}"
    if _bootstrap_exec ssh-keygen "$@" -f "${key}"; then
        BOOTSTRAP_INSTALLED+=("${label}")
    else
        BOOTSTRAP_FAILED+=("${label}")
        return 1
    fi
}

# _pq_ssh_enable_server <sshd>
#
# Creates the post-quantum host key, checks that the server's own settings
# allow the key type, and reloads it. A rejected configuration is never loaded.
function _pq_ssh_enable_server() {
    local -r sshd="${1:?sshd path missing in call to _pq_ssh_enable_server}"
    local -r host_key="$(_pq_ssh_host_key)"
    local settings old suffix word
    local -a check=("${sshd}" -T)
    while IFS= read -r word; do
        [ -z "${word}" ] || check+=("${word}")
    done <<< "$(_pq_ssh_sshd_args)"

    if _pq_ssh_host_key_unlisted; then
        logc "    - {{YELLOW}}WARN:{{RESET}} the SSH service names its host keys with {{BOLD}}-h{{RESET}}, and none has the final post-quantum type"
        BOOTSTRAP_TODO+=("add an ssh-mldsa44-ed25519 host key to the -h options of the SSH service")
        return 1
    fi

    if _pq_ssh_experimental_key "${host_key}"; then
        # The client can be newer than the server, which then still needs this key
        if ! settings="$(_bootstrap_privileged "${check[@]}")" \
            || ! grep -qiE '^pubkeyacceptedalgorithms .*ssh-mldsa44-ed25519(,|$)' <<< "${settings}"; then
            logc "    - {{YELLOW}}WARN:{{RESET}} {{BOLD}}${sshd}{{RESET}} does not accept the final post-quantum key type, so its host key was kept"
            BOOTSTRAP_TODO+=("upgrade the SSH server to OpenSSH 10.6 and allow ssh-mldsa44-ed25519 in sshd_config")
            return 1
        fi
        old="$(_pq_ssh_archive_name "${host_key}")"
        logc "    - archiving the experimental {{BOLD}}${host_key##*/}{{RESET}} as {{BOLD}}${old##*/}{{RESET}}"
        for suffix in "" .pub -cert.pub; do
            [ -e "${host_key}${suffix}" ] || continue
            _bootstrap_privileged mv "${host_key}${suffix}" "${old}${suffix}" || return 1
        done
    fi

    if [ ! -e "${host_key}" ]; then
        logc "    - creating a post-quantum {{BOLD}}host key{{RESET}}"
        # -A only adds the host keys that do not exist yet
        _bootstrap_privileged ssh-keygen -A || return 1
    fi

    if ! settings="$(_bootstrap_privileged "${check[@]}")"; then
        logc "    - {{YELLOW}}WARN:{{RESET}} sshd rejected its configuration, so it was not reloaded"
        return 1
    fi
    if ! grep -qi '^hostkey .*mldsa44' <<< "${settings}" \
        || ! grep -qiE '^pubkeyacceptedalgorithms .*ssh-mldsa44-ed25519(,|$)' <<< "${settings}"; then
        logc "    - {{YELLOW}}WARN:{{RESET}} the settings in {{BOLD}}sshd_config{{RESET}} exclude post-quantum keys"
        BOOTSTRAP_TODO+=("allow ssh-mldsa44-ed25519 in sshd_config")
        return 1
    fi

    local unit
    if has_command "systemctl"; then
        # Debian names the unit ssh and most others name it sshd
        for unit in ssh sshd; do
            if systemctl is-active --quiet "${unit}.service"; then
                _bootstrap_privileged systemctl reload-or-restart "${unit}.service"
                return
            fi
        done
    elif has_command "rc-service"; then
        _bootstrap_privileged rc-service --ifstarted sshd reload
    else
        BOOTSTRAP_TODO+=("restart sshd to load its post-quantum host key")
    fi
}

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
    logc "    - installing {{BOLD}}{{BLUE}}Rex{{RESET}} {{DIM}}(apt, ${channel} channel){{RESET}}"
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
    if ! _rex_systemd_running; then
        logc "    - {{DIM}}skipped the Rex service: systemd is not running on this host{{RESET}}"
        return 0
    fi
    if _rex_service_enabled; then
        logc "    - {{BOLD}}Rex{{RESET}} is already set up to start with this host"
        return 0
    fi

    confirm "Set up Rex as a service that starts with this host?" || return 0
    # The socket alone would wait for a first connection before starting Rex
    if ! _bootstrap_exec "${rex}" server install < /dev/null \
        || ! _bootstrap_exec systemctl --user enable rex.service; then
        logc "    - {{YELLOW}}WARN:{{RESET}} could not set up the {{BOLD}}Rex{{RESET}} service"
        BOOTSTRAP_FAILED+=("Rex service")
        return 0
    fi
    BOOTSTRAP_INSTALLED+=("Rex service")

    # Without the socket, another server is in use and this one has to wait
    if ! systemctl --user is-active --quiet rex.socket 2> /dev/null; then
        BOOTSTRAP_TODO+=("the Rex service takes over at the next boot, because a Rex server is already in use")
    elif ! _bootstrap_exec systemctl --user start rex.service; then
        logc "    - {{YELLOW}}WARN:{{RESET}} the {{BOLD}}Rex{{RESET}} service did not start"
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
            logc "    - pointing {{BOLD}}${file}{{RESET}} at {{BOLD}}${new}{{RESET}}"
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
    logc "    - the {{BOLD}}Rex{{RESET}} service is in use, so it keeps running the old binary until it restarts"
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
        logc "    - removing {{BOLD}}${file}{{RESET}}"
        _rex_remove_copy "${file}" || return 1
    done
    hash -r
    _rex_restart_if_idle
}

# _bootstrap_offer_rex
#
# On Debian and Ubuntu, offers Rex as an APT package so that `apt upgrade`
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
        # Both packages are named rex, so installing one removes the other
        logc "    - {{DIM}}skipped Rex: the unrelated {{BOLD}}rex{{RESET}}{{DIM}} package, a Perl automation tool, is installed{{RESET}}"
        return 0
    fi

    local -a copies=()
    while IFS= read -r file; do
        [ -z "${file}" ] || copies+=("${file}")
    done <<< "$(_rex_unpackaged_copies)"

    if [ "${#copies[@]}" -eq 0 ]; then
        if [ "${package}" = "rex" ]; then
            logc "    - {{BOLD}}Rex{{RESET}} is already installed with {{BOLD}}apt{{RESET}}"
        else
            confirm "Install Rex (terminal multiplexer)?" || return 0
            if ! _rex_apt_install; then
                logc "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}Rex{{RESET}}"
                BOOTSTRAP_FAILED+=("Rex")
                return 0
            fi
            BOOTSTRAP_INSTALLED+=("Rex (apt)")
        fi
        _bootstrap_offer_rex_service "$(_rex_package_bin)"
        return 0
    fi

    if [ "${package}" = "rex" ]; then
        logc "    - {{BOLD}}rex{{RESET}} is installed with {{BOLD}}apt{{RESET}}, but there is another copy outside it {{DIM}}($(_bootstrap_join "${copies[@]}")){{RESET}}"
    else
        logc "    - {{BOLD}}rex{{RESET}} is installed on the system but not using the {{REVERSE}}apt{{NO_REVERSE}} package manager {{DIM}}($(_bootstrap_join "${copies[@]}")){{RESET}}"
    fi
    for file in "${copies[@]}"; do
        case "${file}" in
            "${HOME}/.local/bin/rex" | /usr/local/bin/rex) ;;
            *)
                # Nix, Homebrew or a custom build: deleting its file would break it
                logc "    - {{DIM}}not moved: ${file} was not put there by Rex's install script{{RESET}}"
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
        logc "    - {{YELLOW}}WARN:{{RESET}} could not finish moving {{BOLD}}Rex{{RESET}} to apt"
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

# _bootstrap_list <item> [<item> ...]
#
# Logs each item as an indented bullet.
function _bootstrap_list() {
    local item
    for item in "$@"; do
        logc "        {{DIM}}•{{RESET}} ${item}"
    done
}

# bootstrap_step_starship
#
# Step 1: offers to install Starship, then checks its prompt.
function bootstrap_step_starship() {
    logc "\n{{BOLD}}1. Prompt{{RESET}}"
    if has_command "starship"; then
        logc "    - {{BOLD}}starship{{RESET}} is already installed"
    else
        logc "    - {{BOLD}}{{GREEN}}starship{{RESET}} -- the prompt this config expects -- is not installed"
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
    logc "\n{{BOLD}}2. Shell{{RESET}}"

    local current
    if ! current="$(login_shell)"; then
        logc "    - {{DIM}}skipped: no login shell to change on this host{{RESET}}"
    else
        logc "    - login shell is {{BOLD}}${current##*/}{{RESET}} {{DIM}}(${current}){{RESET}}"
        if [[ "${current##*/}" == bash ]] && confirm "Do you want to switch to zsh?"; then
            logc "    - Bash upgrade skipped because you chose zsh"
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
    logc "\n{{BOLD}}3. Build tools{{RESET}}"
    if build_tools_present; then
        logc "    - the build tools are already installed"
        return 0
    fi

    logc "    - the build tools are missing"
    confirm "Install build tools?" || return 0
    if install_build_tools_for_host; then
        _bootstrap_refresh_path
        if build_tools_present; then
            BOOTSTRAP_INSTALLED+=("Build tools")
        elif is_mac; then
            BOOTSTRAP_TODO+=("finish installing Xcode Command Line Tools")
        else
            logc "    - could not find the build tools after installation"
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
        logc "    - {{BOLD}}Nala{{RESET}} is already installed"
        return 0
    fi

    confirm "Install Nala (APT frontend)?" || return 0
    # shellcheck source="./install.sh"
    if source "${UTILS}/install.sh" && install_nala pm_install apt; then
        BOOTSTRAP_INSTALLED+=("Nala")
    else
        logc "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}Nala{{RESET}} from the configured APT sources"
        BOOTSTRAP_FAILED+=("Nala")
    fi
}

# bootstrap_step_core_utils
#
# Step 4: offers to install the missing core utilities.
function bootstrap_step_core_utils() {
    logc "\n{{BOLD}}4. Core utilities{{RESET}}"
    _bootstrap_offer_nala

    local -a missing=()
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] && missing+=("$(core_util_label "${line}")")
    done <<< "$(missing_core_utils)"

    if [ "${#missing[@]}" -eq 0 ]; then
        logc "    - all core utilities are already installed"
        return 0
    fi

    logc "    - not yet installed:"
    _bootstrap_list "${missing[@]}"
    if confirm "Install them?"; then
        install_core_utils
    fi
}

# bootstrap_step_uv
#
# Step 5: offers to install uv when it is missing.
function bootstrap_step_uv() {
    logc "\n{{BOLD}}5. Python package manager{{RESET}}"

    if has_command "uv"; then
        logc "    - {{BOLD}}uv{{RESET}} is already installed"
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
        logc "    - {{BOLD}}Node.js{{RESET}} and {{BOLD}}npm{{RESET}} are already installed"
        _bootstrap_offer_node_24
        return 0
    fi

    local label
    case "${missing[*]}" in
        "node npm") label="Node.js and npm" ;;
        node) label="Node.js" ;;
        npm) label="npm" ;;
    esac
    logc "    - {{BOLD}}${label}{{RESET}} missing"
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
    logc "    - {{YELLOW}}Node.js $(node --version 2> /dev/null) is older than v24{{RESET}}"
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
    logc "\n{{BOLD}}6. JavaScript{{RESET}}"
    bootstrap_offer_node_and_npm

    if has_command "bun"; then
        logc "    - {{BOLD}}Bun{{RESET}} is already installed"
        return 0
    fi

    logc "    - {{BOLD}}Bun{{RESET}} is missing"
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
    logc "\n{{BOLD}}7. Rust and just{{RESET}}"

    if has_command "cargo" && has_command "cargo-binstall"; then
        logc "    - {{BOLD}}Rust{{RESET}} and {{BOLD}}cargo-binstall{{RESET}} are already installed"
        retry_core_utils_with_cargo
        return 0
    fi

    local question="Install Rust (rustup) and cargo-binstall?"
    if has_command "cargo"; then
        logc "    - {{BOLD}}Rust{{RESET}} is installed but {{BOLD}}cargo-binstall{{RESET}} is not"
        logc "    - installing cargo-binstall also updates stable Rust and Cargo"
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
        logc "    - installing {{BOLD}}{{BLUE}}just{{RESET}} {{DIM}}(cargo-binstall){{RESET}}"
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

    logc "    - installing {{BOLD}}{{BLUE}}just{{RESET}} {{DIM}}(official installer){{RESET}}"
    _run_remote_script "https://just.systems/install.sh" bash --to "${HOME}/.local/bin" < /dev/null || return 1
    _bootstrap_refresh_path
    has_command "just"
}

# _bootstrap_offer_just
#
# Offers just once Rust setup has finished and records the outcome.
function _bootstrap_offer_just() {
    if has_command "just"; then
        logc "    - {{BOLD}}just{{RESET}} is already installed"
        return 0
    fi

    confirm "Install just (command runner)?" || return 0
    if install_just_for_host; then
        BOOTSTRAP_INSTALLED+=("just")
    else
        logc "    - {{YELLOW}}WARN:{{RESET}} could not install {{BOLD}}just{{RESET}}"
        BOOTSTRAP_FAILED+=("just")
    fi
}

# bootstrap_step_neovim
#
# Step 8: offers a current Neovim and Tree-sitter CLI.
function bootstrap_step_neovim() {
    logc "\n{{BOLD}}8. Neovim{{RESET}}"
    local version="" question needs_nvim=0 needs_tree_sitter=0
    if ! has_command "nvim"; then
        logc "    - {{BOLD}}Neovim{{RESET}} is missing"
        needs_nvim=1
    elif ! version="$(neovim_version nvim)"; then
        logc "    - {{YELLOW}}could not determine the current Neovim version{{RESET}}"
        needs_nvim=1
    elif _neovim_version_is_modern "${version}"; then
        logc "    - Neovim {{BOLD}}${version}{{RESET}} is already installed"
    else
        logc "    - {{YELLOW}}Neovim ${version} is older than v0.12.0{{RESET}}"
        needs_nvim=1
    fi

    if ! has_command "tree-sitter"; then
        logc "    - {{BOLD}}Tree-sitter CLI{{RESET}} is missing"
        needs_tree_sitter=1
    elif ! version="$(tree_sitter_version tree-sitter)"; then
        logc "    - {{YELLOW}}could not determine the current Tree-sitter CLI version{{RESET}}"
        needs_tree_sitter=1
    elif _tree_sitter_version_is_supported "${version}"; then
        logc "    - Tree-sitter CLI {{BOLD}}${version}{{RESET}} is already installed"
    else
        logc "    - {{YELLOW}}Tree-sitter CLI ${version} is older than 0.26.1{{RESET}}"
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
            logc "    - could not activate Neovim v0.12.0 or later"
            BOOTSTRAP_FAILED+=("Neovim")
        fi
    fi
    if [ "${needs_tree_sitter}" -eq 1 ]; then
        if install_tree_sitter_for_host; then
            BOOTSTRAP_INSTALLED+=("Tree-sitter CLI")
        else
            logc "    - could not activate Tree-sitter CLI 0.26.1 or later"
            BOOTSTRAP_FAILED+=("Tree-sitter CLI")
        fi
    fi
}

# bootstrap_step_ai_agents
#
# Step 9: offers to install the missing AI agent CLIs. Skipped when
# `curl` is not installed.
function bootstrap_step_ai_agents() {
    logc "\n{{BOLD}}9. AI agents{{RESET}}"

    if ! has_command "curl"; then
        logc "    - {{DIM}}skipped: the agent installers need {{BOLD}}curl{{RESET}}{{DIM}}, which is not installed{{RESET}}"
        return 0
    fi

    local -a missing=()
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] && missing+=("$(ai_agent_label "${line}") {{DIM}}(${line}){{RESET}}")
    done <<< "$(missing_ai_agents)"

    if [ "${#missing[@]}" -eq 0 ]; then
        logc "    - all AI agent CLIs are already installed"
        return 0
    fi

    logc "    - not yet installed:"
    _bootstrap_list "${missing[@]}"
    if confirm "Install the AI agent CLIs?"; then
        install_ai_agents
    fi
}

# ---------------------------------------------------------------------------
# SSH config, hosts and authorized keys after a key change
# ---------------------------------------------------------------------------

# _pq_ssh_config_files [config]
#
# Prints the SSH config and each file it includes, once.
function _pq_ssh_config_files() {
    local -r config="${1:-${HOME}/.ssh/config}"
    local -a files=("${config}")
    local seen=$'\n' file line keyword rest include item i=0
    # Keeps a quoted path with spaces whole while its glob is expanded
    local IFS=''
    while [ "${i}" -lt "${#files[@]}" ]; do
        file="${files[${i}]}"
        i=$((i + 1))
        [ -f "${file}" ] && [ -r "${file}" ] || continue
        case "${seen}" in
            *$'\n'"${file}"$'\n'*) continue ;;
        esac
        seen="${seen}${file}"$'\n'
        printf '%s\n' "${file}"
        while IFS= read -r line || [ -n "${line}" ]; do
            line="${line%$'\r'}"
            line="${line#"${line%%[![:space:]]*}"}"
            keyword="${line%%[[:space:]=]*}"
            case "${keyword}" in
                [Ii][Nn][Cc][Ll][Uu][Dd][Ee]) ;;
                *) continue ;;
            esac
            rest="${line#"${keyword}"}"
            rest="${rest#"${rest%%[![:space:]=]*}"}"
            while true; do
                rest="${rest#"${rest%%[![:space:]]*}"}"
                case "${rest}" in
                    "") break ;;
                    \"*\"*)
                        include="${rest#\"}"
                        include="${include%%\"*}"
                        rest="${rest#\"*\"}"
                        ;;
                    *)
                        include="${rest%%[[:space:]]*}"
                        rest="${rest#"${include}"}"
                        ;;
                esac
                include="${include/#\~/${HOME}}"
                case "${include}" in
                    /*) ;;
                    *) include="${HOME}/.ssh/${include}" ;;
                esac
                # Unquoted on purpose: Include accepts glob patterns
                for item in ${include}; do
                    files+=("${item}")
                done
            done
        done < "${file}"
    done
}

# _pq_ssh_config_hosts [config]
#
# Prints each concrete host alias named by a `Host` line in the SSH config and
# the files it includes, once. Patterns with wildcards or negation are skipped,
# because they do not name a host to log in to.
function _pq_ssh_config_hosts() {
    local seen=" " file line keyword rest item
    while IFS= read -r file; do
        while IFS= read -r line || [ -n "${line}" ]; do
            line="${line%$'\r'}"
            line="${line#"${line%%[![:space:]]*}"}"
            keyword="${line%%[[:space:]=]*}"
            case "${keyword}" in
                [Hh][Oo][Ss][Tt]) ;;
                *) continue ;;
            esac
            rest="${line#"${keyword}"}"
            rest="${rest#"${rest%%[![:space:]=]*}"}"
            set -f
            for item in ${rest}; do
                item="${item//\"/}"
                case "${item}" in
                    '' | *'*'* | *'?'* | '!'*) continue ;;
                esac
                case "${seen}" in
                    *" ${item} "*) ;;
                    *)
                        seen="${seen}${item} "
                        printf '%s\n' "${item}"
                        ;;
                esac
            done
            set +f
        done < "${file}"
    done < <(_pq_ssh_config_files "$@")
}

# _pq_ssh_config_key <IdentityFile value>
#
# Prints the path an `IdentityFile` value names, with quotes removed and a
# leading `~` or `%d` expanded to the home directory.
function _pq_ssh_config_key() {
    local file="${1}"
    file="${file%"${file##*[![:space:]]}"}"
    file="${file#\"}"
    file="${file%\"}"
    case "${file}" in
        "~/"*) file="${HOME}/${file#"~/"}" ;;
        "%d/"*) file="${HOME}/${file#"%d/"}" ;;
    esac
    if is_windows && has_command "cygpath" && [[ "${file}" == [A-Za-z]:* ]]; then
        file="$(cygpath -u "${file}")" || return 1
    fi
    printf '%s\n' "${file}"
}

# _pq_ssh_config_key_kind <path>
#
# Prints how the SSH config should treat an identity: `pq` and `rsa` for the
# current keys, `gone` for a key that was archived or removed, else `other`.
function _pq_ssh_config_key_kind() {
    case "${1}" in
        "${HOME}/.ssh/id_mldsa44_ed25519") echo "pq" ;;
        "${HOME}/.ssh/id_rsa") echo "rsa" ;;
        "${HOME}/.ssh/id_ecdsa" | "${HOME}/.ssh/id_ed25519")
            if [ ! -e "${1}" ] && _pq_ssh_archived_key "${1}" > /dev/null; then
                echo "gone"
            else
                echo "other"
            fi
            ;;
        "$(_pq_ssh_staged_rsa_dir)/id_rsa")
            if [ -e "${1}" ]; then
                echo "other"
            else
                echo "gone"
            fi
            ;;
        *) echo "other" ;;
    esac
}

# _pq_ssh_rewrite_block <use pq: 1|0> <line>...
#
# Prints one `Host` or `Match` block of an SSH config with its `IdentityFile`
# lines moved to the current keys. The post-quantum key goes above `id_rsa`,
# and a key that was archived or removed gives way to both. Other lines and
# other keys are printed unchanged.
function _pq_ssh_rewrite_block() {
    local -r use_pq="${1}"
    shift
    local -a kinds=()
    local line trimmed keyword rest kind has_pq=0 has_rsa=0 i=0
    for line in "$@"; do
        kind="other"
        trimmed="${line#"${line%%[![:space:]]*}"}"
        keyword="${trimmed%%[[:space:]=]*}"
        case "${keyword}" in
            [Ii][Dd][Ee][Nn][Tt][Ii][Tt][Yy][Ff][Ii][Ll][Ee])
                rest="${trimmed#"${keyword}"}"
                rest="${rest#"${rest%%[![:space:]=]*}"}"
                kind="$(_pq_ssh_config_key_kind "$(_pq_ssh_config_key "${rest}")")"
                ;;
        esac
        case "${kind}" in
            pq) has_pq=1 ;;
            rsa) has_rsa=1 ;;
        esac
        kinds+=("${kind}")
    done
    # An OpenSSH without post-quantum support cannot read that key
    [ "${use_pq}" -eq 1 ] || has_pq=1

    for line in "$@"; do
        kind="${kinds[${i}]}"
        i=$((i + 1))
        if [ "${kind}" = rsa ] || [ "${kind}" = gone ]; then
            if [ "${has_pq}" -eq 0 ]; then
                printf '%sIdentityFile ~/.ssh/id_mldsa44_ed25519\n' "${line%%[![:space:]]*}"
                has_pq=1
            fi
        fi
        if [ "${kind}" = gone ]; then
            if [ "${has_rsa}" -eq 0 ]; then
                printf '%sIdentityFile ~/.ssh/id_rsa\n' "${line%%[![:space:]]*}"
                has_rsa=1
            fi
            continue
        fi
        printf '%s\n' "${line}"
    done
}

# _pq_ssh_rewrite_config <file> <use pq: 1|0>
#
# Prints an SSH config file with the `IdentityFile` lines of every block moved
# to the current keys.
function _pq_ssh_rewrite_config() {
    local -r file="${1:?file missing in call to _pq_ssh_rewrite_config}" use_pq="${2:-0}"
    local -a block=()
    local line trimmed
    while IFS= read -r line || [ -n "${line}" ]; do
        trimmed="${line#"${line%%[![:space:]]*}"}"
        case "${trimmed%%[[:space:]=]*}" in
            [Hh][Oo][Ss][Tt] | [Mm][Aa][Tt][Cc][Hh])
                if [ "${#block[@]}" -gt 0 ]; then
                    _pq_ssh_rewrite_block "${use_pq}" "${block[@]}"
                fi
                block=()
                ;;
        esac
        block+=("${line}")
    done < "${file}"
    if [ "${#block[@]}" -gt 0 ]; then
        _pq_ssh_rewrite_block "${use_pq}" "${block[@]}"
    fi
}

# bootstrap_pq_ssh_config
#
# Offers to point the `IdentityFile` lines in ~/.ssh/config and its includes
# at the current keys, so hosts that named an archived key or only `id_rsa`
# use the post-quantum key with the RSA 4096 fallback. The originals are saved
# outside ~/.ssh, where an `Include` pattern cannot pick them up, and are put
# back if OpenSSH rejects the result.
function bootstrap_pq_ssh_config() {
    local -r rsa="${HOME}/.ssh/id_rsa"
    [ -r "${rsa}.pub" ] && [ "$(_ssh_key_bits "${rsa}")" -ge 4096 ] || return 0

    local use_pq=0 file staged
    if [ -r "${HOME}/.ssh/id_mldsa44_ed25519" ] && pq_ssh_supported \
        && ! _pq_ssh_experimental_key "${HOME}/.ssh/id_mldsa44_ed25519"; then
        use_pq=1
    fi
    local -a files=() rewritten=()
    while IFS= read -r file; do
        [ -n "${file}" ] && [ -w "${file}" ] && [ -O "${file}" ] || continue
        staged="$(mktemp)" || return 1
        _pq_ssh_rewrite_config "${file}" "${use_pq}" > "${staged}"
        if [ "$(cat "${file}")" = "$(cat "${staged}")" ]; then
            rm -f "${staged}"
            continue
        fi
        files+=("${file}")
        rewritten+=("${staged}")
    done < <(_pq_ssh_config_files)
    [ "${#files[@]}" -gt 0 ] || return 0

    logc "    - these SSH config files name a key that was archived, or {{BOLD}}id_rsa{{RESET}} without your post-quantum key:"
    _bootstrap_list "${files[@]}"
    if ! confirm "Update their IdentityFile lines to use your new keys?"; then
        rm -f "${rewritten[@]}"
        BOOTSTRAP_TODO+=("point the IdentityFile lines in your SSH config at your new keys")
        return 0
    fi

    local -r backups="$(adaptive_editor_install_dir)/ssh/config-backups/$(date +%Y%m%d-%H%M%S)"
    local -a saved=()
    local i=0 failed=0
    (umask 077 && mkdir -p "${backups}") || failed=1
    while [ "${failed}" -eq 0 ] && [ "${i}" -lt "${#files[@]}" ]; do
        file="${files[${i}]}"
        if _bootstrap_exec cp -p "${file}" "${backups}/${i}-${file##*/}"; then
            saved+=("${i}")
            # Copying over the file keeps its permissions and any symlink
            _bootstrap_exec cp "${rewritten[${i}]}" "${file}" || failed=1
        else
            failed=1
        fi
        i=$((i + 1))
    done
    rm -f "${rewritten[@]}"

    if [ "${failed}" -eq 1 ] || ! _pq_ssh_check_config ssh; then
        for i in ${saved[@]+"${saved[@]}"}; do
            _bootstrap_exec cp -p "${backups}/${i}-${files[${i}]##*/}" "${files[${i}]}"
        done
        logc "    - {{YELLOW}}WARN:{{RESET}} could not update the SSH config, so it was left as it was"
        BOOTSTRAP_FAILED+=("SSH config update")
        return 1
    fi
    logc "    - updated ${#files[@]} SSH config file(s). The originals are in {{BOLD}}${backups}{{RESET}}"
    BOOTSTRAP_INSTALLED+=("SSH config updated for the new keys")
}

# _pq_ssh_login_keys <ssh -G output>
#
# Prints the private keys that may still open a host, in the order to try
# them: the archived copies of the keys its config names, every other archived
# default key, the named keys still in place, then `id_rsa`.
function _pq_ssh_login_keys() {
    local -r settings="${1}" pq="${HOME}/.ssh/id_mldsa44_ed25519"
    local -a named=() candidates=()
    local line file seen=$'\n'
    while IFS= read -r line; do
        line="${line%$'\r'}"
        case "${line}" in
            identityfile\ *) named+=("$(_pq_ssh_config_key "${line#identityfile }")") ;;
        esac
    done <<< "${settings}"

    for file in ${named[@]+"${named[@]}"}; do
        candidates+=("$(_pq_ssh_archived_key "${file}")")
    done
    for file in id_rsa id_ed25519 id_ecdsa; do
        candidates+=("$(_pq_ssh_archived_key "${HOME}/.ssh/${file}")")
    done
    candidates+=(${named[@]+"${named[@]}"} "${HOME}/.ssh/id_rsa")

    for file in "${candidates[@]}"; do
        # An archived post-quantum key is experimental, so this OpenSSH cannot use it
        [[ "${file}" != "${pq}_old"* ]] || continue
        [ -n "${file}" ] && [ "${file}" != "${pq}" ] && [ -f "${file}" ] && [ -r "${file}" ] || continue
        case "${seen}" in
            *$'\n'"${file}"$'\n'*) continue ;;
        esac
        seen="${seen}${file}"$'\n'
        printf '%s\n' "${file}"
    done
}

# _pq_ssh_setting <ssh -G output> <name>
#
# Prints the first value of a resolved ssh setting.
function _pq_ssh_setting() {
    local line
    while IFS= read -r line; do
        line="${line%$'\r'}"
        if [ "${line%% *}" = "${2}" ]; then
            printf '%s\n' "${line#* }"
            return 0
        fi
    done <<< "${1}"
    return 1
}

# _pq_ssh_is_forge <hostname>
#
# Returns true for git hosting services, which take keys in their web settings
# instead of an authorized_keys file.
function _pq_ssh_is_forge() {
    case "$(printf '%s' "${1}" | tr '[:upper:]' '[:lower:]')" in
        github.com | ssh.github.com | *.github.com | gitlab.com | altssh.gitlab.com) return 0 ;;
        bitbucket.org | altssh.bitbucket.org | codeberg.org | git.sr.ht) return 0 ;;
        ssh.dev.azure.com | vs-ssh.visualstudio.com) return 0 ;;
        *) return 1 ;;
    esac
}

# _pq_ssh_new_public_keys <rsa key>
#
# Prints the public keys to install on hosts: the post-quantum key when this
# OpenSSH supports it, then the RSA 4096 key. An experimental key is left out.
function _pq_ssh_new_public_keys() {
    if [ -r "${HOME}/.ssh/id_mldsa44_ed25519.pub" ] && pq_ssh_supported \
        && ! _pq_ssh_experimental_key "${HOME}/.ssh/id_mldsa44_ed25519"; then
        cat "${HOME}/.ssh/id_mldsa44_ed25519.pub" || return 1
    fi
    cat "$1.pub"
}

# _pq_ssh_hosts_state
#
# Prints the file recording which hosts hold the post-quantum key without being
# able to use it yet.
function _pq_ssh_hosts_state() {
    printf '%s\n' "$(adaptive_editor_install_dir)/ssh/hosts"
}

# _pq_ssh_keys_id <rsa key>
#
# Prints a checksum of the new public keys, so a record stops counting after
# another key change.
function _pq_ssh_keys_id() {
    local keys sum
    keys="$(_pq_ssh_new_public_keys "$1")" || return 1
    sum="$(printf '%s\n' "${keys}" | cksum)" || return 1
    # Earlier versions recorded every host they had handled under other prefixes
    printf 'rsa-only-%s\n' "${sum%% *}"
}

# _pq_ssh_host_rsa_only <alias> <keys id>
#
# Returns true when the host was given these keys but only accepts the RSA one,
# because its OpenSSH predates post-quantum keys.
function _pq_ssh_host_rsa_only() {
    local -r state="$(_pq_ssh_hosts_state)"
    [ -r "${state}" ] || return 1
    grep -qxF "$(printf '%s\t%s' "${1}" "${2}")" "${state}"
}

# _pq_ssh_record_host <alias> <keys id>
#
# Records that a host holds the current keys but only accepts the RSA one.
function _pq_ssh_record_host() {
    local -r state="$(_pq_ssh_hosts_state)"
    _pq_ssh_host_rsa_only "$1" "$2" && return 0
    mkdir -p "${state%/*}" && printf '%s\t%s\n' "${1}" "${2}" >> "${state}"
}

# _pq_ssh_append_command
#
# Prints the command run on a host to add the keys read from stdin to its
# authorized_keys, skipping keys already there. It is wrapped in `sh -c` with
# single quotes and kept on one line so Bash, zsh, fish and csh login shells all
# pass it through unchanged.
function _pq_ssh_append_command() {
    cat << 'REMOTE'
sh -c 'umask 077; f="$HOME/.ssh/authorized_keys"; mkdir -p "$HOME/.ssh" && touch "$f" || exit 1; if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then echo >> "$f"; fi; n=0; while IFS= read -r key; do [ -n "$key" ] || continue; grep -qxF "$key" "$f" && continue; printf "%s\n" "$key" >> "$f" || exit 1; n=$((n + 1)); done; echo "adaptive-added=$n"'
REMOTE
}

# _pq_ssh_windows_append_script
#
# Prints the PowerShell that adds keys. Bash 3.2 cannot parse this heredoc
# inside a command substitution, so it has its own function.
function _pq_ssh_windows_append_script() {
    cat << 'REMOTE'
$ErrorActionPreference = 'Stop'
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if ($identity.Groups.Value -contains 'S-1-5-32-544') {
        $file = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    } else {
        $file = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    }
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Expected an existing OpenSSH key file at $file. Check AuthorizedKeysFile in sshd_config."
    }
    $existing = [IO.File]::ReadAllText($file)
    $keys = [Console]::In.ReadToEnd() -split '\r?\n'
    $new = @()
    foreach ($key in $keys) {
        if (!$key) { continue }
        if (!($key -cmatch '^(ssh-rsa|ssh-mldsa44-ed25519) ([A-Za-z0-9+/]+=*)( |$)')) {
            throw 'Unexpected SSH public key format'
        }
        $blob = [regex]::Escape($Matches[2])
        if ($existing -cnotmatch "(?m)^[^#\r\n]*[ \t]$blob([ \t]|\r?$)") {
            $new += $key
        }
    }
    if ($new.Count) {
        $text = ($new -join [Environment]::NewLine) + [Environment]::NewLine
        if ($existing.Length -and !$existing.EndsWith("`n")) { $text = [Environment]::NewLine + $text }
        [IO.File]::AppendAllText($file, $text, [Text.UTF8Encoding]::new($false))
    }
    Write-Output "adaptive-added=$($new.Count)"
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
REMOTE
}

# _pq_ssh_windows_append_command
#
# Encode the script for both cmd.exe and PowerShell login shells. Read only
# public keys from stdin and preserve the existing OpenSSH file permissions.
function _pq_ssh_windows_append_command() {
    has_command iconv && has_command base64 || return 1
    local encoded
    encoded="$(set -o pipefail
        _pq_ssh_windows_append_script | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\r\n')" || return 1
    printf 'powershell.exe -NoProfile -NonInteractive -EncodedCommand %s\n' "${encoded}"
}

# _pq_ssh_login <alias> <key> <algorithms> <debug log> [command...]
#
# Logs in without reusing an existing connection. A debug log can be used to
# verify which identity authenticated, since configured identity files still apply.
# Set BOOTSTRAP_SSH_BATCH to keep ssh from asking for anything.
function _pq_ssh_login() {
    local -r alias="${1}" key="${2}" algorithms="${3}"
    local debug_log="${4}"
    shift 4
    local -a options=(-T -o ControlPath=none -o ClearAllForwardings=yes -o ForwardAgent=no
        -o PermitLocalCommand=no -o ConnectTimeout=10 -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
        -o PreferredAuthentications=publickey -o IdentitiesOnly=yes -i "${key}")
    if [ -n "${algorithms}" ]; then
        options+=(-o "PubkeyAcceptedAlgorithms=${algorithms}")
    fi
    if [ -n "${BOOTSTRAP_SSH_BATCH:-}" ]; then
        options+=(-o BatchMode=yes)
    fi
    if [ -n "${debug_log}" ]; then
        # A portable OpenSSH may use a different Git Bash root and /tmp.
        # Both runtimes must refer to the same physical debug file.
        if is_windows && has_command "cygpath"; then
            debug_log="$(cygpath -am "${debug_log}")" || return 1
        fi
        options+=(-v -E "${debug_log}")
    fi
    LC_ALL=C _bootstrap_exec ssh "${options[@]}" -- "${alias}" "$@"
}

# _pq_ssh_works <alias> <key> <algorithms>
#
# Returns true when a fresh connection completes public-key authentication
# with the expected fingerprint, even if the remote command is unavailable.
function _pq_ssh_works() (
    local info fingerprint debug_log
    info="$(ssh-keygen -E sha256 -lf "$2.pub" < /dev/null)" || return 1
    read -r _ fingerprint _ <<< "${info}"
    [[ "${fingerprint}" == SHA256:* ]] || return 1
    debug_log="$(mktemp)" || return 1
    trap 'rm -f "${debug_log}"' EXIT
    _pq_ssh_login "$1" "$2" "$3" "${debug_log}" true < /dev/null > /dev/null 2>&1 || true
    awk -v fingerprint="${fingerprint}" '
        { sub(/\r$/, "") }
        /^debug1: (Offering public key|Trying private key):/ ||
        / with partial success\.$/ { accepted = "" }
        /^debug1: Server accepts key:/ {
            accepted = ""
            for (i = 1; i <= NF; i++)
                if ($i ~ /^SHA256:[A-Za-z0-9+\/]+$/) accepted = $i
        }
        /^Authenticated to .* using "publickey"\.$/ ||
        /^debug1: Authentication succeeded \(publickey\)\.$/ {
            authenticated = (accepted == fingerprint)
        }
        END { exit !authenticated }
    ' "${debug_log}"
)

# _pq_ssh_probe <alias> <key> <algorithms>
#
# Prints whether a host takes a key, without ever prompting:
#
# - `accepted` when the server accepts the key, even if a passphrase keeps this
#   check from finishing the login
# - `error: <diagnostic>` when SSH fails before authentication
# - `refused` for anything else
function _pq_ssh_probe() (
    local info fingerprint debug_log
    info="$(ssh-keygen -E sha256 -lf "$2.pub" 2> /dev/null < /dev/null)" || info=""
    read -r _ fingerprint _ <<< "${info}"
    if [[ "${fingerprint}" != SHA256:* ]] || ! debug_log="$(mktemp)"; then
        echo "refused"
        return 0
    fi
    trap 'rm -f "${debug_log}"' EXIT
    _pq_ssh_login "$1" "$2" "$3" "${debug_log}" true < /dev/null > /dev/null 2>> "${debug_log}" || true
    awk -v fingerprint="${fingerprint}" '
        { sub(/\r$/, "") }
        /^debug1: Server accepts key:/ {
            for (i = 1; i <= NF; i++) if ($i == fingerprint) accepted = 1
        }
        /^ssh: connect to host / || /^ssh: Could not resolve hostname / ||
        /^Connection (closed|reset|timed out)/ || /^Connection to .* timed out/ ||
        /^Host key verification failed/ || /^Unable to negotiate with / || /^kex_exchange_identification:/ {
            if (!diagnostic) diagnostic = $0
        }
        /^debug1: Remote protocol version .*remote software version OpenSSH_for_Windows/ { windows = 1 }
        /^debug1: Authentications that can continue:/ { reached = 1 }
        END {
            if (accepted) print "accepted"
            else if (diagnostic && !reached) print "error: " diagnostic
            else print windows ? "windows" : "refused"
        }
    ' "${debug_log}"
)

# _pq_ssh_key_type <private key>
#
# Prints the key's type for authentication probes. Fails for anything but the
# final post-quantum type.
function _pq_ssh_key_type() {
    local key_type
    read -r key_type _ < "${1}.pub" || return 1
    case "${key_type}" in
        ssh-mldsa44-ed25519) echo "${key_type}" ;;
        *) return 1 ;;
    esac
}

# _pq_ssh_check_host <alias> <rsa key> <forge: 0|1>
#
# Prints the best new key a host accepts today (`pq` or `rsa`), `none`, or
# `windows` for a pending Windows host, or the SSH error. Git hosting services are only asked about the RSA key.
function _pq_ssh_check_host() {
    local -r alias="${1}" rsa="${2}" pq="${HOME}/.ssh/id_mldsa44_ed25519"
    local status key_type
    if [ "${3}" -eq 0 ] && [ -r "${pq}" ] && [ -r "${pq}.pub" ] && pq_ssh_supported \
        && key_type="$(_pq_ssh_key_type "${pq}")"; then
        status="$(BOOTSTRAP_SSH_BATCH=1 _pq_ssh_probe "${alias}" "${pq}" "${key_type}")"
        case "${status}" in
            accepted) echo "pq"; return 0 ;;
            error:*) echo "${status}"; return 0 ;;
        esac
    fi
    status="$(BOOTSTRAP_SSH_BATCH=1 _pq_ssh_probe "${alias}" "${rsa}" "rsa-sha2-512,rsa-sha2-256")"
    case "${status}" in
        accepted) echo "rsa" ;;
        error:*) echo "${status}" ;;
        windows) echo "windows" ;;
        *) echo "none" ;;
    esac
}

# _pq_ssh_update_host <alias> <new RSA key> <probe result> <login key>...
#
# Adds the new public keys to a host's authorized_keys by logging in with the
# first earlier key the host accepts, then verifies both new identities
# independently.
function _pq_ssh_update_host() {
    local -r alias="${1}" rsa="${2}"
    local -r probe="${3}"
    shift 3
    local keys key output errors rc added=0 pq_verified=0 command destination
    if [ "${probe}" = windows ]; then
        command="$(_pq_ssh_windows_append_command)" || { echo "could not encode the Windows SSH command (requires iconv and base64)"; return 0; }
        destination="Windows OpenSSH authorized keys"
    else
        command="$(_pq_ssh_append_command)"
        destination="~/.ssh/authorized_keys"
    fi
    keys="$(_pq_ssh_new_public_keys "${rsa}")" || { echo "could not read local SSH public keys"; return 0; }
    errors="$(mktemp)" || errors=/dev/null
    for key in "$@"; do
        rc=0
        output="$(_pq_ssh_login "${alias}" "${key}" "" "" "${command}" 2> "${errors}" <<< "${keys}")" || rc=$?
        if [ "${rc}" -eq 255 ] && grep -q 'Permission denied' "${errors}" 2> /dev/null; then
            continue
        fi
        if [ "${rc}" -ne 0 ] || [[ "${output}" != *adaptive-added=* ]]; then
            if [ "${rc}" -eq 255 ]; then
                echo "SSH connection or login failed (exit 255)"
            elif [ "${rc}" -ne 0 ]; then
                echo "remote command to add keys to ${destination} failed (exit ${rc})"
            else
                echo "remote command did not confirm the update to ${destination}"
            fi
            if [ "${errors}" != /dev/null ]; then
                if [ -s "${errors}" ]; then
                    printf '    - %s (SSH output)\n' "${alias}" >&2
                    cat "${errors}" >&2
                fi
                rm -f "${errors}"
            fi
            return 0
        fi
        added=1
        break
    done
    [ "${errors}" = /dev/null ] || rm -f "${errors}"
    if [ "${added}" -eq 0 ]; then
        echo "refused"
        return 0
    fi

    local -r pq="${HOME}/.ssh/id_mldsa44_ed25519"
    local key_type
    if [ -r "${pq}" ] && [ -r "${pq}.pub" ] && pq_ssh_supported \
        && key_type="$(_pq_ssh_key_type "${pq}")" \
        && _pq_ssh_works "${alias}" "${pq}" "${key_type}"; then
        pq_verified=1
    fi
    if _pq_ssh_works "${alias}" "${rsa}" "rsa-sha2-512,rsa-sha2-256"; then
        if [ "${pq_verified}" -eq 1 ]; then
            echo "pq"
        else
            echo "rsa"
        fi
    elif [ "${pq_verified}" -eq 1 ]; then
        echo "pq-only"
    else
        echo "remote update completed, but SSH could not verify login with any new key"
    fi
}

# _pq_ssh_prompt_file
#
# Prints where the prompt for updating hosts by hand is written.
function _pq_ssh_prompt_file() {
    printf '%s\n' "$(adaptive_editor_install_dir)/ssh/update-authorized-keys.md"
}

# _pq_ssh_write_prompt <new RSA key> <host line>...
#
# Writes a prompt an AI agent can follow to update hosts that were not updated
# automatically. Each host line is `alias<TAB>user@hostname:port`.
function _pq_ssh_write_prompt() {
    local -r rsa="${1}" file="$(_pq_ssh_prompt_file)"
    shift
    local line alias target
    mkdir -p "${file%/*}" || return 1
    {
        printf '%s\n\n' "# Add my new SSH keys to these hosts"
        printf '%s\n' "My RSA 4096 key is \`${rsa}\`, and my post-quantum key, if present, is \`~/.ssh/id_mldsa44_ed25519\`. The keys they replaced are archived beside them as \`~/.ssh/id_*_old\`."
        printf '%s\n\n' "Check these hosts in my ~/.ssh/config for the new keys:"
        for line in "$@"; do
            alias="${line%%$'\t'*}"
            target="${line#*$'\t'}"
            printf -- '- `%s` (%s)\n' "${alias}" "${target}"
        done
        printf '\n%s\n\n' "For each host:"
        printf '%s\n' "1. Open a fresh connection with \`ssh -o ControlPath=none -o IdentitiesOnly=yes -i <earlier key> <alias>\`, trying each archived key and then any other key the host's config names. If the host is unreachable or every login fails, report that and move on."
        printf '%s\n' "2. Find the file sshd reads keys from (\`AuthorizedKeysFile\` in \`sshd -T\`; Windows uses \`administrators_authorized_keys\` for administrators) and back it up."
        printf '%s\n' "3. Add my RSA public key at \`${rsa}.pub\` and my post-quantum public key at \`~/.ssh/id_mldsa44_ed25519.pub\` if present. Skip existing keys and preserve file ownership and permissions."
        printf '%s\n' "4. Verify each key on a fresh connection with \`ssh -v -o ControlPath=none -o IdentitiesOnly=yes -i <new key> <alias> true\`. Compare the accepted fingerprint with \`ssh-keygen -lf <new key>.pub\` and check that public-key authentication completed."
        printf '%s\n' "5. Ask me before changing any IdentityFile settings after verification."
        printf '%s\n\n' "6. Leave the old keys in place on the host, and tell me which hosts are ready for them to be removed."
        printf '%s\n' "Finish with a table of the hosts showing which new keys work."
    } > "${file}"
}

# bootstrap_pq_ssh_hosts
#
# Checks on every run that each host named in the SSH config accepts the
# post-quantum key, or the RSA 4096 key as a fallback. Offers to add both to the
# hosts that do not, logging in with an archived key or another key the host
# still accepts. Git hosting services are only checked, since their keys are
# added in their web settings.
function bootstrap_pq_ssh_hosts() {
    local -r rsa="${HOME}/.ssh/id_rsa"
    local keys_id alias settings diagnostic hostname
    has_command "ssh" || return 0
    [ -r "${rsa}.pub" ] && [ "$(_ssh_key_bits "${rsa}")" -ge 4096 ] || return 0
    keys_id="$(_pq_ssh_keys_id "${rsa}")" || return 0
    diagnostic="$(mktemp)" || return 1

    local -a hosts=() targets=() logins=() is_forge=()
    local invalid=0
    while IFS= read -r alias; do
        [ -n "${alias}" ] || continue
        if ! settings="$(ssh -G -T -- "${alias}" 2> "${diagnostic}" < /dev/null)"; then
            printf '    - Could not resolve SSH configuration for %s\n' "${alias}" >&2
            cat "${diagnostic}" >&2
            BOOTSTRAP_SSH_DIAGNOSTICS+=("$(cat "${diagnostic}")")
            invalid=1
            continue
        fi
        hostname="$(_pq_ssh_setting "${settings}" hostname)" || hostname="${alias}"
        hosts+=("${alias}")
        targets+=("$(_pq_ssh_setting "${settings}" user)@${hostname}:$(_pq_ssh_setting "${settings}" port)")
        if _pq_ssh_is_forge "${hostname}"; then
            is_forge+=(1)
            logins+=("")
        else
            is_forge+=(0)
            logins+=("$(_pq_ssh_login_keys "${settings}")")
        fi
    done < <(_pq_ssh_config_hosts)
    rm -f "${diagnostic}"
    if [ "${invalid}" -eq 1 ]; then
        BOOTSTRAP_FAILED+=("SSH client configuration for key migration")
        BOOTSTRAP_TODO+=("fix the SSH configuration shown above before migrating keys")
        return 1
    fi
    [ "${#hosts[@]}" -gt 0 ] || return 0

    logc "    - checking which of the ${#hosts[@]} host(s) in ~/.ssh/config accept your new keys"
    local i=0 checks
    checks="$(mktemp -d)" || return 1
    while [ "${i}" -lt "${#hosts[@]}" ]; do
        _pq_ssh_check_host "${hosts[${i}]}" "${rsa}" "${is_forge[${i}]}" > "${checks}/${i}" &
        i=$((i + 1))
        # A few at a time, so unreachable hosts do not add up their timeouts
        [ $((i % 8)) -ne 0 ] || wait
    done
    wait

    local status
    local -a probes=() pending=() labels=() manual=() forges=() refused=() login_keys=()
    i=0
    while [ "${i}" -lt "${#hosts[@]}" ]; do
        alias="${hosts[${i}]}"
        status="$(cat "${checks}/${i}")"
        case "${status}" in
            pq) logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: accepts your post-quantum key" ;;
            error:*)
                logc "    - {{YELLOW}}WARN:{{RESET}} {{BOLD}}${alias}{{RESET}}: SSH key check failed (${status#error: })"
                BOOTSTRAP_TODO+=("retry the SSH key check for ${alias} with adaptive_bootstrap (${status#error: })")
                ;;
            *)
                if [ "${is_forge[${i}]}" -eq 1 ]; then
                    if [ "${status}" = rsa ]; then
                        logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: accepts your RSA 4096 key"
                    else
                        logc "    - {{BOLD}}${alias}{{RESET}}: {{DIM}}does not accept your RSA 4096 key yet{{RESET}}"
                        forges+=("${alias}")
                    fi
                elif [ "${status}" = rsa ] && { ! pq_ssh_supported || ! _pq_ssh_key_type "${HOME}/.ssh/id_mldsa44_ed25519" > /dev/null 2>&1; }; then
                    logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: accepts your RSA 4096 key"
                elif [ "${status}" = rsa ] && _pq_ssh_host_rsa_only "${alias}" "${keys_id}"; then
                    logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: accepts your RSA 4096 key {{DIM}}(it has the post-quantum key, but its OpenSSH does not accept it){{RESET}}"
                else
                    # The key that already works is the best way in
                    [ "${status}" != rsa ] || logins[i]="${rsa}"$'\n'"${logins[${i}]}"
                    probes[i]="${status}"
                    pending+=("${i}")
                    if [ "${status}" = rsa ]; then
                        labels+=("{{BOLD}}${alias}{{RESET}} {{DIM}}(${targets[${i}]}; only accepts your RSA 4096 key){{RESET}}")
                    elif [ "${status}" = windows ]; then
                        labels+=("{{BOLD}}${alias}{{RESET}} {{DIM}}(${targets[${i}]}; Windows administrators share administrators_authorized_keys){{RESET}}")
                    else
                        labels+=("{{BOLD}}${alias}{{RESET}} {{DIM}}(${targets[${i}]}){{RESET}}")
                    fi
                fi
                ;;
        esac
        i=$((i + 1))
    done
    rm -rf "${checks}"

    if [ "${#forges[@]}" -gt 0 ]; then
        logc "    - add {{BOLD}}${rsa}.pub{{RESET}} in the web settings of $(_bootstrap_join "${forges[@]}")"
        BOOTSTRAP_TODO+=("add ~${rsa#"${HOME}"}.pub to $(_bootstrap_join "${forges[@]}")")
    fi
    [ "${#pending[@]}" -gt 0 ] || return 0

    logc "    - these hosts need your new keys:"
    _bootstrap_list "${labels[@]}"
    logc "    - {{DIM}}ssh may ask for key passphrases; keys loaded in ssh-agent are not asked for again{{RESET}}"
    if ! confirm "Log in to these ${#pending[@]} host(s) and add your new keys?"; then
        for i in "${pending[@]}"; do
            manual+=("${hosts[${i}]}"$'\t'"${targets[${i}]}")
        done
        _pq_ssh_write_prompt "${rsa}" "${manual[@]}" || return 0
        logc "    - to update them later, give an AI agent the prompt in {{BOLD}}$(_pq_ssh_prompt_file){{RESET}}"
        BOOTSTRAP_TODO+=("add your new SSH keys to ${#manual[@]} host(s) with the prompt in $(_pq_ssh_prompt_file)")
        return 0
    fi

    local result key
    for i in "${pending[@]}"; do
        alias="${hosts[${i}]}"
        login_keys=()
        while IFS= read -r key; do
            [ -z "${key}" ] || login_keys+=("${key}")
        done <<< "${logins[${i}]}"
        result="$(_pq_ssh_update_host "${alias}" "${rsa}" "${probes[i]}" ${login_keys[@]+"${login_keys[@]}"})"
        case "${result}" in
            pq) logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: post-quantum and RSA 4096 keys verified" ;;
            pq-only)
                logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: post-quantum key verified {{DIM}}(the RSA 4096 fallback could not be verified){{RESET}}"
                ;;
            rsa)
                logc "    - {{GREEN}}✓{{RESET}} {{BOLD}}${alias}{{RESET}}: RSA 4096 key verified"
                _pq_ssh_record_host "${alias}" "${keys_id}"
                ;;
            refused)
                logc "    - {{YELLOW}}WARN:{{RESET}} {{BOLD}}${alias}{{RESET}}: does not accept any key on this machine"
                refused+=("${alias}")
                ;;
            *)
                logc "    - {{YELLOW}}WARN:{{RESET}} {{BOLD}}${alias}{{RESET}}: ${result}"
                BOOTSTRAP_FAILED+=("${alias}: ${result}")
                manual+=("${alias}"$'\t'"${targets[${i}]}")
                ;;
        esac
    done

    if [ "${#refused[@]}" -gt 0 ]; then
        BOOTSTRAP_TODO+=("add your new SSH keys by hand to $(_bootstrap_join "${refused[@]}"), which accepts no key on this machine")
    fi
    if [ "${#manual[@]}" -gt 0 ]; then
        _pq_ssh_write_prompt "${rsa}" "${manual[@]}" || true
        logc "    - give an AI agent the prompt in {{BOLD}}$(_pq_ssh_prompt_file){{RESET}} to finish the rest"
        BOOTSTRAP_TODO+=("finish the SSH key update with the prompt in $(_pq_ssh_prompt_file)")
    fi
}

# _pq_ssh_cluster_keys
#
# Prints the authorized_keys file that a Proxmox cluster shares between its
# nodes, when this host is a node whose own authorized_keys is that file.
# Fails on every other host.
function _pq_ssh_cluster_keys() {
    local -r file="${ADAPTIVE_PVE_DIR:-/etc/pve}/priv/authorized_keys"
    [ -f "${file}" ] && [ "${HOME}/.ssh/authorized_keys" -ef "${file}" ] || return 1
    printf '%s\n' "${file}"
}

# _pq_ssh_key_listed <public key line> <authorized_keys file>
#
# Returns true when the file already holds the key, under any comment.
function _pq_ssh_key_listed() {
    local kind blob
    read -r kind blob _ <<< "${1}"
    [ -n "${blob}" ] && grep -qF -- "${kind} ${blob}" "${2}"
}

# bootstrap_pq_ssh_proxmox
#
# On a Proxmox node, offers to add this node's post-quantum and RSA 4096
# public keys to the cluster's shared authorized_keys, so every node accepts
# them. Keys are only ever appended: Proxmox registers each node's `id_rsa`
# there itself and uses it between nodes, so no existing entry is touched.
function bootstrap_pq_ssh_proxmox() {
    local file key line payload=""
    file="$(_pq_ssh_cluster_keys)" || return 0

    local -a missing=() names=()
    for key in "${HOME}/.ssh/id_mldsa44_ed25519" "${HOME}/.ssh/id_rsa"; do
        [ -r "${key}" ] && [ -r "${key}.pub" ] || continue
        if [ "${key##*/}" = id_rsa ]; then
            [ "$(_ssh_key_bits "${key}")" -ge 4096 ] || continue
        else
            pq_ssh_supported && ! _pq_ssh_experimental_key "${key}" || continue
        fi
        IFS= read -r line < "${key}.pub" || [ -n "${line}" ] || continue
        _pq_ssh_key_listed "${line}" "${file}" && continue
        missing+=("${line}")
        names+=("${key##*/}.pub")
    done
    [ "${#missing[@]}" -gt 0 ] || return 0

    logc "    - this is a {{BOLD}}Proxmox{{RESET}} node, and the authorized_keys its cluster shares lacks this node's $(_bootstrap_join "${names[@]}")"
    logc "    - {{DIM}}every node reads that file; keys are only added, and the RSA keys Proxmox uses between nodes stay as they are{{RESET}}"
    if ! confirm "Add this node's new keys to ${file}?"; then
        BOOTSTRAP_TODO+=("add this node's $(_bootstrap_join "${names[@]}") to ${file}")
        return 0
    fi

    # A file without a final newline would run the first key into its last line
    if [ -s "${file}" ] && [ -n "$(tail -c 1 "${file}")" ]; then
        payload=$'\n'
    fi
    for line in "${missing[@]}"; do
        payload="${payload}${line}"$'\n'
    done
    printf '%s' "${payload}" | _bootstrap_exec tee -a "${file}" > /dev/null
    for line in "${missing[@]}"; do
        if ! _pq_ssh_key_listed "${line}" "${file}"; then
            logc "    - {{YELLOW}}WARN:{{RESET}} could not write to {{BOLD}}${file}{{RESET}}. A cluster without quorum is read-only"
            BOOTSTRAP_FAILED+=("Proxmox cluster authorized_keys")
            return 1
        fi
    done
    logc "    - added $(_bootstrap_join "${names[@]}") to {{BOLD}}${file}{{RESET}}"
    BOOTSTRAP_INSTALLED+=("Proxmox cluster authorized_keys")
}

# _pq_ssh_classic_authorized_keys [file]
#
# Prints `owner<TAB>keys<TAB>kind` for each owner in authorized_keys without a
# post-quantum key. Keys are grouped by their comment. The kind is `fallback`
# when every key is RSA with at least 4096 bits, else `weak`. An RSA key's
# size is read from the length of its encoded form.
function _pq_ssh_classic_authorized_keys() {
    local -r file="${1:-${HOME}/.ssh/authorized_keys}"
    [ -r "${file}" ] || return 0
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            type = ""
            # Options may come before the key type
            for (i = 1; i < NF; i++)
                if ($i ~ /^(ssh|ecdsa-sha2|sk-ssh|sk-ecdsa)-[A-Za-z0-9@.-]+$/) { type = $i; break }
            if (type == "") next
            owner = ""
            for (j = i + 2; j <= NF; j++) owner = owner (owner == "" ? "" : " ") $j
            if (owner == "") owner = "unnamed key on line " NR
            if (type == "ssh-mldsa44-ed25519@openssh.com") type = "experimental post-quantum"
            else if (type ~ /mldsa/) { pq[owner] = 1; next }
            if (type == "ssh-rsa") {
                # An RSA 4096 public key is 535 bytes, or 716 characters, and a 3072-bit one is 544
                if (length($(i + 1)) >= 700) type = "RSA 4096"
                else { type = "RSA under 4096 bits"; weak[owner] = 1 }
            } else weak[owner] = 1
            if (!(owner in types)) { order[++n] = owner; types[owner] = type }
            else if (index(", " types[owner] ", ", ", " type ", ") == 0) types[owner] = types[owner] ", " type
        }
        END {
            for (k = 1; k <= n; k++)
                if (!(order[k] in pq))
                    printf "%s\t%s\t%s\n", order[k], types[order[k]], (order[k] in weak) ? "weak" : "fallback"
        }
    ' "${file}"
}

# _pq_ssh_vouch_script
#
# Prints the script a host runs to show its newer public keys. It signs them
# with each older key it holds, which proves that the same machine owns both.
# Public keys alone prove nothing, since anyone can copy them.
function _pq_ssh_vouch_script() {
    cat << 'REMOTE'
main() {
    cd "$HOME/.ssh" 2> /dev/null || return 0
    SSH_ASKPASS_REQUIRE=never; export SSH_ASKPASS_REQUIRE
    keys="$(mktemp)" || return 1
    trap 'rm -f "$keys"' EXIT
    for f in id_mldsa44_ed25519 id_rsa; do
        [ -f "$f" ] && [ -r "$f.pub" ] || continue
        read -r type blob _ < "$f.pub"
        case "$type" in ssh-mldsa44-ed25519 | ssh-rsa) printf '%s %s\n' "$type" "$blob" ;; esac
    done > "$keys"
    [ -s "$keys" ] || return 0
    sed 's/^/adaptive-new /' "$keys"
    for f in *.pub; do
        [ -f "${f%.pub}" ] || continue
        read -r type blob _ < "$f"
        case "$type" in ssh-ed25519 | ssh-rsa | ecdsa-sha2-*) ;; *) continue ;; esac
        signature="$(ssh-keygen -Y sign -n adaptive-shell-keys -f "${f%.pub}" < "$keys" 2> /dev/null | tr '\n' '|')"
        [ -z "$signature" ] || printf 'adaptive-sig %s %s %s\n' "$type" "$blob" "$signature"
    done
}
main < /dev/null
REMOTE
}

# _pq_ssh_vouched_keys <alias>
#
# Logs in to a host without prompting and prints the output of the vouch
# script, or nothing when the host cannot be reached or has no POSIX shell.
function _pq_ssh_vouched_keys() {
    local key algorithms output
    for key in "${HOME}/.ssh/id_mldsa44_ed25519" "${HOME}/.ssh/id_rsa"; do
        [ -r "${key}" ] && [ -r "${key}.pub" ] || continue
        algorithms="rsa-sha2-512,rsa-sha2-256"
        if [ "${key##*/}" = id_mldsa44_ed25519 ]; then
            pq_ssh_supported && algorithms="$(_pq_ssh_key_type "${key}")" || continue
        fi
        if output="$(_pq_ssh_vouch_script | BOOTSTRAP_SSH_BATCH=1 _pq_ssh_login "${1}" "${key}" "${algorithms}" "" sh -s 2> /dev/null)"; then
            printf '%s\n' "${output}"
            return 0
        fi
    done
    return 0
}

# _pq_ssh_authorized_entry <key type> <key blob> <file>
#
# Prints the options of a key in authorized_keys on one line and its comment on
# the next. Fails when the key is not listed or is a certificate authority.
function _pq_ssh_authorized_entry() {
    KEY="${1} ${2}" awk '
        /^[[:space:]]*#/ { next }
        {
            sub(/\r$/, "")
            at = index($0, ENVIRON["KEY"])
            if (!at) next
            options = substr($0, 1, at - 1)
            comment = substr($0, at + length(ENVIRON["KEY"]))
            if (options != "" && options !~ /[ \t]$/ || comment != "" && comment !~ /^[ \t]/) next
            if (tolower(options) ~ /cert-authority/) next
            gsub(/^[ \t]+|[ \t]+$/, "", options)
            gsub(/^[ \t]+|[ \t]+$/, "", comment)
            print options; print comment
            found = 1
            exit
        }
        END { exit !found }
    ' "${3}"
}

# _pq_ssh_newer_entries <vouch output file> <authorized_keys>
#
# Prints the authorized_keys lines to add for a host: its post-quantum and
# RSA 4096 keys, when a key that is already listed signed them. They keep the
# listed key's options, so a restricted login stays restricted.
function _pq_ssh_newer_entries() (
    local tag type blob signature options comment line
    local -r safe='^[A-Za-z0-9+/]+=*$'
    local work
    work="$(mktemp -d)" || return 1
    trap 'rm -rf "${work}"' EXIT
    : > "${work}/keys"
    while read -r tag type blob _; do
        [ "${tag}" = adaptive-new ] && [[ "${blob}" =~ ${safe} ]] || continue
        case "${type}" in
            ssh-mldsa44-ed25519 | ssh-rsa) printf '%s %s\n' "${type}" "${blob}" >> "${work}/keys" ;;
        esac
    done < "${1}"

    while read -r tag type blob signature; do
        [ "${tag}" = adaptive-sig ] && [[ "${blob}" =~ ${safe} ]] || continue
        _pq_ssh_authorized_entry "${type}" "${blob}" "${2}" > "${work}/entry" || continue
        printf 'machine %s %s\n' "${type}" "${blob}" > "${work}/signers"
        printf '%s' "${signature}" | tr '|' '\n' > "${work}/signature"
        ssh-keygen -Y verify -f "${work}/signers" -I machine -n adaptive-shell-keys \
            -s "${work}/signature" < "${work}/keys" > /dev/null 2>&1 || continue
        { IFS= read -r options; IFS= read -r comment; } < "${work}/entry"
        while read -r type blob; do
            # An RSA 4096 public key encodes to 716 characters
            [ "${type}" != ssh-rsa ] || [ "${#blob}" -ge 700 ] || continue
            ! _pq_ssh_key_listed "${type} ${blob}" "${2}" || continue
            line="${options:+${options} }${type} ${blob}${comment:+ ${comment}}"
            printf '%s\n' "${line}"
        done < "${work}/keys"
        return 0
    done < "${1}"
)

# bootstrap_pq_ssh_newer_authorized_keys
#
# Looks for newer keys on the machines whose older keys are in
# ~/.ssh/authorized_keys, and offers to add them. Only the hosts in
# ~/.ssh/config can be asked, and only without a prompt. Keys are never removed.
function bootstrap_pq_ssh_newer_authorized_keys() {
    local -r file="${HOME}/.ssh/authorized_keys"
    local alias settings hostname line entries checks i=0 payload="" seen=$'\n'
    local -a hosts=() labels=()
    has_command "ssh" && [ -n "$(_pq_ssh_classic_authorized_keys "${file}")" ] || return 0
    while IFS= read -r alias; do
        [ -n "${alias}" ] || continue
        settings="$(ssh -G -T -- "${alias}" 2> /dev/null < /dev/null)" || continue
        hostname="$(_pq_ssh_setting "${settings}" hostname)" || hostname="${alias}"
        _pq_ssh_is_forge "${hostname}" || hosts+=("${alias}")
    done < <(_pq_ssh_config_hosts)
    [ "${#hosts[@]}" -gt 0 ] || return 0

    logc "    - checking whether your ${#hosts[@]} SSH host(s) have newer keys than this host's ~/.ssh/authorized_keys"
    checks="$(mktemp -d)" || return 1
    for alias in "${hosts[@]}"; do
        _pq_ssh_vouched_keys "${alias}" > "${checks}/${i}" &
        i=$((i + 1))
        [ $((i % 8)) -ne 0 ] || wait
    done
    wait

    i=0
    for alias in "${hosts[@]}"; do
        entries=""
        while IFS= read -r line; do
            [ -n "${line}" ] || continue
            # Two aliases can name the same machine
            case "${seen}" in *$'\n'"${line}"$'\n'*) continue ;; esac
            seen="${seen}${line}"$'\n'
            entries="${entries}${line}"$'\n'
        done < <(_pq_ssh_newer_entries "${checks}/${i}" "${file}")
        i=$((i + 1))
        [ -n "${entries}" ] || continue
        payload="${payload}${entries}"
        case "${entries}" in
            *"ssh-mldsa44-ed25519 "*"ssh-rsa "*) line="post-quantum and RSA 4096 keys" ;;
            *"ssh-mldsa44-ed25519 "*) line="post-quantum key" ;;
            *) line="RSA 4096 key" ;;
        esac
        labels+=("{{BOLD}}${alias}{{RESET}} {{DIM}}(${line}){{RESET}}")
    done
    rm -rf "${checks}"
    [ "${#labels[@]}" -gt 0 ] || return 0

    logc "    - these machines can log in here with an older key, which they used to sign newer ones:"
    _bootstrap_list "${labels[@]}"
    if ! confirm "Add the newer keys of these ${#labels[@]} machine(s) to ~/.ssh/authorized_keys?"; then
        BOOTSTRAP_TODO+=("add the newer keys of ${#labels[@]} machine(s) to ~/.ssh/authorized_keys with adaptive_bootstrap")
        return 0
    fi
    line="${payload%$'\n'}"
    # A file without a final newline would run the first key into its last line
    if [ -n "$(tail -c 1 "${file}")" ]; then
        payload=$'\n'"${payload}"
    fi
    printf '%s' "${payload}" | _bootstrap_exec tee -a "${file}" > /dev/null
    if ! grep -qxF -- "${line##*$'\n'}" "${file}"; then
        logc "    - {{YELLOW}}WARN:{{RESET}} could not write to {{BOLD}}${file}{{RESET}}"
        BOOTSTRAP_FAILED+=("newer keys in authorized_keys")
        return 1
    fi
    logc "    - added them; the older keys still work until you remove them"
    BOOTSTRAP_INSTALLED+=("newer keys in authorized_keys")
}

# bootstrap_pq_ssh_authorized_keys
#
# Reports the owners in ~/.ssh/authorized_keys that reach this host without a
# post-quantum key. Those with only an RSA 4096 key use the accepted fallback
# and are listed apart from those with anything weaker, which get a follow-up.
function bootstrap_pq_ssh_authorized_keys() {
    local owner types kind
    local -a fallback=() weak=()
    while IFS=$'\t' read -r owner types kind; do
        [ -n "${owner}" ] || continue
        if [ "${kind}" = fallback ]; then
            fallback+=("{{BOLD}}${owner}{{RESET}}")
        else
            weak+=("{{BOLD}}${owner}{{RESET}} {{DIM}}(${types}){{RESET}}")
        fi
    done <<< "$(_pq_ssh_classic_authorized_keys)"

    if [ "${#weak[@]}" -gt 0 ]; then
        logc "    - {{YELLOW}}WARN:{{RESET}} this host's ~/.ssh/authorized_keys still relies on older keys for these logins; the machines may have newer keys that were never added here:"
        _bootstrap_list "${weak[@]}"
        BOOTSTRAP_TODO+=("move ${#weak[@]} login(s) in ~/.ssh/authorized_keys to post-quantum or RSA 4096 keys")
    fi
    if [ "${#fallback[@]}" -gt 0 ]; then
        logc "    - these logins in ~/.ssh/authorized_keys use the RSA 4096 fallback, without a post-quantum key:"
        _bootstrap_list "${fallback[@]}"
    fi
}

# bootstrap_step_pq_ssh
#
# Step 10: checks for post-quantum (ML-DSA-44 + Ed25519) SSH support, a key for
# this user, an RSA 4096 key for hosts that are not ready for it (like GitHub),
# and a host key for the SSH server, then offers whatever is missing and
# archives the keys these replace. Linux gets all of it, and macOS and Windows
# get outgoing logins. Each points the SSH config at the new keys and offers
# to add them to the hosts it names. Unix hosts also report older incoming keys.
function bootstrap_step_pq_ssh() {
    _bootstrap_step_pq_ssh_keys || return 1
    local rc=0
    if is_linux || is_mac || is_windows; then
        bootstrap_pq_ssh_config || rc=1
        bootstrap_pq_ssh_hosts || rc=1
    fi
    if is_linux || is_mac; then
        bootstrap_pq_ssh_proxmox || rc=1
        bootstrap_pq_ssh_newer_authorized_keys || rc=1
        bootstrap_pq_ssh_authorized_keys
    fi
    return "${rc}"
}

# _bootstrap_step_pq_ssh_keys
#
# The local part of step 10: OpenSSH, keys and the SSH server.
function _bootstrap_step_pq_ssh_keys() {
    logc "\n{{BOLD}}10. Post-quantum SSH{{RESET}}"
    # ssh rejects a config that others can write to, so this comes first
    _ssh_protect_files
    if has_command "ssh"; then
        _pq_ssh_check_config ssh || return 1
    fi
    if ! is_linux && ! is_mac && ! is_windows; then
        logc "    - skipped: not yet implemented on {{BOLD}}$(os){{RESET}}"
        return 0
    fi
    if is_mac; then
        logc "    - {{DIM}}covers logging in to other hosts; accepting logins is not yet implemented on macOS{{RESET}}"
    elif is_windows; then
        logc "    - {{DIM}}covers logging in to other hosts on Windows{{RESET}}"
    fi

    local -r user_key="${HOME}/.ssh/id_mldsa44_ed25519" rsa_key="${HOME}/.ssh/id_rsa"
    local -r staged_dir="$(_pq_ssh_staged_rsa_dir)"
    local -a missing=() retiring=() superseded=()
    local sshd="" needs_upgrade=0 needs_server=0 needs_user_key=0 needs_rsa_key=0 key old rsa_old="" archived=0
    local user_key_experimental=0 upgrade_status=0
    if is_linux; then
        sshd="$(_pq_ssh_sshd)" || sshd=""
    fi

    # An installed post-quantum OpenSSH behind an older copy needs no upgrade
    bootstrap_pq_ssh_precedence || return 1

    if ! pq_ssh_supported; then
        needs_upgrade=1
        missing+=("OpenSSH 10.6 or newer, the first with the final post-quantum key type")
    fi
    if [ ! -e "${user_key}" ]; then
        needs_user_key=1
        missing+=("a post-quantum key for logging in to other hosts")
    elif _pq_ssh_experimental_key "${user_key}"; then
        needs_user_key=1
        user_key_experimental=1
        missing+=("a post-quantum key to replace your experimental one, which OpenSSH 10.6 cannot use")
        old="$(_pq_ssh_archive_name "${user_key}")"
        retiring+=("{{BOLD}}${user_key##*/}{{RESET}} → ${old##*/} {{DIM}}(once OpenSSH 10.6 is installed){{RESET}}")
    fi
    if [ ! -e "${rsa_key}" ]; then
        needs_rsa_key=1
        missing+=("an RSA 4096 key for hosts that do not accept post-quantum keys")
    elif [ "$(_ssh_key_bits "${rsa_key}")" -lt 4096 ]; then
        needs_rsa_key=1
        missing+=("an RSA 4096 key to replace your smaller id_rsa")
        rsa_old="$(_pq_ssh_archive_name "${rsa_key}")"
        retiring+=("{{BOLD}}id_rsa{{RESET}} → ${rsa_old##*/}")
    fi
    while IFS= read -r key; do
        [ -n "${key}" ] || continue
        superseded+=("${key}")
        old="$(_pq_ssh_archive_name "${key}")"
        retiring+=("{{BOLD}}${key##*/}{{RESET}} → ${old##*/} {{DIM}}(once the post-quantum key is in place){{RESET}}")
    done <<< "$(_pq_ssh_superseded_keys)"
    if [ -n "${sshd}" ] && { [ ! -e "$(_pq_ssh_host_key)" ] || _pq_ssh_host_key_unlisted; }; then
        missing+=("a host key for this SSH server")
        needs_server=1
    elif [ -n "${sshd}" ] && _pq_ssh_experimental_key "$(_pq_ssh_host_key)"; then
        missing+=("a host key to replace this SSH server's experimental one")
        needs_server=1
    fi
    # An upgraded server also needs its settings checked and reloading
    if [ -n "${sshd}" ] && [ "${needs_upgrade}" -eq 1 ]; then
        needs_server=1
    fi

    if [ "${#missing[@]}" -eq 0 ] && [ "${#retiring[@]}" -eq 0 ] && [ ! -d "${staged_dir}" ]; then
        logc "    - post-quantum SSH keys are already enabled"
        bootstrap_pq_ssh_side_channels
        _ssh_protect_files
        return 0
    fi

    if [ "${#missing[@]}" -gt 0 ]; then
        logc "    - missing:"
        _bootstrap_list "${missing[@]}"
    fi
    if [ "${#retiring[@]}" -gt 0 ]; then
        logc "    - older keys to archive beside the new ones:"
        _bootstrap_list "${retiring[@]}"
    fi
    if [ -d "${staged_dir}" ]; then
        logc "    - the RSA key an earlier bootstrap staged in {{BOLD}}${staged_dir}{{RESET}} is no longer used and will be removed"
    fi
    if [ "${needs_upgrade}" -eq 1 ] && ! _pq_ssh_can_upgrade; then
        if is_windows; then
            logc "    - install a current Git for Windows or another OpenSSH client with standardized post-quantum keys, then run {{BOLD}}adaptive_bootstrap{{RESET}} again"
        else
            logc "    - upgrade OpenSSH yourself, then run {{BOLD}}adaptive_bootstrap{{RESET}} again"
        fi
        BOOTSTRAP_TODO+=("upgrade OpenSSH for post-quantum keys")
        return 0
    fi
    if [ "${needs_upgrade}" -eq 1 ] && [ -n "${sshd}" ] && _pq_ssh_sshd_names_experimental; then
        logc "    - {{YELLOW}}WARN:{{RESET}} this server's settings name {{BOLD}}ssh-mldsa44-ed25519@openssh.com{{RESET}}, which would stop sshd from starting after the upgrade"
        BOOTSTRAP_TODO+=("remove ssh-mldsa44-ed25519@openssh.com from sshd_config, then rerun adaptive_bootstrap to upgrade OpenSSH")
        return 0
    fi
    local question="Enable post-quantum SSH keys (ML-DSA-44 + Ed25519), with an RSA 4096 fallback?"
    if [ "${#missing[@]}" -eq 0 ]; then
        question="Archive the SSH keys that your post-quantum key replaces?"
        [ "${#retiring[@]}" -gt 0 ] || question="Remove the staged RSA key?"
    fi
    confirm "${question}" || return 0

    # The fallback works with any OpenSSH, so it does not depend on the upgrade
    if [ "${needs_rsa_key}" -eq 1 ] && _pq_ssh_create_rsa_key && [ -n "${rsa_old}" ]; then
        archived=1
    fi

    if [ "${needs_upgrade}" -eq 1 ]; then
        _pq_ssh_upgrade || upgrade_status=$?
        if [ "${upgrade_status}" -eq 2 ]; then
            # Not a failure: the later steps still set up the RSA key on hosts
            logc "    - this host's package sources do not offer {{BOLD}}OpenSSH 10.6{{RESET}} yet, so it stays on the RSA 4096 key"
            BOOTSTRAP_TODO+=("rerun adaptive_bootstrap for post-quantum SSH once this host's package sources offer OpenSSH 10.6")
            _ssh_protect_files
            return 0
        elif [ "${upgrade_status}" -ne 0 ]; then
            logc "    - {{YELLOW}}WARN:{{RESET}} could not upgrade OpenSSH for post-quantum keys"
            BOOTSTRAP_FAILED+=("post-quantum SSH")
            _ssh_protect_files
            return 1
        fi
        BOOTSTRAP_INSTALLED+=("OpenSSH upgrade")
    fi

    if [ "${needs_server}" -eq 1 ]; then
        if _pq_ssh_enable_server "${sshd}"; then
            BOOTSTRAP_INSTALLED+=("post-quantum SSH host key")
        else
            BOOTSTRAP_FAILED+=("post-quantum SSH host key")
        fi
    fi

    if [ "${user_key_experimental}" -eq 1 ]; then
        _pq_ssh_archive_key "${user_key}" || needs_user_key=0
    fi
    if [ "${needs_user_key}" -eq 1 ] && _pq_ssh_create_key "post-quantum SSH key" "${user_key}" -t mldsa44-ed25519; then
        BOOTSTRAP_TODO+=("add ${user_key}.pub to the hosts that support it")
    fi

    # An elliptic-curve key is only retired once its replacement can be used
    if [ "${#superseded[@]}" -gt 0 ]; then
        if [ -e "${user_key}" ] && pq_ssh_supported && ! _pq_ssh_experimental_key "${user_key}"; then
            for key in "${superseded[@]}"; do
                _pq_ssh_archive_key "${key}" && archived=1
            done
        else
            logc "    - keeping the elliptic-curve keys until the post-quantum key is in place"
        fi
    fi
    if [ "${archived}" -eq 1 ]; then
        BOOTSTRAP_TODO+=("use 'ssh -i ~/.ssh/<key>_old' for hosts that only know an archived key")
    fi
    _pq_ssh_remove_staged_rsa

    bootstrap_pq_ssh_side_channels
    _ssh_protect_files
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
    logc "\n{{BOLD}}11. Environment file{{RESET}}"
    local -r env_file="${HOME}/.env"
    if [ ! -f "${env_file}" ]; then
        logc "    - {{DIM}}there is no ~/.env file{{RESET}}"
        return 0
    fi
    if is_windows; then
        logc "    - {{DIM}}skipped: Git Bash cannot store the mode of ~/.env{{RESET}}"
        return 0
    fi
    if [ -n "$(find -L "${env_file}" -perm 400)" ]; then
        logc "    - {{BOLD}}~/.env{{RESET}} is only readable by you (mode 400)"
        return 0
    fi
    if [ ! -O "${env_file}" ]; then
        logc "    - {{YELLOW}}~/.env{{RESET}} is not mode 400 and belongs to another user"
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
        logc "    - {{DIM}}skipped: the filesystem of ~/.env does not store POSIX modes{{RESET}}"
        return 0
    fi

    logc "    - {{YELLOW}}~/.env{{RESET}} often holds tokens and API keys, but is not mode 400 (readable only by you)"
    if ! confirm "Set ~/.env to mode 400?"; then
        return 0
    fi
    if _bootstrap_exec chmod 400 "${env_file}"; then
        logc "    - set {{BOLD}}~/.env{{RESET}} to mode 400"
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
        logc "    - {{RED}}ERROR:{{RESET}} {{BOLD}}git{{RESET}} is needed to install ${name}"
        return 1
    fi
    logc "    - cloning {{BOLD}}{{BLUE}}${name}{{RESET}} into ~/.zsh"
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
    logc "    - installing {{BOLD}}{{BLUE}}ble.sh{{RESET}} into ~/.local/share/blesh"
    if has_command "curl"; then
        _bootstrap_exec curl -fsSL "${url}" -o "${tmp}/ble.tar.xz" || return 1
    elif has_command "wget"; then
        _bootstrap_exec wget -qO "${tmp}/ble.tar.xz" "${url}" || return 1
    else
        logc "    - {{RED}}ERROR:{{RESET}} {{BOLD}}curl{{RESET}} or {{BOLD}}wget{{RESET}} is needed to install ble.sh"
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

    logc "    - zsh does not save its history, so it can only suggest commands from the current session"
    confirm "Save zsh history in ~/.zsh_history?" || return 0
    _zsh_add_history_settings || BOOTSTRAP_FAILED+=("zsh history")
}

# bootstrap_step_suggestions [running_bash_version]
#
# Step 12: offers history suggestions, shown in grey while typing. An empty
# version means the caller runs zsh. zsh, as the caller or login shell, gets
# zsh-autosuggestions, and Bash gets ble.sh.
function bootstrap_step_suggestions() {
    logc "\n{{BOLD}}12. History suggestions{{RESET}}"
    local -r version="${1:-}"
    local current
    current="$(login_shell)" || current=""

    if [ -z "${version}" ] || [ "${current##*/}" = zsh ]; then
        if zsh_suggestions_file > /dev/null ||
            _startup_file_mentions 'autosuggestions' "${ZDOTDIR:-${HOME}}/.zshrc" "${ZDOTDIR:-${HOME}}/.zpreztorc"; then
            logc "    - {{BOLD}}zsh-autosuggestions{{RESET}} is already installed"
        else
            logc "    - {{BOLD}}{{GREEN}}zsh-autosuggestions{{RESET}} suggests commands from your history in grey as you type"
            confirm "Install zsh-autosuggestions?" || return 0
            if ! install_zsh_suggestions; then
                BOOTSTRAP_FAILED+=("zsh-autosuggestions")
                return 0
            fi
            BOOTSTRAP_INSTALLED+=("zsh-autosuggestions")
            logc "    - press {{BOLD}}Right arrow{{RESET}} to accept a suggestion"
        fi
        _bootstrap_offer_zsh_history
        return 0
    fi

    if _startup_file_mentions 'ble\.sh|blesh' "${HOME}/.bashrc" "${HOME}/.bash_profile"; then
        logc "    - {{BOLD}}ble.sh{{RESET}} is already set up in your Bash startup files"
        return 0
    fi
    if [ "${version%%.*}" -lt 4 ]; then
        logc "    - {{DIM}}skipped: suggestions need Bash 4 or newer, and this is ${version}{{RESET}}"
        return 0
    fi
    local installed=0
    ! bash_suggestions_file > /dev/null || installed=1
    if [ "${installed}" -eq 1 ] && [ -f "${HOME}/.adaptive-suggestions" ]; then
        logc "    - {{BOLD}}ble.sh{{RESET}} is already installed"
        return 0
    fi

    logc "    - {{BOLD}}{{GREEN}}ble.sh{{RESET}} suggests commands from your history in grey as you type"
    logc "      {{DIM}}it replaces Bash's line editor, and also adds syntax highlighting and completion menus{{RESET}}"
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
        logc "    - start a new shell to use it, then press {{BOLD}}Right arrow{{RESET}} to accept a suggestion"
    else
        BOOTSTRAP_FAILED+=("ble.sh preference")
    fi
}

# adaptive_bootstrap_run [running_bash_version]
#
# Runs the interactive first-run setup for Starship, the login shell,
# build tools, core utilities, Rex, uv, JavaScript, Rust, just, Neovim, Tree-sitter CLI,
# AI agents, post-quantum SSH, ~/.env and history suggestions. Returns non-zero when a requested step fails.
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

    logc ""
    logc "{{BOLD}}Host setup{{RESET}} for {{BOLD}}{{BLUE}}$(uname -n 2> /dev/null || hostname){{RESET}} {{DIM}}(${where}; package manager: $(host_pkg_manager || echo none)){{RESET}}"

    _bootstrap_refresh_path

    bootstrap_step_starship
    bootstrap_step_shell "${1-${BASH_VERSION}}"
    bootstrap_step_build_tools
    bootstrap_step_core_utils
    _bootstrap_offer_rex
    bootstrap_step_uv
    bootstrap_step_javascript
    bootstrap_step_rust
    _bootstrap_offer_just
    bootstrap_step_neovim
    bootstrap_step_ai_agents
    bootstrap_step_pq_ssh
    bootstrap_step_env_file
    bootstrap_step_suggestions "${1-${BASH_VERSION}}"

    if [ "${#BOOTSTRAP_INSTALLED[@]}" -gt 0 ] || [ "${#BOOTSTRAP_FAILED[@]}" -gt 0 ] || [ "${#BOOTSTRAP_TODO[@]}" -gt 0 ]; then
        logc ""
    fi
    if [ "${#BOOTSTRAP_INSTALLED[@]}" -gt 0 ]; then
        logc "{{GREEN}}Installed:{{RESET}} $(_bootstrap_join "${BOOTSTRAP_INSTALLED[@]}")"
    fi
    if [ "${#BOOTSTRAP_FAILED[@]}" -gt 0 ]; then
        logc "{{RED}}Failed:{{RESET}} $(_bootstrap_join "${BOOTSTRAP_FAILED[@]}")"
        if [ "${#BOOTSTRAP_SSH_DIAGNOSTICS[@]}" -gt 0 ]; then
            printf '%s\n' "${BOOTSTRAP_SSH_DIAGNOSTICS[@]}" | sed 's/^/    /' >&2
        fi
    fi
    if [ "${#BOOTSTRAP_TODO[@]}" -gt 0 ]; then
        local item
        logc "    {{BOLD}}{{YELLOW}}TODO:{{RESET}}\n"
        for item in "${BOOTSTRAP_TODO[@]}"; do
            logc "    - $(_bootstrap_highlight_paths "${item}")"
        done
    fi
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
