#!/usr/bin/env bash

# Source guard - must be BEFORE path setup to prevent re-execution
[[ "${__DETECTION_SH_LOADED:-}" == "f40fd6dc" ]] && declare -f "get_shell" > /dev/null && return 0
__DETECTION_SH_LOADED="f40fd6dc"

if [ -z "${ADAPTIVE_SHELL}" ] || [[ "${ADAPTIVE_SHELL}" == "" ]]; then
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

# shellcheck source="./logging.sh" extended-analysis=false
source "${UTILS}/logging.sh"
# shellcheck source="./os.sh" extended-analysis=false
source "${UTILS}/os.sh"
# shellcheck source="./text.sh" extended-analysis=false
source "${UTILS}/text.sh"
# shellcheck source="./empty.sh" extended-analysis=false
source "${UTILS}/empty.sh"

# get_shell
#
# Return the *name* of the current interactive shell (not a path).
function get_shell() {
  # Prefer version vars (fast, reliable)
  if [ -n "${ZSH_VERSION-}" ];  then printf '%s\n' zsh;  return; fi
  if [ -n "${BASH_VERSION-}" ]; then printf '%s\n' bash; return; fi
  if [ -n "${FISH_VERSION-}" ]; then printf '%s\n' fish; return; fi

  # Fallback to $SHELL or the process name
  if [ -n "${SHELL-}" ]; then
    printf '%s\n' "$(basename -- "$SHELL")"; return
  fi

  # POSIX-ish fallback
  if command -v ps >/dev/null 2>&1; then
    ps -p $$ -o comm= 2>/dev/null | awk -F/ '{print $NF}' | sed 's/^-*//'
    return
  fi

  printf '%s\n' sh
}

# is_pve_host
#
# Returns an exit code which indicates whether the given machine is
# a PVE host or not.
function is_pve_host() {
    if has_command "pveversion"; then
        debug "is_pve_host" "is a pve node"
        return 0
    else
        debug "is_pve_host" "is NOT a pve node"
        return 1
    fi
}


# is_root_user()
#
# Returns 0 if the current user is root (UID 0), 1 otherwise.
function is_root_user() {
    [ "$(id -u)" -eq 0 ]
}

# is_pve_container
#
# Check for an LXC or KVM guest with locally configured Proxmox API credentials.
# Use is_pve_lxc or is_pve_vm for an API-backed placement check.
function is_pve_container() {
    source "${UTILS}/pve.sh"
    # A guest can be managed by Proxmox when it uses LXC or KVM.
    if ! is_lxc && ! is_kvm_vm; then
        return 1
    fi

    # Must have API key access
    has_pve_api_key
}

# is_pve_aware
#
# returns true when a non PVE host or container has set the
# PVE_API_TOKEN
function is_pve_aware() {
    if ! is_pve_container && ! is_pve_host; then
        if is_empty "${PVE_API_TOKEN:-}"; then
            return 1
        else
            return 0
        fi
    else
        return 1
    fi
}


# is_zsh()
#
# returns true/false based on whether the current shell is zsh.
function is_zsh() {
    [ -n "${ZSH_VERSION-}" ];
}

# is_bash()
#
# returns true/false based on whether the current shell is zsh.
function is_bash() {
    # Fast path: check for Bash-specific variable
    [ -n "${BASH_VERSION-}" ] && return 0

    # Fallback using normalized get_shell
    [[ "$(get_shell)" == "bash" ]]
}

# is_fish()
#
# returns true/false based on whether the current shell is zsh.
function is_fish() {
    # Fast path: check for Fish-specific variable
    [ -n "${FISH_VERSION-}" ] && return 0

    # Fallback using normalized get_shell
    [[ "$(get_shell)" == "fish" ]]
}

# is_nushell()
#
# returns true/false based on whether the current shell is nushell
is_nushell()   { [[ "$(get_shell)" == "nu" ]]; }

# is_xonsh()
#
# returns true/false based on whether the current shell is xonsh ("conch shell" a
# based shell.)
is_xonsh(){ [[ "$(get_shell)" == "xonsh" ]]; }

