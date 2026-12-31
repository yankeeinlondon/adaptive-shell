#!/usr/bin/env bash
# Step 10 of the host bootstrap: post-quantum SSH keys, with RSA 4096 as the
# fallback. `utils/bootstrap.sh` sources this file; the step runs in its Bash
# child process and reports through the helpers defined there.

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

# ---------------------------------------------------------------------------
# Report lines
# ---------------------------------------------------------------------------

# _ssh_line <mark> <indent> <text>
#
# Prints one line of the step's report: the mark at the given indent, then the
# text wrapped to 80 columns. A parenthetical in the text is set in italics.
function _ssh_line() {
    local -r mark="${1}" indent="${2}"
    local pad text
    pad="$(printf '%*s' "${indent}" '')"
    text="$(printf '%s\n' "${3}" | sed -E 's/(^| )\(([^()]*)\)/\1{{ITALIC}}(\2){{NO_ITALIC}}/g')"
    logc "$(_bootstrap_wrap "${pad}${mark} " "${pad}  " "${text}")"
}

# _ssh_ok <text>
#
# Reports something that is done or already fine.
function _ssh_ok() { _ssh_line "{{GREEN}}✓{{RESET}}" 4 "${1}"; }

# _ssh_fail <text>
#
# Reports something that failed.
function _ssh_fail() { _ssh_line "{{RED}}✗{{RESET}}" 4 "${1}"; }

# _ssh_warn <text>
#
# Reports something that needs attention.
function _ssh_warn() { _ssh_line "{{YELLOW}}⚠{{RESET}}" 4 "${1}"; }

# _ssh_note <text>
#
# Reports a plain fact at the top level of a section.
function _ssh_note() { _ssh_line "{{DIM}}•{{RESET}}" 4 "${1}"; }

# _ssh_item <text> [depth]
#
# Prints a detail of the line above it, nested one level, or `depth` levels.
function _ssh_item() { _ssh_line "{{DIM}}•{{RESET}}" $((4 + 4 * ${2:-1})) "${1}"; }

# _ssh_text <text> [depth]
#
# Prints text under the item above it, aligned with that item's text, such as
# the contents of a line in a file the item names.
function _ssh_text() {
    local pad
    pad="$(printf '%*s' $((6 + 4 * ${2:-1})) '')"
    logc "$(_bootstrap_wrap "${pad}" "${pad}" "${1}")"
}

# _ssh_next <text> [summary text] [depth]
#
# Prints a follow-up under the line above it and lists it, or the shorter
# summary text, among the follow-ups at the end of the run.
function _ssh_next() {
    _ssh_line "{{CYAN}}→{{RESET}}" $((4 + 4 * ${3:-1})) "${1}"
    BOOTSTRAP_TODO+=("${2:-${1}}")
}

# _ssh_hint <text> [depth]
#
# Prints a follow-up that only makes sense in place, so the summary at the
# end of the run leaves it out.
function _ssh_hint() { _ssh_line "{{CYAN}}→{{RESET}}" $((4 + 4 * ${2:-1})) "${1}"; }

# _ssh_heading <title> [detail]...
#
# Starts a part of the step's report, such as "Keys" or "Outgoing".
function _ssh_heading() {
    local -r title="${1}"
    shift
    local detail=""
    while [ "$#" -gt 0 ]; do
        detail="${detail} · ${1}"
        shift
    done
    [ -z "${detail}" ] || detail="{{DIM}}${detail}{{RESET}}"
    logc "\n    {{BOLD}}${title}{{RESET}}${detail}"
}

# _ssh_tilde <path>
#
# Prints a path with the home directory written as `~`.
function _ssh_tilde() {
    case "${1}" in
        "${HOME}") printf '~\n' ;;
        "${HOME}/"*) printf '~/%s\n' "${1#"${HOME}/"}" ;;
        *) printf '%s\n' "${1}" ;;
    esac
}

# ---------------------------------------------------------------------------
# Versions and package sources
# ---------------------------------------------------------------------------

# _pq_ssh_numeric_version <version text>
#
# Prints the major.minor part of a version such as `1:10.2p1-2ubuntu3`.
function _pq_ssh_numeric_version() {
    printf '%s\n' "${1}" | sed -nE 's/^([0-9]+:)?([0-9]+)\.([0-9]+).*/\2.\3/p' | head -n 1
}

# _pq_ssh_version_at_least <version> <minimum>
#
# Returns true when a major.minor version is at least the minimum.
function _pq_ssh_version_at_least() {
    awk -v a="${1}" -v b="${2}" 'BEGIN {
        split(a, x, "."); split(b, y, ".")
        exit !((x[1] + 0 > y[1] + 0) || (x[1] + 0 == y[1] + 0 && x[2] + 0 >= y[2] + 0))
    }'
}

# _pq_ssh_client_version [ssh]
#
# Prints the major.minor OpenSSH version of the `ssh` on PATH, or of the given
# `ssh`.
function _pq_ssh_client_version() {
    local version
    version="$("${1:-ssh}" -V 2>&1 < /dev/null)" || true
    version="${version#*OpenSSH_}"
    version="${version#for_Windows_}"
    _pq_ssh_numeric_version "${version}"
}

# _pq_ssh_package_query <command> [args...]
#
# Runs a read-only package query. Tests replace it, so they never ask the
# package manager of the machine that runs them.
function _pq_ssh_package_query() {
    "$@" 2> /dev/null < /dev/null
}

# _pq_ssh_sources_name
#
# Prints a name for this host's package sources, as in "Ubuntu's sources".
function _pq_ssh_sources_name() {
    local name
    case "$(host_pkg_manager 2> /dev/null)" in
        brew) echo "Homebrew"; return 0 ;;
        port) echo "MacPorts"; return 0 ;;
        nix) echo "Nixpkgs"; return 0 ;;
    esac
    name="$(distro 2> /dev/null)" || name=""
    case "${name}" in
        "") echo "this host" ;;
        arch*) echo "Arch" ;;
        *)
            name="${name%%/*}"
            printf '%s%s\n' "$(printf '%s' "${name:0:1}" | tr '[:lower:]' '[:upper:]')" "${name:1}"
            ;;
    esac
}

# _pq_ssh_offered_version
#
# Prints the major.minor version of OpenSSH that the package sources offer, or
# nothing when that cannot be told without changing the host. Debian 13 gets
# OpenSSH from backports, which may not be enabled yet, so it is not asked.
function _pq_ssh_offered_version() {
    local version=""
    case "$(host_pkg_manager 2> /dev/null)" in
        apt)
            _pq_ssh_backports_suite > /dev/null && return 0
            version="$(_pq_ssh_package_query env LC_ALL=C apt-cache policy openssh-client | sed -n 's/^ *Candidate: *//p')"
            [ "${version}" != "(none)" ] || version=""
            ;;
        pacman) version="$(_pq_ssh_package_query env LC_ALL=C pacman -Si openssh | sed -n 's/^Version *: *//p')" ;;
        dnf | yum) version="$(_pq_ssh_package_query dnf -q repoquery --latest-limit 1 --qf '%{version}' openssh-clients)" ;;
        apk) version="$(_pq_ssh_package_query apk policy openssh-client | sed -n '2s/^ *\([^:]*\):.*/\1/p')" ;;
        brew) version="$(_pq_ssh_package_query brew info openssh | sed -nE '1s/.*stable ([^ ,]+).*/\1/p')" ;;
    esac
    _pq_ssh_numeric_version "${version}"
}

# _pq_ssh_upgrade_changes
#
# Prints the packages the OpenSSH upgrade would change, one per line, or fails
# when the package manager cannot tell beforehand. On Arch the upgrade is a
# full system upgrade, so these are all the outdated packages.
function _pq_ssh_upgrade_changes() {
    case "$(host_pkg_manager 2> /dev/null)" in
        apt)
            local -a packages=(openssh-client)
            _pq_ssh_sshd > /dev/null && packages+=(openssh-server)
            _pq_ssh_package_query env LC_ALL=C apt-get -s install --no-remove "${packages[@]}" | sed -n 's/^Inst \([^ ]*\).*/\1/p'
            ;;
        pacman)
            has_command "checkupdates" || return 1
            _pq_ssh_package_query checkupdates | awk '{ print $1 }'
            ;;
        *) return 1 ;;
    esac
}

# _pq_ssh_only_openssh <package>...
#
# Returns true when every package is part of OpenSSH.
function _pq_ssh_only_openssh() {
    local package
    for package in "$@"; do
        case "${package}" in
            openssh | openssh-* | ssh) ;;
            *) return 1 ;;
        esac
    done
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

# _pq_ssh_can_upgrade
#
# Returns true when the bootstrap can upgrade OpenSSH by itself. Git for
# Windows owns its bundled OpenSSH, and replacing Git while Git Bash runs can
# break it.
function _pq_ssh_can_upgrade() {
    is_windows && return 1
    case "$(host_pkg_manager 2> /dev/null)" in
        apt | apk | dnf | yum | pacman | brew | port | zypper | nix) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Upgrading OpenSSH
# ---------------------------------------------------------------------------

# _pq_ssh_log_file
#
# Prints the log that keeps the package manager's output of an upgrade.
function _pq_ssh_log_file() {
    printf '%s\n' "$(adaptive_editor_install_dir)/logs/openssh-upgrade.log"
}

# _pq_ssh_sleep <seconds>
#
# Waits. Tests replace it.
function _pq_ssh_sleep() { sleep "${1}"; }

# _pq_ssh_logged <command> [args...]
#
# Runs a command as root with its output appended to the upgrade log.
function _pq_ssh_logged() {
    local -r log="$(_pq_ssh_log_file)"
    mkdir -p "${log%/*}" 2> /dev/null || true
    _bootstrap_privileged "$@" >> "${log}" 2>&1
}

# _pq_ssh_apt <args>...
#
# Runs apt-get as root with its output in the upgrade log. While another
# program holds apt's lock, as automatic updates often do, it waits for up to
# two minutes before giving up.
function _pq_ssh_apt() {
    local -r log="$(_pq_ssh_log_file)"
    local waited=0 rc start holder
    while true; do
        start="$( (wc -l < "${log}") 2> /dev/null || echo 0)"
        rc=0
        _pq_ssh_logged env DEBIAN_FRONTEND=noninteractive apt-get "$@" < /dev/null || rc=$?
        [ "${rc}" -ne 0 ] || return 0
        holder="$(tail -n "+$((start + 1))" "${log}" 2> /dev/null \
            | sed -n 's/.*held by process \([0-9]*\) (\([^)]*\)).*/\2 (process \1)/p' | head -n 1)"
        if [ -z "${holder}" ] || [ "${waited}" -ge 120 ]; then
            return "${rc}"
        fi
        [ "${waited}" -gt 0 ] || _ssh_item "waiting for ${holder} to finish…"
        _pq_ssh_sleep 5
        waited=$((waited + 5))
    done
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
            _ssh_item "enabling ${suite} for a newer OpenSSH"
            printf '%s\n' "Types: deb" "URIs: https://deb.debian.org/debian" "Suites: ${suite}" "Components: main" \
                "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg" \
                | _bootstrap_privileged tee "${apt_dir}/sources.list.d/adaptive-${suite}.sources" > /dev/null || return 1
        fi
        target=(-t "${suite}")
    fi

    # An earlier step may have refreshed the index before backports existed
    _pq_ssh_apt update || return 1
    # --no-remove and --force-confold keep a remote host reachable: never drop
    # a package to satisfy the upgrade or replace a customized sshd_config.
    _pq_ssh_apt install -y --no-remove -o Dpkg::Options::=--force-confold ${target[@]+"${target[@]}"} "${packages[@]}"
}

# _pq_ssh_install_openssh
#
# Installs the newest OpenSSH the package sources offer, with the package
# manager's output in the upgrade log.
function _pq_ssh_install_openssh() {
    local -r log="$(_pq_ssh_log_file)"
    local mgr
    mgr="$(host_pkg_manager)" || mgr=""
    mkdir -p "${log%/*}" 2> /dev/null || true
    case "${mgr}" in
        apt) _pq_ssh_apt_upgrade ;;
        pacman) _pq_ssh_logged pacman -Syu --noconfirm ;;
        apk)
            local pkg="openssh-client"
            _pq_ssh_sshd > /dev/null && pkg="openssh"
            _pq_ssh_logged apk add --upgrade "${pkg}"
            ;;
        dnf | yum)
            { pm_install "${mgr}" openssh-clients && {
                ! _pq_ssh_sshd > /dev/null || pm_install "${mgr}" openssh-server
            }; } >> "${log}" 2>&1
            ;;
        brew | port | zypper | nix) pm_install "${mgr}" openssh >> "${log}" 2>&1 ;;
        *) return 1 ;;
    esac
}

# _pq_ssh_upgrade_failure <log lines before the upgrade>
#
# Reports why the upgrade failed, from what it wrote to the log.
function _pq_ssh_upgrade_failure() {
    local -r log="$(_pq_ssh_log_file)"
    local output reason line
    local -a details=()
    output="$(tail -n "+$((${1:-0} + 1))" "${log}" 2> /dev/null)" || output=""
    if grep -q 'Could not get lock' <<< "${output}"; then
        reason="another program is using apt"
        details+=("$(grep -m 1 'Could not get lock' <<< "${output}" | sed 's/^E: //')")
    elif grep -qi 'incorrect password attempt\|a password is required\|is not in the sudoers' <<< "${output}"; then
        reason="the upgrade needs root access, and sudo refused it"
        details+=("$(grep -im 1 'incorrect password attempt\|a password is required\|is not in the sudoers' <<< "${output}" | sed 's/^sudo: //')")
    elif grep -q '^E: ' <<< "${output}"; then
        reason="$(host_pkg_manager) reported an error"
        while IFS= read -r line; do
            details+=("${line#E: }")
        done <<< "$(grep '^E: ' <<< "${output}" | head -n 2)"
    else
        reason="$(host_pkg_manager || echo "the package manager") reported an error"
        while IFS= read -r line; do
            [ -z "${line}" ] || details+=("${line}")
        done <<< "$(grep -v '^[[:space:]]*$' <<< "${output}" | tail -n 2)"
    fi
    _ssh_fail "the upgrade failed: ${reason}"
    for line in ${details[@]+"${details[@]}"}; do
        [ -z "${line}" ] || _ssh_item "${line}"
    done
    _ssh_item "log: $(_ssh_tilde "${log}")"
    if [ "${reason}" = "another program is using apt" ]; then
        _ssh_next "rerun adaptive_bootstrap once it finishes"
    else
        _ssh_next "fix that, then rerun adaptive_bootstrap"
    fi
}

# _pq_ssh_upgrade
#
# Upgrades OpenSSH and reports the outcome. Returns 0 when the result supports
# post-quantum keys, 2 when the package sources still offer an older version,
# and 1 when the upgrade failed.
function _pq_ssh_upgrade() {
    local -r log="$(_pq_ssh_log_file)" before="$(_pq_ssh_client_version)" note="${1:-}"
    local start
    start="$( (wc -l < "${log}") 2> /dev/null || echo 0)"
    if ! _pq_ssh_install_openssh; then
        _pq_ssh_upgrade_failure "${start}"
        BOOTSTRAP_FAILED+=("couldn't upgrade OpenSSH")
        return 1
    fi
    _bootstrap_refresh_path
    hash -r
    # The upgrade often lands behind the system's own copy, as Homebrew's
    # does behind Apple's /usr/bin on macOS
    bootstrap_pq_ssh_precedence || return 1
    if ! pq_ssh_supported; then
        _ssh_warn "$(host_pkg_manager) installed OpenSSH $(_pq_ssh_client_version), still without post-quantum keys"
        _ssh_next "rerun adaptive_bootstrap once $(_pq_ssh_sources_name)'s sources offer OpenSSH 10.6"
        return 2
    fi
    _ssh_ok "upgraded OpenSSH ${before:+${before} → }$(_pq_ssh_client_version)${note:+ (${note})}"
    BOOTSTRAP_INSTALLED+=("upgraded OpenSSH to $(_pq_ssh_client_version)")
    _pq_ssh_check_config ssh || return 1
}

# ---------------------------------------------------------------------------
# The SSH client configuration
# ---------------------------------------------------------------------------

# _pq_ssh_config_backup_dir
#
# Prints a new directory for backups of the SSH config, outside the reach of
# `Include` patterns in ~/.ssh.
function _pq_ssh_config_backup_dir() {
    local -r dir="$(adaptive_editor_install_dir)/ssh/config-backups/$(date +%Y%m%d-%H%M%S)"
    (umask 077 && mkdir -p "${dir}") || return 1
    printf '%s\n' "${dir}"
}

# _pq_ssh_fix_usekeychain <ssh> <diagnostic>
#
# Adds `IgnoreUnknown UseKeychain` to the top of the config file that a
# standard OpenSSH rejected for Apple's `UseKeychain` option, and checks the
# config again.
function _pq_ssh_fix_usekeychain() {
    local -r ssh_cmd="${1}" diagnostic="${2}"
    local file line backups staged
    file="$(sed -n 's/^\(.*\): line \([0-9]*\): Bad configuration option: usekeychain.*/\1/Ip' <<< "${diagnostic}" | head -n 1)"
    line="$(sed -n 's/^.*: line \([0-9]*\): Bad configuration option: usekeychain.*/\1/Ip' <<< "${diagnostic}" | head -n 1)"
    [ -n "${file}" ] && [ -f "${file}" ] && [ -w "${file}" ] || return 1
    _ssh_warn "OpenSSH $(_pq_ssh_client_version "${ssh_cmd}") rejected $(_ssh_tilde "${file}")"
    _ssh_item "line ${line}: Bad configuration option: usekeychain"
    _ssh_item "UseKeychain is an Apple-only option"
    backups="$(_pq_ssh_config_backup_dir)" || return 1
    staged="$(mktemp)" || return 1
    { printf 'IgnoreUnknown UseKeychain\n'; cat "${file}"; } > "${staged}"
    if ! _bootstrap_exec cp -p "${file}" "${backups}/${file##*/}" || ! _bootstrap_exec cp "${staged}" "${file}"; then
        rm -f "${staged}"
        return 1
    fi
    rm -f "${staged}"
    _ssh_ok "added \"IgnoreUnknown UseKeychain\" to the top of $(_ssh_tilde "${file}")"
    _ssh_item "backup: $(_ssh_tilde "${backups}")"
    BOOTSTRAP_INSTALLED+=("added IgnoreUnknown UseKeychain to $(_ssh_tilde "${file}")")
    if "${ssh_cmd}" -G -T -- git@github.com > /dev/null 2>&1 < /dev/null; then
        _ssh_ok "OpenSSH $(_pq_ssh_client_version "${ssh_cmd}") accepts the config"
        return 0
    fi
    return 1
}

