import { spawnSync } from 'child_process'
import { mkdtempSync, rmSync, readFileSync, existsSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { isWindows } from './platform'

/**
 * Host the bash code under test should believe it is running on.
 */
export type HostKind = 'mac' | 'linux' | 'nixos' | 'windows'

export interface BootstrapRunOptions {
  /** script run after `utils/bootstrap.sh` is sourced and mocks are installed */
  script: string
  /** commands `has_command` reports as installed */
  commands?: string[]
  /** the OS the mocks report; defaults to linux */
  host?: HostKind
  /** `_bootstrap_exec` calls (by substring) that exit non-zero */
  failingCalls?: string[]
  /** uid reported by `id -u`; defaults to 1000 (non-root) */
  uid?: number
  /** extra environment variables */
  env?: Record<string, string>
}

export interface BootstrapRunResult {
  /** every command routed through `_bootstrap_exec`, in order */
  calls: string[]
  stdout: string
  stderr: string
  code: number
}

export const REPO_ROOT = process.cwd()

/**
 * Sources utils/bootstrap.sh in a fresh bash process with the host-changing
 * and host-detecting functions replaced by mocks, runs `script`, and returns
 * what it printed plus every command it would have executed.
 */
export function runBootstrap(options: BootstrapRunOptions): BootstrapRunResult {
  const {
    script,
    commands = [],
    host = 'linux',
    failingCalls = [],
    uid = 1000,
    env = {}
  } = options

  const workDir = mkdtempSync(join(tmpdir(), 'bootstrap-test-'))
  const callLog = join(workDir, 'calls.log')

  const fullScript = `
source "${REPO_ROOT}/utils/bootstrap.sh"

MOCK_COMMANDS=" ${commands.join(' ')} "
MOCK_FAILING=(${failingCalls.map(c => `"${c}"`).join(' ')})

has_command() { [[ "\${MOCK_COMMANDS}" == *" $1 "* ]]; }
is_mac() { [[ "${host}" == "mac" ]]; }
is_windows() { [[ "${host}" == "windows" ]]; }
is_linux() { [[ "${host}" == "linux" || "${host}" == "nixos" ]]; }
is_nixos() { [[ "${host}" == "nixos" ]]; }
# A wide terminal, so the bootstrap wraps at its own limit of 80 columns
terminal_columns() { echo 200; }
id() { if [[ "$1" == "-u" ]]; then echo ${uid}; else command id "$@"; fi; }
_bootstrap_refresh_path() { :; }
_nix_profile_verb() { echo add; }
node() { echo v24.0.0; }
_npm_global_writable() { return 0; }
_nixos_runs_generic_binaries() { [[ -n "\${MOCK_NIX_LD:-}" ]]; }

_bootstrap_exec() {
  local call="$*" failing
  echo "\${call}" >> "${callLog}"
  for failing in "\${MOCK_FAILING[@]}"; do
    if [[ "\${call}" == *"\${failing}"* ]]; then
      return 1
    fi
  done
  return 0
}

${script}
`

  const result = spawnSync('bash', ['-c', fullScript], {
    cwd: REPO_ROOT,
    encoding: 'utf-8',
    env: {
      ...process.env,
      HOME: workDir,
      XDG_CONFIG_HOME: join(workDir, '.config'),
      STARSHIP_CONFIG: '',
      ADAPTIVE_SHELL: REPO_ROOT,
      ADAPTIVE_PKG_MANAGER: '',
      ADAPTIVE_OS_RELEASE: join(workDir, 'os-release'),
      // Tests may themselves run in a Rex terminal, which adds a prompt
      TERM: process.env.TERM === 'xterm-rex' ? 'xterm-256color' : process.env.TERM,
      TERM_PROGRAM: '',
      REX_BLOCK: '',
      // Git Bash copies files on `ln -s` unless told to make real links
      ...(isWindows ? { MSYS: 'winsymlinks:nativestrict' } : {}),
      ...env
    }
  })

  const calls = existsSync(callLog)
    ? readFileSync(callLog, 'utf-8').split('\n').filter(Boolean)
    : []

  rmSync(workDir, { recursive: true, force: true })

  return {
    calls,
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? '',
    code: result.status ?? -1
  }
}

/** Runs the step against a host directory inside the temporary home. */
export function runPqStep(script: string, options: Partial<BootstrapRunOptions> & { rsa?: boolean } = {}) {
  return runBootstrap({
    commands: ['ssh', 'apt-get', 'sudo', 'systemctl'],
    ...options,
    script: `
export ADAPTIVE_SSH_DIR="$HOME/etc-ssh" ADAPTIVE_APT_DIR="$HOME/apt"
mkdir -p "$ADAPTIVE_SSH_DIR" "$ADAPTIVE_APT_DIR/sources.list.d"
SUPPORTED=1
SETTINGS=$'HostKey /etc/ssh/ssh_host_mldsa44_ed25519_key\\nPubkeyAcceptedAlgorithms ssh-ed25519,ssh-mldsa44-ed25519'
eval "real_$(declare -f pq_ssh_supported)"
pq_ssh_supported() { [ "$SUPPORTED" = 1 ]; }
eval "real_$(declare -f _pq_ssh_capable_dir)"
_pq_ssh_capable_dir() { return 1; }
unset SSH_AUTH_SOCK GIT_SSH_COMMAND GIT_SSH
ssh() { [ "$1" = -G ] || command ssh "$@"; }
_pq_ssh_sshd() { echo /usr/sbin/sshd; }
host_pkg_manager() { echo apt; }
distro() { echo Ubuntu; }
# OFFERED is the OpenSSH version apt offers, unknown when empty
OFFERED=""
_pq_ssh_package_query() {
  case "$*" in
    *apt-cache*) [ -z "$OFFERED" ] || printf 'openssh-client:\n  Installed: 1:10.2p1\n  Candidate: 1:%sp1\n' "$OFFERED" ;;
    *'apt-get -s'*) printf 'Inst openssh-client\n%s' "\${ALSO_CHANGES:-}" ;;
  esac
}
eval "real_$(declare -f _pq_ssh_client_version)"
_pq_ssh_client_version() { if [ "$SUPPORTED" = 1 ]; then echo 10.6; else echo "\${OLD_VERSION:-10.2}"; fi; }
_pq_ssh_sleep() { :; }
gh() { return 1; }
export BOOTSTRAP_SSH_GITHUB_PROBE=""
systemctl() { [[ "$*" == *" ssh.service" ]]; }
user_key() { mkdir -p "$HOME/.ssh"; : > "$HOME/.ssh/id_mldsa44_ed25519"; echo 'ssh-mldsa44-ed25519 USER' > "$HOME/.ssh/id_mldsa44_ed25519.pub"; }
rsa_key() { mkdir -p "$HOME/.ssh"; : > "$HOME/.ssh/id_rsa"; echo 'ssh-rsa USER' > "$HOME/.ssh/id_rsa.pub"; }
BITS=4096
eval "real_$(declare -f _ssh_key_bits)"
_ssh_key_bits() { echo "$BITS"; }
[ "${options.rsa ?? true}" = false ] || rsa_key
host_key() { : > "$ADAPTIVE_SSH_DIR/ssh_host_mldsa44_ed25519_key"; }
trixie() { printf 'ID=debian\\nVERSION_CODENAME=trixie\\n' > "$ADAPTIVE_OS_RELEASE"; }
confirm() { echo "ASKED: $*"; return 0; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *'sshd -T') printf '%s\\n' "$SETTINGS" ;;
    *'apt-get install'* | *'pacman -Syu'*) [ -n "\${STILL_OLD:-}" ] || SUPPORTED=1 ;;
  esac
}
${script}
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]:-}"
echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"
echo "TODO: \${BOOTSTRAP_TODO[*]:-}"`
  })
}

/** Removes colors and joins wrapped lines, so a test can look for a phrase. */
export function unwrapped(output: string): string {
  return output.replace(/\x1b\[[0-9;]*m/g, '').replace(/\n +/g, ' ')
}

export interface BootstrapSummary {
  changed: string[]
  failed: string[]
  next: string[]
}

/**
 * Reads the end-of-run summary from the bootstrap's output: each entry of its
 * "changed", "failed" and "next" blocks, with wrapped lines joined and colors
 * removed.
 */
export function bootstrapSummary(output: string): BootstrapSummary {
  const summary: BootstrapSummary = { changed: [], failed: [], next: [] }
  const text = output.replace(/\x1b\[[0-9;]*m/g, '')
  const start = text.lastIndexOf('\nSummary · ')
  if (start < 0) return summary
  let block: string[] | undefined
  for (const line of text.slice(start + 1).split('\n').slice(1)) {
    const heading = line.match(/^ {4}\S (changed|failed|next)$/)
    if (heading) {
      block = summary[heading[1] as keyof BootstrapSummary]
    } else if (block && line.startsWith('        • ')) {
      block.push(line.slice(10))
    } else if (block && block.length > 0 && line.startsWith('          ')) {
      block[block.length - 1] += ` ${line.trim()}`
    } else if (line.trim() !== '') {
      block = undefined
    }
  }
  return summary
}