# is_docker_container
#
# Check whether the current Linux environment is a Docker container.
function is_docker_container() {
    [[ "$(uname -s)" != "Linux" ]] && return 1

    local container_type
    if has_command systemd-detect-virt &&
        container_type="$(systemd-detect-virt --container 2>/dev/null)"; then
        [[ "$container_type" == docker ]]
        return $?
    fi

    [[ -f /.dockerenv ]] || grep -qiE \
        '(^|[:/])(docker/[0-9a-f]{12,64}|docker-[0-9a-f]{12,64}[.]scope)(/|$)' \
        /proc/1/cgroup /proc/self/cgroup 2>/dev/null
}

# is_docker
#
# Compatibility alias for is_docker_container.
function is_docker() {
    is_docker_container
}

# is_docker_host
#
# Check whether Docker Engine responds through a local socket or Windows named pipe.
function is_docker_host() {
    has_command docker || return 1

    local context_endpoint endpoint components runtime_dir
    local -a endpoints
    context_endpoint="$(command docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)" || context_endpoint=''

    if is_windows; then
        endpoints=( 'npipe:////./pipe/docker_engine' )
    else
        runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        endpoints=( 'unix:///var/run/docker.sock' "unix://${runtime_dir}/docker.sock"
            "unix://${HOME}/.docker/run/docker.sock" "unix://${HOME}/.docker/desktop/docker.sock" )
    fi

    for endpoint in "${DOCKER_HOST:-}" "$context_endpoint" "${endpoints[@]}"; do
        case "$endpoint" in
            unix:///*) [[ -S "${endpoint#unix://}" ]] || continue ;;
            npipe:////./pipe/*) ;;
            *) continue ;;
        esac
        if components="$(DOCKER_HOST='' DOCKER_CONTEXT='' DOCKER_TLS='' DOCKER_TLS_VERIFY='' \
            MSYS2_ARG_CONV_EXCL=npipe: command docker --host "$endpoint" version \
            --format '{{range .Server.Components}}{{println .Name}}{{end}}' 2>/dev/null)" &&
            printf '%s\n' "$components" | grep -qx Engine; then
            return 0
        fi
    done
    return 1
}

# is_lxc()
#
# Check for LXC container (Linux only)
is_lxc() {
    [[ "$(uname -s)" != "Linux" ]] && return 1

    local container_type
    if has_command systemd-detect-virt &&
        container_type="$(systemd-detect-virt --container 2>/dev/null)"; then
        [[ "$container_type" == lxc || "$container_type" == lxc-libvirt ]]
        return $?
    fi

    ( tr '\000' '\n' 2>/dev/null < /proc/1/environ ) |
        grep -x -e 'container=lxc' -e 'container=lxc-libvirt' >/dev/null ||
        grep -qiE '(^|[:/])lxc([./-]|$)' /proc/1/cgroup 2>/dev/null
}

# is_pve_lxc
#
# Check whether this LXC matches a running container on the configured Proxmox API.
# Requires API access and an interface MAC that matches the container configuration.
function is_pve_lxc() {
    is_lxc || return 1
    source "${UTILS}/pve.sh" || return 1
    _pve_guest_location lxc false true >/dev/null 2>&1 || return 1
}

# is_vm
#
# Check for VM (any hypervisor) - Linux only
# Note: This detects Linux VMs via /proc and /sys interfaces.
# Windows/macOS have different virtualization detection mechanisms.
is_vm() {
    # These checks only apply to Linux
    [[ "$(uname -s)" != "Linux" ]] && return 1

    # Check common VM indicators
    if grep -q 'hypervisor' /proc/cpuinfo 2>/dev/null ||
       ( [ -f /sys/class/dmi/id/product_name ] &&
         grep -qi -e 'qemu' -e 'kvm' /sys/class/dmi/id/product_name ); then
        return 0
    fi
    return 1
}