# _pq_ssh_check_config <ssh>
#
# Checks that an `ssh` can read the client configuration, without opening a
# connection. Fixes Apple's `UseKeychain` for a standard OpenSSH, and reports
# anything else with OpenSSH's own diagnostic.
function _pq_ssh_check_config() {
    local diagnostic line
    if diagnostic="$("$1" -G -T -- git@github.com 2>&1 > /dev/null < /dev/null)"; then
        return 0
    fi
    if grep -qi 'bad configuration option: usekeychain' <<< "${diagnostic}" \
        && _pq_ssh_fix_usekeychain "$1" "${diagnostic}"; then
        return 0
    fi
    _ssh_fail "ssh can't read your SSH config"
    while IFS= read -r line; do
        [ -z "${line}" ] || _ssh_item "${line}"
    done <<< "$(grep -v '^[[:space:]]*$' <<< "${diagnostic}" | head -n 3)"
    _ssh_next "fix that, then rerun adaptive_bootstrap" "fix the SSH config shown above, then rerun adaptive_bootstrap"
    BOOTSTRAP_FAILED+=("couldn't read the SSH config")
    return 1
}

# _pq_ssh_copy_label <dir>
#
# Prints who provides the OpenSSH in a directory, as in "Homebrew's ", or
# nothing when that is not known.
function _pq_ssh_copy_label() {
    case "${1}" in
        /opt/homebrew/* | /usr/local/opt/* | /usr/local/Cellar/* | /home/linuxbrew/*) echo "Homebrew's " ;;
        /opt/local/*) echo "MacPorts' " ;;
        /usr/bin | /bin)
            if is_mac; then
                echo "Apple's "
            elif is_windows; then
                echo "Git for Windows' "
            fi
            ;;
        /usr/local/bin) is_mac && echo "Homebrew's " ;;
    esac
    return 0
}

# bootstrap_pq_ssh_precedence
#
# Checks that the OpenSSH tools found first on PATH are a build that supports
# post-quantum keys, when one is installed anywhere, and otherwise links that
# build into Adaptive's SSH directory at the front of PATH. On Windows, git is
# pointed at it as well. Returns non-zero only when that failed.
function bootstrap_pq_ssh_precedence() {
    local dir shadowed tool active active_dir version count=0 tools=""
    local ssh_shadowed=0
    dir="$(_pq_ssh_capable_dir)" || return 0
    shadowed="$(_pq_ssh_shadowed "${dir}")"
    [ -n "${shadowed}" ] || return 0
    version="$(_pq_ssh_client_version "${dir}/ssh")"

    while IFS=$'\t' read -r tool active; do
        [ -n "${tool}" ] || continue
        count=$((count + 1))
        tools="${tools:+${tools}, }${tool}"
        if [ "${tool}" = ssh ]; then
            ssh_shadowed=1
            active_dir="${active%/*}"
        fi
    done <<< "${shadowed}"

    if [ "${ssh_shadowed}" -eq 1 ]; then
        local active_version
        active_version="$(_pq_ssh_client_version "$(type -P ssh)")"
        _ssh_warn "ssh runs $(_pq_ssh_copy_label "${active_dir}")OpenSSH ${active_version:-of another version}, but $(_pq_ssh_copy_label "${dir}")${version} is installed"
        if is_windows; then
            _ssh_item "${dir}"
        else
            _ssh_item "${active_dir} comes before ${dir} on PATH"
        fi
    else
        local first="${tools%%,*}" rest
        rest=$((count - 1))
        _ssh_warn "ssh is OpenSSH ${version}, but ${first}$([ "${rest}" -gt 0 ] && printf ' and %s more' "${rest}") run$([ "${count}" -eq 1 ] && printf 's') another version"
        _ssh_item "the others come from ${dir}"
    fi

    _pq_ssh_check_config "${dir}/ssh" || {
        _ssh_item "so the older copy stays first"
        return 1
    }
    if _pq_ssh_link_tools "${dir}" && [ -z "$(_pq_ssh_shadowed "${dir}")" ]; then
        if [ "${ssh_shadowed}" -eq 1 ]; then
            _ssh_ok "$(_pq_ssh_copy_label "${dir}")OpenSSH ${version} now runs first$(is_windows && printf ' in Git Bash')"
        else
            _ssh_ok "all of OpenSSH ${version} now runs first"
        fi
        _ssh_item "linked into $(_ssh_tilde "$(adaptive_ssh_shim_dir)"), first on PATH"
        BOOTSTRAP_INSTALLED+=("linked OpenSSH ${version} ahead of the older copy on PATH")
        is_windows && _pq_ssh_point_git "${dir}"
        return 0
    fi
    _ssh_fail "$(type -P ssh) still runs first: couldn't link ${version} into"
    _ssh_item "$(_ssh_tilde "$(adaptive_ssh_shim_dir)")"
    BOOTSTRAP_FAILED+=("couldn't put OpenSSH ${version} first on PATH")
    return 1
}

# _pq_ssh_point_git <dir>
#
# Points git's `core.sshCommand` at the `ssh` in a directory. Git for Windows
# otherwise runs the OpenSSH it bundles.
function _pq_ssh_point_git() {
    local program="${1}/ssh.exe"
    [ -e "${program}" ] || program="${1}/ssh"
    program="$(cygpath -m "${program}" 2> /dev/null || printf '%s' "${program}")"
    if _bootstrap_exec git config --global core.sshCommand "${program}"; then
        _ssh_ok "git uses it too"
        _ssh_item "core.sshCommand = ${program}"
        BOOTSTRAP_INSTALLED+=("set git's core.sshCommand to OpenSSH $(_pq_ssh_client_version "${1}/ssh")")
    else
        _ssh_fail "couldn't point git at it"
        _ssh_next "run git config --global core.sshCommand \"${program}\""
        BOOTSTRAP_FAILED+=("couldn't set git's core.sshCommand")
    fi
}

# bootstrap_pq_ssh_side_channels
#
# Warns about SSH clients that are used without going through PATH: the one
# git is configured to run, and the SSH agent macOS starts.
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
                _ssh_warn "git runs ${program} (from ${setting}), which has no post-quantum keys"
                _ssh_next "point ${setting} at an ssh with post-quantum keys"
            fi
            # Git only uses the first of these that is set
            break
        done
    fi

    if is_mac && [[ "${SSH_AUTH_SOCK:-}" == */com.apple.launchd.*/Listeners ]] \
        && pq_ssh_supported && ! _pq_ssh_dir_supported /usr/bin; then
        _ssh_warn "macOS starts Apple's ssh-agent, which can't hold post-quantum keys"
        _ssh_next "start the newer agent at login: eval \"\$(ssh-agent -s)\""
    fi
}

# ---------------------------------------------------------------------------
# Keys in ~/.ssh
# ---------------------------------------------------------------------------

# _ssh_key_bits <key>
#
# Prints the size of an SSH key in bits, or 0 when it cannot be read.
function _ssh_key_bits() {
    local info
    info="$(ssh-keygen -lf "${1:?key missing in call to _ssh_key_bits}" 2> /dev/null < /dev/null)" || info=""
    info="${info%% *}"
    echo "${info:-0}"
}

# _pq_ssh_key_usable
#
# Returns true when ~/.ssh/id_mldsa44_ed25519 exists with its public key and
# this OpenSSH can use it, which rules out the experimental type of OpenSSH
# 10.4 and 10.5.
function _pq_ssh_key_usable() {
    local -r key="${HOME}/.ssh/id_mldsa44_ed25519"
    [ -r "${key}" ] && pq_ssh_supported && _pq_ssh_key_type "${key}" > /dev/null 2>&1
}

# _pq_ssh_rsa_ready
#
# Returns true when ~/.ssh/id_rsa exists with its public key and has at least
# 4096 bits, which makes it the accepted fallback for the post-quantum key.
function _pq_ssh_rsa_ready() {
    local -r key="${HOME}/.ssh/id_rsa"
    [ -r "${key}.pub" ] && [ "$(_ssh_key_bits "${key}")" -ge 4096 ]
}

# _ssh_rename_key <from> <to>
#
# Renames a private key along with its public key and certificate. Prints
# the error of a rename that failed.
function _ssh_rename_key() {
    local -r from="${1:?source missing in call to _ssh_rename_key}"
    local -r to="${2:?target missing in call to _ssh_rename_key}"
    local suffix
    for suffix in "" .pub -cert.pub; do
        [ -e "${from}${suffix}" ] || continue
        _bootstrap_exec mv "${from}${suffix}" "${to}${suffix}" 2>&1 > /dev/null || return 1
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
# Prints the default identities that the post-quantum and RSA 4096 keys
# replace: the elliptic-curve keys and the obsolete DSA key. Hardware-backed
# `_sk` keys and keys under other names are not listed.
function _pq_ssh_superseded_keys() {
    local key
    for key in "${HOME}/.ssh/id_dsa" "${HOME}/.ssh/id_ecdsa" "${HOME}/.ssh/id_ed25519"; do
        if [ -e "${key}" ] || [ -e "${key}.pub" ]; then
            printf '%s\n' "${key}"
        fi
    done
}

# _pq_ssh_other_keys
#
# Prints the names of the private keys in ~/.ssh that the bootstrap leaves
# alone: keys under other names and hardware-backed `_sk` keys.
function _pq_ssh_other_keys() {
    local file name
    for file in "${HOME}/.ssh/"*; do
        [ -f "${file}" ] || continue
        name="${file##*/}"
        case "${name}" in
            *.pub | id_rsa | id_mldsa44_ed25519 | id_dsa | id_ecdsa | id_ed25519 | *_old | *_old[0-9]*) continue ;;
        esac
        _ssh_is_private_key "${file}" && printf '%s\n' "${name}"
    done
    return 0
}

# _pq_ssh_archive_key <key> <reason>
#
# Archives a key pair under its next free `_old` name and reports it.
function _pq_ssh_archive_key() {
    local -r key="${1:?key missing in call to _pq_ssh_archive_key}" reason="${2:-}"
    local old note error
    old="$(_pq_ssh_archive_name "${key}")"
    note="${reason}"
    [ "${old}" = "${key}_old" ] || note="${key##*/}_old was taken"
    if error="$(_ssh_rename_key "${key}" "${old}")"; then
        _ssh_ok "archived {{BOLD}}${key##*/}{{RESET}} → ${old##*/}${note:+ (${note})}"
        BOOTSTRAP_INSTALLED+=("archived ${key##*/} → ${old##*/}")
        return 0
    fi
    _ssh_fail "couldn't archive {{BOLD}}${key##*/}{{RESET}}${error:+ (${error%%$'\n'*})}"
    _ssh_item "it stays in use"
    _ssh_next "check the permissions of ~/.ssh, then rerun adaptive_bootstrap"
    BOOTSTRAP_FAILED+=("couldn't archive ${key##*/}")
    return 1
}

# _pq_ssh_retire_old_keys <reason> [key]...
#
# Archives the elliptic-curve and DSA keys once a stronger key can take over:
# the post-quantum key, or the RSA 4096 key while OpenSSH cannot use one.
# Returns true when a key was archived.
function _pq_ssh_retire_old_keys() {
    local -r reason="${1}"
    shift
    [ "$#" -gt 0 ] || return 1
    local key archived=1
    if ! _pq_ssh_key_usable && ! _pq_ssh_rsa_ready; then
        for key in "$@"; do
            _ssh_warn "kept {{BOLD}}${key##*/}{{RESET}}, since no RSA 4096 or post-quantum key replaces it"
        done
        return 1
    fi
    for key in "$@"; do
        _pq_ssh_archive_key "${key}" "${reason}" && archived=0
    done
    return "${archived}"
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
    local file
    local -a others=()
    _bootstrap_exec rm -f "${dir}/id_rsa" "${dir}/id_rsa.pub" "${dir}/verified" || true
    for file in "${dir}"/* "${dir}"/.[!.]*; do
        [ -e "${file}" ] && others+=("${file##*/}")
    done
    if [ "${#others[@]}" -eq 0 ] && _bootstrap_exec rmdir "${dir}"; then
        _ssh_ok "removed $(_ssh_tilde "${dir}") (left by an earlier bootstrap)"
        BOOTSTRAP_INSTALLED+=("removed $(_ssh_tilde "${dir}")")
        return 0
    fi
    _ssh_ok "removed the staged RSA key from $(_ssh_tilde "${dir}")"
    if [ "${#others[@]}" -gt 0 ]; then
        _ssh_warn "kept the folder, which holds files the bootstrap didn't write"
        _ssh_item "$(_bootstrap_join "${others[@]}")"
    else
        _ssh_fail "couldn't remove the folder $(_ssh_tilde "${dir}")"
        BOOTSTRAP_FAILED+=("couldn't remove $(_ssh_tilde "${dir}")")
        return 1
    fi
}

# _pq_ssh_create_key <path> <label> <ssh-keygen args...>
#
# Creates a key pair and reports it. ssh-keygen asks for the passphrase.
function _pq_ssh_create_key() {
    local -r key="${1:?path missing in call to _pq_ssh_create_key}" label="${2:-}"
    shift 2
    local errors
    if [ ! -d "${HOME}/.ssh" ]; then
        mkdir -p "${HOME}/.ssh" && chmod 700 "${HOME}/.ssh"
    fi
    _ssh_note "passphrase for the new {{BOLD}}${key##*/}{{RESET}} (empty for none; ssh-agent can remember it so you type it once per session)"
    errors="$(mktemp)" || errors=/dev/null
    if _bootstrap_exec ssh-keygen -q "$@" -f "${key}" 2> "${errors}"; then
        [ "${errors}" = /dev/null ] || rm -f "${errors}"
        _ssh_ok "created {{BOLD}}${key##*/}{{RESET}}${label:+ (${label})}"
        BOOTSTRAP_INSTALLED+=("created ${key##*/}${label:+ (${label})}")
        return 0
    fi
    local error=""
    [ "${errors}" = /dev/null ] || { error="$(head -n 1 "${errors}")"; rm -f "${errors}"; }
    _ssh_fail "couldn't create {{BOLD}}${key##*/}{{RESET}}${error:+ (${error})}"
    BOOTSTRAP_FAILED+=("couldn't create ${key##*/}")
    return 1
}

# _pq_ssh_create_rsa_key
#
# Creates an RSA 4096 key at `id_rsa`. A smaller existing key is archived
# first, and restored if the new key cannot be created.
function _pq_ssh_create_rsa_key() {
    local -r key="${HOME}/.ssh/id_rsa"
    local old="" bits
    if [ -e "${key}" ] || [ -e "${key}.pub" ]; then
        bits="$(_ssh_key_bits "${key}")"
        old="$(_pq_ssh_archive_name "${key}")"
        _pq_ssh_archive_key "${key}" "RSA ${bits}" || return 1
    fi

    if ! _pq_ssh_create_key "${key}" "RSA 4096" -t rsa -b 4096; then
        if [ -n "${old}" ] && [ ! -e "${key}" ] && _ssh_rename_key "${old}" "${key}" > /dev/null; then
            _ssh_ok "restored {{BOLD}}id_rsa{{RESET}} (RSA ${bits})"
        fi
        return 1
    fi
}

# _pq_ssh_rsa_state
#
# Prints `missing`, `small` or `ready` for ~/.ssh/id_rsa.
function _pq_ssh_rsa_state() {
    local -r key="${HOME}/.ssh/id_rsa"
    if [ ! -e "${key}" ] && [ ! -e "${key}.pub" ]; then
        echo missing
    elif [ "$(_ssh_key_bits "${key}")" -lt 4096 ]; then
        echo small
    else
        echo ready
    fi
}

# ---------------------------------------------------------------------------
# The SSH server
# ---------------------------------------------------------------------------

# _pq_ssh_sshd_lines
#
# Prints the lines of the SSH server's configuration in the order sshd reads
# them, as `file<TAB>line number<TAB>text`, following `Include`. Comments and
# blank lines are left out. Files only root may read are read through sudo.
function _pq_ssh_sshd_lines() {
    local -r dir="${ADAPTIVE_SSH_DIR:-/etc/ssh}"
    _pq_ssh_sshd_file_lines "${dir}/sshd_config" "${dir}" 0
}

