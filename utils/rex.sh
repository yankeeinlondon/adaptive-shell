#!/usr/bin/env bash

# Detection of the Rex terminal multiplexer (https://superlogical.com/rex)
# and its server. Nothing in this file changes the host.

# Source guard - must be BEFORE path setup to prevent re-execution
[[ -n "${__REX_SH_LOADED:-}" ]] && declare -f "is_rex" > /dev/null && return
__REX_SH_LOADED=1

if [ -z "${ADAPTIVE_SHELL:-}" ]; then
    UTILS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    ROOT="${UTILS%"/utils"}"
else
    ROOT="${ADAPTIVE_SHELL}"
    UTILS="${ROOT}/utils"
fi

# shellcheck source="./os.sh"
source "${UTILS}/os.sh"
# shellcheck source="./detection.sh"
source "${UTILS}/detection.sh"

# is_rex
#
# Returns true when the current terminal is Rex. SSH passes on `TERM` but not
# the other variables, so this also holds on a host reached from a Rex terminal.
function is_rex() {
    [ "${TERM_PROGRAM:-}" = "rex" ] || [ "${TERM:-}" = "xterm-rex" ] || [ -n "${REX_BLOCK:-}" ]
}

# rex_installed
#
# Returns true when the `rex` on PATH is the multiplexer. Several package
# managers carry an unrelated `rex`, a Perl automation framework.
function rex_installed() {
    has_command "rex" || return 1
    case "$(rex server --help 2> /dev/null)" in
        *"Rex server"*) return 0 ;;
        *) return 1 ;;
    esac
}

# _rex_user_systemctl <args...>
#
# Runs `systemctl --user`, which needs XDG_RUNTIME_DIR; `su` and some
# containers leave it unset.
function _rex_user_systemctl() {
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" systemctl --user "$@" 2> /dev/null
}

# _rex_windows_service
#
# Prints the start mode and command line of the Windows service that runs Rex.
function _rex_windows_service() {
    has_command "powershell.exe" || return 1
    # shellcheck disable=SC2016
    powershell.exe -NoProfile -Command 'Get-CimInstance Win32_Service |
        Where-Object { $_.PathName -match "rex.*server run" } |
        ForEach-Object { $_.StartMode + " " + $_.PathName }' 2> /dev/null < /dev/null | tr -d '\r'
}

# _rex_mac_service
#
# Prints launchd's description of the Rex server on macOS.
function _rex_mac_service() {
    has_command "launchctl" || return 1
    local label
    label="$(launchctl list 2> /dev/null | awk '$3 ~ /^com\.superlogical\.rex\.server/ { print $3; exit }')"
    [ -n "${label}" ] && launchctl print "gui/$(id -u)/${label}" 2> /dev/null
}

# _rex_service
#
# Prints which service manager runs the Rex server: `user` or `system` for
# systemd, `openrc`, `launchd` or `windows`. Returns 1 when none does.
function _rex_service() {
    if is_windows; then
        [ -n "$(_rex_windows_service)" ] && echo "windows"
    elif is_mac; then
        [ -n "$(_rex_mac_service)" ] && echo "launchd"
    elif has_command "systemctl"; then
        # Both commands succeed when at least one of the units matches
        if _rex_user_systemctl -q is-enabled rex.socket rex.service ||
            _rex_user_systemctl -q is-active rex.socket rex.service; then
            echo "user"
        elif systemctl -q is-enabled rex.socket rex.service 2> /dev/null ||
            systemctl -q is-active rex.socket rex.service 2> /dev/null; then
            echo "system"
        else
            return 1
        fi
    elif has_command "rc-service"; then
        if _rex_openrc_enabled || rc-service rex status > /dev/null 2>&1; then
            echo "openrc"
        else
            return 1
        fi
    else
        return 1
    fi
}

# _rex_openrc_enabled
#
# Returns true when OpenRC starts Rex in one of its runlevels.
function _rex_openrc_enabled() {
    has_command "rc-update" && rc-update show 2> /dev/null | grep -qE '^ *rex \|'
}

