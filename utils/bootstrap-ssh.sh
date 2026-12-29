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
# Prints the default elliptic-curve identities, which the post-quantum and
# RSA 4096 keys replace. Hardware-backed `_sk` keys and keys under other names
# are not listed.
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

# _pq_ssh_retire_curve_keys [key]...
#
# Archives the elliptic-curve keys once a stronger key can take over: the
# post-quantum key, or the RSA 4096 key while OpenSSH cannot use one. Returns
# true when a key was archived.
function _pq_ssh_retire_curve_keys() {
    [ "$#" -gt 0 ] || return 1
    if ! _pq_ssh_key_usable && ! _pq_ssh_rsa_ready; then
        logc "    - keeping the elliptic-curve keys until a post-quantum or RSA 4096 key is in place"
        return 1
    fi
    local key archived=1
    for key in "$@"; do
        _pq_ssh_archive_key "${key}" && archived=0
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
    _pq_ssh_rsa_ready || return 0

    local use_pq=0 file staged
    _pq_ssh_key_usable && use_pq=1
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
    if _pq_ssh_key_usable && _pq_ssh_works "${alias}" "${pq}" "$(_pq_ssh_key_type "${pq}")"; then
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
    has_command "ssh" && _pq_ssh_rsa_ready || return 0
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
    if [ "${#hosts[@]}" -eq 0 ]; then
        logc "    - {{DIM}}~/.ssh/config names no hosts, so none were checked for your new keys{{RESET}}"
        return 0
    fi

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
                elif [ "${status}" = rsa ] && ! _pq_ssh_key_usable; then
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

# _pq_ssh_authorized_key_owners [file]
#
# Prints `owner<TAB>keys<TAB>kind` for each owner in authorized_keys, with keys
# grouped by their comment. The kind is `pq` for an owner with a post-quantum
# key, `fallback` when every key is RSA with at least 4096 bits, else `weak`.
# An RSA key's size is read from the length of its encoded form.
function _pq_ssh_authorized_key_owners() {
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
            else if (type ~ /mldsa/) { pq[owner] = 1; type = "post-quantum" }
            if (type == "ssh-rsa") {
                # An RSA 4096 public key is 535 bytes, or 716 characters, and a 3072-bit one is 544
                if (length($(i + 1)) >= 700) type = "RSA 4096"
                else { type = "RSA under 4096 bits"; weak[owner] = 1 }
            } else weak[owner] = 1
            if (!(owner in types)) { order[++n] = owner; types[owner] = type }
            else if (index(", " types[owner] ", ", ", " type ", ") == 0) types[owner] = types[owner] ", " type
        }
        END {
            for (k = 1; k <= n; k++) {
                owner = order[k]
                kind = (owner in pq) ? "pq" : (owner in weak) ? "weak" : "fallback"
                printf "%s\t%s\t%s\n", owner, types[owner], kind
            }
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
    has_command "ssh" && _pq_ssh_authorized_key_owners "${file}" | grep -qv $'\tpq$' || return 0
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
# Counts the owners in ~/.ssh/authorized_keys by their strongest kind of key,
# then lists those that reach this host without a post-quantum key. Those with
# only an RSA 4096 key use the accepted fallback and are listed apart from
# those with anything weaker, which get a follow-up.
function bootstrap_pq_ssh_authorized_keys() {
    local owner types kind pq=0
    local -a fallback=() weak=()
    while IFS=$'\t' read -r owner types kind; do
        case "${kind}" in
            pq) pq=$((pq + 1)) ;;
            fallback) fallback+=("{{BOLD}}${owner}{{RESET}}") ;;
            weak) weak+=("{{BOLD}}${owner}{{RESET}} {{DIM}}(${types}){{RESET}}") ;;
        esac
    done <<< "$(_pq_ssh_authorized_key_owners)"
    [ $((pq + ${#fallback[@]} + ${#weak[@]})) -gt 0 ] || return 0

    logc "    - logins in ~/.ssh/authorized_keys: {{BOLD}}${pq}{{RESET}} post-quantum, {{BOLD}}${#fallback[@]}{{RESET}} RSA 4096, {{BOLD}}${#weak[@]}{{RESET}} older"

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

# _pq_ssh_upgrade_blocked <needs upgrade: 1|0> [sshd]
#
# Returns true, with a follow-up, when OpenSSH needs an upgrade for
# post-quantum keys that the bootstrap must not attempt.
function _pq_ssh_upgrade_blocked() {
    [ "${1}" -eq 1 ] || return 1
    if ! _pq_ssh_can_upgrade; then
        if is_windows; then
            logc "    - install a current Git for Windows or another OpenSSH client with standardized post-quantum keys, then run {{BOLD}}adaptive_bootstrap{{RESET}} again"
        else
            logc "    - upgrade OpenSSH yourself, then run {{BOLD}}adaptive_bootstrap{{RESET}} again"
        fi
        BOOTSTRAP_TODO+=("upgrade OpenSSH for post-quantum keys")
        return 0
    fi
    if [ -n "${2:-}" ] && _pq_ssh_sshd_names_experimental; then
        logc "    - {{YELLOW}}WARN:{{RESET}} this server's settings name {{BOLD}}ssh-mldsa44-ed25519@openssh.com{{RESET}}, which would stop sshd from starting after the upgrade"
        BOOTSTRAP_TODO+=("remove ssh-mldsa44-ed25519@openssh.com from sshd_config, then rerun adaptive_bootstrap to upgrade OpenSSH")
        return 0
    fi
    return 1
}

# _pq_ssh_keys_question <post-quantum possible: 1|0> <missing> <retiring> <superseded> <needs RSA: 1|0>
#
# Prints the question that covers what the key step is about to do. The
# counts are those of its lists of missing, retiring and superseded keys.
function _pq_ssh_keys_question() {
    local -r pq_possible="${1}" missing="${2}" retiring="${3}" superseded="${4}" needs_rsa="${5}"
    if [ "${pq_possible}" -eq 0 ]; then
        if [ "${superseded}" -gt 0 ]; then
            echo "Use an RSA 4096 key in place of your elliptic-curve keys until post-quantum keys are available?"
        elif [ "${needs_rsa}" -eq 1 ]; then
            echo "Create an RSA 4096 key until post-quantum keys are available?"
        else
            echo "Remove the staged RSA key?"
        fi
    elif [ "${missing}" -gt 0 ]; then
        echo "Enable post-quantum SSH keys (ML-DSA-44 + Ed25519), with an RSA 4096 fallback?"
    elif [ "${retiring}" -gt 0 ]; then
        echo "Archive the SSH keys that your post-quantum key replaces?"
    else
        echo "Remove the staged RSA key?"
    fi
}

# _bootstrap_step_pq_ssh_keys
#
# The local part of step 10: OpenSSH, keys and the SSH server. When OpenSSH
# cannot get post-quantum keys, the RSA 4096 key still replaces the
# elliptic-curve keys, since it is the preferred fallback.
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
    local user_key_experimental=0 upgrade_status=0 pq_possible=1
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
        retiring+=("{{BOLD}}${key##*/}{{RESET}} → ${old##*/}")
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
    _pq_ssh_upgrade_blocked "${needs_upgrade}" "${sshd}" && pq_possible=0
    # Without post-quantum keys, only the RSA 4096 key and the archiving remain
    if [ "${pq_possible}" -eq 0 ] && [ "${needs_rsa_key}" -eq 0 ] && [ "${#superseded[@]}" -eq 0 ] \
        && [ ! -d "${staged_dir}" ]; then
        return 0
    fi
    confirm "$(_pq_ssh_keys_question "${pq_possible}" "${#missing[@]}" "${#retiring[@]}" "${#superseded[@]}" "${needs_rsa_key}")" || return 0

    # The fallback works with any OpenSSH, so it does not depend on the upgrade
    if [ "${needs_rsa_key}" -eq 1 ] && _pq_ssh_create_rsa_key && [ -n "${rsa_old}" ]; then
        archived=1
    fi

    if [ "${pq_possible}" -eq 1 ] && [ "${needs_upgrade}" -eq 1 ]; then
        _pq_ssh_upgrade || upgrade_status=$?
        case "${upgrade_status}" in
            0) BOOTSTRAP_INSTALLED+=("OpenSSH upgrade") ;;
            2)
                # Not a failure: the RSA key takes over, and the later steps set it up on hosts
                logc "    - this host's package sources do not offer {{BOLD}}OpenSSH 10.6{{RESET}} yet, so it stays on the RSA 4096 key"
                BOOTSTRAP_TODO+=("rerun adaptive_bootstrap for post-quantum SSH once this host's package sources offer OpenSSH 10.6")
                pq_possible=0
                ;;
            *)
                logc "    - {{YELLOW}}WARN:{{RESET}} could not upgrade OpenSSH for post-quantum keys"
                BOOTSTRAP_FAILED+=("post-quantum SSH")
                _ssh_protect_files
                return 1
                ;;
        esac
    fi

    if [ "${pq_possible}" -eq 1 ]; then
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
    fi

    _pq_ssh_retire_curve_keys ${superseded[@]+"${superseded[@]}"} && archived=1
    if [ "${archived}" -eq 1 ]; then
        BOOTSTRAP_TODO+=("use 'ssh -i ~/.ssh/<key>_old' for hosts that only know an archived key")
    fi
    _pq_ssh_remove_staged_rsa

    [ "${pq_possible}" -eq 0 ] || bootstrap_pq_ssh_side_channels
    _ssh_protect_files
}