# _pq_ssh_sshd_file_lines <file> <dir> <depth>
#
# Prints the lines of one sshd configuration file for `_pq_ssh_sshd_lines`.
function _pq_ssh_sshd_file_lines() {
    local -r file="${1}" dir="${2}" depth="${3}"
    local content number=0 line keyword rest item
    [ -e "${file}" ] && [ "${depth}" -lt 8 ] || return 0
    if [ -r "${file}" ]; then
        content="$(cat "${file}")"
    else
        # Fedora only lets root read these
        content="$(_bootstrap_privileged cat "${file}" 2> /dev/null)" || return 0
    fi
    while IFS= read -r line || [ -n "${line}" ]; do
        number=$((number + 1))
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        case "${line}" in '' | '#'*) continue ;; esac
        printf '%s\t%s\t%s\n' "${file}" "${number}" "${line}"
        keyword="${line%%[[:space:]=]*}"
        case "${keyword}" in
            [Ii][Nn][Cc][Ll][Uu][Dd][Ee])
                rest="${line#"${keyword}"}"
                rest="${rest#"${rest%%[![:space:]=]*}"}"
                for item in ${rest}; do
                    case "${item}" in /*) ;; *) item="${dir}/${item}" ;; esac
                    for item in ${item}; do
                        _pq_ssh_sshd_file_lines "${item}" "${dir}" $((depth + 1))
                    done
                done
                ;;
        esac
    done <<< "${content}"
}

# _pq_ssh_sshd_experimental_lines
#
# Prints the lines of the SSH server's configuration that name the
# experimental key type, as `_pq_ssh_sshd_lines` does. OpenSSH 10.6 does not
# know that name, and sshd refuses to start on a name it does not know.
function _pq_ssh_sshd_experimental_lines() {
    _pq_ssh_sshd_lines | awk -F'\t' '$3 ~ /ssh-mldsa44-ed25519@openssh[.]com/'
}

# _pq_ssh_sshd_names_experimental
#
# Returns true when the SSH server's settings name the experimental key type.
function _pq_ssh_sshd_names_experimental() {
    [ -n "$(_pq_ssh_sshd_experimental_lines)" ]
}

# _pq_ssh_sshd_backup_dir
#
# Prints a new directory for backups of the SSH server's settings.
function _pq_ssh_sshd_backup_dir() {
    local -r dir="$(adaptive_editor_install_dir)/ssh/sshd-backups/$(date +%Y%m%d-%H%M%S)"
    (umask 077 && mkdir -p "${dir}") || return 1
    printf '%s\n' "${dir}"
}

# _pq_ssh_edit_root_file <file> <backup dir> <line number> <new text or empty to remove>
#
# Replaces one line of a file root owns, after copying the file into the backup
# directory. The edited file keeps its owner and mode.
function _pq_ssh_edit_root_file() {
    local -r file="${1}" backups="${2}" number="${3}" text="${4}"
    local staged
    staged="$(mktemp)" || return 1
    _bootstrap_privileged cat "${file}" 2> /dev/null | TEXT="${text}" awk -v n="${number}" '
        NR == n { if (ENVIRON["TEXT"] != "") print ENVIRON["TEXT"]; next }
        { print }
    ' > "${staged}"
    if [ ! -e "${backups}/${file##*/}" ]; then
        _bootstrap_privileged cp -p "${file}" "${backups}/${file##*/}" || { rm -f "${staged}"; return 1; }
    fi
    _bootstrap_privileged cp "${staged}" "${file}"
    local rc=$?
    rm -f "${staged}"
    return "${rc}"
}

# _pq_ssh_restore_root_files <backup dir> <file>...
#
# Puts back the files saved in a backup directory.
function _pq_ssh_restore_root_files() {
    local -r backups="${1}"
    shift
    local file
    for file in "$@"; do
        [ -e "${backups}/${file##*/}" ] || continue
        _bootstrap_privileged cp "${backups}/${file##*/}" "${file}"
    done
}

# _pq_ssh_sshd_test <sshd>
#
# Checks the SSH server's configuration the way its service runs it.
function _pq_ssh_sshd_test() {
    local -a check=("${1}" -t)
    local word
    while IFS= read -r word; do
        [ -z "${word}" ] || check+=("${word}")
    done <<< "$(_pq_ssh_sshd_args)"
    _bootstrap_privileged "${check[@]}" 2>&1
}

# _pq_ssh_remove_experimental_settings <sshd> <backup dir>
#
# Removes the experimental key type from the server's settings before an
# upgrade, keeping the rest of each setting. A setting left empty is dropped.
# The old server must accept the result; otherwise the files are restored.
function _pq_ssh_remove_experimental_settings() {
    local -r sshd="${1}" backups="${2}"
    local file number text keyword value item kept new
    local -a files=()
    while IFS=$'\t' read -r file number text; do
        [ -n "${file}" ] || continue
        keyword="${text%%[[:space:]=]*}"
        value="${text#"${keyword}"}"
        value="${value#"${value%%[![:space:]=]*}"}"
        kept=""
        local prefix=""
        case "${value}" in [+^-]*) prefix="${value:0:1}"; value="${value:1}" ;; esac
        local IFS=','
        for item in ${value}; do
            [ "${item}" = 'ssh-mldsa44-ed25519@openssh.com' ] && continue
            kept="${kept:+${kept},}${item}"
        done
        unset IFS
        new=""
        [ -z "${kept}" ] || new="${keyword} ${prefix}${kept}"
        _pq_ssh_edit_root_file "${file}" "${backups}" "${number}" "${new}" || return 1
        _ssh_ok "removed ssh-mldsa44-ed25519@openssh.com from ${file##*/}:${number}"
        files+=("${file}")
    done <<< "$(_pq_ssh_sshd_experimental_lines)"
    _ssh_item "backup: $(_ssh_tilde "${backups}")"
    if ! _pq_ssh_sshd_test "${sshd}" > /dev/null; then
        _pq_ssh_restore_root_files "${backups}" "${files[@]}"
        _ssh_warn "kept OpenSSH $(_pq_ssh_client_version): sshd $(_pq_ssh_client_version) rejected the edited setting"
        _ssh_item "the setting was restored from its backup"
        return 1
    fi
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

# _pq_ssh_service_file
#
# Prints the systemd file that sets the SSH service's command line.
function _pq_ssh_service_file() {
    local unit value file
    for unit in ssh sshd; do
        value="$(systemctl show -p DropInPaths --value "${unit}.service" 2> /dev/null)" || continue
        for file in ${value}; do
            grep -qs '^ExecStart=.*-h' "${file}" && { printf '%s\n' "${file}"; return 0; }
        done
        value="$(systemctl show -p FragmentPath --value "${unit}.service" 2> /dev/null)" || continue
        [ -n "${value}" ] && { printf '%s\n' "${value}"; return 0; }
    done
    return 1
}

# _pq_ssh_sshd_version <sshd>
#
# Prints the major.minor OpenSSH version of an SSH server, or nothing.
function _pq_ssh_sshd_version() {
    local version
    version="$("${1}" -V 2>&1 < /dev/null)" || true
    case "${version}" in
        *OpenSSH_*) _pq_ssh_numeric_version "${version#*OpenSSH_}" ;;
        *) [ -x "${1%/*}/../bin/ssh" ] && _pq_ssh_client_version "${1%/*}/../bin/ssh" ;;
    esac
    return 0
}

# _pq_ssh_settings_exclusion <sshd -T output>
#
# Prints the configuration line that keeps post-quantum keys out of the
# server's settings, as `kind<TAB>file<TAB>line<TAB>text`, where the kind is
# `hostkey` or `algorithms`. The file and line are empty when no line could be
# found. Fails when the settings allow the keys.
function _pq_ssh_settings_exclusion() {
    local -r settings="${1}"
    local kind="" file number text keyword pattern
    if ! grep -qi '^hostkey .*mldsa44' <<< "${settings}"; then
        # HostKey lines replace the default keys, so the new key needs its own
        kind="hostkey"
        pattern='hostkey'
    elif ! grep -qiE '^pubkeyacceptedalgorithms .*ssh-mldsa44-ed25519(,|$)' <<< "${settings}"; then
        kind="algorithms"
        pattern='pubkeyacceptedalgorithms|pubkeyacceptedkeytypes'
    else
        return 1
    fi
    while IFS=$'\t' read -r file number text; do
        [ -n "${file}" ] || continue
        keyword="$(printf '%s' "${text%%[[:space:]=]*}" | tr '[:upper:]' '[:lower:]')"
        if printf '%s\n' "${keyword}" | grep -qxE "${pattern}"; then
            printf '%s\t%s\t%s\t%s\n' "${kind}" "${file}" "${number}" "${text}"
            return 0
        fi
    done <<< "$(_pq_ssh_sshd_lines)"
    printf '%s\t\t\t\n' "${kind}"
}

# _pq_ssh_allow_settings <sshd> <kind> <file> <line> <text>
#
# Changes one line of the server's settings so it allows post-quantum keys,
# checks the result and restores the file if sshd rejects it.
function _pq_ssh_allow_settings() {
    local -r sshd="${1}" kind="${2}" file="${3}" number="${4}" text="${5}"
    local backups new
    backups="$(_pq_ssh_sshd_backup_dir)" || return 1
    if [ "${kind}" = hostkey ]; then
        new="${text}"$'\n'"HostKey $(_pq_ssh_host_key)"
    else
        new="${text},ssh-mldsa44-ed25519"
    fi
    _pq_ssh_edit_root_file "${file}" "${backups}" "${number}" "${new}" || return 1
    if ! _pq_ssh_sshd_test "${sshd}" > /dev/null; then
        _pq_ssh_restore_root_files "${backups}" "${file}"
        _ssh_fail "sshd rejected the change, so ${file##*/} was restored"
        return 1
    fi
    _ssh_item "backup: $(_ssh_tilde "${backups}")"
}

# _pq_ssh_reload_sshd
#
# Reloads the SSH server so it uses its post-quantum host key, and reports the
# outcome.
function _pq_ssh_reload_sshd() {
    local -r host_key="${1}" verb="${2}"
    local unit output
    if has_command "systemctl"; then
        # Debian names the unit ssh and most others name it sshd
        for unit in ssh sshd; do
            systemctl is-active --quiet "${unit}.service" || continue
            if output="$(_bootstrap_privileged systemctl reload-or-restart "${unit}.service" 2>&1)"; then
                _ssh_ok "sshd ${verb} and was reloaded"
                _ssh_item "${host_key}"
                return 0
            fi
            _ssh_fail "couldn't reload sshd"
            [ -z "${output}" ] || _ssh_item "${output%%$'\n'*}"
            _ssh_next "see journalctl -u ${unit}.service"
            BOOTSTRAP_FAILED+=("couldn't reload sshd")
            return 1
        done
        _ssh_ok "sshd ${verb} (sshd isn't running; it will use the key when it starts)"
        return 0
    elif has_command "rc-service"; then
        if _bootstrap_privileged rc-service --ifstarted sshd reload > /dev/null 2>&1; then
            _ssh_ok "sshd ${verb} and was reloaded"
            _ssh_item "${host_key}"
            return 0
        fi
        _ssh_fail "couldn't reload sshd"
        BOOTSTRAP_FAILED+=("couldn't reload sshd")
        return 1
    fi
    _ssh_ok "sshd ${verb}"
    _ssh_next "restart sshd so it uses the key"
}

# _pq_ssh_enable_server <sshd>
#
# Gives the SSH server a post-quantum host key, replacing an experimental one,
# makes sure its settings allow the key type, and reloads it.
function _pq_ssh_enable_server() {
    local -r sshd="${1:?sshd path missing in call to _pq_ssh_enable_server}"
    local -r host_key="$(_pq_ssh_host_key)"
    local settings old suffix word verb="has a post-quantum host key" replaced=0
    local -a check=("${sshd}" -T)
    while IFS= read -r word; do
        [ -z "${word}" ] || check+=("${word}")
    done <<< "$(_pq_ssh_sshd_args)"

    if _pq_ssh_host_key_unlisted; then
        _ssh_warn "the SSH service lists its host keys itself, without a post-quantum one"
        _ssh_item "$(_pq_ssh_service_file || echo "the ssh service")"
        _ssh_next "add -h ${host_key} to its ExecStart line, then run sudo systemctl daemon-reload" \
            "add -h ${host_key} to the SSH service's ExecStart line"
        return 1
    fi

    if _pq_ssh_experimental_key "${host_key}"; then
        # The client can be newer than the server, which then still needs this key
        if ! settings="$(_bootstrap_privileged "${check[@]}" 2> /dev/null)" \
            || ! grep -qiE '^pubkeyacceptedalgorithms .*ssh-mldsa44-ed25519(,|$)' <<< "${settings}"; then
            local version
            version="$(_pq_ssh_sshd_version "${sshd}")"
            _ssh_warn "sshd is OpenSSH ${version:-of an older version}, older than ssh ($(_pq_ssh_client_version))"
            _ssh_item "the SSH service runs ${sshd}"
            _ssh_item "its experimental host key was kept, since that sshd can't use the final type"
            _ssh_next "upgrade that build to 10.6, then rerun adaptive_bootstrap" "upgrade ${sshd} to OpenSSH 10.6"
            return 1
        fi
        old="$(_pq_ssh_archive_name "${host_key}")"
        for suffix in "" .pub -cert.pub; do
            [ -e "${host_key}${suffix}" ] || continue
            _bootstrap_privileged mv "${host_key}${suffix}" "${old}${suffix}" || return 1
        done
        replaced=1
    fi

    if [ ! -e "${host_key}" ]; then
        # -A only adds the host keys that do not exist yet
        _bootstrap_privileged ssh-keygen -A > /dev/null || {
            _ssh_fail "couldn't create a post-quantum host key"
            BOOTSTRAP_FAILED+=("couldn't create a post-quantum host key")
            return 1
        }
    fi

    if ! settings="$(_bootstrap_privileged "${check[@]}" 2>&1)"; then
        _ssh_fail "sshd rejects its configuration, so it wasn't reloaded"
        local line
        while IFS= read -r line; do
            [ -z "${line}" ] || _ssh_item "${line}"
        done <<< "$(grep -v '^[[:space:]]*$' <<< "${settings}" | head -n 2)"
        _ssh_next "fix that line, then rerun adaptive_bootstrap" "fix the sshd configuration error shown above"
        BOOTSTRAP_FAILED+=("couldn't reload sshd")
        return 1
    fi
    local exclusion kind file number text
    if exclusion="$(_pq_ssh_settings_exclusion "${settings}")"; then
        kind="${exclusion%%$'\t'*}"
        exclusion="${exclusion#*$'\t'}"
        file="${exclusion%%$'\t'*}"
        exclusion="${exclusion#*$'\t'}"
        number="${exclusion%%$'\t'*}"
        text="${exclusion#*$'\t'}"
        _ssh_warn "sshd's settings leave out post-quantum keys"
        if [ -z "${file}" ]; then
            _ssh_next "allow ssh-mldsa44-ed25519 in its settings, then reload sshd" "allow ssh-mldsa44-ed25519 in sshd's settings"
            return 1
        fi
        _ssh_item "${file}:${number}"
        _ssh_text "${text}"
        local question="Add ssh-mldsa44-ed25519 to that setting and reload sshd?"
        [ "${kind}" = algorithms ] || question="Add the post-quantum host key beside that setting and reload sshd?"
        if ! confirm "${question}"; then
            _ssh_next "allow ssh-mldsa44-ed25519 in ${file}" "allow ssh-mldsa44-ed25519 in ${file}"
            return 1
        fi
        _pq_ssh_allow_settings "${sshd}" "${kind}" "${file}" "${number}" "${text}" || {
            BOOTSTRAP_FAILED+=("couldn't allow post-quantum keys in sshd's settings")
            return 1
        }
        verb="allows post-quantum keys"
    elif [ "${replaced}" -eq 1 ]; then
        verb="has a new post-quantum host key (replacing its experimental one)"
    fi

    if _pq_ssh_reload_sshd "${host_key}" "${verb}"; then
        BOOTSTRAP_INSTALLED+=("gave sshd a post-quantum host key")
        [ "${replaced}" -eq 0 ] || _ssh_item "the experimental one is kept as ${old##*/}"
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# macOS and Windows
# ---------------------------------------------------------------------------

# _pq_ssh_mac_remote_login
#
# Returns true when Remote Login, Apple's SSH server, is on.
function _pq_ssh_mac_remote_login() {
    launchctl print-disabled system 2> /dev/null | grep -qE '"com\.openssh\.sshd" => (false|enabled)'
}

# _pq_ssh_mac_newest_release
#
# Prints the newest macOS version that Software Update offers for this Mac,
# or fails when Software Update cannot be asked.
function _pq_ssh_mac_newest_release() {
    local versions
    versions="$(softwareupdate --list-full-installers 2> /dev/null < /dev/null)" || return 1
    printf '%s\n' "${versions}" | sed -n 's/.*Version: \([0-9.]*\).*/\1/p' \
        | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 | grep .
}

# _pq_ssh_mac_server_report
#
# Reports on Apple's SSH server, which only a macOS update can change.
function _pq_ssh_mac_server_report() {
    if ! _pq_ssh_mac_remote_login; then
        _ssh_ok "Remote Login is off, so no incoming logins"
        return 0
    fi
    local version current newest chip="Intel"
    version="$(_pq_ssh_client_version /usr/bin/ssh)"
    if [ -n "${version}" ] && _pq_ssh_version_at_least "${version}" 10.6; then
        _ssh_ok "sshd is Apple's OpenSSH ${version}, so incoming logins can be post-quantum"
        return 0
    fi
    _ssh_warn "sshd is Apple's OpenSSH ${version:-of an older version}, so incoming logins can't be post-quantum"
    current="$(sw_vers -productVersion 2> /dev/null)" || current=""
    [ "$(uname -m 2> /dev/null)" != arm64 ] || chip="Apple silicon"
    if ! newest="$(_pq_ssh_mac_newest_release)"; then
        _ssh_item "couldn't ask Software Update which macOS this Mac can run"
        return 0
    fi
    if [ -n "${current}" ] && [ "${newest}" != "${current}" ] \
        && _pq_ssh_version_at_least "$(_pq_ssh_numeric_version "${newest}")" "$(_pq_ssh_numeric_version "${current}")"; then
        _ssh_item "macOS ${newest} is available for this Mac (you have ${current})"
        _ssh_next "install it in System Settings › General › Software Update, then rerun adaptive_bootstrap" \
            "install macOS ${newest}, then rerun adaptive_bootstrap"
    else
        _ssh_item "${newest} is the newest macOS this ${chip} Mac can run"
        _ssh_item "incoming logins stay on RSA 4096 until Apple ships OpenSSH 10.6"
    fi
}

# _pq_ssh_git_for_windows_version
#
# Prints the version of Git for Windows, as in `2.47`.
function _pq_ssh_git_for_windows_version() {
    git --version 2> /dev/null | sed -nE 's/^git version ([0-9]+\.[0-9]+).*/\1/p'
}

# ---------------------------------------------------------------------------
# Step 10: Keys
# ---------------------------------------------------------------------------

# _pq_ssh_report_no_pq <current version> <experimental: 1|0>
#
# Reports that this OpenSSH cannot use post-quantum keys.
function _pq_ssh_report_no_pq() {
    if [ "${2}" -eq 1 ]; then
        _ssh_warn "OpenSSH ${1} only has the experimental post-quantum key type"
    else
        _ssh_warn "OpenSSH ${1:-on this host} has no post-quantum keys"
    fi
}

# _pq_ssh_plan_upgrade <sshd>
#
# Reports whether OpenSSH can be upgraded to 10.6 and, when it can, does so,
# asking first only when more than OpenSSH would change or the server's
# settings need editing. Prints nothing on stdout. Returns 0 when OpenSSH now
# supports post-quantum keys, 2 when it stays as it is, and 1 when the upgrade
# failed.
function _pq_ssh_plan_upgrade() {
    local -r sshd="${1}"
    local current offered sources experimental=0 changes="" question="" note="only the OpenSSH packages changed"
    current="$(_pq_ssh_client_version)"
    sources="$(_pq_ssh_sources_name)"
    case "${current}" in 10.4 | 10.5) experimental=1 ;; esac

    if is_windows; then
        local git_version
        git_version="$(_pq_ssh_git_for_windows_version)"
        _ssh_warn "no post-quantum keys yet: Git for Windows ${git_version:-on this host} has OpenSSH ${current:-of an older version}"
        _ssh_item "a newer Git for Windows has 10.6, but replacing Git while Git Bash runs can break this session, so it wasn't done"
        _ssh_next "close Git Bash, update Git for Windows, rerun adaptive_bootstrap" \
            "update Git for Windows to get OpenSSH 10.6, then rerun adaptive_bootstrap"
        _ssh_hint "or unpack a portable Git into"
        _ssh_item "$(_ssh_tilde "$(adaptive_editor_install_dir)/ssh/portable-git")" 2
        return 2
    fi

    _pq_ssh_report_no_pq "${current}" "${experimental}"
    if is_mac && ! has_command "brew" && ! has_command "port"; then
        _ssh_item "Homebrew can install OpenSSH 10.6, but it isn't installed"
        _ssh_next "install Homebrew, then rerun adaptive_bootstrap"
        return 2
    fi
    if ! _pq_ssh_can_upgrade; then
        _ssh_item "the bootstrap can't upgrade OpenSSH on this host"
        _ssh_next "upgrade OpenSSH to 10.6 yourself, then rerun adaptive_bootstrap"
        return 2
    fi

    offered="$(_pq_ssh_offered_version)"
    if [ -n "${offered}" ] && ! _pq_ssh_version_at_least "${offered}" 10.6; then
        if [ "${experimental}" -eq 1 ]; then
            _ssh_item "10.6 has the final type, which ${sources}'s sources don't offer yet"
        else
            _ssh_item "they need OpenSSH 10.6, which ${sources}'s sources don't offer yet"
        fi
        _ssh_next "rerun adaptive_bootstrap once they do" "rerun adaptive_bootstrap once ${sources}'s sources offer OpenSSH 10.6"
        return 2
    fi
    if [ -n "${offered}" ]; then
        if [ "${experimental}" -eq 1 ]; then
            _ssh_item "10.6 replaced it with the final type, and can't use the old keys"
        fi
    fi

    local -a others=()
    if changes="$(_pq_ssh_upgrade_changes)"; then
        local package
        while IFS= read -r package; do
            [ -n "${package}" ] || continue
            _pq_ssh_only_openssh "${package}" || others+=("${package}")
        done <<< "${changes}"
    fi
    if [ "$(host_pkg_manager)" = pacman ]; then
        if [ -z "${changes}" ] && ! has_command "checkupdates"; then
            _ssh_item "Arch only supports upgrading everything at once (pacman -Syu)"
            _ssh_item "install pacman-contrib to see what that changes beforehand"
            question="Upgrade every outdated package with pacman -Syu?"
        elif [ "${#others[@]}" -gt 0 ]; then
            local count kernel
            count=$(($(printf '%s\n' "${changes}" | grep -c .)))
            _ssh_item "Arch has ${offered:-a newer OpenSSH}, but only a full system upgrade can install it"
            _ssh_item "that upgrades ${count} packages$(printf '%s\n' "${others[@]}" | grep -qE '^linux(-lts|-zen|-hardened)?$' && printf ', including the kernel')"
            if printf '%s\n' "${others[@]}" | grep -qE '^linux(-lts|-zen|-hardened)?$'; then
                _ssh_item "the new kernel takes effect after a reboot"
            fi
            _ssh_item "sshd restarts, but open SSH sessions, including this one, stay up"
            question="Upgrade all ${count} packages with pacman -Syu?"
            note="with ${count} packages"
        else
            note="the rest of the system was current"
        fi
    elif [ "${#others[@]}" -gt 0 ]; then
        _ssh_item "$(host_pkg_manager) would also change $(_bootstrap_join "${others[@]}")"
        question="Upgrade OpenSSH and these ${#others[@]} packages?"
        note="with ${#others[@]} other packages"
    fi

    local backups=""
    if [ -n "${sshd}" ] && _pq_ssh_sshd_names_experimental; then
        local file number text
        _ssh_item "this setting would stop sshd 10.6 from starting:"
        while IFS=$'\t' read -r file number text; do
            [ -n "${file}" ] || continue
            _ssh_item "${file}:${number}" 2
            _ssh_text "${text}" 2
        done <<< "$(_pq_ssh_sshd_experimental_lines)"
        question="Upgrade OpenSSH to 10.6 and update that setting?"
    fi

    if [ -n "${question}" ] && ! confirm "${question}"; then
        _ssh_next "rerun adaptive_bootstrap to upgrade OpenSSH" "rerun adaptive_bootstrap to upgrade OpenSSH to 10.6"
        return 2
    fi
    if [ -n "${sshd}" ] && _pq_ssh_sshd_names_experimental; then
        backups="$(_pq_ssh_sshd_backup_dir)" || return 1
        _pq_ssh_remove_experimental_settings "${sshd}" "${backups}" || return 2
    fi
    _ssh_line "{{DIM}}…{{RESET}}" 4 "upgrading OpenSSH ($(host_pkg_manager))"
    _pq_ssh_upgrade "${note}"
}