# is_kvm_vm
#
# Check if running in a KVM/QEMU VM specifically (Linux only).
# This is the virtualization technology used by Proxmox VE,
# but also by other hypervisors (libvirt, oVirt, OpenStack, etc.)
is_kvm_vm() {
    # These checks only apply to Linux
    [[ "$(uname -s)" != "Linux" ]] && return 1

    # Method 1: Use systemd-detect-virt if available (most reliable)
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        local virt_type
        virt_type=$(systemd-detect-virt --vm 2>/dev/null)
        if [[ "$virt_type" == "kvm" || "$virt_type" == "qemu" ]]; then
            return 0
        fi
    fi

    # Method 2: Check DMI/SMBIOS for QEMU manufacturer
    if [ -f /sys/class/dmi/id/sys_vendor ]; then
        if grep -qi 'qemu' /sys/class/dmi/id/sys_vendor 2>/dev/null; then
            return 0
        fi
    fi

    # Method 3: Check product name for KVM
    if [ -f /sys/class/dmi/id/product_name ]; then
        if grep -qi -e 'kvm' -e 'qemu' /sys/class/dmi/id/product_name 2>/dev/null; then
            return 0
        fi
    fi

    return 1
}

# is_pve_vm
#
# Check whether this Linux QEMU/KVM guest matches a running Proxmox VM.
# Requires API access and an interface MAC that matches the VM configuration.
function is_pve_vm() {
    is_kvm_vm || return 1
    if is_lxc || is_docker ||
        { has_command systemd-detect-virt && systemd-detect-virt --container --quiet 2>/dev/null; }; then
        return 1
    fi

    source "${UTILS}/pve.sh" >/dev/null 2>&1 || return 1
    _pve_guest_location qemu false true >/dev/null 2>&1 || return 1
}

# using_bash_3
#
# tests whether the host OS has bash version 3 installed
function using_bash_3() {
    local -r version=$(bash_version)

    if starts_with "3" "${version}"; then
        debug "using_bash_3" "IS version 3 variant!"
        return 0
    else
        debug "using_bash_3" "is not version 3 variant"
        return 1
    fi
}

# bash_version()
#
# returns the version number of bash for the host OS
function bash_version() {
    local version
    version=$(bash --version)
    version=$(strip_after "(" "$version")
    version=$(strip_before "version " "$version")

    echo "$version"
}


# get_arch()
#
# Gets the system architecture in standardized format
function get_arch() {
    case $(os) in
        linux|macos)
            local arch
            arch=$(uname -m)
            # Normalize architecture names
            case $arch in
                x86_64)    echo "x86_64" ;;
                aarch64)   echo "arm64" ;;
                armv7l)    echo "armv7" ;;
                armv6l)    echo "armv6" ;;
                *)         echo "$arch" ;;
            esac
            ;;
        windows)
            # Check environment variables first
            if [ -n "$PROCESSOR_ARCHITECTURE" ]; then
                case "$PROCESSOR_ARCHITECTURE" in
                    AMD64) echo "x86_64" ;;
                    ARM64) echo "arm64" ;;
                    *)     echo "$PROCESSOR_ARCHITECTURE" ;;
                esac
            else
                # Fallback to PowerShell command
                powershell.exe -Command "[System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLower()"
            fi
            ;;
        *)
            echo "unknown"
            return 1
            ;;
    esac
}


# has_command <cmd>
#
# Checks whether a particular program passed in via $1 is installed
# on the OS or not (at least within the $PATH). This function explicitly
# excludes shell functions from detection, allowing wrapper functions
# to exist without being mistakenly identified as the real command.
function has_command() {
    local -r cmd="${1:?cmd is missing}"

    # Check for actual executable in PATH (not functions or aliases)
    # Use shell-specific methods since type -P is bash-only
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        # Zsh: use whence -p (finds executables in PATH only)
        if whence -p "${cmd}" &> /dev/null; then
            return 0
        fi
        # Also accept shell builtins
        local cmd_type
        cmd_type="$(whence -w "${cmd}" 2>/dev/null)"
        if [[ "${cmd_type}" == *": builtin" ]]; then
            return 0
        fi
    else
        # Bash: use type -P (finds executables in PATH only)
        if type -P "${cmd}" &> /dev/null; then
            return 0
        fi
        # Also accept shell builtins
        if [[ "$(type -t "${cmd}" 2>/dev/null)" == "builtin" ]]; then
            return 0
        fi
    fi

    return 1
}

# has_function <name>
#
# Checks whether a shell function with the given name is defined.
# Returns true only for functions, not for executables, aliases, or builtins.
function has_function() {
    local -r name="${1:?function name is missing}"

    if [[ -n "${ZSH_VERSION:-}" ]]; then
        # Zsh: whence -w outputs "name: function" for functions
        [[ "$(whence -w "${name}" 2>/dev/null)" == *": function" ]]
    else
        # Bash: type -t outputs "function" for functions
        [[ "$(type -t "${name}" 2>/dev/null)" == "function" ]]
    fi
}