# _rex_service_command <service>
#
# Prints the command line that the service manager starts the server with.
function _rex_service_command() {
    local unit=""
    case "${1:-}" in
        user) unit="$(_rex_user_systemctl show rex.service -p ExecStart)" ;;
        system) unit="$(systemctl show rex.service -p ExecStart 2> /dev/null)" ;;
        launchd) _rex_mac_service | tr '\n\t' '  ' ;;
        windows) _rex_windows_service ;;
        openrc) cat /etc/conf.d/rex 2> /dev/null ;;
    esac
    [ -z "${unit}" ] || printf '%s\n' "${unit}" | sed -n 's/.*argv\[\]=\(.*\) ; ignore_errors=.*/\1/p'
}

# _rex_command_has_tailscale <command>
#
# Returns true when a server command line turns Tailscale on.
function _rex_command_has_tailscale() {
    printf '%s\n' "${1:-}" | grep -qE -e '--tailscale(=true)?([^=[:alnum:]-]|$)'
}

# _rex_tailscale_name [service]
#
# Prints the tailnet DNS name of the running Rex server. Returns 1 when the
# server is not connected to a tailnet.
function _rex_tailscale_name() {
    local dns_name
    if [ "${1:-}" = "system" ] || [ "${1:-}" = "openrc" ]; then
        dns_name="$(rex -S unix:///run/rex/server.sock server status --json --autostart=false 2> /dev/null < /dev/null)"
    else
        dns_name="$(rex server status --json --autostart=false 2> /dev/null < /dev/null)"
    fi
    dns_name="$(printf '%s' "${dns_name}" | tr -d '\r\n' |
        sed -n 's/.*"tailscale": *{ *"state": *"running"[^{}]*"dns_name": *"\([^"]*\)".*/\1/p')"
    [ -n "${dns_name}" ] && printf '%s\n' "${dns_name%.}"
}

# _rex_lingers
#
# Returns true when systemd starts this account's services at boot instead of
# at the first login.
function _rex_lingers() {
    [ "$(loginctl show-user "$(id -un)" -p Linger 2> /dev/null)" = "Linger=yes" ]
}

# runs_rex_server
#
# Returns true when this host runs the Rex server as a service. A server that
# a `rex` command started by itself does not count.
function runs_rex_server() {
    _rex_service > /dev/null
}

# runs_rex_server_with_tailscale
#
# Returns true when this host runs the Rex server as a service and that server
# is now connected to a tailnet with its own node.
function runs_rex_server_with_tailscale() {
    local service
    service="$(_rex_service)" || return 1
    rex_installed || return 1
    # Asking for the status would start a server that waits on its socket
    case "${service}" in
        user) _rex_user_systemctl -q is-active rex.service || return 1 ;;
        system) systemctl -q is-active rex.service 2> /dev/null || return 1 ;;
    esac
    _rex_tailscale_name "${service}" > /dev/null
}

# rex_server_starts_with_machine
#
# Returns true when the Rex server starts at boot without a login or a `rex`
# command. A server now on a tailnet must also start with Tailscale on, since
# `rex server tailscale on` only lasts until the server stops.
#
# An enabled `rex.socket` is not enough, although `rex server install` stops
# there: the server then waits for the first local `rex` command and cannot be
# reached from other machines.
function rex_server_starts_with_machine() {
    local service
    service="$(_rex_service)" || return 1
    case "${service}" in
        user) _rex_user_systemctl -q is-enabled rex.service && _rex_lingers ;;
        system) systemctl -q is-enabled rex.service 2> /dev/null ;;
        openrc) _rex_openrc_enabled ;;
        launchd) _rex_mac_service | grep -qiE 'runatload|keepalive' ;;
        windows) _rex_windows_service | grep -q '^Auto ' ;;
        *) return 1 ;;
    esac || return 1

    ! runs_rex_server_with_tailscale ||
        _rex_command_has_tailscale "$(_rex_service_command "${service}")"
}