# _bootstrap_step_pq_ssh_keys
#
# The "Keys" part of step 10: OpenSSH itself, this user's keys and the SSH
# server's host key. When OpenSSH cannot get post-quantum keys, the RSA 4096
# key still replaces the elliptic-curve keys, since it is the preferred
# fallback. Returns non-zero when the rest of the step cannot run.
function _bootstrap_step_pq_ssh_keys() {
    logc "\n{{BOLD}}10. Post-quantum SSH{{RESET}}"
    if ! is_linux && ! is_mac && ! is_windows; then
        _ssh_note "skipped: not yet implemented on {{BOLD}}$(os){{RESET}}"
        return 1
    fi
    _ssh_heading "Keys"
    # ssh rejects a config that others can write to, so this comes first
    _ssh_protect_files
    if has_command "ssh"; then
        _pq_ssh_check_config ssh || return 1
    fi

    local -r user_key="${HOME}/.ssh/id_mldsa44_ed25519" rsa_key="${HOME}/.ssh/id_rsa"
    local sshd="" upgraded=0 key reason pq_ready=0
    if is_linux; then
        sshd="$(_pq_ssh_sshd)" || sshd=""
    fi

    # An installed post-quantum OpenSSH behind an older copy needs no upgrade
    bootstrap_pq_ssh_precedence || true

    if pq_ssh_supported; then
        if _pq_ssh_experimental_key "${user_key}"; then
            _ssh_warn "OpenSSH $(_pq_ssh_client_version), but your post-quantum keys are the old experimental type"
        else
            _ssh_ok "OpenSSH $(_pq_ssh_client_version), with post-quantum keys"
            _pq_ssh_key_usable && _pq_ssh_rsa_ready && pq_ready=1
        fi
    elif _pq_ssh_plan_upgrade "${sshd}"; then
        upgraded=1
    fi
    is_mac && _pq_ssh_mac_server_report

    # The server's host key, once this OpenSSH has the final key type. An
    # upgraded server also needs its settings checked and reloading.
    if [ -n "${sshd}" ] && pq_ssh_supported; then
        if [ ! -e "$(_pq_ssh_host_key)" ] || _pq_ssh_host_key_unlisted \
            || _pq_ssh_experimental_key "$(_pq_ssh_host_key)" || [ "${upgraded}" -eq 1 ]; then
            _pq_ssh_enable_server "${sshd}" || true
        else
            _ssh_ok "sshd has a post-quantum host key"
        fi
    fi

    # This user's post-quantum key
    if pq_ssh_supported; then
        if _pq_ssh_experimental_key "${user_key}"; then
            _pq_ssh_archive_key "${user_key}" "experimental" || true
        fi
        if [ ! -e "${user_key}" ]; then
            _pq_ssh_create_key "${user_key}" "" -t mldsa44-ed25519 || true
        fi
    elif _pq_ssh_experimental_key "${user_key}"; then
        _ssh_ok "kept {{BOLD}}id_mldsa44_ed25519{{RESET}} (experimental; only for OpenSSH 10.4 or 10.5)"
    fi

    # The RSA 4096 fallback
    if [ "${pq_ready}" -eq 1 ]; then
        _ssh_ok "{{BOLD}}id_mldsa44_ed25519{{RESET}}, with id_rsa (RSA 4096) as the fallback"
    else
        _pq_ssh_step_rsa_key
    fi

    # Keys the new ones replace
    reason="RSA 4096 replaces it"
    _pq_ssh_key_usable && reason="the post-quantum key replaces it"
    local -a superseded=()
    while IFS= read -r key; do
        [ -z "${key}" ] || superseded+=("${key}")
    done <<< "$(_pq_ssh_superseded_keys)"
    _pq_ssh_github_check ${superseded[@]+"${superseded[@]}"}
    _pq_ssh_retire_old_keys "${reason}" ${superseded[@]+"${superseded[@]}"} || true
    _pq_ssh_remove_staged_rsa || true
    _pq_ssh_report_github_key

    local others
    others="$(_pq_ssh_other_keys | paste -sd, - | sed 's/,/, /g')"
    [ -z "${others}" ] || _ssh_note "other keys, left as they are: ${others}"

    bootstrap_pq_ssh_side_channels
    _ssh_protect_files
    return 0
}

# _pq_ssh_step_rsa_key
#
# Makes sure ~/.ssh/id_rsa is an RSA 4096 key, replacing a smaller one. On a
# Proxmox node the other nodes reach this one with id_rsa, so the new key goes
# into the cluster's shared authorized_keys before the old one is archived.
function _pq_ssh_step_rsa_key() {
    local -r key="${HOME}/.ssh/id_rsa"
    local state bits
    state="$(_pq_ssh_rsa_state)"
    case "${state}" in
        ready)
            if _pq_ssh_key_usable; then
                _ssh_ok "{{BOLD}}id_rsa{{RESET}} is RSA 4096, kept for hosts without post-quantum keys"
            else
                _ssh_ok "{{BOLD}}id_rsa{{RESET}} is RSA 4096, the fallback until then"
            fi
            ;;
        missing) _pq_ssh_create_key "${key}" "RSA 4096" -t rsa -b 4096 || true ;;
        small)
            bits="$(_ssh_key_bits "${key}")"
            if _pq_ssh_cluster_keys > /dev/null; then
                _pq_ssh_replace_node_rsa_key "${bits}" || true
            else
                _ssh_warn "{{BOLD}}id_rsa{{RESET}} is RSA ${bits}, below the 4096 bits now expected"
                _pq_ssh_create_rsa_key || true
            fi
            ;;
    esac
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
        _ssh_ok "set ${keys} private $([ "${keys}" -eq 1 ] && echo key || echo keys) in ~/.ssh to mode 400 (only you can read them)"
    fi
    if [ "${files}" -gt 0 ]; then
        _ssh_ok "set ${files} other $([ "${files}" -eq 1 ] && echo file || echo files) in ~/.ssh to mode 600 (only you can change them)"
    fi
    if [ "${failed}" -eq 1 ]; then
        _ssh_fail "couldn't set the permissions of some files in ~/.ssh"
        BOOTSTRAP_FAILED+=("couldn't set SSH file permissions")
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
    if _pq_ssh_key_usable; then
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

# _pq_ssh_attempt_failed <alias>
#
# Returns true when the last attempt to add the new keys to a host failed.
function _pq_ssh_attempt_failed() {
    _bootstrap_state_get "ssh-failed.${1}" > /dev/null
}

# _pq_ssh_record_attempt <alias> [failed result]
#
# Records that adding the new keys to a host failed, with the date, or forgets
# an earlier failure when no result is given.
function _pq_ssh_record_attempt() {
    _bootstrap_state_set "ssh-failed.${1}" "${2:+${2} $(date +%Y-%m-%d)}"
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
    local status
    if [ "${3}" -eq 0 ] && _pq_ssh_key_usable; then
        status="$(BOOTSTRAP_SSH_BATCH=1 _pq_ssh_probe "${alias}" "${pq}" "$(_pq_ssh_key_type "${pq}")")"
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

# ---------------------------------------------------------------------------
# Step 10: Outgoing, pointing ~/.ssh/config at the new keys
# ---------------------------------------------------------------------------

# _pq_ssh_config_key_kind <path>
#
# Prints how the SSH config should treat an identity: `pq` and `rsa` for the
# current keys, `gone` for a key that was archived or removed, `deleted` for an
# archived key that was deleted, `missing` for any other key that does not
# exist, else `other`.
function _pq_ssh_config_key_kind() {
    local -r key="${1}"
    case "${key}" in
        "${HOME}/.ssh/id_mldsa44_ed25519") echo "pq" ;;
        "${HOME}/.ssh/id_rsa") echo "rsa" ;;
        "${HOME}/.ssh/id_dsa" | "${HOME}/.ssh/id_ecdsa" | "${HOME}/.ssh/id_ed25519")
            if [ ! -e "${key}" ] && _pq_ssh_archived_key "${key}" > /dev/null; then
                echo "gone"
            elif [ ! -e "${key}" ]; then
                echo "missing"
            else
                echo "other"
            fi
            ;;
        "$(_pq_ssh_staged_rsa_dir)/id_rsa")
            if [ -e "${key}" ]; then echo "other"; else echo "gone"; fi
            ;;
        "${HOME}/.ssh/"*_old | "${HOME}/.ssh/"*_old[0-9]*)
            if [ -e "${key}" ]; then echo "other"; else echo "deleted"; fi
            ;;
        *)
            if [ -e "${key}" ] || [[ "${key}" == *%* ]]; then echo "other"; else echo "missing"; fi
            ;;
    esac
}

# _pq_ssh_identity_value <line>
#
# Prints the value of an `IdentityFile` line, or fails for any other line.
function _pq_ssh_identity_value() {
    local trimmed keyword rest
    trimmed="${1#"${1%%[![:space:]]*}"}"
    keyword="${trimmed%%[[:space:]=]*}"
    case "${keyword}" in
        [Ii][Dd][Ee][Nn][Tt][Ii][Tt][Yy][Ff][Ii][Ll][Ee]) ;;
        *) return 1 ;;
    esac
    rest="${trimmed#"${keyword}"}"
    rest="${rest#"${rest%%[![:space:]=]*}"}"
    printf '%s\n' "${rest%$'\r'}"
}

# _pq_ssh_rewrite_block <use pq: 1|0> <line>...
#
# Prints one `Host` or `Match` block of an SSH config with its `IdentityFile`
# lines moved to the current keys. The post-quantum key goes above `id_rsa`,
# a key that was archived or removed gives way to both, and the line of an
# archived key that was deleted is dropped. Other lines are printed unchanged.
function _pq_ssh_rewrite_block() {
    local -r use_pq="${1}"
    shift
    local -a kinds=()
    local line value kind has_pq=0 has_rsa=0 i=0 indent
    for line in "$@"; do
        kind="other"
        if value="$(_pq_ssh_identity_value "${line}")"; then
            kind="$(_pq_ssh_config_key_kind "$(_pq_ssh_config_key "${value}")")"
        fi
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
        indent="${line%%[![:space:]]*}"
        if [ "${kind}" = rsa ] || [ "${kind}" = gone ]; then
            if [ "${has_pq}" -eq 0 ]; then
                printf '%sIdentityFile ~/.ssh/id_mldsa44_ed25519\n' "${indent}"
                has_pq=1
            fi
        fi
        case "${kind}" in
            gone)
                if [ "${has_rsa}" -eq 0 ]; then
                    printf '%sIdentityFile ~/.ssh/id_rsa\n' "${indent}"
                    has_rsa=1
                fi
                continue
                ;;
            deleted) continue ;;
        esac
        printf '%s\n' "${line}"
    done
}

# _pq_ssh_config_blocks <file>
#
# Prints each block of an SSH config file as `start line<TAB>header`, where
# the header is its `Host` or `Match` line, or empty for the lines above the
# first one.
function _pq_ssh_config_blocks() {
    local line trimmed n=0
    printf '1\t\n'
    while IFS= read -r line || [ -n "${line}" ]; do
        n=$((n + 1))
        line="${line%$'\r'}"
        trimmed="${line#"${line%%[![:space:]]*}"}"
        case "${trimmed%%[[:space:]=]*}" in
            [Hh][Oo][Ss][Tt] | [Mm][Aa][Tt][Cc][Hh]) printf '%s\t%s\n' "${n}" "${trimmed}" ;;
        esac
    done < "${1}"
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

# _pq_ssh_block_keys <file> <header>
#
# Prints the key names (`id_rsa`) the `IdentityFile` lines of one block name,
# one per line, in order.
function _pq_ssh_block_keys() {
    local line trimmed header="" value
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%$'\r'}"
        trimmed="${line#"${line%%[![:space:]]*}"}"
        case "${trimmed%%[[:space:]=]*}" in
            [Hh][Oo][Ss][Tt] | [Mm][Aa][Tt][Cc][Hh]) header="${trimmed}"; continue ;;
        esac
        [ "${header}" = "${2}" ] || continue
        value="$(_pq_ssh_identity_value "${line}")" || continue
        value="$(_pq_ssh_config_key "${value}")"
        printf '%s\n' "${value#"${HOME}/.ssh/"}"
    done < "${1}"
}