function is_keyword() {
    local _var=${1:?no parameter passed into is_array}
    local declaration=""
    # shellcheck disable=SC2086
    declaration=$(LC_ALL=C type -t $1)

    if [[ "$declaration" == "keyword" ]]; then
        return 0
    else
        return 1
    fi
}

# is_git_repo <path || CWD>
#
# Tests whether the given path is inside a git repository.
# Returns 0 if inside a git repo, 1 otherwise.
function is_git_repo() {
    local dir_path="${1:-${PWD}}"

    # Handle non-existent paths
    if [[ ! -e "${dir_path}" ]]; then
        return 1
    fi

    # If path is a file, use its directory
    if [[ -f "${dir_path}" ]]; then
        dir_path="$(dirname "${dir_path}")"
    fi

    # Check if inside a git work tree
    git -C "${dir_path}" rev-parse --is-inside-work-tree &>/dev/null
}

# repo_is_dirty <path || CWD>
#
# Tests whether the git repository has uncommitted changes.
# Returns 0 if dirty (has changes), 1 if clean or not a git repo.
function repo_is_dirty() {
    local dir_path="${1:-${PWD}}"

    # Handle non-existent paths
    if [[ ! -e "${dir_path}" ]]; then
        return 1
    fi

    # If path is a file, use its directory
    if [[ -f "${dir_path}" ]]; then
        dir_path="$(dirname "${dir_path}")"
    fi

    # Must be a git repo
    if ! is_git_repo "${dir_path}"; then
        return 1
    fi

    # Check for any changes (staged, unstaged, or untracked)
    local status
    status="$(git -C "${dir_path}" status --porcelain 2>/dev/null)"

    # If status output is non-empty, repo is dirty
    [[ -n "${status}" ]]
}

# repo_root <path || CWD>
#
# Finds the root directory of a git repository.
# Outputs the absolute path to the repo root on success.
# Returns 0 on success, 1 if not a git repo or path doesn't exist.
function repo_root() {
    local dir_path="${1:-${PWD}}"

    # Handle non-existent paths
    if [[ ! -e "${dir_path}" ]]; then
        return 1
    fi

    # If path is a file, use its directory
    if [[ -f "${dir_path}" ]]; then
        dir_path="$(dirname "${dir_path}")"
    fi

    # Must be a git repo
    if ! is_git_repo "${dir_path}"; then
        return 1
    fi

    # Get the repo root
    git -C "${dir_path}" rev-parse --show-toplevel 2>/dev/null
}

# is_monorepo <path || $CWD>
#
# Tests whether the repository is a monorepo (contains multiple packages/workspaces).
# Checks for: pnpm-workspace.yaml, lerna.json, or workspaces field in package.json.
# Returns 0 if monorepo, 1 otherwise.
function is_monorepo() {
    local dir_path="${1:-${PWD}}"
    local root

    # Get repo root (or use path directly if not a git repo)
    if is_git_repo "${dir_path}"; then
        root="$(repo_root "${dir_path}")"
    else
        # Not a git repo - check the path directly
        if [[ -d "${dir_path}" ]]; then
            root="${dir_path}"
        else
            return 1
        fi
    fi

    # Check for pnpm workspaces
    if [[ -f "${root}/pnpm-workspace.yaml" ]]; then
        return 0
    fi

    # Check for Lerna
    if [[ -f "${root}/lerna.json" ]]; then
        return 0
    fi

    # Check for npm/yarn workspaces in package.json
    if [[ -f "${root}/package.json" ]]; then
        if grep -q '"workspaces"' "${root}/package.json" 2>/dev/null; then
            return 0
        fi
    fi

    return 1
}