# _pq_ssh_block_name <header>
#
# Prints how a block is named in the report: the host aliases of a `Host`
# line, or the whole line for `Host *` and `Match`.
function _pq_ssh_block_name() {
    local -r header="${1}"
    local keyword rest
    keyword="${header%%[[:space:]=]*}"
    rest="${header#"${keyword}"}"
    rest="${rest#"${rest%%[![:space:]=]*}"}"
    case "${keyword}" in
        [Hh][Oo][Ss][Tt])
            case "${rest}" in
                *'*'* | *'?'* | *'!'*) printf 'Host %s\n' "${rest}" ;;
                *) printf '%s\n' "${rest}" | sed 's/[[:space:]][[:space:]]*/, /g' ;;
            esac
            ;;
        '') echo "all hosts" ;;
        *) printf '%s\n' "${header}" ;;
    esac
}

# _pq_ssh_change_text <old keys> <new keys>
#
# Describes how a block's keys changed, as "IdentityFile id_ed25519 → id_rsa".
function _pq_ssh_change_text() {
    local -r old="${1}" new="${2}"
    local removed="" added="" key
    while IFS= read -r key; do
        [ -n "${key}" ] || continue
        grep -qxF -- "${key}" <<< "${new}" || removed="${removed:+${removed}, }${key}"
    done <<< "${old}"
    while IFS= read -r key; do
        [ -n "${key}" ] || continue
        grep -qxF -- "${key}" <<< "${old}" || added="${added:+${added}, then }${key}"
    done <<< "${new}"
    if [ -n "${removed}" ] && [ -n "${added}" ]; then
        printf 'IdentityFile %s → %s\n' "${removed}" "${added}"
    elif [ -n "${removed}" ]; then
        printf 'removed IdentityFile %s\n' "${removed}"
    else
        printf 'IdentityFile %s added above id_rsa\n' "${added}"
    fi
}

# _pq_ssh_describe_changes <original> <rewritten> <label>
#
# Prints `change<TAB>block name (label)` for each block the rewrite changed.
function _pq_ssh_describe_changes() {
    local -r original="${1}" rewritten="${2}" label="${3}"
    local _start header old new
    while IFS=$'\t' read -r _start header; do
        old="$(_pq_ssh_block_keys "${original}" "${header}")"
        new="$(_pq_ssh_block_keys "${rewritten}" "${header}")"
        [ "${old}" != "${new}" ] || continue
        printf '%s\t%s (%s)\n' "$(_pq_ssh_change_text "${old}" "${new}")" "$(_pq_ssh_block_name "${header}")" "${label}"
    done <<< "$(_pq_ssh_config_blocks "${original}")"
}

# _pq_ssh_report_changes <changes>
#
# Reports the changed blocks, grouped by what changed.
function _pq_ssh_report_changes() {
    local change where last=""
    # Grouped in the order the changes first appear
    while IFS=$'\t' read -r change where; do
        [ -n "${change}" ] || continue
        if [ "${change}" != "${last}" ]; then
            _ssh_ok "${change}"
            BOOTSTRAP_INSTALLED+=("updated ~/.ssh/config: ${change}")
            last="${change}"
        fi
        _ssh_item "${where}"
    done <<< "$(awk -F'\t' '
        NF { if (!($1 in rows)) order[++n] = $1; rows[$1] = rows[$1] $0 "\n" }
        END { for (i = 1; i <= n; i++) printf "%s", rows[order[i]] }
    ' <<< "${1}")"
}

# _pq_ssh_apply_config <use pq: 1|0>
#
# Rewrites the `IdentityFile` lines in ~/.ssh/config and its includes, and
# reports what changed per host. The originals are saved outside ~/.ssh, where
# an `Include` pattern cannot pick them up, and are put back if OpenSSH
# rejects the result. Files the user may not edit are reported instead.
function _pq_ssh_apply_config() {
    local -r use_pq="${1}"
    local file staged label changes="" all=""
    local -a files=() rewritten=()
    while IFS= read -r file; do
        [ -n "${file}" ] || continue
        staged="$(mktemp)" || return 1
        _pq_ssh_rewrite_config "${file}" "${use_pq}" > "${staged}"
        if [ "$(cat "${file}")" = "$(cat "${staged}")" ]; then
            rm -f "${staged}"
            continue
        fi
        label="$(_ssh_tilde "${file}")"
        changes="$(_pq_ssh_describe_changes "${file}" "${staged}" "${label}")"
        if [ ! -w "${file}" ] || [ ! -O "${file}" ]; then
            local hosts keys
            hosts="$(cut -f2 <<< "${changes}" | sed 's/ (.*)$//' | paste -sd, - | sed 's/,/, /g')"
            keys="$(cut -f1 <<< "${changes}" | sed -n 's/^IdentityFile \([^ ]*\) →.*/\1/p' | sort -u | paste -sd, - | sed 's/,/, /g')"
            _ssh_warn "can't edit ${label}, which names ${keys:-an archived key}"
            [ -z "${hosts}" ] || _ssh_item "for hosts: ${hosts}"
            _ssh_next "change its IdentityFile lines to ~/.ssh/id_rsa" "change the IdentityFile lines in ${label} to ~/.ssh/id_rsa"
            rm -f "${staged}"
            continue
        fi
        files+=("${file}")
        rewritten+=("${staged}")
        all="${all}${changes}"$'\n'
    done < <(_pq_ssh_config_files)
    [ "${#files[@]}" -gt 0 ] || return 0

    local backups i=0 failed=0
    local -a saved=()
    backups="$(_pq_ssh_config_backup_dir)" || failed=1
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

    local diagnostic=""
    if [ "${failed}" -eq 0 ]; then
        diagnostic="$(ssh -G -T -- git@github.com 2>&1 > /dev/null < /dev/null)" || failed=1
    fi
    if [ "${failed}" -eq 1 ]; then
        for i in ${saved[@]+"${saved[@]}"}; do
            _bootstrap_exec cp -p "${backups}/${i}-${files[${i}]##*/}" "${files[${i}]}"
        done
        _ssh_fail "ssh rejected the updated config, so the originals were restored"
        [ -z "${diagnostic}" ] || _ssh_item "${diagnostic%%$'\n'*}"
        _ssh_next "fix that, then rerun adaptive_bootstrap" "fix the SSH config error shown above, then rerun adaptive_bootstrap"
        BOOTSTRAP_FAILED+=("couldn't update ~/.ssh/config")
        return 1
    fi
    _pq_ssh_report_changes "${all}"
    _ssh_item "backup: $(_ssh_tilde "${backups}")"
}

# _pq_ssh_report_missing_keys
#
# Reports keys the SSH config names that do not exist, without changing them.
# A missing key can be intentional, such as one on a drive that is unplugged.
function _pq_ssh_report_missing_keys() {
    local file line value key _start header seen=$'\n'
    while IFS= read -r file; do
        [ -n "${file}" ] || continue
        header=""
        while IFS= read -r line || [ -n "${line}" ]; do
            line="${line%$'\r'}"
            value="${line#"${line%%[![:space:]]*}"}"
            case "${value%%[[:space:]=]*}" in
                [Hh][Oo][Ss][Tt] | [Mm][Aa][Tt][Cc][Hh]) header="${value}"; continue ;;
            esac
            value="$(_pq_ssh_identity_value "${line}")" || continue
            key="$(_pq_ssh_config_key "${value}")"
            [ "$(_pq_ssh_config_key_kind "${key}")" = missing ] || continue
            case "${seen}" in *$'\n'"${key}"$'\t'"${header}"$'\n'*) continue ;; esac
            seen="${seen}${key}"$'\t'"${header}"$'\n'
            _ssh_warn "$(_ssh_tilde "${file}") names ${key##*/}, which doesn't exist"
            _ssh_item "for hosts: $(_pq_ssh_block_name "${header}")"
        done < "${file}"
    done < <(_pq_ssh_config_files)
}

# bootstrap_pq_ssh_config
#
# Points the `IdentityFile` lines in ~/.ssh/config and its includes at the
# current keys, so hosts that named an archived key, or only `id_rsa`, use the
# post-quantum key with the RSA 4096 fallback. Lines naming an archived key
# that was deleted are removed.
function bootstrap_pq_ssh_config() {
    local use_pq=0
    _pq_ssh_key_usable && use_pq=1
    if _pq_ssh_rsa_ready; then
        _pq_ssh_apply_config "${use_pq}" || return 1
    fi
    _pq_ssh_report_missing_keys
}

# ---------------------------------------------------------------------------
# Step 10: Outgoing, the hosts in ~/.ssh/config
# ---------------------------------------------------------------------------

# _pq_ssh_error_text <ssh error>
#
# Prints what an ssh error means, followed by a follow-up on the next line
# when there is one.
function _pq_ssh_error_text() {
    case "${1}" in
        *"timed out"*) printf 'unreachable (connection timed out)\n' ;;
        *"Connection refused"*) printf 'unreachable (connection refused; is sshd running?)\n' ;;
        *"Could not resolve hostname"* | *"Name or service not known"*) printf 'unknown host name (DNS lookup failed)\n' ;;
        *"IDENTIFICATION HAS CHANGED"* | *"host key for"*"has changed"*)
            printf 'host key changed (this happens after a reinstall, but can also mean someone is intercepting the connection)\n'
            ;;
        *"Host key verification failed"*)
            printf 'has never been connected to, so its host key is not trusted\n'
            ;;
        *"Unable to negotiate"*) printf 'no key exchange in common (its OpenSSH is too old)\n' ;;
        *"Connection closed"* | *"kex_exchange_identification"* | *"Connection reset"*) printf 'the connection closed before login\n' ;;
        *) printf '%s\n' "${1#error: }" ;;
    esac
}

# _pq_ssh_error_hint <alias> <ssh error>
#
# Prints the follow-up for an ssh error, or nothing.
function _pq_ssh_error_hint() {
    case "${2}" in
        *"IDENTIFICATION HAS CHANGED"* | *"host key for"*"has changed"*)
            printf 'if you expected it: ssh-keygen -R %s, then rerun adaptive_bootstrap\n' "${1}"
            ;;
        *"Host key verification failed"*)
            printf 'connect once with ssh %s to check and trust it, then rerun adaptive_bootstrap\n' "${1}"
            ;;
        *) printf 'rerun adaptive_bootstrap once %s is reachable\n' "${1}" ;;
    esac
}

# _pq_ssh_forge_name <hostname>
#
# Prints the name of a git hosting service and where it takes SSH keys.
function _pq_ssh_forge_name() {
    case "$(printf '%s' "${1}" | tr '[:upper:]' '[:lower:]')" in
        github.com | ssh.github.com | *.github.com) printf 'GitHub\thttps://github.com/settings/keys\n' ;;
        gitlab.com | altssh.gitlab.com) printf 'GitLab\thttps://gitlab.com/-/user_settings/ssh_keys\n' ;;
        bitbucket.org | altssh.bitbucket.org) printf 'Bitbucket\thttps://bitbucket.org/account/settings/ssh-keys/\n' ;;
        codeberg.org) printf 'Codeberg\thttps://codeberg.org/user/settings/keys\n' ;;
        git.sr.ht) printf 'sourcehut\thttps://meta.sr.ht/keys\n' ;;
        *) printf '%s\t\n' "${1}" ;;
    esac
}

# _pq_ssh_gitlab_add <alias>
#
# Offers to add the RSA 4096 key to GitLab with glab, when it is signed in.
# Returns non-zero when glab cannot do it, so the caller shows the link.
function _pq_ssh_gitlab_add() {
    has_command "glab" && glab auth status > /dev/null 2>&1 < /dev/null || return 1
    if ! confirm "Add id_rsa.pub to your GitLab account with glab?"; then
        _ssh_hint "declined: rerun adaptive_bootstrap to add it"
        return 0
    fi
    local output
    if output="$(_bootstrap_exec glab ssh-key add "${HOME}/.ssh/id_rsa.pub" --title "$(_pq_ssh_key_title)" 2>&1 < /dev/null)"; then
        _ssh_ok "added id_rsa.pub to GitLab"
        BOOTSTRAP_INSTALLED+=("added id_rsa.pub to GitLab")
    else
        _ssh_fail "GitLab rejected the key (${output%%$'\n'*})"
        BOOTSTRAP_FAILED+=("couldn't add id_rsa.pub to GitLab")
    fi
}

# _pq_ssh_key_title
#
# Prints the title new keys get on git hosting services, as "basalt (RSA 4096)".
function _pq_ssh_key_title() {
    printf '%s (RSA 4096)\n' "$(hostname -s 2> /dev/null || hostname 2> /dev/null || echo host)"
}

# _pq_ssh_report_group <mark> <text> <alias>...
#
# Reports hosts with the same result on one line, with their names nested.
function _pq_ssh_report_group() {
    local -r mark="${1}" text="${2}"
    shift 2
    [ "$#" -gt 0 ] || return 0
    if [ "$#" -eq 1 ]; then
        "_ssh_${mark}" "{{BOLD}}${1}{{RESET}} ${text}"
        return 0
    fi
    local plural="${text/#accepts/accept}"
    "_ssh_${mark}" "{{BOLD}}$#{{RESET}} ${plural/#needs/need}"
    _ssh_item "$(_bootstrap_join "$@")"
}

# _pq_ssh_progress <text>
#
# Shows a progress line on a terminal, to be replaced by the results.
function _pq_ssh_progress() {
    [ -t 2 ] || return 0
    printf '    %s\r' "${1}" >&2
}

# _pq_ssh_progress_done
#
# Clears the progress line.
function _pq_ssh_progress_done() {
    [ -t 2 ] || return 0
    printf '\r\033[K' >&2
}

# _pq_ssh_update_host <alias> <new RSA key> <probe result> <login key>...
#
# Adds the new public keys to a host's authorized_keys by logging in with the
# first earlier key the host accepts, removes this user's experimental
# post-quantum key there, then verifies the new identities on a fresh
# connection. Prints `result<TAB>login key<TAB>details`.
function _pq_ssh_update_host() {
    local -r alias="${1}" rsa="${2}" probe="${3}"
    shift 3
    local keys key output errors rc added=0 pq_verified=0 command used="" removed=""
    if [ "${probe}" = windows ]; then
        command="$(_pq_ssh_windows_append_command)" || {
            printf 'failed\t\tcan'"'"'t encode the Windows command (needs iconv and base64)\n'
            return 0
        }
    else
        command="$(_pq_ssh_append_command)"
    fi
    keys="$(_pq_ssh_new_public_keys "${rsa}")" || { printf 'failed\t\tcan'"'"'t read the new public keys\n'; return 0; }
    if [ "${probe}" != windows ]; then
        local blob
        for key in "${HOME}/.ssh/id_mldsa44_ed25519"_old*.pub; do
            [ -r "${key}" ] || continue
            read -r _ blob _ < "${key}" || continue
            [ -z "${blob}" ] || keys="${keys}"$'\n'"-${blob}"
        done
    fi
    errors="$(mktemp)" || errors=/dev/null
    for key in "$@"; do
        rc=0
        output="$(_pq_ssh_login "${alias}" "${key}" "" "" "${command}" 2> "${errors}" <<< "${keys}")" || rc=$?
        if [ "${rc}" -eq 255 ] && grep -q 'Permission denied' "${errors}" 2> /dev/null; then
            continue
        fi
        if [ "${rc}" -ne 0 ] || [[ "${output}" != *adaptive-added=* ]]; then
            local detail=""
            [ "${errors}" = /dev/null ] || detail="$(grep -v '^[[:space:]]*$' "${errors}" | head -n 2 | paste -sd'|' -)"
            [ "${errors}" = /dev/null ] || rm -f "${errors}"
            if [ "${rc}" -eq 255 ]; then
                printf 'dropped\t%s\t%s\n' "${key}" "${detail}"
            elif [ "${rc}" -ne 0 ]; then
                printf 'command\t%s\texit %s|%s\n' "${key}" "${rc}" "${detail}"
            else
                printf 'command\t%s\tthe host did not confirm the change|%s\n' "${key}" "${detail}"
            fi
            return 0
        fi
        added=1
        used="${key}"
        [[ "${output}" != *adaptive-removed=[1-9]* ]] || removed=1
        break
    done
    [ "${errors}" = /dev/null ] || rm -f "${errors}"
    if [ "${added}" -eq 0 ]; then
        printf 'refused\t\t\n'
        return 0
    fi

    local -r pq="${HOME}/.ssh/id_mldsa44_ed25519"
    if _pq_ssh_key_usable && _pq_ssh_works "${alias}" "${pq}" "$(_pq_ssh_key_type "${pq}")"; then
        pq_verified=1
    fi
    if _pq_ssh_works "${alias}" "${rsa}" "rsa-sha2-512,rsa-sha2-256"; then
        if [ "${pq_verified}" -eq 1 ]; then
            printf 'pq\t%s\t%s\n' "${used}" "${removed}"
        else
            printf 'rsa\t%s\t%s\n' "${used}" "${removed}"
        fi
    elif [ "${pq_verified}" -eq 1 ]; then
        printf 'pq-only\t%s\t%s\n' "${used}" "${removed}"
    else
        printf 'unverified\t%s\t%s\n' "${used}" "${removed}"
    fi
}

# _pq_ssh_report_update <alias> <result line> <keys id>
#
# Reports the outcome of adding keys to one host. Returns non-zero when the
# host still needs them.
function _pq_ssh_report_update() {
    local -r alias="${1}" keys_id="${3}"
    local result used details via="" pad
    IFS=$'\t' read -r result used details <<< "${2}"
    [ -z "${used}" ] || [ "${used}" = "${HOME}/.ssh/id_rsa" ] || via=" (via ${used##*/})"
    pad="$(printf '%-12s' "${alias}")"
    case "${result}" in
        pq | rsa | pq-only)
            local what="new keys added and verified"
            [ "${result}" != pq-only ] || what="id_mldsa44_ed25519 added and verified (its sshd refuses RSA keys, so id_rsa isn't a fallback there)"
            [ "${result}" != rsa ] || ! _pq_ssh_key_usable || what="new keys added; id_rsa verified (its OpenSSH can't use the post-quantum key)"
            _pq_ssh_key_usable || what="id_rsa added and verified"
            if [ -n "${via}" ] && [[ "${what}" == *")" ]]; then
                what="${what%)}; ${via# (}"
                via=""
            fi
            _ssh_ok "{{BOLD}}${pad}{{RESET}}${what}${via}"
            [ -z "${details}" ] || _ssh_item "removed your old experimental key"
            [ "${result}" != rsa ] || ! _pq_ssh_key_usable || _pq_ssh_record_host "${alias}" "${keys_id}"
            BOOTSTRAP_INSTALLED+=("added the new keys to ${alias}")
            return 0
            ;;
        unverified)
            _ssh_warn "{{BOLD}}${pad}{{RESET}}keys added, but neither could log in"
            _ssh_next "check AuthorizedKeysFile in its sshd settings" "check AuthorizedKeysFile on ${alias}, where the new keys can't log in"
            ;;
        refused)
            _ssh_fail "{{BOLD}}${pad}{{RESET}}accepts no key on this machine"
            _ssh_next "add ~/.ssh/id_rsa.pub to its ~/.ssh/authorized_keys by hand" "add ~/.ssh/id_rsa.pub to ${alias} by hand"
            return 1
            ;;
        dropped)
            _ssh_fail "{{BOLD}}${pad}{{RESET}}the connection dropped while adding keys"
            ;;
        command)
            _ssh_fail "{{BOLD}}${pad}{{RESET}}the command that adds keys failed (${details%%|*})"
            details="${details#*|}"
            ;;
        *)
            _ssh_fail "{{BOLD}}${pad}{{RESET}}couldn't add the keys"
            ;;
    esac
    local line
    while IFS= read -r line; do
        [ -z "${line}" ] || _ssh_item "${line}"
    done <<< "$(tr '|' '\n' <<< "${details}")"
    BOOTSTRAP_FAILED+=("couldn't add keys to ${alias}")
    return 1
}

# bootstrap_pq_ssh_hosts
#
# Checks on every run, without prompting, that each host named in the SSH
# config accepts the post-quantum key, or the RSA 4096 key as a fallback, and
# offers to add both to the hosts that do not, logging in with an archived key
# or another key the host still accepts. Git hosting services are only
# checked, since they take keys in their web settings, and GitHub has a part
# of its own. Sets `PQ_SSH_HOSTS_PENDING` to the number of hosts that still
# need the new keys.
function bootstrap_pq_ssh_hosts() {
    local -r rsa="${HOME}/.ssh/id_rsa"
    local keys_id alias settings diagnostic hostname
    PQ_SSH_HOSTS_PENDING=0
    PQ_SSH_HOSTS_CHECKED=0
    has_command "ssh" && _pq_ssh_rsa_ready || return 0
    keys_id="$(_pq_ssh_keys_id "${rsa}")" || return 0

    local -a hosts=() targets=() logins=() forge=()
    while IFS= read -r alias; do
        [ -n "${alias}" ] || continue
        if ! settings="$(ssh -G -T -- "${alias}" 2>&1 < /dev/null)"; then
            _ssh_fail "{{BOLD}}${alias}{{RESET}}: ssh can't read its settings, so it was skipped"
            _ssh_item "$(grep -v '^[[:space:]]*$' <<< "${settings}" | head -n 1)"
            BOOTSTRAP_FAILED+=("couldn't read the SSH settings for ${alias}")
            PQ_SSH_HOSTS_PENDING=$((PQ_SSH_HOSTS_PENDING + 1))
            continue
        fi
        hostname="$(_pq_ssh_setting "${settings}" hostname)" || hostname="${alias}"
        if _pq_ssh_is_forge "${hostname}"; then
            # GitHub has its own part of the report
            case "$(_pq_ssh_forge_name "${hostname}")" in GitHub*) continue ;; esac
            forge+=("${hostname}")
            logins+=("")
        else
            forge+=("")
            logins+=("$(_pq_ssh_login_keys "${settings}")")
        fi
        hosts+=("${alias}")
        targets+=("$(_pq_ssh_setting "${settings}" user)@${hostname}:$(_pq_ssh_setting "${settings}" port)")
    done < <(_pq_ssh_config_hosts)
    if [ "${#hosts[@]}" -eq 0 ]; then
        [ "${PQ_SSH_HOSTS_PENDING}" -gt 0 ] && return 1
        if [ -z "$(_pq_ssh_config_hosts)" ]; then
            _ssh_warn "no Host entries, so no hosts were checked or moved to $(_pq_ssh_key_usable && echo "your new keys" || echo id_rsa)"
            _ssh_next "add your hosts as Host entries and rerun adaptive_bootstrap" \
                "add your hosts to ~/.ssh/config as Host entries, then rerun adaptive_bootstrap"
        fi
        return 0
    fi
    PQ_SSH_HOSTS_CHECKED="${#hosts[@]}"

    _pq_ssh_progress "checking ${#hosts[@]} hosts…"
    local i=0 checks
    checks="$(mktemp -d)" || return 1
    while [ "${i}" -lt "${#hosts[@]}" ]; do
        _pq_ssh_check_host "${hosts[${i}]}" "${rsa}" "$([ -n "${forge[${i}]}" ] && echo 1 || echo 0)" > "${checks}/${i}" &
        i=$((i + 1))
        # A few at a time, so unreachable hosts do not add up their timeouts
        [ $((i % 8)) -ne 0 ] || wait
    done
    wait
    _pq_ssh_progress_done

    local status pq_ok=1
    _pq_ssh_key_usable || pq_ok=0
    local -a probes=() pending=() accept_pq=() accept_rsa=() rsa_only=() manual=() forge_missing=()
    i=0
    while [ "${i}" -lt "${#hosts[@]}" ]; do
        alias="${hosts[${i}]}"
        status="$(cat "${checks}/${i}")"
        [ "${status}" != pq ] || _pq_ssh_record_attempt "${alias}"
        case "${status}" in
            pq) accept_pq+=("${alias}") ;;
            error:*)
                _ssh_warn "{{BOLD}}${alias}{{RESET}} $(_pq_ssh_error_text "${status#error: }")"
                _ssh_next "$(_pq_ssh_error_hint "${alias}" "${status}")"
                PQ_SSH_HOSTS_PENDING=$((PQ_SSH_HOSTS_PENDING + 1))
                ;;
            *)
                if [ -n "${forge[${i}]}" ]; then
                    if [ "${status}" = rsa ]; then
                        accept_rsa+=("${alias}")
                    else
                        forge_missing+=("${i}")
                    fi
                elif [ "${status}" = rsa ] && [ "${pq_ok}" -eq 0 ]; then
                    accept_rsa+=("${alias}")
                elif [ "${status}" = rsa ] && _pq_ssh_host_rsa_only "${alias}" "${keys_id}"; then
                    rsa_only+=("${alias}")
                else
                    # The key that already works is the best way in
                    [ "${status}" != rsa ] || logins[i]="${rsa}"$'\n'"${logins[${i}]}"
                    probes[i]="${status}"
                    pending+=("${i}")
                fi
                ;;
        esac
        i=$((i + 1))
    done
    rm -rf "${checks}"

    _pq_ssh_report_group ok "accepts id_mldsa44_ed25519" ${accept_pq[@]+"${accept_pq[@]}"}
    _pq_ssh_report_group ok "accepts id_rsa" ${accept_rsa[@]+"${accept_rsa[@]}"}
    _pq_ssh_report_group ok "accepts id_rsa (has the post-quantum key, but its OpenSSH can't use it)" \
        ${rsa_only[@]+"${rsa_only[@]}"}

    local name url
    for i in ${forge_missing[@]+"${forge_missing[@]}"}; do
        IFS=$'\t' read -r name url <<< "$(_pq_ssh_forge_name "${forge[${i}]}")"
        _ssh_fail "{{BOLD}}${forge[${i}]}{{RESET}} doesn't accept id_rsa"
        if [ "${name}" = GitLab ] && _pq_ssh_gitlab_add "${hosts[${i}]}"; then
            continue
        fi
        if [ -n "${url}" ]; then
            _ssh_next "add ~/.ssh/id_rsa.pub at" "add ~/.ssh/id_rsa.pub to ${name}"
            _ssh_item "${url}" 2
        else
            _ssh_next "add ~/.ssh/id_rsa.pub in its settings" "add ~/.ssh/id_rsa.pub to ${name}"
        fi
        PQ_SSH_HOSTS_PENDING=$((PQ_SSH_HOSTS_PENDING + 1))
    done
    [ "${#pending[@]}" -gt 0 ] || return 0

    local -a names=()
    for i in "${pending[@]}"; do
        names+=("${hosts[${i}]}")
    done
    local keys="id_mldsa44_ed25519 and id_rsa"
    [ "${pq_ok}" -eq 1 ] || keys="id_rsa"
    _pq_ssh_report_group note "needs ${keys}" "${names[@]}"
    _ssh_note "to log in, ssh may ask for an older key's passphrase"

    # Hosts that failed before get their own question, which defaults to No
    local question retry
    local -a group=() accepted=() declined=()
    for retry in 0 1; do
        group=()
        names=()
        for i in "${pending[@]}"; do
            if _pq_ssh_attempt_failed "${hosts[${i}]}"; then
                [ "${retry}" -eq 1 ] || continue
            else
                [ "${retry}" -eq 0 ] || continue
            fi
            group+=("${i}")
            names+=("${hosts[${i}]}")
        done
        [ "${#group[@]}" -gt 0 ] || continue
        question="Add your new keys to $(_bootstrap_join "${names[@]}")?"
        if [ "${retry}" -eq 0 ]; then
            confirm "${question}" && accepted+=("${group[@]}") && continue
        elif [ "${#group[@]}" -eq 1 ]; then
            confirm "${question} "$'(\033[3mprior attempt was unsuccessful\033[23m)' n && accepted+=("${group[@]}") && continue
        else
            confirm "${question} "$'(\033[3mprior attempts were unsuccessful\033[23m)' n && accepted+=("${group[@]}") && continue
        fi
        declined+=("${names[@]}")
        for i in "${group[@]}"; do
            manual+=("${hosts[${i}]}"$'\t'"${targets[${i}]}")
        done
    done
    PQ_SSH_HOSTS_PENDING=$((PQ_SSH_HOSTS_PENDING + ${#declined[@]}))

    local result key
    local -a login_keys=() failed=()
    for i in ${accepted[@]+"${accepted[@]}"}; do
        alias="${hosts[${i}]}"
        login_keys=()
        while IFS= read -r key; do
            [ -z "${key}" ] || login_keys+=("${key}")
        done <<< "${logins[${i}]}"
        result="$(_pq_ssh_update_host "${alias}" "${rsa}" "${probes[i]}" ${login_keys[@]+"${login_keys[@]}"})"
        if _pq_ssh_report_update "${alias}" "${result}" "${keys_id}"; then
            _pq_ssh_record_attempt "${alias}"
            continue
        fi
        _pq_ssh_record_attempt "${alias}" "${result%%$'\t'*}"
        PQ_SSH_HOSTS_PENDING=$((PQ_SSH_HOSTS_PENDING + 1))
        case "${result}" in
            refused*) ;;
            *)
                failed+=("${alias}")
                manual+=("${alias}"$'\t'"${targets[${i}]}")
                ;;
        esac
    done

    [ "${#manual[@]}" -gt 0 ] || return 0
    _pq_ssh_write_prompt "${rsa}" "${manual[@]}" || return 0
    local -r prompt_file="$(_ssh_tilde "$(_pq_ssh_prompt_file)")"
    if [ "${#declined[@]}" -gt 0 ]; then
        _ssh_hint "rerun adaptive_bootstrap later, or give an AI agent"
        _ssh_item "${prompt_file}" 2
        BOOTSTRAP_TODO+=("add your new keys to $(_bootstrap_join "${declined[@]}"): rerun adaptive_bootstrap, or give an AI agent ${prompt_file}")
    fi
    if [ "${#failed[@]}" -gt 0 ]; then
        _ssh_next "an AI agent can finish it with" \
            "finish $(_bootstrap_join "${failed[@]}") with an AI agent and ${prompt_file}"
        _ssh_item "${prompt_file}" 2
    fi
}

# ---------------------------------------------------------------------------
# Step 10: Proxmox cluster
# ---------------------------------------------------------------------------

# _pq_ssh_cluster_quorum
#
# Prints how many cluster nodes are online, as "1 of 3 nodes online".
function _pq_ssh_cluster_quorum() {
    local status total online
    has_command "pvecm" || return 1
    status="$(pvecm status 2> /dev/null < /dev/null)" || return 1
    total="$(sed -n 's/^Expected votes: *\([0-9]*\).*/\1/p' <<< "${status}")"
    online="$(sed -n 's/^Total votes: *\([0-9]*\).*/\1/p' <<< "${status}")"
    [ -n "${total}" ] && [ -n "${online}" ] || return 1
    printf '%s of %s nodes online (pvecm status)\n' "${online}" "${total}"
}

# _pq_ssh_cluster_append <file> <public key line>...
#
# Appends keys to the cluster's shared authorized_keys and checks they landed.
function _pq_ssh_cluster_append() {
    local -r file="${1}"
    shift
    local payload="" line
    # A file without a final newline would run the first key into its last line
    if [ -s "${file}" ] && [ -n "$(tail -c 1 "${file}")" ]; then
        payload=$'\n'
    fi
    for line in "$@"; do
        payload="${payload}${line}"$'\n'
    done
    printf '%s' "${payload}" | _bootstrap_exec tee -a "${file}" > /dev/null 2>&1
    for line in "$@"; do
        _pq_ssh_key_listed "${line}" "${file}" || return 1
    done
}

# _pq_ssh_cluster_failed
#
# Reports that the cluster's shared authorized_keys could not be written.
function _pq_ssh_cluster_failed() {
    local quorum
    _ssh_fail "couldn't write to it: the cluster has no quorum, so it's read-only"
    quorum="$(_pq_ssh_cluster_quorum)" && _ssh_item "${quorum}"
    _ssh_next "rerun adaptive_bootstrap once the cluster has quorum"
    BOOTSTRAP_FAILED+=("couldn't add keys to the Proxmox cluster's authorized_keys")
}

# _pq_ssh_replace_node_rsa_key <bits>
#
# Replaces a smaller `id_rsa` on a Proxmox node. The other nodes reach this one
# with that key, so the new key is created beside it and must reach the
# cluster's shared authorized_keys before the old one is archived.
function _pq_ssh_replace_node_rsa_key() {
    local -r bits="${1}" key="${HOME}/.ssh/id_rsa" file="$(_pq_ssh_cluster_keys)"
    local -r staged="${HOME}/.ssh/id_rsa.adaptive-new"
    local line
    _ssh_warn "{{BOLD}}id_rsa{{RESET}} is RSA ${bits}, and Proxmox nodes use it to reach each other"
    _ssh_item "it's replaced only after the cluster's file has the new key"
    rm -f "${staged}" "${staged}.pub"
    _pq_ssh_create_key "${staged}" "RSA 4096" -t rsa -b 4096 || return 1
    IFS= read -r line < "${staged}.pub" || [ -n "${line}" ] || return 1
    line="${line% *} $(id -un 2> /dev/null || echo root)@$(hostname -s 2> /dev/null || echo node)"
    if ! confirm "Add the new id_rsa.pub to the cluster's $(_ssh_tilde "${file}"), so every node accepts it?"; then
        rm -f "${staged}" "${staged}.pub"
        _ssh_warn "kept {{BOLD}}id_rsa{{RESET}} (RSA ${bits}): declined adding the new key to the cluster"
        _ssh_hint "rerun adaptive_bootstrap to replace it"
        return 1
    fi
    if ! _pq_ssh_cluster_append "${file}" "${line}"; then
        rm -f "${staged}" "${staged}.pub"
        _ssh_warn "kept {{BOLD}}id_rsa{{RESET}} (RSA ${bits}): the cluster has no quorum, so the new key couldn't reach the other nodes"
        _ssh_next "rerun adaptive_bootstrap once the cluster has quorum" "rerun adaptive_bootstrap once the Proxmox cluster has quorum, to replace id_rsa"
        return 1
    fi
    _ssh_ok "added the new id_rsa.pub to the cluster's authorized_keys"
    _pq_ssh_archive_key "${key}" "RSA ${bits}" || { rm -f "${staged}" "${staged}.pub"; return 1; }
    _ssh_rename_key "${staged}" "${key}" > /dev/null
    _ssh_ok "{{BOLD}}id_rsa{{RESET}} is the new RSA 4096 key"
}

# bootstrap_pq_ssh_proxmox
#
# On a Proxmox node, offers to add this node's post-quantum and RSA 4096
# public keys to the cluster's shared authorized_keys, so every node accepts
# them. Keys are only ever appended: Proxmox registers each node's `id_rsa`
# there itself and uses it between nodes, so no existing entry is touched.
function bootstrap_pq_ssh_proxmox() {
    local file key line
    file="$(_pq_ssh_cluster_keys)" || return 0

    local -a missing=() names=()
    for key in "${HOME}/.ssh/id_mldsa44_ed25519" "${HOME}/.ssh/id_rsa"; do
        if [ "${key##*/}" = id_rsa ]; then
            _pq_ssh_rsa_ready || continue
        else
            _pq_ssh_key_usable || continue
        fi
        IFS= read -r line < "${key}.pub" || [ -n "${line}" ] || continue
        _pq_ssh_key_listed "${line}" "${file}" && continue
        missing+=("${line}")
        names+=("${key##*/}.pub")
    done

    _ssh_heading "Proxmox cluster" "${file}"
    if [ "${#missing[@]}" -eq 0 ]; then
        _ssh_ok "this node's keys are already in it"
        return 0
    fi
    _ssh_note "every node reads this file, so a key added here opens all of them"
    _ssh_warn "this node's new keys aren't in it yet"
    _ssh_item "$(_bootstrap_join "${names[@]}")"
    if ! confirm "Add them, leaving the existing keys as they are?"; then
        _ssh_hint "declined: rerun adaptive_bootstrap to add them"
        return 0
    fi
    if ! _pq_ssh_cluster_append "${file}" "${missing[@]}"; then
        _pq_ssh_cluster_failed
        return 1
    fi
    _ssh_ok "added, so every node now accepts this node's new keys"
    BOOTSTRAP_INSTALLED+=("added $(_bootstrap_join "${names[@]}") to the Proxmox cluster's authorized_keys")
}