# has_package_json <path || CWD>
#
# Checks if a `package.json` file can be found in the path or repo root.
# Returns 0 if found, 1 otherwise.
function has_package_json() {
    local dir_path="${1:-${PWD}}"

    # Handle non-existent paths
    if [[ ! -e "${dir_path}" ]]; then
        return 1
    fi

    # If path is a file, use its directory
    if [[ -f "${dir_path}" ]]; then
        dir_path="$(dirname "${dir_path}")"
    fi

    # Check directly in path
    if [[ -f "${dir_path}/package.json" ]]; then
        return 0
    fi

    # Check in repo root if in a git repo
    if is_git_repo "${dir_path}"; then
        local root
        root="$(repo_root "${dir_path}")"
        if [[ -f "${root}/package.json" ]]; then
            return 0
        fi
    fi

    return 1
}

# has_typescript_files <path || CWD>
#
# Looks for TypeScript files (.ts, .tsx) in the path, repo root, and src/ subdirectory.
# Returns 0 if found, 1 otherwise.
function has_typescript_files() {
    local dir_path="${1:-${PWD}}"
    local root
    local found

    # Handle non-existent paths
    if [[ ! -e "${dir_path}" ]]; then
        return 1
    fi

    # If path is a file, use its directory
    if [[ -f "${dir_path}" ]]; then
        dir_path="$(dirname "${dir_path}")"
    fi

    # Determine root directory to search
    if is_git_repo "${dir_path}"; then
        root="$(repo_root "${dir_path}")"
    else
        root="${dir_path}"
    fi

    # Check in path directly (with limited depth for performance)
    # Use -quit for efficiency and capture result to avoid pipefail issues
    found="$(find "${dir_path}" -maxdepth 3 \( -name '*.ts' -o -name '*.tsx' \) -print -quit 2>/dev/null || true)"
    if [[ -n "${found}" ]]; then
        return 0
    fi

    # Check in repo root if different from path
    if [[ "${root}" != "${dir_path}" ]]; then
        found="$(find "${root}" -maxdepth 3 \( -name '*.ts' -o -name '*.tsx' \) -print -quit 2>/dev/null || true)"
        if [[ -n "${found}" ]]; then
            return 0
        fi
    fi

    # Check in src/ subdirectory
    if [[ -d "${root}/src" ]]; then
        found="$(find "${root}/src" -maxdepth 3 \( -name '*.ts' -o -name '*.tsx' \) -print -quit 2>/dev/null || true)"
        if [[ -n "${found}" ]]; then
            return 0
        fi
    fi

    return 1
}

# looks_like_js_project
#
# Looks for files in the current directory which indicate
# this is a JavaScript/TypeScript project.
# Returns 0 if JS/TS project detected, 1 otherwise.
function looks_like_js_project() {
    local found

    # Home directory is never a JS project (even if it has .js config files)
    if [[ "${PWD}" == "${HOME}" ]]; then
        return 1
    fi

    # Primary indicator: package.json
    if [[ -f "./package.json" ]]; then
        return 0
    fi

    # Check repo root if in a git repo
    if is_git_repo "."; then
        local root
        root="$(repo_root ".")"
        if [[ -f "${root}/package.json" ]]; then
            return 0
        fi
    fi

    # Fallback: look for JS/TS files in current directory
    found="$(find . -maxdepth 2 \( -name '*.js' -o -name '*.ts' -o -name '*.mjs' -o -name '*.cjs' -o -name '*.jsx' -o -name '*.tsx' \) -print -quit 2>/dev/null || true)"
    if [[ -n "${found}" ]]; then
        return 0
    fi

    return 1
}

# looks_like_rust_project
#
# Looks for files in the current directory which indicate
# this is a Rust project.
# Returns 0 if Rust project detected, 1 otherwise.
function looks_like_rust_project() {
    local found

    # Home directory is never a Rust project
    if [[ "${PWD}" == "${HOME}" ]]; then
        return 1
    fi

    # Primary indicator: Cargo.toml
    if [[ -f "./Cargo.toml" ]]; then
        return 0
    fi

    # Check repo root if in a git repo
    if is_git_repo "."; then
        local root
        root="$(repo_root ".")"
        if [[ -f "${root}/Cargo.toml" ]]; then
            return 0
        fi
    fi

    # Fallback: look for .rs files
    found="$(find . -maxdepth 2 -name '*.rs' -print -quit 2>/dev/null || true)"
    if [[ -n "${found}" ]]; then
        return 0
    fi

    return 1
}