# ---------------------------------------------------------------------------
# Step 10: Incoming, ~/.ssh/authorized_keys
# ---------------------------------------------------------------------------

# _pq_ssh_authorized_key_owners [file]
#
# Prints `owner<TAB>types<TAB>kind<TAB>flags` for each login in authorized_keys,
# with keys grouped by their comment. A login counts by its strongest key: the
# kind is `pq`, `fallback` for RSA of at least 4096 bits, `hardware` for a
# security key, else `weak`. The types are those of its older keys, or of its
# strongest. The flags hold `older` when an older key is listed beside a
# stronger one, `restricted` for a key limited to one command, and `nocomment`
# for a key without a comment, which is named by its line. Certificate
# authorities are printed with the kind `ca`. An RSA key's size is read from
# the length of its encoded form.
function _pq_ssh_authorized_key_owners() {
    local -r file="${1:-${HOME}/.ssh/authorized_keys}"
    [ -r "${file}" ] || return 0
    awk '
        function rsa_bits(blob,    pad, bytes) {
            pad = 0
            if (blob ~ /==$/) pad = 2; else if (blob ~ /=$/) pad = 1
            bytes = length(blob) * 3 / 4 - pad
            # type, exponent and length fields take 22 bytes, plus a leading zero
            return int((bytes - 23) * 8 / 1024 + 0.5) * 1024
        }
        function rank(kind) { return kind == "pq" ? 4 : kind == "fallback" ? 3 : kind == "hardware" ? 2 : 1 }
        /^[[:space:]]*(#|$)/ { next }
        {
            sub(/\r$/, "")
            type = ""
            # Options may come before the key type
            for (i = 1; i < NF; i++)
                if ($i ~ /^(ssh|ecdsa-sha2|sk-ssh|sk-ecdsa)-[A-Za-z0-9@.-]+$/) { type = $i; break }
            if (type == "") next
            options = ""
            for (j = 1; j < i; j++) options = options " " $j
            owner = ""
            for (j = i + 2; j <= NF; j++) owner = owner (owner == "" ? "" : " ") $j
            flags = ""
            if (owner == "") { owner = "line " NR; flags = "nocomment" }
            if (tolower(options) ~ /cert-authority/) {
                if (!(owner in ca)) { ca[owner] = 1; cas[++c] = owner }
                next
            }
            if (tolower(options) ~ /command=/) flags = flags (flags == "" ? "" : ",") "restricted"
            if (type == "ssh-mldsa44-ed25519@openssh.com") { name = "post-quantum (experimental)"; kind = "weak" }
            else if (type ~ /mldsa/) { name = "post-quantum"; kind = "pq" }
            else if (type == "ssh-rsa") {
                bits = rsa_bits($(i + 1))
                name = bits > 0 ? "RSA " bits : "RSA"
                kind = bits >= 4096 ? "fallback" : "weak"
            }
            else if (type ~ /^sk-ssh-ed25519/) { name = "security key, Ed25519"; kind = "hardware" }
            else if (type ~ /^sk-ecdsa/) { name = "security key, ECDSA"; kind = "hardware" }
            else if (type == "ssh-ed25519") { name = "Ed25519"; kind = "weak" }
            else if (type ~ /^ecdsa/) { name = "ECDSA"; kind = "weak" }
            else if (type == "ssh-dss") { name = "DSA"; kind = "weak" }
            else { name = type; kind = "weak" }
            if (!(owner in best)) { order[++n] = owner; best[owner] = kind; strong[owner] = name }
            else if (rank(kind) > rank(best[owner])) { best[owner] = kind; strong[owner] = name }
            else if (kind == best[owner] && index(", " strong[owner] ", ", ", " name ", ") == 0) strong[owner] = strong[owner] ", " name
            if (kind == "weak" && index(", " weak[owner] ", ", ", " name ", ") == 0)
                weak[owner] = weak[owner] (weak[owner] == "" ? "" : ", ") name
            if (flags != "") flag[owner] = flags
        }
        END {
            for (k = 1; k <= n; k++) {
                owner = order[k]
                kind = best[owner]
                flags = flag[owner]
                if (kind != "weak" && weak[owner] != "") flags = flags (flags == "" ? "" : ",") "older"
                types = kind == "weak" ? weak[owner] : strong[owner]
                printf "%s\t%s\t%s\t%s\n", owner, types, kind, (flags == "" ? "-" : flags)
            }
            for (k = 1; k <= c; k++) printf "%s\t-\tca\t-\n", cas[k]
        }
    ' "${file}"
}

# _pq_ssh_authorized_counts
#
# Prints the number of post-quantum, RSA 4096, hardware and older logins in
# ~/.ssh/authorized_keys, separated by spaces.
function _pq_ssh_authorized_counts() {
    _pq_ssh_authorized_key_owners | awk -F'\t' '
        { count[$3]++ }
        END { printf "%d %d %d %d\n", count["pq"], count["fallback"], count["hardware"], count["weak"] }
    '
}

# _pq_ssh_counts_text <counts>
#
# Words the counts of `_pq_ssh_authorized_counts`.
function _pq_ssh_counts_text() {
    local pq fallback hardware weak
    read -r pq fallback hardware weak <<< "${1}"
    printf '%s post-quantum, %s RSA 4096, ' "${pq}" "${fallback}"
    [ "${hardware}" -eq 0 ] || printf '%s hardware, ' "${hardware}"
    printf '%s older\n' "${weak}"
}

# _pq_ssh_vouch_script
#
# Prints the script a host runs to show its newer public keys. It signs them
# with each older key it holds, which proves that the same machine owns both,
# and lists the keys it archived. Public keys alone prove nothing, since anyone
# can copy them.
function _pq_ssh_vouch_script() {
    cat << 'REMOTE'
main() {
    echo adaptive-reached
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
        case "$type" in ssh-ed25519 | ssh-rsa | ecdsa-sha2-* | ssh-dss) ;; *) continue ;; esac
        case "$f" in *_old.pub | *_old[0-9]*.pub) printf 'adaptive-archived %s %s\n' "$type" "$blob" ;; esac
        signature="$(ssh-keygen -Y sign -n adaptive-shell-keys -f "${f%.pub}" < "$keys" 2> /dev/null | tr '\n' '|')"
        [ -z "$signature" ] || printf 'adaptive-sig %s %s %s\n' "$type" "$blob" "$signature"
    done
}
main < /dev/null
REMOTE
}

# _pq_ssh_newer_entries <vouch output file> <authorized_keys>
#
# Prints what to change in authorized_keys for a host: `add<TAB>line` for its
# post-quantum and RSA 4096 keys, when a key that is already listed signed
# them, and `retire<TAB>type blob` for that older key when the host archived
# it. Added lines keep the listed key's options, so a restricted login stays
# restricted.
function _pq_ssh_newer_entries() (
    local tag type blob signature options comment line
    local -r safe='^[A-Za-z0-9+/]+=*$'
    local work
    work="$(mktemp -d)" || return 1
    trap 'rm -rf "${work}"' EXIT
    : > "${work}/keys"
    : > "${work}/archived"
    while read -r tag type blob _; do
        [[ "${blob}" =~ ${safe} ]] || continue
        case "${tag}" in
            adaptive-new)
                case "${type}" in
                    ssh-mldsa44-ed25519 | ssh-rsa) printf '%s %s\n' "${type}" "${blob}" >> "${work}/keys" ;;
                esac
                ;;
            adaptive-archived) printf '%s %s\n' "${type}" "${blob}" >> "${work}/archived" ;;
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
        local signer="${type} ${blob}" added=0
        while read -r type blob; do
            # An RSA 4096 public key encodes to 716 characters
            [ "${type}" != ssh-rsa ] || [ "${#blob}" -ge 700 ] || continue
            ! _pq_ssh_key_listed "${type} ${blob}" "${2}" || continue
            line="${options:+${options} }${type} ${blob}${comment:+ ${comment}}"
            printf 'add\t%s\n' "${line}"
            added=1
        done < "${work}/keys"
        if [ "${added}" -eq 1 ] && grep -qxF -- "${signer}" "${work}/archived"; then
            printf 'retire\t%s\n' "${signer}"
        fi
        return 0
    done < "${1}"
)

# _pq_ssh_vouched_keys <alias>
#
# Logs in to a host without prompting and prints the output of the vouch
# script, or nothing when the host cannot be reached or has no POSIX shell.
function _pq_ssh_vouched_keys() {
    local key algorithms output
    for key in "${HOME}/.ssh/id_mldsa44_ed25519" "${HOME}/.ssh/id_rsa"; do
        algorithms="rsa-sha2-512,rsa-sha2-256"
        if [ "${key##*/}" = id_mldsa44_ed25519 ]; then
            _pq_ssh_key_usable || continue
            algorithms="$(_pq_ssh_key_type "${key}")"
        else
            [ -r "${key}" ] && [ -r "${key}.pub" ] || continue
        fi
        if output="$(_pq_ssh_vouch_script | BOOTSTRAP_SSH_BATCH=1 _pq_ssh_login "${1}" "${key}" "${algorithms}" "" sh -s 2> /dev/null)"; then
            printf '%s\n' "${output}"
            return 0
        fi
    done
    return 0
}

# _pq_ssh_key_names <type blob lines>
#
# Words the key types of authorized_keys lines, as "post-quantum, RSA 4096".
function _pq_ssh_key_names() {
    local line names=""
    while IFS= read -r line; do
        case "${line}" in
            *ssh-mldsa44-ed25519\ *) names="${names:+${names}, }post-quantum" ;;
            *ssh-rsa\ *) names="${names:+${names}, }RSA 4096" ;;
        esac
    done <<< "${1}"
    printf '%s\n' "${names}"
}

# _pq_ssh_remove_authorized <file> <type blob>...
#
# Removes the lines of the given keys from an authorized_keys file.
function _pq_ssh_remove_authorized() {
    local -r file="${1}"
    shift
    local staged key
    staged="$(mktemp)" || return 1
    cp "${file}" "${staged}"
    for key in "$@"; do
        KEY="${key}" awk 'index($0, ENVIRON["KEY"]) == 0' "${staged}" > "${staged}.next" && mv "${staged}.next" "${staged}"
    done
    _bootstrap_exec cp "${staged}" "${file}"
    local rc=$?
    rm -f "${staged}"
    return "${rc}"
}

# bootstrap_pq_ssh_newer_authorized_keys
#
# Asks the hosts in ~/.ssh/config, without prompting, for newer keys of the
# machines whose older keys are in ~/.ssh/authorized_keys, and offers to add
# them. When a machine archived the older key it signed with, also offers to
# remove that key here.
function bootstrap_pq_ssh_newer_authorized_keys() {
    local -r file="${HOME}/.ssh/authorized_keys"
    local alias settings hostname line checks i=0 payload="" seen=$'\n' entries retire
    local -a hosts=() found=() nothing=() unasked=() retired=()
    has_command "ssh" || return 0
    _pq_ssh_authorized_key_owners "${file}" | cut -f3 | grep -qvx 'pq\|ca' || return 0
    while IFS= read -r alias; do
        [ -n "${alias}" ] || continue
        settings="$(ssh -G -T -- "${alias}" 2> /dev/null < /dev/null)" || continue
        hostname="$(_pq_ssh_setting "${settings}" hostname)" || hostname="${alias}"
        _pq_ssh_is_forge "${hostname}" || hosts+=("${alias}")
    done < <(_pq_ssh_config_hosts)
    [ "${#hosts[@]}" -gt 0 ] || return 0

    _pq_ssh_progress "asking ${#hosts[@]} hosts for newer keys…"
    checks="$(mktemp -d)" || return 1
    for alias in "${hosts[@]}"; do
        _pq_ssh_vouched_keys "${alias}" > "${checks}/${i}" &
        i=$((i + 1))
        [ $((i % 8)) -ne 0 ] || wait
    done
    wait
    _pq_ssh_progress_done

    local owners
    owners="$(_pq_ssh_authorized_key_owners "${file}")"
    i=0
    for alias in "${hosts[@]}"; do
        if ! grep -qx adaptive-reached "${checks}/${i}"; then
            unasked+=("${alias}")
            i=$((i + 1))
            continue
        fi
        entries=""
        while IFS=$'\t' read -r line retire; do
            [ -n "${line}" ] || continue
            case "${line}" in
                add)
                    # Two aliases can name the same machine
                    case "${seen}" in *$'\n'"${retire}"$'\n'*) continue ;; esac
                    seen="${seen}${retire}"$'\n'
                    entries="${entries}${retire}"$'\n'
                    ;;
                retire) retired+=("${retire}") ;;
            esac
        done < <(_pq_ssh_newer_entries "${checks}/${i}" "${file}")
        i=$((i + 1))
        if [ -z "${entries}" ]; then
            nothing+=("${alias}")
            continue
        fi
        payload="${payload}${entries}"
        local comment now
        comment="${entries%%$'\n'*}"
        comment="$(awk '{ for (i = 1; i < NF; i++) if ($i ~ /^ssh-/) { c = ""; for (j = i + 2; j <= NF; j++) c = c (c == "" ? "" : " ") $j; print c; exit } }' <<< "${comment}")"
        now="$(awk -F'\t' -v o="${comment}" '$1 == o { print $2; exit }' <<< "${owners}")"
        found+=("$(printf '%-14s' "${comment:-${alias}}")$(_pq_ssh_key_names "${entries}")${now:+ (now ${now})}")
    done
    rm -rf "${checks}"

    _ssh_note "asked the ${#hosts[@]} hosts in ~/.ssh/config for newer keys"
    if [ "${#found[@]}" -eq 0 ]; then
        _ssh_ok "none has newer keys"
        [ "${#unasked[@]}" -eq 0 ] || _ssh_item "couldn't ask: $(_bootstrap_join "${unasked[@]}") (no login without a prompt)"
        return 0
    fi
    _ssh_ok "{{BOLD}}${#found[@]}{{RESET}} $([ "${#found[@]}" -eq 1 ] && echo has || echo have) them, signed by a key already listed here"
    for line in "${found[@]}"; do
        _ssh_item "${line}"
    done
    [ "${#nothing[@]}" -eq 0 ] || _ssh_item "nothing newer: $(_bootstrap_join "${nothing[@]}")"
    [ "${#unasked[@]}" -eq 0 ] || _ssh_item "couldn't ask: $(_bootstrap_join "${unasked[@]}") (no login without a prompt)"
    if ! confirm "Add their newer keys to ~/.ssh/authorized_keys?"; then
        _ssh_hint "declined: rerun adaptive_bootstrap to add them"
        return 0
    fi
    line="${payload%$'\n'}"
    # A file without a final newline would run the first key into its last line
    if [ -n "$(tail -c 1 "${file}")" ]; then
        payload=$'\n'"${payload}"
    fi
    printf '%s' "${payload}" | _bootstrap_exec tee -a "${file}" > /dev/null
    if ! grep -qxF -- "${line##*$'\n'}" "${file}"; then
        _ssh_fail "couldn't write ~/.ssh/authorized_keys"
        BOOTSTRAP_FAILED+=("couldn't add newer keys to ~/.ssh/authorized_keys")
        return 1
    fi
    local count
    count="$(printf '%s' "${payload}" | grep -c .)"
    _ssh_ok "added ${count} keys, so logins are now $(_pq_ssh_counts_text "$(_pq_ssh_authorized_counts)")"
    BOOTSTRAP_INSTALLED+=("added ${count} newer keys to ~/.ssh/authorized_keys")

    [ "${#retired[@]}" -gt 0 ] || return 0
    _ssh_note "${#retired[@]} of these machines archived the older key they log in with"
    if ! confirm "Remove those older keys from ~/.ssh/authorized_keys?"; then
        return 0
    fi
    if _pq_ssh_remove_authorized "${file}" "${retired[@]}"; then
        _ssh_ok "removed ${#retired[@]} older keys their machines no longer use"
        BOOTSTRAP_INSTALLED+=("removed ${#retired[@]} archived keys from ~/.ssh/authorized_keys")
    else
        _ssh_fail "couldn't remove them from ~/.ssh/authorized_keys"
        BOOTSTRAP_FAILED+=("couldn't remove archived keys from ~/.ssh/authorized_keys")
    fi
}