# looks_like_python_project
#
# Looks for files in the current directory which indicate
# this is a Python project.
# Returns 0 if Python project detected, 1 otherwise.
function looks_like_python_project() {
    local root="."
    local found

    # Home directory is never a Python project
    if [[ "${PWD}" == "${HOME}" ]]; then
        return 1
    fi

    # Check repo root if in a git repo
    if is_git_repo "."; then
        root="$(repo_root ".")"
    fi

    # Primary indicators: Python project files
    if [[ -f "${root}/pyproject.toml" ]] ||
       [[ -f "${root}/requirements.txt" ]] ||
       [[ -f "${root}/setup.py" ]] ||
       [[ -f "${root}/setup.cfg" ]] ||
       [[ -f "${root}/Pipfile" ]]; then
        return 0
    fi

    # Fallback: look for .py files
    found="$(find "${root}" -maxdepth 2 -name '*.py' -print -quit 2>/dev/null || true)"
    if [[ -n "${found}" ]]; then
        return 0
    fi

    return 1
}

# in_package_json <find>
#
# tests whether a given string exists in the package.json file
# located in the current directory.
function in_package_json() {
    # shellcheck source="./text.sh"
    source "${UTILS}/text.sh"
    # shellcheck source="./filesystem.sh"
    source "${UTILS}/filesystem.sh"

    local find="${1:?find string missing in call to in_package_json}"
    local -r pkg="$(get_file "./package.json")"

    if contains "${find}" "${pkg}"; then
        return 0;
    else
        return 1;
    fi
}

# has_package_json_script <script_name>
#
# Checks if a script with the given name exists in the "scripts"
# section of package.json in the current directory or repo root.
# Returns 0 if found, 1 otherwise.
function has_package_json_script() {
    local -r script_name="${1:?script name is missing}"
    local dir_path="${PWD}"
    local pkg_path=""

    # Find package.json
    if [[ -f "${dir_path}/package.json" ]]; then
        pkg_path="${dir_path}/package.json"
    elif is_git_repo "${dir_path}"; then
        local root
        root="$(repo_root "${dir_path}")"
        if [[ -f "${root}/package.json" ]]; then
            pkg_path="${root}/package.json"
        fi
    fi

    # No package.json found
    if [[ -z "${pkg_path}" ]]; then
        return 1
    fi

    # Try jq first (most reliable)
    if has_command "jq"; then
        jq -e ".scripts.\"${script_name}\"" "${pkg_path}" >/dev/null 2>&1
        return $?
    fi

    # Fallback to grep - look for script in scripts section
    if grep -A 100 '"scripts"[[:space:]]*:' "${pkg_path}" 2>/dev/null | \
       grep -q "\"${script_name}\"[[:space:]]*:"; then
        return 0
    fi

    return 1
}

# inject_package_json_script <script_name> <script_path>
#
# Adds or updates a script in package.json's "scripts" section.
# Creates the "scripts" section if it doesn't exist.
# Returns 0 on success, 1 on failure.
function inject_package_json_script() {
    local -r script_name="${1:?script name is missing}"
    local -r script_path="${2:?script path is missing}"
    local dir_path="${PWD}"
    local pkg_path=""

    # Find package.json
    if [[ -f "${dir_path}/package.json" ]]; then
        pkg_path="${dir_path}/package.json"
    elif is_git_repo "${dir_path}"; then
        local root
        root="$(repo_root "${dir_path}")"
        if [[ -f "${root}/package.json" ]]; then
            pkg_path="${root}/package.json"
        fi
    fi

    # No package.json found
    if [[ -z "${pkg_path}" ]]; then
        return 1
    fi

    # Require jq for reliable JSON manipulation
    if ! has_command "jq"; then
        return 1
    fi

    # Create temporary file
    local tmp_file
    tmp_file="$(mktemp)"

    # Ensure .scripts exists and set the script value
    # Using // {} creates an empty object if .scripts is null/missing
    if jq ".scripts //= {} | .scripts.\"${script_name}\" = \"${script_path}\"" "${pkg_path}" > "${tmp_file}"; then
        # Replace original file
        mv "${tmp_file}" "${pkg_path}"
        return 0
    else
        rm -f "${tmp_file}"
        return 1
    fi
}

# CLI invocation handler - allows running script directly with a function name
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Set up paths for sourcing dependencies
    UTILS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    ROOT="${UTILS%"/utils"}"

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