# bootstrap_pq_ssh_authorized_keys
#
# Counts the logins in ~/.ssh/authorized_keys by their strongest key and lists
# them, then asks the hosts in ~/.ssh/config for newer keys of the older ones.
function bootstrap_pq_ssh_authorized_keys() {
    local -r file="${HOME}/.ssh/authorized_keys"
    local owner types kind flags total=0 width=10 note
    local -a pq=() fallback=() hardware=() weak=() cas=() older=()
    if [ ! -s "${file}" ]; then
        _ssh_heading "Incoming" "~/.ssh/authorized_keys"
        _ssh_note "no keys, so nobody logs in here with a key"
        return 0
    fi
    while IFS=$'\t' read -r owner types kind flags; do
        [ -n "${owner}" ] || continue
        note=""
        case ",${flags}," in *,restricted,*) note="limited to one command" ;; esac
        case ",${flags}," in *,nocomment,*) note="${note:+${note}; }no comment" ;; esac
        case "${kind}" in
            pq) pq+=("${owner}") ;;
            fallback) fallback+=("${owner}") ;;
            hardware) hardware+=("${owner}"$'\t'"${types}"$'\t'"${note}") ;;
            weak) weak+=("${owner}"$'\t'"${types}"$'\t'"${note}") ;;
            ca) cas+=("${owner}"); continue ;;
        esac
        case ",${flags}," in *,older,*) older+=("${owner}") ;; esac
        total=$((total + 1))
        [ "${#owner}" -le "${width}" ] || width="${#owner}"
    done <<< "$(_pq_ssh_authorized_key_owners "${file}")"
    [ "${width}" -le 26 ] || width=26

    _ssh_heading "Incoming" "~/.ssh/authorized_keys" "${total} logins"
    local count_width="${#total}"
    _pq_ssh_count_row "${#pq[@]}" "${count_width}" "post-quantum" ${older[@]+"${older[@]}"} -- ${pq[@]+"${pq[@]}"}
    if [ "${#fallback[@]}" -gt 0 ]; then
        _pq_ssh_count_row "${#fallback[@]}" "${count_width}" "RSA 4096" ${older[@]+"${older[@]}"} -- "${fallback[@]}"
        _ssh_item "$(_bootstrap_join "${fallback[@]}")"
    fi
    if [ "${#hardware[@]}" -gt 0 ]; then
        _ssh_ok "$(printf '{{BOLD}}%-*s{{RESET}}  hardware key%s' "${count_width}" "${#hardware[@]}" "$([ "${#hardware[@]}" -eq 1 ] || echo s)") (security keys, not post-quantum)"
        _pq_ssh_login_rows "${width}" "${hardware[@]}"
    fi
    if [ "${#weak[@]}" -gt 0 ]; then
        _ssh_fail "$(printf '{{BOLD}}%-*s{{RESET}}  older' "${count_width}" "${#weak[@]}")"
        _pq_ssh_login_rows "${width}" "${weak[@]}"
    fi
    if [ "${#weak[@]}" -gt 0 ]; then
        bootstrap_pq_ssh_newer_authorized_keys || true
        if [ "$(_pq_ssh_authorized_counts | awk '{ print $4 }')" -gt 0 ]; then
            _ssh_next "to move the older logins, run this on each of their machines:" \
                "move the older logins in ~/.ssh/authorized_keys to RSA 4096 or post-quantum keys"
            _ssh_item "ssh-copy-id -i ~/.ssh/id_rsa.pub $(id -un 2> /dev/null || echo "${USER}")@$(hostname -s 2> /dev/null || hostname)" 2
        fi
    fi
    if [ "${#cas[@]}" -gt 0 ]; then
        _ssh_note "trusts certificates from ${#cas[@]} authorit$([ "${#cas[@]}" -eq 1 ] && echo y || echo ies): $(_bootstrap_join "${cas[@]}")"
    fi
    return 0
}

# _pq_ssh_count_row <count> <width> <label> <older owners>... -- <owners>...
#
# Prints a count row of the Incoming report: a yield sign for none, else a
# check mark, noting how many of the logins still list an older key too.
function _pq_ssh_count_row() {
    local -r count="${1}" width="${2}" label="${3}"
    shift 3
    local -a older=()
    while [ "$#" -gt 0 ] && [ "${1}" != -- ]; do
        older+=("${1}")
        shift
    done
    shift
    local owner n=0 text
    for owner in "$@"; do
        if printf '%s\n' ${older[@]+"${older[@]}"} | grep -qxF -- "${owner}"; then
            n=$((n + 1))
        fi
    done
    text="$(printf '{{BOLD}}%-*s{{RESET}}  %s' "${width}" "${count}" "${label}")"
    [ "${n}" -eq 0 ] || text="${text} (${n} still $([ "${n}" -eq 1 ] && echo lists || echo list) an older key too)"
    if [ "${count}" -eq 0 ]; then
        _ssh_warn "${text}"
    else
        _ssh_ok "${text}"
    fi
}

# _pq_ssh_login_rows <width> <owner<TAB>types<TAB>note>...
#
# Lists logins with their key types in an aligned column.
function _pq_ssh_login_rows() {
    local -r width="${1}"
    shift
    local row owner types note
    for row in "$@"; do
        IFS=$'\t' read -r owner types note <<< "${row}"
        _ssh_item "$(printf '{{BOLD}}%-*s{{RESET}}  {{DIM}}%s{{RESET}}' "${width}" "${owner}" "${types}")${note:+ (${note})}"
    done
}

# ---------------------------------------------------------------------------
# Step 10: GitHub
# ---------------------------------------------------------------------------

# _pq_ssh_public_blob <key>
#
# Prints `type blob` of a key's public half.
function _pq_ssh_public_blob() {
    local type blob
    [ -r "${1}.pub" ] || return 1
    read -r type blob _ < "${1}.pub" || [ -n "${blob}" ] || return 1
    printf '%s %s\n' "${type}" "${blob}"
}

# _pq_ssh_gh_ready
#
# Returns true when gh is installed and signed in to GitHub.
function _pq_ssh_gh_ready() {
    has_command "gh" && gh auth status --hostname github.com > /dev/null 2>&1 < /dev/null
}

# _pq_ssh_github_check <superseded key>...
#
# Finds the key GitHub logs you in with and the key git signs commits with,
# before older keys are archived. Sets `PQ_SSH_GITHUB_KEY` to the name of the
# key GitHub accepts (empty when unknown), `PQ_SSH_GITHUB_OLD` to the name of
# a superseded key it uses, and `PQ_SSH_SIGNING_OLD` to a superseded key git
# signs with.
function _pq_ssh_github_check() {
    PQ_SSH_GITHUB_KEY=""
    PQ_SSH_GITHUB_OLD=""
    PQ_SSH_SIGNING_OLD=""
    local key blob registered=""
    local -a candidates=("${HOME}/.ssh/id_rsa" "$@")

    if _pq_ssh_gh_ready; then
        registered="$(gh api user/keys --jq '.[].key' 2> /dev/null < /dev/null | awk '{ print $1 " " $2 }')" || registered=""
        for key in "${candidates[@]}"; do
            blob="$(_pq_ssh_public_blob "${key}")" || continue
            grep -qxF -- "${blob}" <<< "${registered}" || continue
            if [ "${key}" = "${HOME}/.ssh/id_rsa" ]; then
                _pq_ssh_rsa_ready && PQ_SSH_GITHUB_KEY="id_rsa"
            elif [ -z "${PQ_SSH_GITHUB_OLD}" ]; then
                PQ_SSH_GITHUB_OLD="${key##*/}"
            fi
        done
        PQ_SSH_GITHUB_KEY="${PQ_SSH_GITHUB_KEY:-${PQ_SSH_GITHUB_OLD}}"
    elif has_command "ssh" && [ -n "${BOOTSTRAP_SSH_GITHUB_PROBE-1}" ]; then
        for key in "${candidates[@]}"; do
            [ -r "${key}" ] && [ -r "${key}.pub" ] || continue
            [ "$(BOOTSTRAP_SSH_BATCH=1 _pq_ssh_probe git@github.com "${key}" "")" = accepted ] || continue
            if [ "${key}" = "${HOME}/.ssh/id_rsa" ]; then
                PQ_SSH_GITHUB_KEY="id_rsa"
                break
            fi
            PQ_SSH_GITHUB_OLD="${key##*/}"
            PQ_SSH_GITHUB_KEY="${PQ_SSH_GITHUB_OLD}"
        done
        [ "${PQ_SSH_GITHUB_KEY}" != id_rsa ] || PQ_SSH_GITHUB_OLD=""
    fi
    [ "${PQ_SSH_GITHUB_KEY}" != id_rsa ] || PQ_SSH_GITHUB_OLD=""

    if has_command "git"; then
        local signing format
        format="$(git config --global --get gpg.format 2> /dev/null)" || format=""
        signing="$(git config --global --get user.signingkey 2> /dev/null)" || signing=""
        if [ "${format}" = ssh ] && [ -n "${signing}" ]; then
            signing="$(_pq_ssh_config_key "${signing}")"
            signing="${signing%.pub}"
            for key in "$@"; do
                [ "${signing}" = "${key}" ] && PQ_SSH_SIGNING_OLD="${key##*/}"
            done
        fi
    fi
    return 0
}

# _pq_ssh_report_github_key
#
# Notes, in the Keys part, that GitHub or git signing still uses a key that is
# being archived. The GitHub part at the end offers the fix.
function _pq_ssh_report_github_key() {
    [ -z "${PQ_SSH_GITHUB_OLD:-}" ] || _ssh_warn "GitHub logs you in with ${PQ_SSH_GITHUB_OLD} (offered below)"
    [ -z "${PQ_SSH_SIGNING_OLD:-}" ] || _ssh_warn "git signs commits with ${PQ_SSH_SIGNING_OLD} (offered below)"
    return 0
}

# _pq_ssh_gh_add_key <type: authentication|signing>
#
# Adds id_rsa.pub to GitHub with gh and reports the outcome.
function _pq_ssh_gh_add_key() {
    local -r type="${1}" title="$(_pq_ssh_key_title)"
    local output
    if output="$(_bootstrap_exec gh ssh-key add "${HOME}/.ssh/id_rsa.pub" --type "${type}" --title "${title}" 2>&1 < /dev/null)"; then
        if [ "${type}" = signing ]; then
            _ssh_ok "added id_rsa.pub to GitHub as a signing key"
            _ssh_item "keep the older key there, so your older commits stay verified"
        else
            _ssh_ok "added id_rsa.pub as \"${title}\""
        fi
        BOOTSTRAP_INSTALLED+=("added id_rsa.pub to GitHub$([ "${type}" = signing ] && echo " as a signing key")")
        return 0
    fi
    if grep -qi 'admin:public_key\|admin:ssh_signing_key\|scope' <<< "${output}"; then
        _ssh_next "gh needs more access to add keys. Run:" "give gh access to add keys: gh auth refresh -s admin:public_key,admin:ssh_signing_key"
        _ssh_item "gh auth refresh -s admin:public_key,admin:ssh_signing_key" 2
    else
        _ssh_fail "GitHub rejected the key (${output%%$'\n'*})"
    fi
    BOOTSTRAP_FAILED+=("couldn't add id_rsa.pub to GitHub")
    return 1
}

# _pq_ssh_switch_signing
#
# Points git's commit signing at id_rsa, adds it to the allowed signers file
# when one is set, and adds it to GitHub as a signing key.
function _pq_ssh_switch_signing() {
    local -r pub="${HOME}/.ssh/id_rsa.pub"
    if ! _bootstrap_exec git config --global user.signingkey "~/.ssh/id_rsa.pub"; then
        _ssh_fail "couldn't change git's signing key"
        BOOTSTRAP_FAILED+=("couldn't switch git signing to id_rsa")
        return 1
    fi
    _ssh_ok "git signs with id_rsa"
    _ssh_item "user.signingkey = ~/.ssh/id_rsa.pub"
    BOOTSTRAP_INSTALLED+=("switched git commit signing to id_rsa")
    local signers email
    signers="$(git config --global --get gpg.ssh.allowedSignersFile 2> /dev/null)" || signers=""
    if [ -n "${signers}" ]; then
        signers="$(_pq_ssh_config_key "${signers}")"
        email="$(git config --global --get user.email 2> /dev/null)" || email="*"
        if ! grep -qF -- "$(_pq_ssh_public_blob "${HOME}/.ssh/id_rsa" | cut -d' ' -f2)" "${signers}" 2> /dev/null; then
            printf '%s %s\n' "${email}" "$(_pq_ssh_public_blob "${HOME}/.ssh/id_rsa")" | _bootstrap_exec tee -a "${signers}" > /dev/null \
                && _ssh_item "added to $(_ssh_tilde "${signers}")"
        fi
    fi
    _pq_ssh_gh_ready && _pq_ssh_gh_add_key signing
    return 0
}

# bootstrap_pq_ssh_github
#
# The GitHub part of step 10: offers to add id_rsa.pub to the GitHub account
# with gh when GitHub still logs you in with an archived key, and to sign
# commits with id_rsa when git signed with one. GitHub has no post-quantum
# keys yet, so the RSA 4096 key is the one it gets.
function bootstrap_pq_ssh_github() {
    [ -n "${PQ_SSH_GITHUB_KEY:-}${PQ_SSH_SIGNING_OLD:-}" ] || return 0
    _pq_ssh_rsa_ready || return 0
    _ssh_heading "GitHub"
    if [ "${PQ_SSH_GITHUB_KEY:-}" = id_rsa ]; then
        _ssh_ok "GitHub accepts id_rsa$(_pq_ssh_key_usable && echo " (GitHub has no post-quantum keys yet)")"
    elif [ -n "${PQ_SSH_GITHUB_OLD:-}" ]; then
        if ! has_command "gh"; then
            _ssh_next "gh isn't installed, so add ~/.ssh/id_rsa.pub at" "add ~/.ssh/id_rsa.pub to GitHub"
            _ssh_item "https://github.com/settings/keys" 2
        elif ! _pq_ssh_gh_ready; then
            _ssh_next "gh isn't signed in, so run gh auth login and rerun adaptive_bootstrap, or add ~/.ssh/id_rsa.pub at" \
                "add ~/.ssh/id_rsa.pub to GitHub"
            _ssh_item "https://github.com/settings/keys" 2
        elif confirm "Add id_rsa.pub to your GitHub account with gh?"; then
            if _pq_ssh_gh_add_key authentication; then
                if [ "$(BOOTSTRAP_SSH_BATCH=1 _pq_ssh_probe git@github.com "${HOME}/.ssh/id_rsa" "")" = accepted ]; then
                    _ssh_ok "GitHub now accepts id_rsa"
                fi
            fi
        else
            _ssh_hint "declined: rerun adaptive_bootstrap to add it"
        fi
    fi
    if [ -n "${PQ_SSH_SIGNING_OLD:-}" ]; then
        if confirm "Sign commits with id_rsa$(_pq_ssh_gh_ready && echo ", and add it to GitHub as a signing key")?"; then
            _pq_ssh_switch_signing
        else
            _ssh_next "point git's user.signingkey at ~/.ssh/id_rsa.pub" \
                "point git's user.signingkey at ~/.ssh/id_rsa.pub, since ${PQ_SSH_SIGNING_OLD} was archived"
        fi
    fi
}

# ---------------------------------------------------------------------------
# Step 10: archived keys
# ---------------------------------------------------------------------------

# _pq_ssh_archived_keys
#
# Prints the archived private keys in ~/.ssh.
function _pq_ssh_archived_keys() {
    local file
    for file in "${HOME}/.ssh/"*_old "${HOME}/.ssh/"*_old[0-9]*; do
        [ -f "${file}" ] || continue
        [[ "${file}" != *.pub ]] || continue
        printf '%s\n' "${file}"
    done
}

# bootstrap_pq_ssh_cleanup <keys archived during this run>
#
# Offers to delete archived keys once every host in ~/.ssh/config accepts the
# new keys and GitHub no longer uses them. Keys archived during this run are
# kept, so they stay available while hosts outside ~/.ssh/config move over.
# Deleting a key also removes its `IdentityFile` lines.
function bootstrap_pq_ssh_cleanup() {
    local -r fresh="${1:-}"
    local key
    local -a keys=()
    while IFS= read -r key; do
        [ -n "${key}" ] || continue
        grep -qxF -- "${key}" <<< "${fresh}" && continue
        [ "${PQ_SSH_GITHUB_OLD:-}_old" != "${key##*/}" ] || continue
        keys+=("${key}")
    done <<< "$(_pq_ssh_archived_keys)"
    [ "${#keys[@]}" -gt 0 ] || return 0
    [ "${PQ_SSH_HOSTS_CHECKED:-0}" -gt 0 ] && [ "${PQ_SSH_HOSTS_PENDING:-1}" -eq 0 ] || return 0

    local -a names=()
    for key in "${keys[@]}"; do
        names+=("${key##*/}")
    done
    _ssh_heading "Archived keys"
    _ssh_note "$(_bootstrap_join "${names[@]}") $([ "${#names[@]}" -eq 1 ] && echo is || echo are) still in ~/.ssh (no host in ~/.ssh/config needs $([ "${#names[@]}" -eq 1 ] && echo it || echo them) any more)"
    confirm "Delete $(_bootstrap_join "${names[@]}")?" || return 0
    local suffix deleted=0
    for key in "${keys[@]}"; do
        for suffix in "" .pub -cert.pub; do
            [ ! -e "${key}${suffix}" ] || _bootstrap_exec rm -f "${key}${suffix}" || true
        done
        if [ ! -e "${key}" ]; then
            _ssh_ok "deleted ${key##*/}"
            BOOTSTRAP_INSTALLED+=("deleted ${key##*/}")
            deleted=1
        else
            _ssh_fail "couldn't delete ${key##*/}"
            BOOTSTRAP_FAILED+=("couldn't delete ${key##*/}")
        fi
    done
    [ "${deleted}" -eq 0 ] || _pq_ssh_apply_config "$(_pq_ssh_key_usable && echo 1 || echo 0)" || true
}

# ---------------------------------------------------------------------------
# Step 10
# ---------------------------------------------------------------------------

# bootstrap_step_pq_ssh
#
# Step 10: post-quantum (ML-DSA-44 + Ed25519) SSH keys, with RSA 4096 as the
# fallback where OpenSSH or a host cannot use them. The Keys part upgrades
# OpenSSH where it safely can, creates the keys and archives the ones they
# replace. Outgoing points ~/.ssh/config at the new keys and adds them to its
# hosts, Incoming reports and improves the logins in ~/.ssh/authorized_keys,
# and GitHub gets the RSA key and the signing key.
function bootstrap_step_pq_ssh() {
    local before
    before="$(_pq_ssh_archived_keys)"
    _bootstrap_step_pq_ssh_keys || return 1
    local fresh rc=0
    fresh="$(comm -13 <(printf '%s\n' "${before}" | sort) <(_pq_ssh_archived_keys | sort))"

    _ssh_heading "Outgoing" "~/.ssh/config"
    bootstrap_pq_ssh_config || rc=1
    bootstrap_pq_ssh_hosts || rc=1
    if is_linux || is_mac; then
        bootstrap_pq_ssh_proxmox || rc=1
        if [ -n "$(_pq_ssh_sshd 2> /dev/null)" ] || [ -s "${HOME}/.ssh/authorized_keys" ]; then
            bootstrap_pq_ssh_authorized_keys || rc=1
        elif is_linux; then
            _ssh_heading "Incoming" "no SSH server installed"
        fi
    fi
    bootstrap_pq_ssh_github || rc=1
    bootstrap_pq_ssh_cleanup "${fresh}" || rc=1
    _ssh_protect_files
    return "${rc}"
}
