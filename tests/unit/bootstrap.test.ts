import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { spawnSync } from 'child_process'
import { mkdtempSync, rmSync, writeFileSync, readFileSync, existsSync, mkdirSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { isShellAvailable } from '../helpers'
import { isWindows } from '../helpers/platform'

/**
 * Host the bash code under test should believe it is running on.
 */
type HostKind = 'mac' | 'linux' | 'nixos' | 'windows'

interface BootstrapRunOptions {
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

interface BootstrapRunResult {
  /** every command routed through `_bootstrap_exec`, in order */
  calls: string[]
  stdout: string
  stderr: string
  code: number
}

const REPO_ROOT = process.cwd()

/**
 * Sources utils/bootstrap.sh in a fresh bash process with the host-changing
 * and host-detecting functions replaced by mocks, runs `script`, and returns
 * what it printed plus every command it would have executed.
 */
function runBootstrap(options: BootstrapRunOptions): BootstrapRunResult {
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

describe('bootstrap.sh', () => {
  describe('spec_packages()', () => {
    it('prints the packages for the given manager in order', () => {
      const result = runBootstrap({
        script: 'spec_packages apt brew:eza apt:eza apt:exa dnf:eza'
      })

      expect(result.code).toBe(0)
      expect(result.stdout.trim().split('\n')).toEqual(['eza', 'exa'])
    })

    it('prints nothing when the manager has no packages', () => {
      const result = runBootstrap({ script: 'spec_packages apk brew:eza apt:eza' })

      expect(result.code).toBe(0)
      expect(result.stdout.trim()).toBe('')
    })

    it('keeps everything after the first colon as the package name', () => {
      const result = runBootstrap({ script: 'spec_packages winget winget:Some.Id:extra' })

      expect(result.stdout.trim()).toBe('Some.Id:extra')
    })
  })

  describe('core_util_spec()', () => {
    it('lists du-dust for apt and dust for brew', () => {
      const result = runBootstrap({
        script: `
spec_packages apt $(core_util_spec dust)
spec_packages brew $(core_util_spec dust)
spec_packages cargo $(core_util_spec dust)`
      })

      expect(result.stdout.trim().split('\n')).toEqual(['du-dust', 'dust', 'du-dust'])
    })

    it('uses winget IDs on Windows', () => {
      const result = runBootstrap({
        script: `for t in curl git wget fzf gh eza dust jq rg; do spec_packages winget $(core_util_spec "$t"); done`
      })

      expect(result.stdout.trim().split('\n')).toEqual([
        'cURL.cURL',
        'Git.Git',
        'JernejSimoncic.Wget',
        'junegunn.fzf',
        'GitHub.cli',
        'eza-community.eza',
        'bootandy.dust',
        'jqlang.jq',
        'BurntSushi.ripgrep.MSVC'
      ])
    })

    it('uses github-cli for gh on Arch and Alpine', () => {
      const result = runBootstrap({
        script: 'spec_packages pacman $(core_util_spec gh); spec_packages apk $(core_util_spec gh)'
      })

      expect(result.stdout.trim().split('\n')).toEqual(['github-cli', 'github-cli'])
    })

    it('fails for an unknown tool', () => {
      const result = runBootstrap({ script: 'core_util_spec not-a-tool' })

      expect(result.code).toBe(1)
    })
  })

  describe('is_nixos()', () => {
    let fixtureDir: string

    beforeEach(() => {
      fixtureDir = mkdtempSync(join(tmpdir(), 'os-release-'))
    })

    afterEach(() => {
      rmSync(fixtureDir, { recursive: true, force: true })
    })

    function runIsNixos(osRelease: string): number {
      const file = join(fixtureDir, 'os-release')
      writeFileSync(file, osRelease)
      // run the real is_nixos, not the mocked one
      const result = spawnSync('bash', ['-c', `source utils/bootstrap.sh && is_nixos`], {
        cwd: REPO_ROOT,
        encoding: 'utf-8',
        env: { ...process.env, ADAPTIVE_OS_RELEASE: file, ADAPTIVE_SHELL: REPO_ROOT }
      })
      return result.status ?? -1
    }

    it('detects NixOS from ID=nixos', () => {
      expect(runIsNixos('NAME=NixOS\nID=nixos\nVERSION_ID="25.05"\n')).toBe(0)
    })

    it('detects NixOS from a quoted ID', () => {
      expect(runIsNixos('NAME="NixOS"\nID="nixos"\n')).toBe(0)
    })

    it('does not treat ID_LIKE=nixos-ish distros or other distros as NixOS', () => {
      expect(runIsNixos('NAME="Ubuntu"\nID=ubuntu\nID_LIKE=debian\n')).toBe(1)
      expect(runIsNixos('NAME="Fedora Linux"\nID=fedora\n')).toBe(1)
    })
  })

  describe('host_pkg_manager()', () => {
    it('honors ADAPTIVE_PKG_MANAGER', () => {
      const result = runBootstrap({
        script: 'host_pkg_manager',
        env: { ADAPTIVE_PKG_MANAGER: 'zypper' }
      })

      expect(result.stdout.trim()).toBe('zypper')
    })

    it('picks apt on Debian/Ubuntu (detected through apt-get)', () => {
      const result = runBootstrap({ script: 'host_pkg_manager', commands: ['apt-get', 'nix-env'] })

      expect(result.stdout.trim()).toBe('apt')
    })

    it('picks dnf on Fedora', () => {
      const result = runBootstrap({ script: 'host_pkg_manager', commands: ['dnf', 'yum'] })

      expect(result.stdout.trim()).toBe('dnf')
    })

    it('picks nix on NixOS', () => {
      const result = runBootstrap({ script: 'host_pkg_manager', host: 'nixos', commands: ['nix-env'] })

      expect(result.stdout.trim()).toBe('nix')
    })

    it('prefers winget on Windows', () => {
      const result = runBootstrap({
        script: 'host_pkg_manager',
        host: 'windows',
        commands: ['choco', 'scoop', 'winget']
      })

      expect(result.stdout.trim()).toBe('winget')
    })

    it('prefers brew on macOS', () => {
      const result = runBootstrap({ script: 'host_pkg_manager', host: 'mac', commands: ['port', 'brew'] })

      expect(result.stdout.trim()).toBe('brew')
    })

    it('fails when no package manager is found', () => {
      const result = runBootstrap({ script: 'host_pkg_manager' })

      expect(result.code).toBe(1)
      expect(result.stdout.trim()).toBe('')
    })
  })

  describe('pm_install()', () => {
    it('uses sudo + apt-get on Debian as a regular user and refreshes the index once', () => {
      const result = runBootstrap({
        script: 'pm_install apt fzf && pm_install apt gh',
        commands: ['apt-get', 'sudo']
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([
        'sudo apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y fzf',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y gh'
      ])
    })

    it('prefers nala when it is installed', () => {
      const result = runBootstrap({
        script: 'pm_install apt fzf',
        commands: ['apt-get', 'nala', 'sudo']
      })

      expect(result.calls).toEqual(['sudo nala update', 'sudo nala install -y fzf'])
    })

    it('skips sudo when running as root', () => {
      const result = runBootstrap({ script: 'pm_install dnf fzf', commands: ['dnf'], uid: 0 })

      expect(result.calls).toEqual(['dnf install -y fzf'])
    })

    it('fails when root is needed but sudo is missing', () => {
      const result = runBootstrap({ script: 'pm_install dnf fzf', commands: ['dnf'] })

      expect(result.code).not.toBe(0)
      expect(result.calls).toEqual([])
      expect(result.stderr).toContain('sudo')
    })

    it('runs brew without sudo', () => {
      const result = runBootstrap({ script: 'pm_install brew eza', host: 'mac', commands: ['brew', 'sudo'] })

      expect(result.calls).toEqual(['brew install eza'])
    })

    it('installs winget packages silently by exact ID', () => {
      const result = runBootstrap({ script: 'pm_install winget junegunn.fzf', host: 'windows', commands: ['winget'] })

      expect(result.calls).toEqual([
        'winget install --exact --id junegunn.fzf --silent --accept-source-agreements --accept-package-agreements --disable-interactivity'
      ])
    })

    it('rejects an unknown package manager', () => {
      const result = runBootstrap({ script: 'pm_install nope fzf' })

      expect(result.code).toBe(1)
      expect(result.calls).toEqual([])
    })
  })

  describe('nix_install()', () => {
    it('installs with `nix profile`, allowing unfree packages', () => {
      const result = runBootstrap({ script: 'nix_install claude-code', host: 'nixos', commands: ['nix', 'nix-env'] })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([
        'env NIXPKGS_ALLOW_UNFREE=1 nix --extra-experimental-features nix-command flakes profile add --impure nixpkgs#claude-code'
      ])
    })

    it('falls back to nix-env (nixos channel, then nixpkgs) when `nix profile` fails', () => {
      const result = runBootstrap({
        script: 'nix_install eza',
        host: 'nixos',
        commands: ['nix', 'nix-env'],
        failingCalls: ['profile add', 'nixos.eza']
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([
        'env NIXPKGS_ALLOW_UNFREE=1 nix --extra-experimental-features nix-command flakes profile add --impure nixpkgs#eza',
        'env NIXPKGS_ALLOW_UNFREE=1 nix-env -iA nixos.eza',
        'env NIXPKGS_ALLOW_UNFREE=1 nix-env -iA nixpkgs.eza'
      ])
    })
  })

  describe('_nix_profile_verb()', () => {
    it('uses `add` when this Nix has it and `install` otherwise', () => {
      const run = (hasAdd: boolean) => spawnSync('bash', ['-c', `
source utils/bootstrap.sh
nix() { [[ "$*" == *"profile add --help"* ]] && return ${hasAdd ? 0 : 1}; return 0; }
_nix_profile_verb`], { cwd: REPO_ROOT, encoding: 'utf-8', env: { ...process.env, ADAPTIVE_SHELL: REPO_ROOT } })

      expect(run(true).stdout.trim()).toBe('add')
      expect(run(false).stdout.trim()).toBe('install')
    })
  })

  describe('_bootstrap_join()', () => {
    it('joins items with commas without external tools', () => {
      const result = runBootstrap({ script: `PATH=/nonexistent; _bootstrap_join "a b" c "d (cargo)"; echo; _bootstrap_join` })

      expect(result.stdout).toBe('a b, c, d (cargo)\n')
    })
  })

  describe('install_from_spec()', () => {
    it('tries the next package variant when one fails', () => {
      const result = runBootstrap({
        script: 'install_from_spec eza apt:eza apt:exa dnf:eza',
        commands: ['apt-get'],
        uid: 0,
        failingCalls: ['install -y eza']
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([
        'apt-get update',
        'env DEBIAN_FRONTEND=noninteractive apt-get install -y eza',
        'env DEBIAN_FRONTEND=noninteractive apt-get install -y exa'
      ])
    })

    it('falls back to cargo-binstall when the package manager has no package', () => {
      const result = runBootstrap({
        script: 'install_from_spec dust dnf:du-dust cargo:du-dust',
        commands: ['dnf', 'cargo', 'cargo-binstall'],
        uid: 0,
        failingCalls: ['dnf install']
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([
        'dnf install -y du-dust',
        'cargo binstall --no-confirm du-dust'
      ])
    })

    it('compiles with cargo install when cargo-binstall is missing', () => {
      const result = runBootstrap({
        script: 'install_from_spec dust cargo:du-dust',
        commands: ['cargo']
      })

      expect(result.calls).toEqual(['cargo install --locked du-dust'])
    })

    it('fails when nothing can install the tool', () => {
      const result = runBootstrap({
        script: 'install_from_spec dust brew:dust cargo:du-dust',
        commands: ['apt-get'],
        uid: 0
      })

      expect(result.code).toBe(1)
      expect(result.calls).toEqual([])
    })
  })

  describe('missing_core_utils()', () => {
    it('lists every missing tool, eza accepting exa', () => {
      const result = runBootstrap({
        script: 'missing_core_utils',
        commands: ['curl', 'git', 'exa', 'cc', 'make']
      })

      expect(result.stdout.trim().split('\n')).toEqual(['wget', 'fzf', 'gh', 'dust', 'jq', 'fx', 'rg'])
    })

    it('reports no missing core utilities when only the compiler is absent', () => {
      const result = runBootstrap({
        script: 'missing_core_utils',
        commands: ['curl', 'git', 'wget', 'fzf', 'gh', 'eza', 'dust', 'jq', 'fx', 'rg', 'make']
      })

      expect(result.stdout.trim()).toBe('')
    })
  })

  describe('fx installation', () => {
    // Git Bash only treats .exe files and scripts as executable
    it.each(([
      { host: 'linux', manager: 'apt-get', asset: 'fx_linux_amd64', binary: 'fx' },
      { host: 'windows', manager: 'winget', asset: 'fx_windows_amd64.exe', binary: 'fx.exe' }
    ] as const).filter(({ host }) => host === 'windows' || !isWindows))('uses an upstream release when the host package manager has no fx package on $host',
      ({ host, manager, asset, binary }) => {
        const result = runBootstrap({
          host,
          commands: ['curl', manager],
          script: `
uname() { [ "$1" = -m ] && echo x86_64; }
eval "recording_$(declare -f has_command)"
has_command() {
  if [ "$1" = fx ]; then [ -x "$HOME/.local/bin/${binary}" ]; else recording_has_command "$@"; fi
}
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$1" in mkdir|chmod|mv) command "$@" ;; esac
}
install_core_util fx`
        })

        expect(result.code).toBe(0)
        expect(result.calls[1]).toContain(`https://github.com/antonmedv/fx/releases/latest/download/${asset}`)
        expect(result.calls[3]).toContain(`/.local/bin/${binary}`)
      })

    it('uses the host fx package when it is available', () => {
      const result = runBootstrap({
        host: 'mac',
        commands: ['brew', 'curl'],
        script: `
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  [[ "$*" == "brew install fx" ]] && MOCK_COMMANDS+="fx "
}
install_core_util fx`
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual(['brew install fx'])
    })
  })

  describe('install_build_tools_for_host()', () => {
    it('installs build-essential on Debian/Ubuntu', () => {
      const result = runBootstrap({
        script: 'install_build_tools_for_host',
        commands: ['apt-get'],
        uid: 0
      })

      expect(result.code).toBe(0)
      expect(result.calls).toContain('env DEBIAN_FRONTEND=noninteractive apt-get install -y build-essential')
    })

    it('installs the development-tools group on Fedora, falling back to dnf4 syntax', () => {
      const result = runBootstrap({
        script: 'install_build_tools_for_host',
        commands: ['dnf'],
        uid: 0,
        failingCalls: ['group install']
      })

      expect(result.calls).toEqual([
        'dnf group install -y development-tools',
        'dnf groupinstall -y Development Tools',
        'dnf install -y gcc gcc-c++ make pkgconf-pkg-config'
      ])
    })

    it('installs base-devel on Arch and build-base on Alpine', () => {
      const arch = runBootstrap({ script: 'install_build_tools_for_host', commands: ['pacman'], uid: 0 })
      const alpine = runBootstrap({ script: 'install_build_tools_for_host', commands: ['apk'], uid: 0 })

      expect(arch.calls).toContain('pacman -S --needed --noconfirm base-devel')
      expect(alpine.calls).toContain('apk add build-base')
    })

    it('installs the MSVC C++ workload on Windows', () => {
      const result = runBootstrap({ script: 'install_build_tools_for_host', host: 'windows', commands: ['winget'] })

      expect(result.calls).toHaveLength(1)
      expect(result.calls[0]).toContain('--id Microsoft.VisualStudio.2022.BuildTools')
      expect(result.calls[0]).toContain('Microsoft.VisualStudio.Workload.VCTools')
    })

    it('does nothing when a compiler is already present', () => {
      const result = runBootstrap({ script: 'install_build_tools_for_host', commands: ['cc', 'make', 'apt-get'] })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([])
    })
  })

  describe('rust', () => {
    it('installs rustup with the official script on Linux', () => {
      const result = runBootstrap({
        script: 'install_rust_toolchain',
        commands: ['curl', 'sh']
      })

      expect(result.calls[0]).toMatch(/^curl .* -o \S+ https:\/\/sh\.rustup\.rs$/)
      expect(result.calls[1]).toMatch(/^sh \S+ -y$/)
    })

    it('installs rustup from nixpkgs on NixOS', () => {
      const result = runBootstrap({
        script: 'install_rust_toolchain',
        host: 'nixos',
        commands: ['nix']
      })

      expect(result.calls).toEqual([
        'env NIXPKGS_ALLOW_UNFREE=1 nix --extra-experimental-features nix-command flakes profile add --impure nixpkgs#rustup',
        'rustup default stable'
      ])
    })

    it('runs rustup-init.exe on Windows', () => {
      const result = runBootstrap({
        script: 'install_rust_toolchain',
        host: 'windows',
        commands: ['curl']
      })

      expect(result.calls[0]).toContain('https://win.rustup.rs/x86_64')
      expect(result.calls[1]).toMatch(/rustup-init\.exe -y$/)
    })

    it('updates stable Rust and uses it to install cargo-binstall', () => {
      const result = runBootstrap({
        script: 'install_cargo_binstall',
        commands: ['cargo', 'rustup', 'cc', 'make']
      })

      expect(result.calls).toEqual([
        'rustup update stable --no-self-update',
        'rustup run stable cargo install --locked cargo-binstall'
      ])
    })

    it('stops before compiling if the stable toolchain update fails', () => {
      const result = runBootstrap({
        script: 'install_cargo_binstall',
        commands: ['cargo', 'rustup', 'cc', 'make'],
        failingCalls: ['rustup update stable']
      })

      expect(result.code).toBe(1)
      expect(result.calls).toEqual(['rustup update stable --no-self-update'])
    })

    it('sets up rustup alongside a distro Cargo', () => {
      const result = runBootstrap({
        commands: ['cargo', 'curl', 'cc', 'make'],
        script: `
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  if [[ "$1" == sh && "$*" == *" --no-modify-path" ]]; then
    [ "$RUSTUP_INIT_SKIP_PATH_CHECK" = yes ] || return 1
    MOCK_COMMANDS+="rustup "
  fi
}
install_cargo_binstall`
      })

      expect(result.calls[0]).toContain('https://sh.rustup.rs')
      expect(result.calls[1]).toMatch(/^sh \S+ -y --no-modify-path$/)
      expect(result.calls.slice(2)).toEqual([
        'rustup update stable --no-self-update',
        'rustup run stable cargo install --locked cargo-binstall'
      ])
    })

    it('installs build tools before compiling cargo-binstall when there is no compiler', () => {
      const result = runBootstrap({
        script: 'install_cargo_binstall',
        commands: ['cargo', 'rustup', 'apt-get'],
        uid: 0
      })

      expect(result.calls).toContain('env DEBIAN_FRONTEND=noninteractive apt-get install -y build-essential')
      expect(result.calls[result.calls.length - 1]).toBe('rustup run stable cargo install --locked cargo-binstall')
    })
  })

  describe('AI agents', () => {
    it('lists missing agents by command name', () => {
      const result = runBootstrap({ script: 'missing_ai_agents', commands: ['claude', 'pi'] })

      expect(result.stdout.trim().split('\n')).toEqual(['codex', 'opencode', 'agy'])
    })

    it.each([
      ['claude', 'https://claude.ai/install.sh', 'bash'],
      ['codex', 'https://chatgpt.com/codex/install.sh', 'sh'],
      ['opencode', 'https://opencode.ai/install', 'bash'],
      ['agy', 'https://antigravity.google/cli/install.sh', 'bash']
    ])('installs %s with its official installer on Linux', (agent, url, interpreter) => {
      const result = runBootstrap({ script: `install_ai_agent ${agent}`, commands: ['curl'] })

      expect(result.code).toBe(0)
      expect(result.calls).toHaveLength(2)
      expect(result.calls[0]).toMatch(new RegExp(`^curl .* -o \\S+ ${url.replace(/\./g, '\\.')}$`))
      expect(result.calls[1]).toMatch(new RegExp(`^${interpreter} \\S+$`))
    })

    it.each([
      ['claude', 'https://claude.ai/install.ps1'],
      ['codex', 'https://chatgpt.com/codex/install.ps1'],
      ['agy', 'https://antigravity.google/cli/install.ps1']
    ])('installs %s with its PowerShell installer on Windows', (agent, url) => {
      const result = runBootstrap({
        script: `install_ai_agent ${agent}`,
        host: 'windows',
        commands: ['curl', 'powershell.exe']
      })

      expect(result.calls).toEqual([
        `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command irm ${url} | iex`
      ])
    })

    it('installs OpenCode with npm on Windows when npm is available', () => {
      const result = runBootstrap({
        script: 'install_ai_agent opencode',
        host: 'windows',
        commands: ['curl', 'npm', 'winget']
      })

      expect(result.calls).toEqual(['npm install -g opencode-ai'])
    })

    it('prefers nixpkgs on NixOS', () => {
      const result = runBootstrap({ script: 'install_ai_agent claude', host: 'nixos', commands: ['curl', 'nix'] })

      expect(result.calls[0]).toBe(
        'env NIXPKGS_ALLOW_UNFREE=1 nix --extra-experimental-features nix-command flakes profile add --impure nixpkgs#claude-code'
      )
    })

    it('falls back to the official installer on NixOS when nixpkgs has no package and nix-ld is enabled', () => {
      const result = runBootstrap({
        script: 'install_ai_agent agy',
        host: 'nixos',
        commands: ['curl', 'nix'],
        env: { MOCK_NIX_LD: '1' }
      })

      expect(result.calls).toHaveLength(2)
      expect(result.calls[0]).toContain('https://antigravity.google/cli/install.sh')
    })

    it('does not download a binary NixOS cannot run, and explains nix-ld', () => {
      const result = runBootstrap({ script: 'install_ai_agent agy', host: 'nixos', commands: ['curl', 'nix'] })

      expect(result.code).toBe(1)
      expect(result.calls).toEqual([])
      expect(result.stderr).toContain('programs.nix-ld.enable = true;')
    })

    it.each(['linux', 'mac', 'windows'] as const)('installs Pi with npm on %s', (host) => {
      const result = runBootstrap({ host, script: 'install_ai_agent pi', commands: ['curl', 'node', 'npm'] })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual(['npm install -g --ignore-scripts @earendil-works/pi-coding-agent'])
    })

    it('installs Pi as root when the npm prefix is not writable', () => {
      const result = runBootstrap({
        script: '_npm_global_writable() { return 1; }; install_ai_agent pi',
        commands: ['curl', 'node', 'npm', 'sudo']
      })

      expect(result.calls).toEqual([
        expect.stringMatching(/^sudo env PATH=.* npm install -g --ignore-scripts @earendil-works\/pi-coding-agent$/)
      ])
    })

    it.each([
      ['Node is older than 24', 'v22.19.0', ['curl', 'node', 'npm']],
      ['npm is missing', 'v24.0.0', ['curl', 'node']],
      ['Node is missing', 'v24.0.0', ['curl']]
    ])('never runs the interactive Pi installer when %s', (_, version, commands) => {
      const result = runBootstrap({ script: `node() { echo ${version}; }; install_ai_agent pi`, commands })

      expect(result.code).toBe(1)
      expect(result.calls).toEqual([])
      expect(result.stderr).toContain('Node.js 24')
    })

    it('reports failure when the installer download fails', () => {
      const result = runBootstrap({
        script: 'install_ai_agent claude',
        commands: ['curl'],
        failingCalls: ['curl']
      })

      expect(result.code).not.toBe(0)
      expect(result.calls).toHaveLength(1)
    })
  })

  describe('_node_at_least()', () => {
    it.each([
      ['v22.19.0', 0],
      ['v22.20.1', 0],
      ['v23.0.0', 0],
      ['v22.18.9', 1],
      ['v18.19.1', 1],
      ['garbage', 1]
    ])('node %s → %i', (version, expected) => {
      const result = runBootstrap({
        script: `node() { echo ${version}; }; _node_at_least 22 19`,
        commands: ['node']
      })

      expect(result.code).toBe(expected)
    })
  })

  describe('bootstrap steps', () => {
    it('skips the AI agent step without asking when curl is missing', () => {
      const result = runBootstrap({
        script: `confirm() { echo "ASKED: $1"; return 0; }; bootstrap_step_ai_agents`
      })

      expect(result.code).toBe(0)
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stderr).toContain('skipped')
      expect(result.calls).toEqual([])
    })

    it('does not ask about core utilities that are all installed', () => {
      const result = runBootstrap({
        script: `confirm() { echo "ASKED: $1"; return 0; }; bootstrap_step_core_utils`,
        commands: ['curl', 'git', 'wget', 'fzf', 'gh', 'eza', 'dust', 'jq', 'fx', 'rg']
      })

      expect(result.stdout).not.toContain('ASKED')
    })

    it('offers build tools separately and respects a decline during Rust setup', () => {
      const result = runBootstrap({
        commands: ['cargo', 'apt-get'],
        script: `
confirm() { echo "ASKED: $1"; [[ "$1" == "Install cargo-binstall?" ]]; }
bootstrap_step_build_tools
bootstrap_step_rust`
      })

      expect(result.stdout).toBe('ASKED: Install build tools?\nASKED: Install cargo-binstall?\n')
      expect(result.stderr).toContain('3. Build tools')
      expect(result.calls).toEqual([])
    })

    it('reports a pending build tools installation after opening the macOS dialog', () => {
      const result = runBootstrap({
        host: 'mac',
        script: `
_mac_clt_installed() { return 1; }
confirm() { return 0; }
bootstrap_step_build_tools
echo "TODO: \${BOOTSTRAP_TODO[*]}"`
      })

      expect(result.calls).toEqual(['xcode-select --install'])
      expect(result.stdout).toContain('TODO: finish installing Xcode Command Line Tools')
    })

    it('installs nothing when the user declines', () => {
      const result = runBootstrap({
        script: `confirm() { return 1; }; bootstrap_step_core_utils; bootstrap_step_rust; bootstrap_step_ai_agents`,
        commands: ['curl', 'apt-get', 'sudo']
      })

      expect(result.calls).toEqual([])
    })

    it('only offers cargo-binstall when Rust is already installed', () => {
      const result = runBootstrap({
        script: `confirm() { echo "ASKED: $1"; return 1; }; bootstrap_step_rust`,
        commands: ['cargo']
      })

      expect(result.stdout).toContain('ASKED: Install cargo-binstall?')
    })

    it('retries a tool the distro lacks with cargo and clears its earlier failure', () => {
      const result = runBootstrap({
        script: `
BOOTSTRAP_FAILED=("gh (GitHub CLI)" "dust (modern du)")
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@"
  [[ "$*" == "cargo binstall --no-confirm du-dust" ]] && MOCK_COMMANDS="\${MOCK_COMMANDS}dust "
  return 0
}
retry_core_utils_with_cargo
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]}"
echo "FAILED: \${BOOTSTRAP_FAILED[*]}"`,
        commands: ['cargo', 'cargo-binstall', 'eza']
      })

      expect(result.calls).toEqual(['cargo binstall --no-confirm du-dust'])
      expect(result.stdout).toContain('INSTALLED: dust (modern du) (cargo)')
      expect(result.stdout).toContain('FAILED: gh (GitHub CLI)\n')
    })

    it('installs Rust then cargo-binstall when accepted', () => {
      const result = runBootstrap({
        script: `
confirm() { return 0; }
install_rust_toolchain() { echo RUST; MOCK_COMMANDS="\${MOCK_COMMANDS}cargo "; }
install_cargo_binstall() { echo BINSTALL; }
bootstrap_step_rust
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]}"`
      })

      expect(result.stdout).toContain('RUST\nBINSTALL')
      expect(result.stdout).toContain('INSTALLED: Rust cargo-binstall')
    })
  })

  describe('just setup', () => {
    const runRustAndJust = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
bootstrap_step_core_utils() { :; }
bootstrap_step_uv() { :; }
bootstrap_step_javascript() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
adaptive_bootstrap_run`
    const recordJustInstall = `
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    'cargo binstall --no-confirm just'|*' install -y just'|*' install just'|*' --id Casey.Just '*|bash*' --to '*)
      MOCK_COMMANDS="\${MOCK_COMMANDS}just " ;;
  esac
}
`

    it('offers just after Rust and prefers cargo-binstall when Rust setup succeeds', () => {
      const result = runBootstrap({
        commands: ['brew'],
        host: 'mac',
        script: `
install_rust_toolchain() { MOCK_COMMANDS="\${MOCK_COMMANDS}cargo "; }
install_cargo_binstall() { MOCK_COMMANDS="\${MOCK_COMMANDS}cargo-binstall "; }
confirm() { echo "ASKED: $1"; return 0; }
${recordJustInstall}
${runRustAndJust}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout.trim().split('\n')).toEqual([
        'ASKED: Install Rust (rustup) and cargo-binstall?',
        'ASKED: Install just (command runner)?',
      ])
      expect(result.calls).toEqual(['cargo binstall --no-confirm just'])
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: Rust, cargo-binstall, just')
    })

    it.each([
      { host: 'mac', manager: 'brew', install: 'brew install just' },
      { host: 'windows', manager: 'winget', install: 'winget install --exact --id Casey.Just' },
      { host: 'linux', manager: 'apt-get', install: 'apt-get install -y just' },
    ] as const)('uses $manager for just when Rust is declined', ({ host, manager, install }) => {
      const result = runBootstrap({
        commands: [manager],
        host,
        uid: 0,
        script: `
confirm() { echo "ASKED: $1"; [[ "$1" == 'Install just (command runner)?' ]]; }
${recordJustInstall}
${runRustAndJust}`
      })

      expect(result.code).toBe(0)
      expect(result.calls.some(call => call.includes(install))).toBe(true)
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: just')
    })

    it('uses the official installer if the host package is unavailable', () => {
      const result = runBootstrap({
        commands: ['apt-get', 'curl'],
        failingCalls: ['apt-get install -y just'],
        uid: 0,
        script: `
confirm() { [[ "$1" == 'Install just (command runner)?' ]]; }
${recordJustInstall}
${runRustAndJust}`
      })

      expect(result.code).toBe(0)
      expect(result.calls[2]).toContain('https://just.systems/install.sh')
      expect(result.calls[3]).toMatch(/^bash .+ --to .+\/\.local\/bin$/)
    })

    it.each([false, true])('makes no changes when already installed or declined (%s)', installed => {
      const result = runBootstrap({
        commands: installed ? ['just'] : [],
        script: 'confirm() { echo ASKED; return 1; }; _bootstrap_offer_just'
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([])
      expect(result.stdout.trim()).toBe(installed ? '' : 'ASKED')
    })
  })

  describe('Nala', () => {
    const coreUtils = ['curl', 'git', 'wget', 'fzf', 'gh', 'eza', 'dust', 'jq', 'fx', 'rg']
    const runCoreStep = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
bootstrap_step_uv() { :; }
bootstrap_step_javascript() { :; }
bootstrap_step_rust() { :; }
_bootstrap_offer_just() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
adaptive_bootstrap_run`

    it.each(['debian', 'ubuntu'])('offers Nala on %s and uses it for subsequent packages', distro => {
      const result = runBootstrap({
        commands: [...coreUtils.filter(tool => tool !== 'fzf'), 'apt-get', 'sudo'],
        script: `
printf '%s\\n' 'ID="${distro}"' > "$ADAPTIVE_OS_RELEASE"
confirm() { echo "ASKED: $1"; return 0; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *'install -y nala') MOCK_COMMANDS="\${MOCK_COMMANDS}nala " ;;
    *'install -y fzf') MOCK_COMMANDS="\${MOCK_COMMANDS}fzf " ;;
  esac
}
${runCoreStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout.trim()).toBe('ASKED: Install Nala (APT frontend)?\nASKED: Install them?')
      expect(result.calls).toEqual([
        'sudo apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y nala',
        'sudo nala install -y fzf',
      ])
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: Nala, fzf (fuzzy finder)')
    })

    it.each([['debian', true], ['linuxmint', false]])('reports existing Nala only on supported distros (%s)', (distro, reported) => {
      const result = runBootstrap({
        commands: [...coreUtils, 'nala'],
        script: `
printf '%s\\n' 'ID=${distro}' 'ID_LIKE="debian ubuntu"' > "$ADAPTIVE_OS_RELEASE"
confirm() { echo "ASKED: $1"; return 1; }
${runCoreStep}`
      })

      expect(result.stdout).not.toContain('ASKED')
      expect(result.stderr.includes('Nala')).toBe(reported)
      expect(result.calls).toEqual([])
    })

    it('leaves APT alone when the offer is declined', () => {
      const result = runBootstrap({
        commands: coreUtils,
        script: `printf '%s\\n' 'ID=debian' > "$ADAPTIVE_OS_RELEASE"
confirm() { echo "ASKED: $1"; return 1; }
${runCoreStep}`
      })

      expect(result.stdout).toContain('ASKED: Install Nala (APT frontend)?')
      expect(result.calls).toEqual([])
      expect(result.code).toBe(0)
    })

    it('reports a failed Nala installation in the summary', () => {
      const result = runBootstrap({
        commands: [...coreUtils, 'apt-get'],
        failingCalls: ['apt-get install -y nala'],
        uid: 0,
        script: `printf '%s\\n' 'ID=ubuntu' > "$ADAPTIVE_OS_RELEASE"
confirm() { return 0; }
${runCoreStep}`
      })

      expect(result.code).toBe(1)
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Failed: Nala')
      expect(result.calls).toEqual(['apt-get update', 'env DEBIAN_FRONTEND=noninteractive apt-get install -y nala'])
    })
  })

  describe('uv', () => {
    const runUvStep = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
bootstrap_step_core_utils() { :; }
bootstrap_step_javascript() { :; }
bootstrap_step_rust() { :; }
_bootstrap_offer_just() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
adaptive_bootstrap_run`

    it('skips the offer when uv is already installed', () => {
      const result = runBootstrap({
        commands: ['uv'],
        script: `confirm() { echo "ASKED: $1"; return 0; }; ${runUvStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('uv is already installed')
      expect(result.calls).toEqual([])
    })

    it('offers to install missing uv and respects a decline', () => {
      const result = runBootstrap({
        script: `confirm() { echo "ASKED: $1"; return 1; }; ${runUvStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout).toContain('ASKED: Install uv?')
      expect(result.calls).toEqual([])
    })

    it.each([
      { host: 'linux', commands: ['curl'], installer: 'sh', call: 'https://astral.sh/uv/install.sh' },
      { host: 'mac', commands: ['curl'], installer: 'sh', call: 'https://astral.sh/uv/install.sh' },
      { host: 'windows', commands: ['powershell.exe'], installer: 'powershell.exe', call: 'https://astral.sh/uv/install.ps1' },
      { host: 'nixos', commands: ['nix'], installer: 'env', call: 'nixpkgs#uv' }
    ] as const)('reports installed uv on $host once it is found on PATH', ({ host, commands, installer, call }) => {
      const result = runBootstrap({
        host,
        commands: [...commands],
        script: `
confirm() { return 0; }
cygpath() {
  [[ "$1" == -w && "$2" == "\${HOME}/.local/bin" ]] || return 1
  printf '%s\\n' 'C:/Users/test/.local/bin'
}
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  if [[ "$1" == "${installer}" ]]; then
    installed_uv=1
    printf 'INSTALL_DIR=%s\\n' "\${UV_INSTALL_DIR:-}"
  fi
}
_bootstrap_refresh_path() {
  if [[ "\${installed_uv:-}" == 1 ]]; then
    MOCK_COMMANDS="\${MOCK_COMMANDS}uv "
  fi
}
${runUvStep}`
      })

      expect(result.code).toBe(0)
      expect(result.calls.some(command => command.includes(call))).toBe(true)
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: uv')
      if (host === 'windows') {
        expect(result.stdout).toContain('INSTALL_DIR=C:/Users/test/.local/bin\n')
      } else if (host !== 'nixos') {
        expect(result.stdout).toContain('/.local/bin\n')
      }
    })

    it('reports failure when the installer exits successfully but uv is still missing', () => {
      const result = runBootstrap({
        commands: ['curl'],
        script: `confirm() { return 0; }; ${runUvStep}`
      })

      expect(result.code).toBe(1)
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Failed: uv')
    })
  })

  describe('JavaScript setup', () => {
    const runJavaScriptStep = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
bootstrap_step_core_utils() { :; }
bootstrap_step_uv() { :; }
bootstrap_step_rust() { :; }
_bootstrap_offer_just() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
adaptive_bootstrap_run`

    const recordInstalls = `
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *"apt-get install -y nodejs") MOCK_COMMANDS+="node " ;;
    *"apt-get install -y npm") MOCK_COMMANDS+="npm " ;;
    *"apt-get install -y unzip") MOCK_COMMANDS+="unzip " ;;
    "brew install node"|*"--id OpenJS.NodeJS.LTS "*|*"nixpkgs#nodejs") MOCK_COMMANDS+="node npm " ;;
    "bash "*adaptive-installer.*|*"https://bun.sh/install.ps1"*|*"nixpkgs#bun") MOCK_COMMANDS+="bun " ;;
  esac
}
`

    it('reports Node.js and npm together and Bun on its own line when installed', () => {
      const result = runBootstrap({
        commands: ['node', 'npm', 'bun'],
        script: `confirm() { echo "ASKED: $1"; return 1; }; ${runJavaScriptStep}`
      })

      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain(
        '    - Node.js and npm are already installed\n    - Bun is already installed'
      )
      expect(result.stdout).toBe('')
      expect(result.calls).toEqual([])
    })

    it('can decline Node.js and npm and still choose Bun', () => {
      const result = runBootstrap({
        commands: ['curl', 'apt-get', 'sudo'],
        script: `${recordInstalls}
confirm() { echo "ASKED: $1"; [[ "$1" == "Install Bun?" ]]; }
${runJavaScriptStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ASKED: Install Node.js and npm?\nASKED: Install Bun?\n')
      expect(result.calls).toContain('sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y unzip')
      expect(result.calls.some(call => call.endsWith('https://bun.sh/install'))).toBe(true)
      expect(result.calls.some(call => /install -y (nodejs|npm)$/.test(call))).toBe(false)
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: Bun')
    })

    it('offers just npm when Node.js is already installed', () => {
      const result = runBootstrap({
        commands: ['node', 'bun', 'apt-get', 'sudo'],
        script: `${recordInstalls}
confirm() { echo "ASKED: $1"; return 0; }
${runJavaScriptStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ASKED: Install npm?\n')
      expect(result.calls).toEqual([
        'sudo apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y npm'
      ])
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: npm')
    })

    it('reports a partial installation when the npm package fails on Debian', () => {
      const result = runBootstrap({
        commands: ['bun', 'apt-get', 'sudo'],
        failingCalls: ['apt-get install -y npm'],
        script: `${recordInstalls}
confirm() { return 0; }
${runJavaScriptStep}`
      })

      expect(result.code).toBe(1)
      expect(result.calls.slice(1)).toEqual([
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y npm'
      ])
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: Node.js\nFailed: npm')
    })

    describe('Node.js 24', () => {
      const oldNode = `${recordInstalls}
NODE=v20.19.2
node() { echo "$NODE"; }
export N_PREFIX="$HOME"
confirm() { echo "ASKED: $1"; return 0; }
eval "installing_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  installing__bootstrap_exec "$@" || return
  case "$*" in
    *'npm install -g n') MOCK_COMMANDS+='n ' ;;
    *' 24') NODE=v24.1.0 ;;
  esac
}`
      const installed = ['node', 'npm', 'bun', 'curl', 'apt-get', 'sudo']
      const n24 = expect.stringMatching(/^(\S+\/)?n 24$/)

      it('upgrades a freshly installed Node.js without another question', () => {
        const result = runBootstrap({ commands: ['bun', 'curl', 'apt-get', 'sudo'], script: `${oldNode}\n${runJavaScriptStep}` })
        expect(result.stdout).toBe('ASKED: Install Node.js and npm?\n')
        expect(result.calls.slice(-2)).toEqual(['npm install -g n', n24])
        expect(result.stderr).toContain('Node.js 24')
        expect(result.code).toBe(0)
      })

      it('asks before upgrading an existing Node.js', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\n${runJavaScriptStep}` })
        expect(result.stdout).toBe('ASKED: Upgrade to Node.js 24?\n')
        expect(result.calls).toEqual(['npm install -g n', n24])
      })

      it('keeps an existing Node.js when declined', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\nconfirm() { return 1; }\n${runJavaScriptStep}` })
        expect(result.calls).toEqual([])
        expect(result.code).toBe(0)
      })

      it('reuses an installed n', () => {
        const result = runBootstrap({ commands: [...installed, 'n'], script: `${oldNode}\n${runJavaScriptStep}` })
        expect(result.calls).toEqual([n24])
      })

      it('uses root when the prefixes are not writable', () => {
        const result = runBootstrap({
          commands: installed,
          script: `${oldNode}\n_npm_global_writable() { return 1; }\nexport N_PREFIX=/nonexistent\n${runJavaScriptStep}`
        })
        expect(result.calls).toEqual([
          expect.stringMatching(/^sudo env PATH=.* npm install -g n$/),
          expect.stringMatching(/^sudo env PATH=.* N_PREFIX=\/nonexistent (\S+\/)?n 24$/)
        ])
      })

      const prefixNode = `mkdir -p "$HOME/bin" && printf '#!/bin/sh\\necho v24.1.0\\n' > "$HOME/bin/node" && chmod +x "$HOME/bin/node"`

      it('fails when n leaves no Node.js 24 behind', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\nnode() { echo v20.0.0; }\n${runJavaScriptStep}` })
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(result.code).toBe(1)
        expect(plain).toContain('Failed: Node.js 24')
        expect(plain).toContain('bin/node is not Node.js 24')
        expect(plain).not.toContain('comes before')
      })

      it('records a follow-up when an older node hides the new Node.js 24', () => {
        const result = runBootstrap({
          commands: installed,
          script: `${oldNode}
node() { echo v20.0.0; }
eval "shadowed_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  shadowed__bootstrap_exec "$@" || return
  case "$*" in *' 24') ${prefixNode} ;; esac
}
${runJavaScriptStep}`
        })
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(result.calls).toEqual(['npm install -g n', n24])
        expect(plain).toContain('Installed: Node.js 24')
        expect(plain).not.toContain('Failed:')
        expect(plain).toMatch(/    TODO:\n\n    - put \S+\/bin before \S+ in PATH to use Node\.js 24\n/)
        expect(plain).toContain('comes before')
        expect(result.code).toBe(0)
      })

      it('lists each follow-up on its own line with its paths in reverse video', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\n${prefixNode}\n${runJavaScriptStep}` })
        expect(result.stderr).toMatch(/\n    \S*TODO:\S*\n\S*\n    - put \x1b\[7m\/\S+\/bin\x1b\[27m \x1b\[3mbefore\x1b\[23m /)
        expect(result.stderr).toContain('to use \x1b[1mNode.js 24\x1b[0m')

        const paths = runBootstrap({ script: `_bootstrap_highlight_paths 'add ~/.ssh/id_rsa.pub to gh, see /etc/ssh/a*, then (/etc/ssh) or a/b.'` })
        expect(paths.stdout).toBe('add {{REVERSE}}~/.ssh/id_rsa.pub{{NO_REVERSE}} to gh, see {{REVERSE}}/etc/ssh/a*{{NO_REVERSE}}, then (/etc/ssh) or a/b.')
      })

      it('does not reinstall a Node.js 24 that an older node hides', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\n${prefixNode}\n${runJavaScriptStep}` })
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(result.calls).toEqual([])
        expect(result.stdout).toBe('')
        expect(plain).not.toContain('Installed:')
        expect(plain).toMatch(/    TODO:\n\n    - put \S+\/bin before \S+ in PATH to use Node\.js 24\n/)
        expect(result.code).toBe(0)
      })

      it('leaves Node.js 24 and newer alone', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\nNODE=v26.0.0\n${runJavaScriptStep}` })
        expect(result.calls).toEqual([])
        expect(result.stdout).toBe('')
      })

      it.each([['windows', ''], ['nixos', ''], ['linux', 'apk']] as const)('does not use n on %s %s', (host, manager) => {
        const result = runBootstrap({ host, commands: installed, env: { ADAPTIVE_PKG_MANAGER: manager }, script: `${oldNode}\n${runJavaScriptStep}` })
        expect(result.calls).toEqual([])
        expect(result.stdout).toBe('')
      })
    })

    it.each([
      { host: 'mac', commands: ['brew', 'curl', 'unzip'], nodePackage: 'brew install node', bunInstaller: 'https://bun.sh/install' },
      { host: 'windows', commands: ['winget', 'powershell.exe'], nodePackage: '--id OpenJS.NodeJS.LTS ', bunInstaller: 'https://bun.sh/install.ps1' },
      { host: 'nixos', commands: ['nix', 'nix-env'], nodePackage: 'nixpkgs#nodejs', bunInstaller: 'nixpkgs#bun' }
    ] as const)('installs both choices on $host', ({ host, commands, nodePackage, bunInstaller }) => {
      const result = runBootstrap({
        host,
        commands: [...commands],
        script: `${recordInstalls}
confirm() { return 0; }
${runJavaScriptStep}`
      })

      expect(result.code).toBe(0)
      expect(result.calls[0]).toContain(nodePackage)
      expect(result.calls.some(call => call.includes(bunInstaller))).toBe(true)
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: Node.js, npm, Bun')
    })
  })

  describe('Neovim setup', () => {
    const runNeovimStep = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
bootstrap_step_core_utils() { :; }
bootstrap_step_uv() { :; }
bootstrap_step_javascript() { :; }
bootstrap_step_rust() { :; }
_bootstrap_offer_just() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
adaptive_bootstrap_run`

    it.each([
      ['v0.11.10', 1],
      ['v0.12.0-dev-100+gabc', 1],
      ['v0.12.0', 0],
      ['v0.12.10', 0],
      ['v0.13.0-dev-100', 0],
      ['v1.0.0', 0]
    ])('checks the minimum version for %s', (version, code) => {
      expect(runBootstrap({ script: `_neovim_version_is_modern ${version}` }).code).toBe(code)
    })

    it('warns about an old version and offers to upgrade after asking', () => {
      const result = runBootstrap({
        commands: ['nvim'],
        script: `
neovim_version() { printf '%s\\n' v0.11.10; }
confirm() { echo "ASKED: $1"; return 1; }
${runNeovimStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stderr).toContain('Neovim v0.11.10 is older than v0.12.0')
      expect(result.stdout).toContain('ASKED: Install the latest stable Neovim and Tree-sitter CLI?')
      expect(result.calls).toEqual([])
    })

    it('only offers Tree-sitter CLI when the current Neovim is modern', () => {
      const result = runBootstrap({
        commands: ['nvim'],
        script: `
neovim_version() { printf '%s\\n' v0.12.1; }
confirm() { echo "ASKED: $1"; return 1; }
${runNeovimStep}`
      })

      expect(result.stdout.trim()).toBe('ASKED: Install Tree-sitter CLI for Neovim?')
      expect(result.calls).toEqual([])
    })

    it('accepts the minimum supported Tree-sitter CLI version', () => {
      const result = runBootstrap({
        commands: ['nvim', 'tree-sitter'],
        script: `
neovim_version() { printf '%s\\n' v0.12.1; }
tree_sitter_version() { printf '%s\\n' 0.26.1; }
confirm() { echo "ASKED: $1"; return 1; }
${runNeovimStep}`
      })

      expect(result.code).toBe(0)
      expect(result.stdout).not.toContain('ASKED:')
      expect(result.calls).toEqual([])
    })

    const recordInstall = `
_bootstrap_refresh_path() { use_adaptive_editor_paths; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$1" in
    mkdir|mv|chmod) command "$@" ;;
    tar|unzip)
      local archive="$3" destination="$5" bundle
      bundle="\${archive##*/}"
      bundle="\${bundle%.tar.gz}"
      bundle="\${bundle%.zip}"
      mkdir -p "$destination/$bundle/bin"
      printf '#!/bin/sh\\necho "NVIM %s"\\n' "\${RELEASE_VERSION:-v0.12.6}" > "$destination/$bundle/bin/nvim"
      cp "$destination/$bundle/bin/nvim" "$destination/$bundle/bin/nvim.exe"
      chmod +x "$destination/$bundle/bin/"*
      ;;
    gzip)
      printf '#!/bin/sh\\necho "tree-sitter %s (fixture)"\\n' "\${TREE_SITTER_RELEASE_VERSION:-0.27.2}"
      ;;
  esac
}
`

    it('upgrades Neovim and Tree-sitter CLI using upstream binaries', () => {
      const result = runBootstrap({
        commands: ['curl', 'tar', 'gzip', 'nvim', 'tree-sitter'],
        script: `
mkdir "$HOME/old-bin"
printf '#!/bin/sh\\necho "NVIM v0.11.10"\\n' > "$HOME/old-bin/nvim"
printf '#!/bin/sh\\necho "tree-sitter 0.25.10"\\n' > "$HOME/old-bin/tree-sitter"
chmod +x "$HOME/old-bin/nvim" "$HOME/old-bin/tree-sitter"
export PATH="$HOME/old-bin:$PATH"
${recordInstall}
confirm() { return 0; }
${runNeovimStep}
command -v nvim
command -v tree-sitter`
      })

      expect(result.code).toBe(0)
      expect(result.calls.some(call => call.includes('neovim/neovim/releases/latest/download/nvim-linux-'))).toBe(true)
      expect(result.calls.some(call => call.includes('tree-sitter/tree-sitter/releases/latest/download/tree-sitter-linux-'))).toBe(true)
      expect(result.stderr).toContain('Tree-sitter CLI 0.25.10 is older than 0.26.1')
      expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('Installed: Neovim, Tree-sitter CLI')
      expect(result.stdout).toContain('/.local/share/adaptive/neovim/release.')
      expect(result.stdout).toContain('/.local/share/adaptive/tree-sitter/bin/tree-sitter')
    })

    it('selects the Windows ARM64 Tree-sitter CLI and installs it with an exe suffix', () => {
      const result = runBootstrap({
        host: 'windows',
        commands: ['curl', 'gzip'],
        env: { PROCESSOR_ARCHITECTURE: 'ARM64' },
        script: `
${recordInstall}
uname() { echo x86_64; }
_install_tree_sitter_release || exit
use_adaptive_editor_paths
tree-sitter.exe --version`
      })

      expect(result.code).toBe(0)
      expect(result.calls.some(call => call.endsWith('/tree-sitter-windows-arm64.gz'))).toBe(true)
      expect(result.stdout.trim()).toBe('tree-sitter 0.27.2 (fixture)')
    })

    it('keeps an existing Tree-sitter CLI when a downloaded binary is incompatible', () => {
      const result = runBootstrap({
        commands: ['curl', 'gzip'],
        env: { TREE_SITTER_RELEASE_VERSION: '0.26.0' },
        script: `
${recordInstall}
bin_dir="$(adaptive_editor_install_dir)/tree-sitter/bin"
mkdir -p "$bin_dir"
printf '#!/bin/sh\\necho "tree-sitter 0.27.1"\\n' > "$bin_dir/tree-sitter"
chmod +x "$bin_dir/tree-sitter"
if _install_tree_sitter_release; then exit 2; fi
"$bin_dir/tree-sitter" --version`
      })

      expect(result.code).toBe(0)
      expect(result.stdout.trim()).toBe('tree-sitter 0.27.1')
      expect(result.calls.some(call => call.startsWith('mv '))).toBe(false)
    })

    it('tries Cargo when the host package provides an older Tree-sitter CLI', () => {
      const result = runBootstrap({
        commands: ['apt-get', 'cargo', 'cargo-binstall'],
        uid: 0,
        script: `
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *'apt-get install -y tree-sitter-cli') cli_version=0.22.6 ;;
    'cargo binstall --no-confirm tree-sitter-cli') cli_version=0.27.2 ;;
  esac
}
tree_sitter_version() { printf '%s\\n' "$cli_version"; }
install_tree_sitter_for_host`
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([
        'apt-get update',
        'env DEBIAN_FRONTEND=noninteractive apt-get install -y tree-sitter-cli',
        'cargo binstall --no-confirm tree-sitter-cli',
      ])
    })

    it('selects and activates the Windows ARM64 ZIP', () => {
      const result = runBootstrap({
        host: 'windows',
        commands: ['curl', 'unzip'],
        script: `
${recordInstall}
uname() { echo aarch64; }
_install_neovim_distribution neovim/neovim || exit
cat "$(adaptive_editor_install_dir)/neovim/active"`
      })

      expect(result.code).toBe(0)
      expect(result.calls.some(call => call.endsWith('/nvim-win-arm64.zip'))).toBe(true)
      expect(result.stdout.trim()).toMatch(/^release\.[^/]+\/nvim-win-arm64\/bin$/)
    })

    it('keeps the active release marker when the new archive contains an old version', () => {
      const result = runBootstrap({
        commands: ['curl', 'tar'],
        env: { RELEASE_VERSION: 'v0.11.10' },
        script: `
${recordInstall}
root="$(adaptive_editor_install_dir)/neovim"
mkdir -p "$root"
echo release.previous/nvim-linux-arm64/bin > "$root/active"
if _install_neovim_distribution neovim/neovim; then exit 2; fi
cat "$root/active"`
      })

      expect(result.code).toBe(0)
      expect(result.stdout.trim()).toBe('release.previous/nvim-linux-arm64/bin')
      expect(result.calls.some(call => call.startsWith('mv '))).toBe(false)
    })
  })

  describe('install_starship_for_host()', () => {
    it('installs curl through the sudo-aware path before the script-based install', () => {
      const result = runBootstrap({
        script: `
source utils/install.sh
unset SUDO
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@"
  # the installed curl shows up on PATH
  [[ "$*" == *"install -y curl" ]] && MOCK_COMMANDS="\${MOCK_COMMANDS}curl "
  return 0
}
install_starship() { echo "INSTALL_STARSHIP SUDO=\${SUDO}"; }
install_starship_for_host`,
        commands: ['apt-get', 'sudo']
      })

      expect(result.calls).toEqual([
        'sudo apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y curl'
      ])
      expect(result.stdout).toContain('INSTALL_STARSHIP SUDO=sudo')
    })

    it('uses winget on Windows and nixpkgs on NixOS', () => {
      const windows = runBootstrap({ script: 'install_starship_for_host', host: 'windows', commands: ['winget'] })
      const nixos = runBootstrap({ script: 'install_starship_for_host', host: 'nixos', commands: ['nix'] })

      expect(windows.calls[0]).toContain('--id Starship.Starship')
      expect(nixos.calls[0]).toContain('nixpkgs#starship')
    })
  })

  describe('Starship prompt offer', () => {
    it('only checks the prompt after a successful installation', () => {
      const script = `
confirm() { printf 'ASKED: %s\\n' "$1"; return 0; }
install_starship_for_host() { echo INSTALL; return "\${INSTALL_STATUS}"; }
configure_starship_prompt() { echo CONFIGURE; }
bootstrap_step_starship`
      const success = runBootstrap({ script, env: { INSTALL_STATUS: '0' } })
      const failure = runBootstrap({ script, env: { INSTALL_STATUS: '1' } })
      expect(success.stdout).toBe('ASKED: Install Starship?\nINSTALL\nCONFIGURE\n')
      expect(failure.stdout).toBe('ASKED: Install Starship?\nINSTALL\n')
    })

    it('skips configuration if the user declines to install Starship', () => {
      const result = runBootstrap({
        script: `
confirm() { printf 'ASKED: %s\\n' "$1"; return 1; }
configure_starship_prompt() { echo CONFIGURE; }
bootstrap_step_starship`
      })
      expect(result.stdout).toBe('ASKED: Install Starship?\n')
    })
  })

  describe.skipIf(spawnSync('starship', ['--version']).status !== 0)('configure_starship_prompt()', () => {
    let home: string

    beforeEach(() => {
      home = mkdtempSync(join(tmpdir(), 'starship-home-'))
    })

    afterEach(() => {
      rmSync(home, { recursive: true, force: true })
    })

    function configure({ accept = true, custom = '' } = {}) {
      return spawnSync('bash', ['-c', `
source utils/bootstrap.sh
confirm() { echo "ASKED: $*"; return ${accept ? 0 : 1}; }
configure_starship_prompt`], {
        cwd: REPO_ROOT,
        encoding: 'utf-8',
        env: {
          ...process.env,
          HOME: home,
          XDG_CONFIG_HOME: join(home, '.config'),
          STARSHIP_CONFIG: custom,
          STARSHIP_CACHE: home,
          ADAPTIVE_SHELL: REPO_ROOT
        }
      })
    }

    const configPath = () => join(home, '.config', 'starship.toml')

    function writeConfig(config: string) {
      mkdirSync(join(home, '.config'), { recursive: true })
      writeFileSync(configPath(), config)
    }

    it('installs the template after consent when there is no config', () => {
      const result = configure()

      expect(result.status).toBe(0)
      expect(result.stdout).toContain('ASKED: Show username@hostname')
      expect(result.stderr).toContain('    - configured the Starship prompt')
      expect(readFileSync(configPath(), 'utf-8')).toBe(
        readFileSync(join(REPO_ROOT, 'resources', 'starship.toml'), 'utf-8')
      )
    })

    it('leaves the file byte-for-byte when the user declines', () => {
      const existing = '[hostname]\nssh_only = false\nformat = "@[$hostname](bold yellow)"\n'
      writeConfig(existing)

      const result = configure({ accept: false })

      expect(result.stdout).toContain('ASKED: Show username@hostname')
      expect(readFileSync(configPath(), 'utf-8')).toBe(existing)
    })

    it('updates existing identity modules while preserving other settings and comments', () => {
      const existing = [
        '# keep this comment',
        'format = """',
        '$hostname$directory',
        '$character"""',
        '[directory]',
        'format = " in [$path]($style) "',
        '[container]',
        'disabled = false',
        '[hostname] # keep this comment too',
        'ssh_only = true',
        'format = "@[$hostname](bold yellow)"',
        '[hostname.aliases]',
        'workstation = "work"',
        '[username]',
        'disabled = true',
        ''
      ].join('\n')
      writeConfig(existing)

      const result = configure()
      const config = readFileSync(configPath(), 'utf-8')

      expect(result.status).toBe(0)
      expect(result.stderr).toContain('    - configured the Starship prompt')
      expect(config).toContain('format = """\n$username$hostname$directory\n$character"""')
      expect(config).toContain('format = "[@$hostname](dimmed $style)"')
      expect(config).toContain('style = "green"')
      expect(config).toContain('show_always = true')
      expect(config).toContain('[directory]\nformat = " in [$path]($style) "')
      expect(config).toContain('[container]\ndisabled = false')
      expect(config).toContain('[hostname] # keep this comment too')
      expect(config).toContain('[hostname.aliases]\nworkstation = "work"')
    })

    it('recognizes a matching config that uses custom foreground colors', () => {
      const existing = [
        'format = "${username}${hostname}$character"',
        '[username]',
        'show_always = true',
        'style_user = "bold #fe9200"',
        'style_root = "bold #fe9200"',
        'format = "[$user]($style)"',
        '[hostname]',
        'ssh_only = false',
        'format = "[@](dimmed #0078ae)[$hostname](dimmed #0078ae) "',
        ''
      ].join('\n')
      writeConfig(existing)

      const result = configure()

      expect(result.status).toBe(0)
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stderr).toContain('    - the Starship prompt already shows')
      expect(readFileSync(configPath(), 'utf-8')).toBe(existing)
    })

    it('restyles an existing two-color prompt while preserving custom colors', () => {
      const existing = [
        'format = "$username$hostname$character"',
        '[username]',
        'show_always = true',
        'style_user = "dimmed #fe9200"',
        'style_root = "dimmed #df6a10"',
        'format = "[$user]($style)"',
        '[hostname]',
        'ssh_only = false',
        'style = "bold dimmed #0078ae"',
        'format = "[@$hostname]($style) "',
        ''
      ].join('\n')
      writeConfig(existing)

      const result = configure()
      const config = readFileSync(configPath(), 'utf-8')

      expect(result.status).toBe(0)
      expect(result.stdout).toContain('ASKED: Show username@hostname')
      expect(config).toContain('style_user = "bold #fe9200"')
      expect(config).toContain('style_root = "bold #df6a10"')
      expect(config).toContain('style = "#0078ae"')
      expect(config).toContain('format = "[@$hostname](dimmed $style) "')
      expect(configure().stdout).not.toContain('ASKED')
    })

    it('offers to dim the hostname in the previous Adaptive prompt and keeps its color', () => {
      const template = readFileSync(join(REPO_ROOT, 'resources', 'starship.toml'), 'utf-8')
      const current = template.replace('style = "green"', 'style = "purple"')
      writeConfig(current.replace('[@$hostname](dimmed $style)', '[@](dimmed $style)[$hostname](bold $style)'))

      const result = configure()

      expect(result.status).toBe(0)
      expect(result.stdout).toContain('ASKED: Show username@hostname')
      expect(readFileSync(configPath(), 'utf-8')).toBe(current)
      expect(configure().stdout).not.toContain('ASKED')
    })

    it('reports an already-configured prompt on the next run', () => {
      configure()
      const first = readFileSync(configPath(), 'utf-8')
      const second = configure()

      expect(second.status).toBe(0)
      expect(second.stdout).not.toContain('ASKED')
      expect(second.stderr).toContain('    - the Starship prompt already shows')
      expect(readFileSync(configPath(), 'utf-8')).toBe(first)
    })

    it('keeps username and hostname together when the right prompt takes a module out of $all', () => {
      const template = readFileSync(join(REPO_ROOT, 'resources', 'starship.toml'), 'utf-8')
      writeConfig('right_format = "$hostname$time"\n' + template)

      const result = configure()

      expect(result.status).toBe(0)
      expect(result.stdout).toContain('ASKED: Show username@hostname')
      const config = readFileSync(configPath(), 'utf-8')
      expect(config).toContain('format = "$username$hostname$all"')
      expect(config).toContain('right_format = "$time"')
      expect(configure().stdout).not.toContain('ASKED')
    })

    it('honors STARSHIP_CONFIG', () => {
      const custom = join(home, 'custom', 'prompt.toml')
      const result = configure({ custom })

      expect(result.status).toBe(0)
      expect(existsSync(custom)).toBe(true)
    })
  })

  describe('resources/starship.toml', () => {
    const template = readFileSync(join(REPO_ROOT, 'resources', 'starship.toml'), 'utf-8')

    it('renders a bold username and a dimmed green @hostname', () => {
      expect(template).toMatch(/\[username\][^[]*show_always = true/)
      expect(template).toContain('style_user = "bold yellow"')
      expect(template).toContain('style_root = "bold red"')
      expect(template).toMatch(/\[hostname\][^[]*ssh_only = false/)
      expect(template).toMatch(/\[hostname\][^[]*style = "green"/)
      expect(template).toContain('format = "[@$hostname](dimmed $style) in "')
    })

    it('disables the container module that renders [Systemd]', () => {
      expect(template).toMatch(/\[container\]\s*\ndisabled = true/)
    })
  })

  describe('login shell (bash -> zsh)', () => {
    /** mocks that make `zsh` appear once a package manager installs it */
    const zshAppearsOnInstall = `
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@"
  local rc=$?
  [[ "$*" == *"install -y zsh" ]] && MOCK_COMMANDS="\${MOCK_COMMANDS}zsh "
  return $rc
}
zsh_path() { echo /usr/bin/zsh; }
`

    describe('login_shell()', () => {
      it('reads the passwd database on Linux', () => {
        const result = runBootstrap({
          script: `getent() { echo "dev:x:1000:1000::/home/dev:/bin/bash"; }; login_shell`,
          commands: ['getent'],
          env: { USER: 'dev', SHELL: '/bin/zsh' }
        })

        expect(result.stdout.trim()).toBe('/bin/bash')
      })

      it('reads the account record with dscl on macOS', () => {
        const result = runBootstrap({
          script: `dscl() { echo "UserShell: /bin/bash"; }; login_shell`,
          host: 'mac',
          env: { USER: 'dev', SHELL: '/bin/zsh' }
        })

        expect(result.stdout.trim()).toBe('/bin/bash')
      })

      it('falls back to $SHELL', () => {
        const result = runBootstrap({
          script: `getent() { return 2; }; login_shell`,
          commands: ['getent'],
          env: { USER: 'dev', SHELL: '/usr/bin/fish' }
        })

        expect(result.stdout.trim()).toBe('/usr/bin/fish')
      })

      it('fails on Windows', () => {
        const result = runBootstrap({ script: 'login_shell', host: 'windows' })

        expect(result.code).toBe(1)
        expect(result.stdout.trim()).toBe('')
      })
    })

    describe('bootstrap_step_shell()', () => {
      it('asks "Do you want to switch to zsh?" when the login shell is bash', () => {
        const result = runBootstrap({
          script: `login_shell() { echo /bin/bash; }; confirm() { echo "ASKED: $1"; return 1; }; bootstrap_step_shell`
        })

        expect(result.stdout).toContain('ASKED: Do you want to switch to zsh?')
        expect(result.calls).toEqual([])
      })

      it.each(['/bin/zsh', '/usr/bin/fish', '/bin/sh'])('does not ask when the login shell is %s', (shell) => {
        const result = runBootstrap({
          script: `login_shell() { echo ${shell}; }; confirm() { echo "ASKED: $1"; return 0; }; bootstrap_step_shell`
        })

        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls).toEqual([])
      })

      it('skips Windows without asking', () => {
        const result = runBootstrap({
          script: `confirm() { echo "ASKED: $1"; return 0; }; bootstrap_step_shell`,
          host: 'windows'
        })

        expect(result.stdout).not.toContain('ASKED')
        expect(result.stderr).toContain('skipped')
      })
    })

    describe('switch_to_zsh()', () => {
      it('installs zsh, registers it in /etc/shells and changes the login shell via sudo', () => {
        const result = runBootstrap({
          script: `${zshAppearsOnInstall}
printf '/bin/sh\\n/bin/bash\\n' > "$HOME/shells"
ADAPTIVE_ETC_SHELLS="$HOME/shells" switch_to_zsh
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]}"
grep -cE '^# (>>>|<<<) adaptive-shell' "$HOME/.zshrc"`,
          commands: ['apt-get', 'sudo', 'chsh'],
          env: { USER: 'dev' }
        })

        expect(result.code).toBe(0)
        expect(result.calls).toEqual([
          'sudo apt-get update',
          'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y zsh',
          expect.stringMatching(/^sudo tee -a \S+\/shells$/),
          'sudo chsh -s /usr/bin/zsh dev'
        ])
        expect(result.stdout).toContain('INSTALLED: zsh login shell -> zsh')
        expect(result.stdout.trim().endsWith('2')).toBe(true)
      })

      it('does not touch /etc/shells when zsh is already listed', () => {
        const result = runBootstrap({
          script: `${zshAppearsOnInstall}
printf '/bin/bash\\n/usr/bin/zsh\\n' > "$HOME/shells"
ADAPTIVE_ETC_SHELLS="$HOME/shells" switch_to_zsh`,
          commands: ['zsh', 'chsh'],
          uid: 0,
          env: { USER: 'root' }
        })

        expect(result.calls).toEqual(['chsh -s /usr/bin/zsh root'])
      })

      it('uses usermod where chsh is not installed', () => {
        const result = runBootstrap({
          script: `${zshAppearsOnInstall}
printf '/usr/bin/zsh\\n' > "$HOME/shells"
ADAPTIVE_ETC_SHELLS="$HOME/shells" switch_to_zsh`,
          commands: ['zsh', 'usermod'],
          uid: 0,
          env: { USER: 'root' }
        })

        expect(result.calls).toEqual(['usermod -s /usr/bin/zsh root'])
      })

      it('runs chsh as the user on macOS (it asks for their password)', () => {
        const result = runBootstrap({
          script: `${zshAppearsOnInstall}
printf '/usr/bin/zsh\\n' > "$HOME/shells"
ADAPTIVE_ETC_SHELLS="$HOME/shells" switch_to_zsh`,
          host: 'mac',
          commands: ['zsh', 'chsh', 'sudo'],
          env: { USER: 'dev' }
        })

        expect(result.calls).toEqual(['chsh -s /usr/bin/zsh dev'])
      })

      it('configures zsh but leaves the login shell to configuration.nix on NixOS', () => {
        const result = runBootstrap({
          script: `${zshAppearsOnInstall}
switch_to_zsh
echo "TODO: \${BOOTSTRAP_TODO[*]}"
test -f "$HOME/.zshrc" && echo ZSHRC`,
          host: 'nixos',
          commands: ['zsh', 'chsh'],
          env: { USER: 'dev' }
        })

        expect(result.code).toBe(0)
        expect(result.calls).toEqual([])
        expect(result.stderr).toContain('users.users.dev.shell = pkgs.zsh;')
        expect(result.stdout).toContain('TODO: set zsh as the login shell in configuration.nix')
        expect(result.stdout).toContain('ZSHRC')
      })

      it('reports failure when zsh cannot be installed', () => {
        const result = runBootstrap({
          script: `${zshAppearsOnInstall}
switch_to_zsh
echo "FAILED: \${BOOTSTRAP_FAILED[*]}"`,
          commands: ['apt-get', 'sudo', 'chsh'],
          failingCalls: ['install -y zsh']
        })

        expect(result.code).toBe(0)
        expect(result.stdout).toContain('FAILED: zsh')
        expect(result.calls.some(c => c.includes('chsh'))).toBe(false)
      })
    })

    describe('zsh_path()', () => {
      it('prefers an executable zsh that /etc/shells already lists', () => {
        const result = runBootstrap({
          script: `
mkdir -p "$HOME/bin" && printf '#!/bin/sh\\n' > "$HOME/bin/zsh" && chmod +x "$HOME/bin/zsh"
printf '/bin/sh\\n/nonexistent/zsh\\n%s\\n' "$HOME/bin/zsh" > "$HOME/shells"
ADAPTIVE_ETC_SHELLS="$HOME/shells" zsh_path | sed "s|$HOME|~|"`
        })

        expect(result.stdout.trim()).toBe('~/bin/zsh')
      })

      it('falls back to the zsh on PATH when /etc/shells lists none', () => {
        const result = runBootstrap({
          script: `
mkdir -p "$HOME/bin" && printf '#!/bin/sh\\n' > "$HOME/bin/zsh" && chmod +x "$HOME/bin/zsh"
printf '/bin/sh\\n' > "$HOME/shells"
PATH="$HOME/bin:$PATH" ADAPTIVE_ETC_SHELLS="$HOME/shells" zsh_path | sed "s|$HOME|~|"`
        })

        expect(result.stdout.trim()).toBe('~/bin/zsh')
      })

      it.skipIf(!existsSync('/bin/zsh'))('uses /bin/zsh on macOS', () => {
        const result = runBootstrap({ script: 'zsh_path', host: 'mac' })

        expect(result.stdout.trim()).toBe('/bin/zsh')
      })
    })

    describe('configure_zsh_for_user()', () => {
      it('writes a history + adaptive-shell block, with the path relative to $HOME', () => {
        const result = runBootstrap({
          script: `ADAPTIVE_SHELL="$HOME/.config/sh" configure_zsh_for_user && cat "$HOME/.zshrc"`
        })

        expect(result.code).toBe(0)
        expect(result.stdout).toContain('# >>> adaptive-shell >>>')
        expect(result.stdout).toContain('SAVEHIST=50000')
        expect(result.stdout).toContain('setopt APPEND_HISTORY SHARE_HISTORY')
        expect(result.stdout).toContain('source "${HOME}/.config/sh/adaptive.sh"')
        expect(result.stdout).toContain('# <<< adaptive-shell <<<')
      })

      it('appends to an existing .zshrc and is idempotent', () => {
        const result = runBootstrap({
          script: `
printf 'export EDITOR=nvim\\n' > "$HOME/.zshrc"
configure_zsh_for_user && configure_zsh_for_user
head -n 1 "$HOME/.zshrc"
grep -c '>>> adaptive-shell >>>' "$HOME/.zshrc"`
        })

        expect(result.stdout.trim().split('\n')).toEqual(['export EDITOR=nvim', '1'])
        expect(result.stderr).toContain('left unchanged')
      })

      it('leaves a .zshrc that already sources adaptive.sh alone', () => {
        const result = runBootstrap({
          script: `
printf 'source ~/.config/sh/adaptive.sh\\n' > "$HOME/.zshrc"
configure_zsh_for_user
cat "$HOME/.zshrc"`
        })

        expect(result.stdout.trim()).toBe('source ~/.config/sh/adaptive.sh')
      })

      it('honors ZDOTDIR', () => {
        const result = runBootstrap({
          script: `ZDOTDIR="$HOME/zdot" configure_zsh_for_user && test -f "$HOME/zdot/.zshrc" && echo OK`
        })

        expect(result.stdout.trim()).toBe('OK')
      })
    })
  })

  describe('bootstrap_step_pq_ssh()', () => {
    /** Runs the step against a host directory inside the temporary home. */
    function runPqStep(script: string, options: Partial<BootstrapRunOptions> & { rsa?: boolean } = {}) {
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
systemctl() { [[ "$*" == *" ssh.service" ]]; }
user_key() { mkdir -p "$HOME/.ssh"; : > "$HOME/.ssh/id_mldsa44_ed25519"; }
rsa_key() { mkdir -p "$HOME/.ssh"; : > "$HOME/.ssh/id_rsa"; }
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
    *'apt-get install'*) [ -n "\${STILL_OLD:-}" ] || SUPPORTED=1 ;;
  esac
}
${script}
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]:-}"
echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"
echo "TODO: \${BOOTSTRAP_TODO[*]:-}"`
      })
    }

    it('reports that everything is enabled without asking', () => {
      const result = runPqStep('user_key; host_key; bootstrap_step_pq_ssh')
      expect(result.stderr).toContain('already enabled')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([])
    })

    it('changes nothing when declined, and defaults to yes', () => {
      const result = runPqStep('confirm() { echo "ASKED: $#"; return 1; }; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.stdout).toContain('ASKED: 1\n')
      expect(result.calls).toEqual([])
    })

    it('creates both keys and reloads the server when OpenSSH is new enough', () => {
      const result = runPqStep('bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([
        'sudo ssh-keygen -A',
        'sudo /usr/sbin/sshd -T',
        'sudo systemctl reload-or-restart ssh.service',
        expect.stringMatching(/^ssh-keygen -t mldsa44-ed25519 -f \S+\/\.ssh\/id_mldsa44_ed25519$/)
      ])
      expect(result.stdout).toContain('FAILED: \n')
      expect(result.stdout).toContain('id_mldsa44_ed25519.pub to the hosts')
    })

    it('only creates a user key on a host without a server', () => {
      const result = runPqStep('_pq_ssh_sshd() { return 1; }; bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([expect.stringContaining('ssh-keygen -t mldsa44-ed25519')])
    })

    it('upgrades from backports on Debian 13', () => {
      const result = runPqStep('trixie; user_key; host_key; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([
        expect.stringMatching(/^sudo tee \S+\/adaptive-trixie-backports\.sources$/),
        'sudo apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove -o Dpkg::Options::=--force-confold -t trixie-backports openssh-client openssh-server',
        'sudo /usr/sbin/sshd -T',
        'sudo systemctl reload-or-restart ssh.service'
      ])
      expect(result.stdout).toContain('INSTALLED: OpenSSH upgrade')
    })

    it.each([
      ['uses enabled backports', 'Suites: trixie-backports', false],
      ['ignores commented-out backports', '# deb http://deb.debian.org/debian trixie-backports main', true]
    ])('%s', (_, source, adds) => {
      const result = runPqStep(`trixie; echo '${source}' > "$ADAPTIVE_APT_DIR/sources.list.d/x.sources"; user_key; SUPPORTED=0; bootstrap_step_pq_ssh`)
      expect(result.calls.some(call => call.includes('tee'))).toBe(adds)
    })

    it('does not add backports on other releases', () => {
      const result = runPqStep('user_key; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls.join('\n')).not.toContain('backports')
    })

    it('stops before creating keys when the upgrade is still too old', () => {
      const result = runPqStep('STILL_OLD=1; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls.join('\n')).not.toContain('ssh-keygen')
      expect(result.stdout).toContain('FAILED: post-quantum SSH\n')
    })

    it('leaves a follow-up where OpenSSH cannot be upgraded safely', () => {
      const result = runPqStep('host_pkg_manager() { echo pacman; }; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stdout).toContain('TODO: upgrade OpenSSH')
      expect(result.calls).toEqual([])
    })

    it('creates both the post-quantum and the RSA 4096 key', () => {
      const result = runPqStep('host_key; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.calls).toEqual([
        expect.stringMatching(/^ssh-keygen -t rsa -b 4096 -f \S+\/\.ssh\/id_rsa$/),
        expect.stringMatching(/^ssh-keygen -t mldsa44-ed25519 -f \S+\/id_mldsa44_ed25519$/)
      ])
      expect(result.stdout).toContain('INSTALLED: RSA 4096 SSH key post-quantum SSH key')
    })

    it('offers the RSA key when only it is missing', () => {
      const result = runPqStep('user_key; host_key; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.stdout).toContain('ASKED')
      expect(result.calls).toEqual([expect.stringContaining('-t rsa -b 4096')])
    })

    /** Renames, removals and key generation really happen inside the temporary home. */
    const realKeys = `
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$1" in
    chmod|mv|rm|rmdir) "$@" ;;
    ssh-keygen)
      [ -z "\${KEYGEN_FAILS:-}" ] || return 1
      echo new > "\${!#}"
      echo 'ssh-rsa NEW comment' > "\${!#}.pub"
      ;;
  esac
}
user_key; host_key
_ssh_key_bits() { if [ "$(cat "$1" 2> /dev/null)" = old ]; then echo 2048; else echo 4096; fi; }`
    const smallRsaKey = `${realKeys}
echo old | tee "$HOME/.ssh/id_rsa" "$HOME/.ssh/id_rsa-cert.pub" > "$HOME/.ssh/id_rsa.pub"`
    const showKeys = `
bootstrap_step_pq_ssh
cd "$HOME/.ssh"
for f in id_rsa id_rsa.pub id_rsa-cert.pub id_rsa_old id_rsa_old.pub id_rsa_old-cert.pub id_rsa_old2 \
  id_ed25519 id_ed25519.pub id_ed25519_old id_ed25519_old.pub id_ecdsa id_ecdsa_old adaptive-rsa-4096; do
  if [ -d "$f" ]; then echo "$f=DIR"; elif [ -e "$f" ]; then echo "$f=$(cat "$f")"; fi
done`

    it('archives a smaller id_rsa with its public key and certificate, then creates the RSA 4096 key', () => {
      const result = runPqStep(`${smallRsaKey}${showKeys}`)
      expect(result.stderr).toMatch(/id_rsa\S* → id_rsa_old/)
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa NEW comment\nid_rsa_old=old\nid_rsa_old.pub=old\nid_rsa_old-cert.pub=old\n')
      expect(result.stdout).toContain('INSTALLED: RSA 4096 SSH key id_rsa archived as id_rsa_old\n')
      expect(result.stdout).toContain("use 'ssh -i ~/.ssh/<key>_old' for hosts that only know an archived key")
    })

    it('never overwrites a key archived earlier', () => {
      const result = runPqStep(`${smallRsaKey}; echo older > "$HOME/.ssh/id_rsa_old"${showKeys}`)
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa NEW comment\nid_rsa_old=older\nid_rsa_old2=old\n')
    })

    it('restores id_rsa when the new key cannot be created', () => {
      const result = runPqStep(`${smallRsaKey}; KEYGEN_FAILS=1${showKeys}`)
      expect(result.stdout).toContain('id_rsa=old\nid_rsa.pub=old\nid_rsa-cert.pub=old\nINSTALLED')
      expect(result.stdout).toContain('FAILED: RSA 4096 SSH key')
      expect(result.stdout).not.toContain('<key>_old')
    })

    it('keeps a smaller id_rsa when declined', () => {
      const result = runPqStep(`${smallRsaKey}; confirm() { return 1; }${showKeys}`)
      expect(result.stdout).toContain('id_rsa=old\nid_rsa.pub=old\nid_rsa-cert.pub=old\nINSTALLED')
      expect(result.calls).toEqual([])
    })

    const curveKeys = `
echo new > "$HOME/.ssh/id_rsa"
echo curve | tee "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_ed25519.pub" > "$HOME/.ssh/id_ecdsa"`

    it('archives the elliptic-curve keys that the post-quantum key replaces', () => {
      const result = runPqStep(`${realKeys}${curveKeys}${showKeys}`)
      expect(result.stdout).toContain('ASKED: Archive the SSH keys that your post-quantum key replaces?')
      expect(result.stdout).toContain('id_rsa=new\nid_ed25519_old=curve\nid_ed25519_old.pub=curve\nid_ecdsa_old=curve\n')
      expect(result.stdout).toContain('INSTALLED: id_ecdsa archived as id_ecdsa_old id_ed25519 archived as id_ed25519_old\n')
    })

    it('keeps the elliptic-curve keys until the post-quantum key exists', () => {
      const result = runPqStep(`${realKeys}${curveKeys}
rm "$HOME/.ssh/id_mldsa44_ed25519"
_pq_ssh_create_key() { return 1; }${showKeys}`)
      expect(result.stderr).toContain('keeping the elliptic-curve keys')
      expect(result.stdout).toContain('id_ed25519=curve\nid_ed25519.pub=curve\nid_ecdsa=curve\n')
    })

    it('removes the RSA key staged by an earlier bootstrap', () => {
      const result = runPqStep(`${realKeys}
echo new > "$HOME/.ssh/id_rsa"
mkdir "$HOME/.ssh/adaptive-rsa-4096"
touch "$HOME/.ssh/adaptive-rsa-4096/id_rsa" "$HOME/.ssh/adaptive-rsa-4096/id_rsa.pub" "$HOME/.ssh/adaptive-rsa-4096/verified"
chmod 400 "$HOME/.ssh/adaptive-rsa-4096/id_rsa"${showKeys}`)
      expect(result.stdout).toContain('ASKED: Remove the staged RSA key?')
      expect(result.stdout).toContain('id_rsa=new\nINSTALLED')
      expect(result.stdout).toContain('FAILED: \n')
    })

    it('leaves a staging directory that holds anything else', () => {
      const result = runPqStep(`${realKeys}
echo new > "$HOME/.ssh/id_rsa"
mkdir "$HOME/.ssh/adaptive-rsa-4096"
touch "$HOME/.ssh/adaptive-rsa-4096/notes"${showKeys} 2> /dev/null`)
      expect(result.stdout).toContain('adaptive-rsa-4096=DIR')
      expect(result.stdout).toContain('FAILED: staged RSA key removal')
    })

    it('still creates the RSA key when the OpenSSH upgrade fails', () => {
      const result = runPqStep('STILL_OLD=1; SUPPORTED=0; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.calls.filter(call => call.startsWith('ssh-keygen'))).toEqual([expect.stringContaining('-t rsa -b 4096')])
      expect(result.stdout).toContain('FAILED: post-quantum SSH\n')
    })

    describe('private key permissions', () => {
      const setup = `
_bootstrap_exec() { [ "$1" != chmod ] || "$@"; }
user_key; host_key
cd "$HOME/.ssh"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\\n' | tee id_rsa id_rsa_old > id_mldsa44_ed25519
echo 'ssh-rsa AAAA' > id_rsa.pub
echo 'Host *' > config
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\\n' > "$HOME/linked"
ln -s "$HOME/linked" id_link
chmod 600 id_* config`
      const show = `
for f in *; do [ -n "$(find "$f" -perm 400)" ] && echo "400: $f"; done
[ -z "$(find "$HOME/linked" -perm 400)" ] && echo "linked target untouched"`

      const protectedKeys = '400: id_mldsa44_ed25519\n400: id_rsa\n400: id_rsa_old\nlinked target untouched\n'

      it('leaves modes alone on Windows, where Git Bash cannot store them', () => {
        const result = runPqStep(`${setup}; bootstrap_step_pq_ssh`, { host: 'windows' })
        expect(result.stderr).not.toContain('mode 400')
        expect(result.stdout).not.toContain('private SSH key permissions')
      })

      it.skipIf(isWindows)('protects private keys and nothing else', () => {
        const result = runPqStep(`${setup}; bootstrap_step_pq_ssh${show}`)
        expect(result.stdout).toContain(protectedKeys)
        expect(result.stderr).toContain('mode 400')
      })

      it.skipIf(isWindows)('also protects keys after setup makes changes', () => {
        const result = runPqStep(`${setup}; rm -f "$ADAPTIVE_SSH_DIR"/*; bootstrap_step_pq_ssh${show}`)
        expect(result.stdout).toContain('ASKED')
        expect(result.stdout).toContain(protectedKeys)
      })

      it.skipIf(isWindows)('says nothing when they are already protected', () => {
        const result = runPqStep(`${setup}; chmod 400 id_rsa id_rsa_old id_mldsa44_ed25519; bootstrap_step_pq_ssh`)
        expect(result.stderr).not.toContain('mode 400')
      })

      it('changes no permissions when declined', () => {
        const result = runPqStep(`${setup}; rm id_rsa; confirm() { return 1; }; bootstrap_step_pq_ssh${show}`)
        expect(result.stdout).not.toContain('400: id_')
      })
    })

    it('reports an unreadable key as 0 bits', () => {
      const result = runPqStep('real__ssh_key_bits "$HOME/nope"')
      expect(result.stdout).toMatch(/^0\n/)
    })

    it('is not yet implemented on Windows', () => {
      const result = runPqStep('SUPPORTED=0; bootstrap_step_pq_ssh', { host: 'windows' })
      expect(result.stderr).toContain('not yet implemented on')
      expect(result.stderr).toContain('Windows')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([])
    })

    it('names other systems it does not support', () => {
      const result = runPqStep('is_linux() { return 1; }; os() { echo freebsd; }; bootstrap_step_pq_ssh')
      expect(result.stderr).toContain('freebsd')
      expect(result.calls).toEqual([])
    })

    const mac = `
eval "$(sed -n '/^function _pq_ssh_sshd()/,/^}/p' "$ADAPTIVE_SHELL/utils/bootstrap.sh")"
host_pkg_manager() { echo brew; }
SUPPORTED=0
pm_install() { _bootstrap_exec "$@" && SUPPORTED=1; }
mkdir -p "$HOME/.ssh"`

    it('sets up outgoing logins on macOS without touching its server', () => {
      const result = runPqStep(`${mac}; bootstrap_step_pq_ssh`, { host: 'mac' })
      expect(result.calls).toEqual(['brew openssh', expect.stringContaining('ssh-keygen -t mldsa44-ed25519')])
      expect(result.stderr).toContain('accepting logins is not yet implemented on macOS')
      expect(result.stdout).not.toContain('UseKeychain')
    })

    it('reports how to handle UseKeychain rejected by the upgraded client', () => {
      const result = runPqStep(`${mac}
ssh() {
  [ "$SUPPORTED" -eq 0 ] && return 0
  echo "/example/config: line 1: Bad configuration option: usekeychain" >&2
  return 255
}
bootstrap_step_pq_ssh`, { host: 'mac' })
      expect(result.stdout).toContain('IgnoreUnknown UseKeychain')
      expect(result.calls).toEqual(['brew openssh'])
    })

    it('reports malformed included configuration before changing SSH', () => {
      const result = runPqStep(`
printf 'Include "%s"\\n' "$HOME/.ssh/extra.conf" > "$HOME/.ssh/config"
echo 'ssh-mldsa44-ed25519 AAAA' > "$HOME/.ssh/extra.conf"
ssh() { command ssh -F "$HOME/.ssh/config" "$@"; }
bootstrap_step_pq_ssh`)
      expect(result.stderr).toMatch(/extra\.conf: line 1: Bad configuration option: ssh-mldsa44-ed25519/)
      expect(result.stdout).toContain('FAILED: SSH client configuration')
      expect(result.stdout).not.toContain('ASKED:')
      expect(result.calls).toEqual([])
    })

    it('does not reload a server that rejects its configuration', () => {
      const result = runPqStep('user_key; bootstrap_step_pq_ssh', { failingCalls: ['sshd -T'] })
      expect(result.calls.join('\n')).not.toContain('systemctl')
      expect(result.stdout).toContain('FAILED: post-quantum SSH host key')
    })

    it('reports an sshd_config that excludes the keys', () => {
      const result = runPqStep("user_key; SETTINGS='PubkeyAcceptedAlgorithms ssh-ed25519'; bootstrap_step_pq_ssh")
      expect(result.calls.join('\n')).not.toContain('systemctl')
      expect(result.stdout).toContain('TODO: allow ssh-mldsa44-ed25519 in sshd_config')
    })

    it.each([
      ['ssh-mldsa44-ed25519', 0],
      ['ssh-mldsa44-ed25519@openssh.com', 1],
      ['ssh-ed25519', 1]
    ])('detects support from the key type %s', (type, code) => {
      const result = runPqStep(`ssh() { echo ${type}; }; real_pq_ssh_supported; echo "CODE: $?"`)
      expect(result.stdout).toContain(`CODE: ${code}`)
    })

    describe('OpenSSH precedence on PATH', () => {
      /**
       * `openssh <dir> <old|pq> <tools...>` creates fake OpenSSH tools in
       * $HOME/<dir>. Only the `pq` kind lists the post-quantum key type.
       * Searches PATH plus $EXTRA and leaves the real system out.
       */
      const fakes = `
openssh() {
  local dir="$HOME/$1" kind="$2" tool version=9.9p2
  [ "$kind" = pq ] && version=10.3p1
  shift 2
  mkdir -p "$dir"
  for tool in "$@"; do
    printf '#!/bin/sh\\ncase "$1" in\\n-Q) echo ssh-ed25519; [ %s = pq ] && echo ssh-mldsa44-ed25519 ;;\\n-V) echo "OpenSSH_%s, OpenSSL 3" >&2 ;;\\n*) echo "%s $*" ;;\\nesac\\n' "$kind" "$version" "$dir/$tool" > "$dir/$tool"
    chmod +x "$dir/$tool"
  done
}
_pq_ssh_capable_dir() { real__pq_ssh_capable_dir; }
EXTRA=""
_pq_ssh_extra_dirs() { [ -z "$EXTRA" ] || echo "$EXTRA"; }
# Only the basic utilities, so the host's own OpenSSH stays out of the way
mkdir -p "$HOME/sys"
for util in sh bash grep cat mkdir rm ln chmod head find mv tee env git readlink; do
  printf '#!/bin/sh\\nexec "%s" "$@"\\n' "$(type -P "$util")" > "$HOME/sys/$util"
  chmod +x "$HOME/sys/$util"
done
BASE_PATH="$HOME/sys"
OLD=(ssh ssh-keygen ssh-add ssh-agent scp sftp ssh-keyscan)
SHIM="$HOME/.local/share/adaptive/ssh/bin"`

      it('links the post-quantum tools when an older copy comes first', () => {
        const result = runPqStep(`${fakes}
openssh old old "\${OLD[@]}"; openssh new pq "\${OLD[@]}"
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "ACTIVE: $(type -P ssh) $(type -P ssh-keygen)"
ssh -Q key | grep mldsa
echo "SOURCE: $(cat "$SHIM/../source")"
[ -L "$SHIM/ssh-agent" ] && echo "LINKED"`, { host: 'mac' })
        expect(result.stderr).toContain('/new')
        expect(result.stderr).toMatch(/ssh\S* → \S+\/old\/ssh \S*\(OpenSSH_9\.9p2\)/)
        expect(result.stderr).toContain('OpenSSH_10.3p1')
        expect(result.stdout).toContain('ASKED: Run the SSH tools from')
        expect(result.stdout).toMatch(/ACTIVE: \S+\/adaptive\/ssh\/bin\/ssh \S+\/adaptive\/ssh\/bin\/ssh-keygen/)
        expect(result.stdout).toContain('ssh-mldsa44-ed25519\n')
        expect(result.stdout).toMatch(/SOURCE: \S+\/new\n/)
        expect(result.stdout).toContain('LINKED')
        expect(result.stdout).toContain('INSTALLED: post-quantum SSH tools on PATH')
      })

      it('does not replace the active tools when the candidate rejects the config', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh
openssh new pq ssh
cat >> "$HOME/new/ssh" <<'SSH'
if [ "$1" = -G ]; then
  echo "/example/config: line 4: Bad configuration option: usekeychain" >&2
  exit 255
fi
SSH
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "ACTIVE: $(type -P ssh)"
[ -e "$SHIM" ] || echo "NO SHIMS"`)
        expect(result.stderr).toContain('/example/config: line 4:')
        expect(result.stdout).toMatch(/ACTIVE: \S+\/old\/ssh/)
        expect(result.stdout).toContain('NO SHIMS')
      })

      it('finds a single shadowed tool even when ssh itself is current', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh-keygen; openssh new pq ssh ssh-keygen ssh-add
PATH="$HOME/new:$HOME/old:$BASE_PATH"
openssh first old ssh-keygen
PATH="$HOME/first:$PATH"
bootstrap_pq_ssh_precedence`)
        expect(result.stderr).toMatch(/ssh-keygen\S* → \S+\/first\/ssh-keygen/)
        expect(result.stderr).not.toMatch(/\bssh\S* → /)
        expect(result.stderr).not.toMatch(/ssh-add\S* → /)
      })

      it('follows a hand-made link to the full install it belongs to', () => {
        const result = runPqStep(`${fakes}
openssh old old "\${OLD[@]}"; openssh "brew/opt/openssh/bin" pq "\${OLD[@]}"
mkdir -p "$HOME/local"
ln -s "$HOME/brew/opt/openssh/bin/ssh" "$HOME/local/ssh"
ln -s ../brew/opt/openssh/bin/ssh-keygen "$HOME/local/ssh-keygen"
PATH="$HOME/local:$HOME/old:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "SOURCE: $(cat "$SHIM/../source")"
echo "ACTIVE: $(type -P ssh-add)"`, { host: 'mac' })
        expect(result.stderr).toMatch(/ssh-add\S* → \S+\/old\/ssh-add/)
        expect(result.stderr).toMatch(/scp\S* → \S+\/old\/scp/)
        expect(result.stderr).not.toMatch(/\bssh\S* → /)
        expect(result.stderr).not.toMatch(/ssh-keygen\S* → /)
        expect(result.stdout).toMatch(/SOURCE: \S+\/brew\/opt\/openssh\/bin\n/)
        expect(result.stdout).toMatch(/ACTIVE: \S+\/adaptive\/ssh\/bin\/ssh-add/)
      })

      it('finds an upgrade that is not on PATH at all', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh brew pq ssh ssh-add
EXTRA="$HOME/brew"; PATH="$HOME/old:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "ACTIVE: $(type -P ssh-add)"`, { host: 'mac' })
        expect(result.stderr).toMatch(/ssh-add\S* → not on PATH/)
        expect(result.stdout).toMatch(/ACTIVE: \S+\/adaptive\/ssh\/bin\/ssh-add/)
      })

      it('leaves a follow-up and changes nothing when declined', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh new pq ssh
PATH="$HOME/old:$HOME/new:$BASE_PATH"
confirm() { return 1; }
bootstrap_pq_ssh_precedence
[ -e "$SHIM" ] || echo "NO SHIMS"`)
        expect(result.stdout).toContain('NO SHIMS')
        expect(result.stdout).toMatch(/TODO: put \S+\/new before older OpenSSH copies in PATH/)
      })

      it.each([
        ['the first copy already supports the keys', 'openssh new pq ssh; openssh old old ssh; PATH="$HOME/new:$HOME/old:$BASE_PATH"'],
        ['no copy supports the keys', 'openssh old old ssh; PATH="$HOME/old:$BASE_PATH"']
      ])('says nothing when %s', (_, setup) => {
        const result = runPqStep(`${fakes}\n${setup}\nbootstrap_pq_ssh_precedence; echo "CODE: $?"`)
        expect(result.stderr).not.toContain('WARN')
        expect(result.stdout).toContain('CODE: 0')
        expect(result.stdout).not.toContain('ASKED')
      })

      it('is satisfied by its own links on the next run', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh new pq ssh
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence > /dev/null 2>&1
confirm() { echo "ASKED AGAIN"; }
bootstrap_pq_ssh_precedence`)
        expect(result.stdout).not.toContain('ASKED AGAIN')
      })

      it('stops using its links once the linked OpenSSH is removed', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh new pq ssh
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence > /dev/null 2>&1
rm -r "$HOME/new"
PATH="$HOME/old:$BASE_PATH"
use_adaptive_editor_paths
echo "ACTIVE: $(type -P ssh)"`)
        expect(result.stdout).toMatch(/ACTIVE: \S+\/old\/ssh\n/)
      })

      it('writes wrapper scripts on Windows and points git at the tools', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh "Program Files/OpenSSH" pq ssh ssh-keygen
PATH="$HOME/old:$BASE_PATH"; EXTRA="$HOME/Program Files/OpenSSH"
bootstrap_step_pq_ssh
[ -L "$SHIM/ssh" ] || echo "SCRIPT"
"$SHIM/ssh-keygen" -t x`, { host: 'windows' })
        expect(result.stdout).toContain('SCRIPT')
        expect(result.stdout).toMatch(/Program Files\/OpenSSH\/ssh-keygen -t x/)
        expect(result.stdout).toMatch(/TODO: make Git use it: git config --global core\.sshCommand "\S+\/Program Files\/OpenSSH\/ssh"/)
        expect(result.stderr).toContain('key setup is not yet implemented on')
      })

      it('fixes precedence instead of upgrading when an upgrade is installed', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh brew pq ssh
EXTRA="$HOME/brew"; PATH="$HOME/old:$BASE_PATH"
pq_ssh_supported() { real_pq_ssh_supported; }
host_pkg_manager() { echo brew; }
_pq_ssh_sshd() { return 1; }
user_key
bootstrap_step_pq_ssh`, { host: 'mac' })
        expect(result.calls).toEqual([])
        expect(result.stdout).toContain('INSTALLED: post-quantum SSH tools on PATH\n')
        expect(result.stderr).toContain('already enabled')
      })

      it('puts a fresh upgrade first without asking again', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh
EXTRA="$HOME/brew"; PATH="$HOME/old:$BASE_PATH"
pq_ssh_supported() { real_pq_ssh_supported; }
host_pkg_manager() { echo brew; }
pm_install() { _bootstrap_exec "$@" && openssh brew pq ssh ssh-keygen; }
_pq_ssh_sshd() { return 1; }
bootstrap_step_pq_ssh`, { host: 'mac' })
        expect(result.calls).toEqual(['brew openssh', expect.stringContaining('ssh-keygen -t mldsa44-ed25519')])
        expect(result.stdout.match(/ASKED/g)).toHaveLength(1)
        expect(result.stdout).toContain('INSTALLED: post-quantum SSH tools on PATH OpenSSH upgrade')
      })
    })

    describe('hosts named in the SSH config', () => {
      /**
       * Each remote host is a directory under $HOME/remote holding its own
       * ~/.ssh/authorized_keys; the real append command runs against it.
       * A missing directory is unreachable, and `no-pq` marks an OpenSSH
       * that predates the post-quantum key. `host <alias> <hostname>
       * <identityfile...>` writes what `ssh -G` resolves for an alias.
       */
      const hosts = `
mkdir -p "$HOME/.ssh"
echo 'ssh-rsa OLD' > "$HOME/.ssh/id_rsa_old.pub"; : > "$HOME/.ssh/id_rsa_old"
echo 'ssh-rsa NEW' > "$HOME/.ssh/id_rsa.pub"; : > "$HOME/.ssh/id_rsa"
echo 'ssh-mldsa44-ed25519 PQ' > "$HOME/.ssh/id_mldsa44_ed25519.pub"; : > "$HOME/.ssh/id_mldsa44_ed25519"
DEFAULTS="~/.ssh/id_rsa ~/.ssh/id_ecdsa ~/.ssh/id_ecdsa_sk ~/.ssh/id_ed25519 ~/.ssh/id_ed25519_sk"
host() {
  local alias="$1" name="$2" file
  shift 2
  mkdir -p "$HOME/g"
  { echo "user ken"; echo "hostname $name"; echo "port 22"; for file in "$@"; do echo "identityfile $file"; done; } > "$HOME/g/$alias"
  echo "Host $alias" >> "$HOME/.ssh/config"
}
remote() {
  mkdir -p "$HOME/remote/$1/.ssh"
  printf "$2" > "$HOME/remote/$1/.ssh/authorized_keys"
}
ssh() { [ "$1" = -G ] && { [ "\${!#}" = git@github.com ] || cat "$HOME/g/\${!#}"; }; }
ssh-keygen() {
  local kind blob
  read -r kind blob < "\${!#}" || return 1
  printf '4096 SHA256:%s test (%s)\\n' "$blob" "$kind"
}
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  [ "$1" = ssh ] || return 0
  shift
  local key="" alias="" accepted debug_log="" fingerprint
  while [ $# -gt 0 ]; do
    case "$1" in
      -i) key="$2"; shift 2 ;;
      -o) shift 2 ;;
      -E) debug_log="$2"; shift 2 ;;
      -T|-v|--) shift ;;
      *) alias="$1"; shift; break ;;
    esac
  done
  local home="$HOME/remote/$alias"
  if [ ! -d "$home" ]; then echo "ssh: connect to host $alias port 22: Operation timed out" >&2; return 255; fi
  accepted="$(cat "$key.pub")"
  if [ -e "$home/no-pq" ] && [ "\${key##*/}" = id_mldsa44_ed25519 ] || ! grep -qxF "$accepted" "$home/.ssh/authorized_keys"; then
    echo "$alias: Permission denied (publickey)." >&2
    return 255
  fi
  if [ -n "$debug_log" ]; then
    fingerprint="\${accepted#* }"
    if [ -e "$home/other-rsa" ] && [[ "$key" == */id_rsa ]]; then
      fingerprint=OTHER
    fi
    if [ ! -e "$home/reused-connection" ]; then
      printf 'debug1: Server accepts key: %s RSA SHA256:%s explicit\\r\\n' "$key" "$fingerprint" >> "$debug_log"
      [ ! -e "$home/partial-auth" ] || return 255
      if [ -e "$home/alternate-private-key" ]; then
        printf 'debug1: Trying private key: another-key\\r\\n' >> "$debug_log"
      fi
      printf 'Authenticated to %s ([10.0.0.2]:22) using "publickey".\\r\\n' "$alias" >> "$debug_log"
    fi
  fi
  HOME="$home" sh -c "$*"
}
show() { echo "== $1"; cat "$HOME/remote/$1/.ssh/authorized_keys"; }`

      const fleet = `${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
host legacy 10.0.0.3 '%d/.ssh/id_rsa'
host plain plain.lan $DEFAULTS
host gone gone.lan '~/.ssh/id_rsa'
host stranger stranger.lan '~/.ssh/id_rsa'
host modern modern.lan '~/.ssh/id_ed25519'
host gh github.com '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
remote legacy 'ssh-rsa OLD'
touch "$HOME/remote/legacy/no-pq"
remote plain 'ssh-ed25519 X\\nssh-rsa OLD\\nssh-rsa NEW\\n'
remote stranger 'ssh-ed25519 OTHER\\n'
remote gh ''`

      /** The ssh calls made after the unattended checks. */
      const logins = (calls: string[]) => calls.filter(call => call.startsWith('ssh ') && !call.includes('BatchMode=yes'))

      const PROMPT = '.local/share/adaptive/ssh/update-authorized-keys.md'

      it('updates each host with an earlier key and reports the rest', () => {
        const result = runPqStep(`${fleet}
bootstrap_pq_ssh_hosts
show home; show legacy; show plain; show stranger; echo "=="`)
        const stderr = result.stderr
        expect(stderr).toContain('checking which of the 7 host(s)')
        for (const alias of ['home', 'legacy', 'plain', 'stranger']) {
          expect(stderr).toMatch(new RegExp(`•\\S* \\S*${alias}\\S* \\S*\\(ken@`))
        }
        expect(stderr).toMatch(/plain\S* \S*\(ken@plain\.lan:22; only accepts your RSA 4096 key/)
        expect(result.stdout).toContain('ASKED: Log in to these 4 host(s) and add your new keys?')

        expect(result.stdout).toContain('== home\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        // a file without a final newline still gets each key on its own line
        expect(result.stdout).toContain('== legacy\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        // keys already present are not added twice
        expect(result.stdout).toContain('== plain\nssh-ed25519 X\nssh-rsa OLD\nssh-rsa NEW\nssh-mldsa44-ed25519 PQ\n==')
        expect(result.stdout).toContain('== stranger\nssh-ed25519 OTHER\n==')

        expect(stderr).toMatch(/home\S*: post-quantum and RSA 4096 keys verified/)
        expect(stderr).toMatch(/legacy\S*: RSA 4096 key verified/)
        expect(stderr).toMatch(/stranger\S*: does not accept any key on this machine/)
        expect(stderr).toMatch(/gone\S*: could not be reached/)
        expect(stderr).toMatch(/modern\S*: could not be reached/)
        // a git hosting service is only checked, never written to
        expect(stderr).toMatch(/gh\S*: \S*does not accept your RSA 4096 key yet/)

        expect(result.stdout).toContain('add ~/.ssh/id_rsa.pub to gh')
        expect(result.stdout).toMatch(/run adaptive_bootstrap again once gone\S* \S*modern can be reached/)
        expect(result.stdout).toMatch(/by hand to stranger/)
        expect(result.stdout).toContain('FAILED: \n')
      })

      it('verifies each new key on its own', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts`)
        const ssh = logins(result.calls)
        expect(ssh).toHaveLength(3)
        expect(ssh[0]).toMatch(/-o IdentitiesOnly=yes -i \S+\/id_rsa_old -- home sh -c /)
        expect(ssh[0]).toContain('-o PasswordAuthentication=no')
        expect(ssh[1]).toMatch(/-i \S+\/id_mldsa44_ed25519 -o PubkeyAcceptedAlgorithms=ssh-mldsa44-ed25519 -v -E \S+ -- home true$/)
        expect(ssh[2]).toMatch(/-i \S+\/id_rsa -o PubkeyAcceptedAlgorithms=rsa-sha2-512,rsa-sha2-256 -v -E \S+ -- home true$/)
        expect(ssh.every(call => call.includes('-o ControlPath=none'))).toBe(true)
      })

      it.each(['alternate-private-key', 'reused-connection', 'partial-auth'])('leaves the host pending when verification sees %s', fault => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
touch "$HOME/remote/home/${fault}"
bootstrap_pq_ssh_hosts
cat "$HOME/${PROMPT}"`)
        expect(result.stdout).toContain('FAILED: SSH key update on 1 host(s)')
        expect(result.stdout).toMatch(/home.*ken@10\.0\.0\.2:22/)
        expect(result.stderr).not.toContain('RSA 4096 key verified')
      })

      it('logs in with the archived copy of the key a host names first', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519_old.pub"; : > "$HOME/.ssh/id_ed25519_old"
host modern modern.lan '~/.ssh/id_ed25519'
remote modern 'ssh-ed25519 CURVE\\n'
bootstrap_pq_ssh_hosts
show modern`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_ed25519_old -- modern sh -c/)
        expect(result.stdout).toContain('== modern\nssh-ed25519 CURVE\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        expect(result.stderr).toContain('post-quantum and RSA 4096 keys verified')
      })

      it('tries every earlier key before giving up on a host', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519_old.pub"; : > "$HOME/.ssh/id_ed25519_old"
echo 'ssh-rsa WORK' > "$HOME/.ssh/work.pub"; : > "$HOME/.ssh/work"
host home 10.0.0.2 '~/.ssh/work' '~/.ssh/id_mldsa44_ed25519'
remote home 'ssh-rsa WORK\\n'
bootstrap_pq_ssh_hosts`)
        const tried = result.calls.filter(call => call.includes(' sh -c ')).map(call => call.match(/-i \S+\/(\S+) -- home/)?.[1])
        expect(tried).toEqual(['id_rsa_old', 'id_ed25519_old', 'work'])
        expect(result.stderr).toContain('post-quantum and RSA 4096 keys verified')
      })

      it('adds the post-quantum key with an RSA 4096 key that was never replaced', () => {
        const result = runPqStep(`${hosts}
rm "$HOME"/.ssh/id_rsa_old*
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa NEW\\n'
bootstrap_pq_ssh_hosts
show home`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_rsa -- home sh -c/)
        expect(result.stdout).toContain('== home\nssh-rsa NEW\nssh-mldsa44-ed25519 PQ\n')
        expect(result.stderr).toContain('post-quantum and RSA 4096 keys verified')
      })

      it('only asks a git hosting service about the RSA 4096 key, on every run', () => {
        const result = runPqStep(`${hosts}
host gh github.com '~/.ssh/id_rsa'
remote gh 'ssh-rsa NEW\\n'
bootstrap_pq_ssh_hosts
show gh
echo "-- second run"
bootstrap_pq_ssh_hosts`)
        expect(result.calls).toHaveLength(2)
        expect(result.calls[0]).toMatch(/-i \S+\/id_rsa -o PubkeyAcceptedAlgorithms=rsa-sha2-512,rsa-sha2-256 -o BatchMode=yes -v -E \S+ -- gh true$/)
        expect(result.stdout).toContain('== gh\nssh-rsa NEW\n-- second run')
        expect(result.stdout).not.toContain('id_rsa.pub to gh')
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
      })

      it('reports a host-specific config error before making any remote changes', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
host broken bad.lan '~/.ssh/id_rsa'
eval "working_$(declare -f ssh)"
ssh() {
  if [ "\${!#}" = broken ]; then
    echo 'extra.conf: line 9: Bad configuration option: bogus' >&2
    return 255
  fi
  working_ssh "$@"
}
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toContain('extra.conf: line 9: Bad configuration option: bogus')
        expect(result.stdout).toContain('FAILED: SSH client configuration for key migration')
        expect(result.stdout).not.toContain('ASKED:')
        expect(result.calls).toEqual([])
      })

      it('checks every host again on the next run and offers those that still need keys', () => {
        const result = runPqStep(`${fleet}
bootstrap_pq_ssh_hosts > /dev/null 2>&1
BOOTSTRAP_TODO=() BOOTSTRAP_FAILED=()
echo "-- second run"; echo "-- second run" >&2
bootstrap_pq_ssh_hosts`)
        const second = result.stdout.split('-- second run')[1]
        const report = result.stderr.split('-- second run')[1]
        // legacy cannot use the post-quantum key it was given, so only stranger is left
        expect(second).toContain('ASKED: Log in to these 1 host(s)')
        expect(second).toContain('by hand to stranger')
        expect(second).toContain('add ~/.ssh/id_rsa.pub to gh')
        expect(report).toMatch(/home\S*: accepts your post-quantum key/)
        expect(report).toMatch(/legacy\S*: accepts your RSA 4096 key .*its OpenSSH does not accept it/)
        expect(report).toMatch(/gone\S*: could not be reached/)
      })

      it('notices a host that stopped accepting the keys', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts > /dev/null 2>&1
remote home 'ssh-rsa OLD\\n'
echo "-- second run"
bootstrap_pq_ssh_hosts
show home`)
        const second = result.stdout.split('-- second run')[1]
        expect(second).toContain('ASKED: Log in to these 1 host(s)')
        expect(second).toContain('== home\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
      })

      it('reports a host that starts accepting the post-quantum key it was given', () => {
        const result = runPqStep(`${hosts}
host legacy 10.0.0.3 '~/.ssh/id_rsa'
remote legacy 'ssh-rsa OLD\\n'
touch "$HOME/remote/legacy/no-pq"
bootstrap_pq_ssh_hosts > /dev/null 2>&1
rm "$HOME/remote/legacy/no-pq"
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/legacy\S*: accepts your post-quantum key/)
      })

      it('asks nothing when every host accepts the post-quantum key, even if the login cannot finish', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
host locked 10.0.0.4 '~/.ssh/id_rsa'
remote home 'ssh-mldsa44-ed25519 PQ\\n'
remote locked 'ssh-mldsa44-ed25519 PQ\\n'
touch "$HOME/remote/locked/partial-auth"
bootstrap_pq_ssh_hosts`)
        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls).toHaveLength(2)
        expect(result.calls.every(call => call.includes('-o BatchMode=yes'))).toBe(true)
      })

      it('is satisfied with the post-quantum key when the RSA fallback cannot be verified', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
touch "$HOME/remote/home/other-rsa"
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/home\S*: post-quantum key verified .*fallback could not be verified/)
        expect(result.stdout).toContain('FAILED: \n')
      })

      it('offers an updated host again after the keys change', () => {
        const result = runPqStep(`${hosts}
host legacy 10.0.0.3 '~/.ssh/id_rsa'
remote legacy 'ssh-rsa OLD\\n'
touch "$HOME/remote/legacy/no-pq"
bootstrap_pq_ssh_hosts > /dev/null 2>&1
echo 'ssh-mldsa44-ed25519 PQ2' > "$HOME/.ssh/id_mldsa44_ed25519.pub"
echo "-- second run"
bootstrap_pq_ssh_hosts`)
        expect(result.stdout.split('-- second run')[1]).toContain('ASKED: Log in to these 1 host(s)')
      })

      it('writes the prompt for every host when declined', () => {
        const result = runPqStep(`${fleet}
confirm() { return 1; }
bootstrap_pq_ssh_hosts
cat "$HOME/${PROMPT}"`)
        expect(logins(result.calls)).toEqual([])
        for (const alias of ['home', 'legacy', 'plain', 'stranger']) {
          expect(result.stdout).toContain(`- \`${alias}\` (ken@`)
        }
        expect(result.stdout).not.toContain('- `gh`')
        expect(result.stdout).toContain('ssh -o ControlPath=none -o IdentitiesOnly=yes -i <earlier key> <alias>')
        expect(result.stdout).toContain('add ~/.ssh/id_rsa.pub to gh')
        expect(result.stdout).toMatch(/add your new SSH keys to 4 host\(s\) with the prompt in \S+update-authorized-keys\.md/)
      })

      it('only adds the RSA key when this OpenSSH lacks post-quantum support', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
SUPPORTED=0
bootstrap_pq_ssh_hosts
show home`)
        expect(result.stdout).toContain('== home\nssh-rsa OLD\nssh-rsa NEW\n')
        expect(result.stderr).toMatch(/home\S*: RSA 4096 key verified/)
      })

      it('does nothing while the RSA key is still small', () => {
        const result = runPqStep(`${fleet}\nBITS=2048\nbootstrap_pq_ssh_hosts`)
        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls).toEqual([])
      })

      it('logs in with the most recently retired key', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-rsa OLD' > "$HOME/.ssh/id_rsa_old2.pub"; : > "$HOME/.ssh/id_rsa_old2"
echo 'ssh-rsa OLDEST' > "$HOME/.ssh/id_rsa_old.pub"
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_rsa_old2 -- home/)
      })

      it('runs as part of step 10 on macOS and Linux only', () => {
        const run = (host: HostKind) => runPqStep(`${fleet}
user_key; host_key
_pq_ssh_sshd() { return 1; }
confirm() { echo "ASKED: $*"; return 1; }
bootstrap_step_pq_ssh`, { host })
        expect(run('mac').stdout).toContain('ASKED: Log in to these 4 host(s)')
        expect(run('linux').stdout).toContain('ASKED: Log in to these 4 host(s)')
        expect(run('windows').stdout).not.toContain('ASKED: Log in')
      })

      it('reads host aliases from the config and the files it includes', () => {
        const result = runPqStep(`
mkdir -p "$HOME/.ssh/conf.d"
cat > "$HOME/.ssh/config" <<'CONFIG'
Include conf.d/*.conf
  host alpha beta "gamma"
Host *.lan !secret
Host=delta
Host alpha
Match host epsilon
    HostName example.com
CONFIG
printf 'Host zeta\\nHost w?\\n' > "$HOME/.ssh/conf.d/extra.conf"
_pq_ssh_config_hosts`)
        expect(result.stdout.split('\nINSTALLED')[0].split('\n')).toEqual(['alpha', 'beta', 'gamma', 'delta', 'zeta'])
      })
    })

    describe('SSH config after a key change', () => {
      const setup = `
_bootstrap_exec() { recording__bootstrap_exec "$@" || return; [ "$1" != cp ] || "$@"; }
user_key; host_key
echo 'ssh-rsa NEW' > "$HOME/.ssh/id_rsa.pub"
: > "$HOME/.ssh/id_ed25519_old"
mkdir -p "$HOME/.ssh/conf.d"
cat > "$HOME/.ssh/config" <<'CONFIG'
Include conf.d/*
IdentityFile ~/.ssh/id_rsa

Host rsa-only
    HostName a.lan
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
Host curve
  identityfile="%d/.ssh/id_ed25519"
Host both
  IdentityFile ~/.ssh/id_ed25519
  IdentityFile ~/.ssh/id_rsa
Match host done
  IdentityFile ~/.ssh/id_rsa
  IdentityFile ~/.ssh/id_mldsa44_ed25519
Host custom
  IdentityFile ~/.ssh/work_key
CONFIG
chmod 600 "$HOME/.ssh/config"
cp "$HOME/.ssh/config" "$HOME/original"
printf 'Host extra\\n  IdentityFile ~/.ssh/adaptive-rsa-4096/id_rsa\\n' > "$HOME/.ssh/conf.d/extra"
show() { echo "== config"; cat "$HOME/.ssh/config"; echo "== extra"; cat "$HOME/.ssh/conf.d/extra"; echo "== end"; }`

      it('puts the post-quantum key above id_rsa and replaces keys that are gone', () => {
        const result = runPqStep(`${setup}
bootstrap_pq_ssh_config
show
cmp "$HOME/original" "$HOME"/.local/share/adaptive/ssh/config-backups/*/0-config && echo "BACKED UP"
[ -n "$(find "$HOME/.ssh/config" -perm 600)" ] && echo "MODE KEPT" >&2
ls "$HOME/.ssh/conf.d"`)
        expect(result.stdout).toContain('ASKED: Update their IdentityFile lines to use your new keys?')
        if (!isWindows) expect(result.stderr).toContain('MODE KEPT')
        expect(result.stdout).toContain(`== config
Include conf.d/*
IdentityFile ~/.ssh/id_mldsa44_ed25519
IdentityFile ~/.ssh/id_rsa

Host rsa-only
    HostName a.lan
    IdentityFile ~/.ssh/id_mldsa44_ed25519
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
Host curve
  IdentityFile ~/.ssh/id_mldsa44_ed25519
  IdentityFile ~/.ssh/id_rsa
Host both
  IdentityFile ~/.ssh/id_mldsa44_ed25519
  IdentityFile ~/.ssh/id_rsa
Match host done
  IdentityFile ~/.ssh/id_rsa
  IdentityFile ~/.ssh/id_mldsa44_ed25519
Host custom
  IdentityFile ~/.ssh/work_key
== extra
Host extra
  IdentityFile ~/.ssh/id_mldsa44_ed25519
  IdentityFile ~/.ssh/id_rsa
== end
BACKED UP
extra
`)
        expect(result.stdout).toContain('INSTALLED: SSH config updated for the new keys')
      })

      it('asks nothing once the config uses the new keys', () => {
        const result = runPqStep(`${setup}
bootstrap_pq_ssh_config > /dev/null 2>&1
echo "-- second run"
bootstrap_pq_ssh_config`)
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
      })

      it('only falls back to id_rsa when this OpenSSH lacks post-quantum support', () => {
        const result = runPqStep(`${setup}\nSUPPORTED=0\nbootstrap_pq_ssh_config\nshow`)
        expect(result.stdout).toContain('Host rsa-only\n    HostName a.lan\n    IdentityFile ~/.ssh/id_rsa\n    IdentitiesOnly yes\nHost curve\n  IdentityFile ~/.ssh/id_rsa\nHost both\n  IdentityFile ~/.ssh/id_rsa\nMatch')
      })

      it('keeps a key that is still in place', () => {
        const result = runPqStep(`${setup}
: > "$HOME/.ssh/id_ed25519"
bootstrap_pq_ssh_config
show`)
        expect(result.stdout).toContain('Host curve\n  identityfile="%d/.ssh/id_ed25519"\nHost both\n  IdentityFile ~/.ssh/id_ed25519\n  IdentityFile ~/.ssh/id_mldsa44_ed25519\n  IdentityFile ~/.ssh/id_rsa\n')
      })

      it('changes nothing when declined', () => {
        const result = runPqStep(`${setup}
confirm() { return 1; }
bootstrap_pq_ssh_config
cmp "$HOME/original" "$HOME/.ssh/config" && echo UNCHANGED`)
        expect(result.calls).toEqual([])
        expect(result.stdout).toContain('UNCHANGED')
        expect(result.stdout).toContain('TODO: point the IdentityFile lines in your SSH config at your new keys')
      })

      it('puts the config back when OpenSSH rejects the result', () => {
        const result = runPqStep(`${setup}
ssh() { ! grep -q mldsa "$HOME/.ssh/conf.d/extra"; }
bootstrap_pq_ssh_config
cmp "$HOME/original" "$HOME/.ssh/config" && grep -q adaptive-rsa-4096 "$HOME/.ssh/conf.d/extra" && echo RESTORED`)
        expect(result.stdout).toContain('RESTORED')
        expect(result.stdout).toContain('FAILED: SSH client configuration SSH config update')
      })

      it('does nothing while the RSA key is still small', () => {
        const result = runPqStep(`${setup}\nBITS=2048\nbootstrap_pq_ssh_config`)
        expect(result.stdout).not.toContain('ASKED')
      })
    })

    describe('Proxmox cluster authorized_keys', () => {
      const node = `
_bootstrap_exec() { recording__bootstrap_exec "$@" || return; [ "$1" != tee ] || "$@"; }
export ADAPTIVE_PVE_DIR="$HOME/pve"
mkdir -p "$HOME/.ssh" "$ADAPTIVE_PVE_DIR/priv"
CLUSTER="$ADAPTIVE_PVE_DIR/priv/authorized_keys"
printf 'ssh-rsa OTHER root@frank\\nssh-rsa NEW root@monster' > "$CLUSTER"
ln -s "$CLUSTER" "$HOME/.ssh/authorized_keys"
echo 'ssh-rsa NEW root@renamed' > "$HOME/.ssh/id_rsa.pub"
echo 'ssh-mldsa44-ed25519 PQ root@monster' > "$HOME/.ssh/id_mldsa44_ed25519.pub"; : > "$HOME/.ssh/id_mldsa44_ed25519"`

      it('appends the keys the shared file lacks and leaves the rest alone', () => {
        const result = runPqStep(`${node}\nbootstrap_pq_ssh_proxmox\necho "== keys"; cat "$CLUSTER"`)
        expect(result.stdout).toMatch(/ASKED: Add this node's new keys to \S+\/pve\/priv\/authorized_keys\?/)
        // the RSA key is already there under another comment
        expect(result.stderr).toContain("lacks this node's id_mldsa44_ed25519.pub")
        expect(result.stdout).toContain('== keys\nssh-rsa OTHER root@frank\nssh-rsa NEW root@monster\nssh-mldsa44-ed25519 PQ root@monster\nINSTALLED: Proxmox cluster authorized_keys\n')
        expect(result.calls).toEqual([expect.stringMatching(/^tee -a \S+\/pve\/priv\/authorized_keys$/)])
      })

      it('also registers a replaced RSA 4096 key', () => {
        const result = runPqStep(`${node}\necho 'ssh-rsa NEWER root@monster' > "$HOME/.ssh/id_rsa.pub"\nbootstrap_pq_ssh_proxmox\ncat "$CLUSTER"`)
        expect(result.stdout).toContain('ssh-rsa NEW root@monster\nssh-mldsa44-ed25519 PQ root@monster\nssh-rsa NEWER root@monster\n')
      })

      it('asks nothing once the keys are listed', () => {
        const result = runPqStep(`${node}\nbootstrap_pq_ssh_proxmox > /dev/null 2>&1\necho "-- second run"\nbootstrap_pq_ssh_proxmox`)
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
      })

      it.each([
        ['a small RSA key', 'BITS=2048', 'ssh-rsa NEWER'],
        ['a post-quantum key this OpenSSH cannot use', 'SUPPORTED=0', 'mldsa']
      ])('does not register %s', (_, setup, absent) => {
        const result = runPqStep(`${node}\necho 'ssh-rsa NEWER root@monster' > "$HOME/.ssh/id_rsa.pub"\n${setup}\nbootstrap_pq_ssh_proxmox\ncat "$CLUSTER"`)
        expect(result.stdout.split('ASKED')[1]).not.toContain(absent)
      })

      it('leaves a follow-up when declined', () => {
        const result = runPqStep(`${node}\nconfirm() { return 1; }\nbootstrap_pq_ssh_proxmox`)
        expect(result.calls).toEqual([])
        expect(result.stdout).toMatch(/TODO: add this node's id_mldsa44_ed25519\.pub to \S+authorized_keys/)
      })

      it('reports a cluster file that cannot be written', () => {
        const result = runPqStep(`${node}\n_bootstrap_exec() { return 1; }\nbootstrap_pq_ssh_proxmox`)
        expect(result.stderr).toContain('without quorum is read-only')
        expect(result.stdout).toContain('FAILED: Proxmox cluster authorized_keys')
      })

      it('does nothing where authorized_keys is not the cluster file', () => {
        const result = runPqStep(`${node}\nrm "$HOME/.ssh/authorized_keys"; cp "$CLUSTER" "$HOME/.ssh/authorized_keys"\nbootstrap_pq_ssh_proxmox`)
        expect(result.stdout).not.toContain('ASKED')
      })

      it('runs before the authorized_keys report in step 10', () => {
        const result = runPqStep(`${node}\n: > "$HOME/.ssh/id_rsa"; host_key; bootstrap_step_pq_ssh`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain('added id_mldsa44_ed25519.pub')
        expect(plain).not.toContain('root@monster')
      })
    })

    describe('authorized_keys', () => {
      // RSA public keys of 4096 and 3072 bits encode to 716 and 544 characters
      const rsa4096 = 'A'.repeat(716)
      const rsa3072 = 'B'.repeat(544)
      const keys = `
mkdir -p "$HOME/.ssh"
cat > "$HOME/.ssh/authorized_keys" <<'KEYS'
# ssh-rsa AAAA a comment
ssh-rsa ${rsa4096} root@frank

ssh-ed25519 BBBB ken@shazam
ssh-rsa ${rsa4096} ken@shazam
ssh-rsa ${rsa4096} ken@shazam
no-pty ssh-rsa ${rsa4096} root@tower
ssh-rsa ${rsa3072} ken@imac
ssh-rsa ${rsa4096} ken@imac
ssh-mldsa44-ed25519 DDDD ken@laptop
ssh-ed25519 EEEE ken@laptop
command="ssh-rsa x",no-pty ecdsa-sha2-nistp256 FFFF deploy key
ssh-ed25519 GGGG
KEYS`

      it('separates logins on the RSA 4096 fallback from those with anything weaker', () => {
        const result = runPqStep(`${keys}\nbootstrap_pq_ssh_authorized_keys`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain(`neither a post-quantum key nor the RSA 4096 fallback:
        • ken@shazam (ssh-ed25519, RSA 4096)
        • ken@imac (RSA under 4096 bits, RSA 4096)
        • deploy key (ecdsa-sha2-nistp256)
        • unnamed key on line 13 (ssh-ed25519)
`)
        expect(plain).toContain(`use the RSA 4096 fallback, without a post-quantum key:
        • root@frank
        • root@tower
`)
        expect(plain).not.toContain('ken@laptop')
        expect(result.stdout).toContain('TODO: move 4 login(s) in ~/.ssh/authorized_keys to post-quantum or RSA 4096 keys')
      })

      it('leaves no follow-up when every login has at least the fallback', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-rsa ${rsa4096} root@frank' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        expect(result.stderr).toContain('use the RSA 4096 fallback')
        expect(result.stdout).toContain('TODO: \n')
      })

      it('says nothing when every login has a post-quantum key or the file is missing', () => {
        const all = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-mldsa44-ed25519 DDDD ken@laptop' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        const none = runPqStep('bootstrap_pq_ssh_authorized_keys')
        for (const result of [all, none]) {
          expect(result.stderr).not.toContain('authorized_keys')
          expect(result.stdout).toContain('TODO: \n')
        }
      })

      it('is reported as part of step 10', () => {
        const result = runPqStep(`${keys}\nuser_key; host_key; bootstrap_step_pq_ssh`)
        expect(result.stdout).toContain('TODO: move 4 login(s)')
      })
    })

    describe('older OpenSSH outside PATH', () => {
      const setup = `
mkdir -p "$HOME/old dir" "$HOME/new"
printf '#!/bin/sh\\necho ssh-ed25519\\n' > "$HOME/old dir/ssh"
printf '#!/bin/sh\\necho ssh-mldsa44-ed25519\\n' > "$HOME/new/ssh"
chmod +x "$HOME/old dir/ssh" "$HOME/new/ssh"`

      it.each([
        ['git config pointing at an old ssh', `git config --global core.sshCommand '"'"$HOME/old dir/ssh"'" -v'`, 'core.sshCommand'],
        ['GIT_SSH_COMMAND pointing at an old ssh', 'export GIT_SSH_COMMAND="$HOME/new/ssh"; git config --global core.sshCommand "\'$HOME/old dir/ssh\'"', null],
        ['GIT_SSH pointing at an old ssh', 'export GIT_SSH="$HOME/old dir/ssh"', 'GIT_SSH'],
        ['git config pointing at a new ssh', 'git config --global core.sshCommand "$HOME/new/ssh -v"', null],
        ['git config naming ssh on PATH', 'git config --global core.sshCommand "ssh -v"', null]
      ])('checks %s', (_, script, setting) => {
        const result = runPqStep(`${setup}; ${script}; bootstrap_pq_ssh_side_channels`, { commands: ['git'] })
        if (setting) {
          expect(result.stdout).toContain(`TODO: point ${setting} at a post-quantum ssh`)
        } else {
          expect(result.stdout).toContain('TODO: \n')
        }
      })

      it.each([
        ['Apple\'s agent with an old /usr/bin', '/private/tmp/com.apple.launchd.x/Listeners', 1, true],
        ['Apple\'s agent once /usr/bin supports the keys', '/private/tmp/com.apple.launchd.x/Listeners', 0, false],
        ['another agent', '/Users/me/.ssh/agent.sock', 1, false]
      ])('checks the macOS ssh-agent: %s', (_, sock, applePq, warns) => {
        const result = runPqStep(`
eval "real_$(declare -f _pq_ssh_dir_supported)"
_pq_ssh_dir_supported() { [ "$1" != /usr/bin ] || return ${applePq === 0 ? 0 : 1}; real__pq_ssh_dir_supported "$1"; }
export SSH_AUTH_SOCK='${sock}'
bootstrap_pq_ssh_side_channels`, { host: 'mac' })
        expect(result.stdout.includes('run the post-quantum ssh-agent')).toBe(warns)
      })
    })
  })

  it('never asks a question that defaults to No', () => {
    const sources = ['adaptive.sh', 'user-functions.sh', 'utils/bootstrap.sh', 'utils/install.sh', 'utils/configure.sh', 'utils/proxmox-utils.sh', 'programs/initialize.sh']
    for (const file of sources) {
      expect(readFileSync(join(REPO_ROOT, file), 'utf-8')).not.toMatch(/\bconfirm "[^"]*" "?[nN]/)
    }
  })

  describe('Bash 3 upgrade', () => {
    it.each(['', '5.3.0'])('reports the Bash check for a zsh login with running Bash version %j', (version) => {
      const result = runBootstrap({
        script: `
login_shell() { echo /bin/zsh; }
confirm() { echo "ASKED: $1"; return 0; }
bootstrap_step_shell "${version}"
`
      })

      expect(result.code).toBe(0)
      expect(result.stderr).toContain(version ? 'running Bash 5.3.0' : 'bootstrap is using Bash')
      expect(result.stderr).toMatch(/    - bash upgrade skipped/i)
      if (version) expect(result.stderr).toContain('    - bash upgrade skipped; bash 5.3.0 is modern')
      expect(result.stdout).not.toContain('ASKED')
    })

    it('finds modern Bash behind an older executable on PATH', () => {
      const result = runBootstrap({
        script: `
mkdir "$HOME/old" "$HOME/new"
printf '#!/bin/sh\\necho 3\\n' > "$HOME/old/bash"
printf '#!/bin/sh\\necho 5\\n' > "$HOME/new/bash"
chmod +x "$HOME/old/bash" "$HOME/new/bash"
PATH="$HOME/old:$HOME/new" modern_bash_path
`
      })

      expect(result.code).toBe(0)
      expect(result.stdout.trim()).toMatch(/\/new\/bash$/)
    })

    it('can move a Bash 3 login to an installed Bash after the user declines zsh', () => {
      const result = runBootstrap({
        script: `
mkdir "$HOME/old"
printf '#!/bin/sh\\necho 3\\n' > "$HOME/old/bash"
chmod +x "$HOME/old/bash"
login_shell() { echo "$HOME/old/bash"; }
modern_bash_path() { echo /opt/homebrew/bin/bash; }
confirm() { echo "ASKED: $1"; [[ "$1" != *zsh* ]]; }
ADAPTIVE_ETC_SHELLS="$HOME/shells" bootstrap_step_shell 5.3.0
`,
        host: 'mac',
        commands: ['chsh', 'sudo'],
        env: { USER: 'dev' }
      })

      expect(result.stdout).toContain('ASKED: Bash 3 detected. Use /opt/homebrew/bin/bash as your login shell?')
      expect(result.calls).toEqual([
        expect.stringMatching(/^sudo tee -a \S+\/shells$/),
        'chsh -s /opt/homebrew/bin/bash dev'
      ])
    })

    it('installs modern Bash for a Bash 3 session without changing a zsh login', () => {
      const result = runBootstrap({
        script: `
login_shell() { echo /bin/zsh; }
confirm() { echo "ASKED: $1"; return 0; }
modern_bash_path() { [ -f "$HOME/bash-installed" ] && echo /opt/homebrew/bin/bash; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  : > "$HOME/bash-installed"
}
bootstrap_step_shell 3.2.57
`,
        host: 'mac',
        commands: ['brew']
      })

      expect(result.stdout).toContain('ASKED: Bash 3 detected. Install Bash 4 or newer?')
      expect(result.calls).toEqual(['brew install bash'])
      expect(result.stderr).toContain('exec /opt/homebrew/bin/bash -l')
    })

    it('reports failure if the package manager still leaves only Bash 3', () => {
      const result = runBootstrap({
        script: `
confirm() { return 0; }
modern_bash_path() { return 1; }
bootstrap_step_bash 3.2.57 /bin/zsh
`,
        host: 'mac',
        commands: ['port', 'sudo']
      })

      expect(result.calls).toEqual(['sudo port -N install bash'])
      expect(result.code).toBe(1)
      expect(result.stderr).toContain('could not find Bash 4 or newer')
    })
  })
})

describe('adaptive_bootstrap()', () => {
  let home: string

  beforeEach(() => {
    home = mkdtempSync(join(tmpdir(), 'adaptive-home-'))
  })

  afterEach(() => {
    rmSync(home, { recursive: true, force: true })
  })

  /** Extracts adaptive_bootstrap from adaptive.sh (sourcing the file runs the whole setup). */
  function runAdaptiveBootstrap(script: string): { code: number; stdout: string; stderr: string } {
    const result = spawnSync('bash', ['-c', `
eval "$(sed -n '/^function adaptive_bootstrap()/,/^}/p' adaptive.sh)"
has_command() { return 1; }
bash() { echo "BOOTSTRAP RAN: $*"; }
${script}`], {
      cwd: REPO_ROOT,
      encoding: 'utf-8',
      env: { ...process.env, HOME: home, ADAPTIVE_SHELL: REPO_ROOT }
    })
    return { code: result.status ?? -1, stdout: result.stdout, stderr: result.stderr }
  }

  it('does not run on first-run when the host was already initialized', () => {
    writeFileSync(join(home, '.adaptive-initialized'), '')
    const result = runAdaptiveBootstrap('adaptive_bootstrap --first-run')

    expect(result.code).toBe(0)
    expect(result.stdout).not.toContain('BOOTSTRAP RAN')
  })

  it('never prompts (or marks the host) from a non-interactive shell', () => {
    const result = runAdaptiveBootstrap('adaptive_bootstrap --first-run')

    expect(result.stdout).not.toContain('BOOTSTRAP RAN')
    expect(existsSync(join(home, '.adaptive-initialized'))).toBe(false)
  })

  it('refuses to run without a terminal even when invoked by hand', () => {
    const result = runAdaptiveBootstrap('adaptive_bootstrap')

    expect(result.stdout).not.toContain('BOOTSTRAP RAN')
    expect(result.stderr).toContain('needs a terminal')
  })

  describe.each((['bash', 'zsh'] as const).filter(isShellAvailable))('prompt editing in %s', (shell) => {
    function runPromptEdit({ setup = '', offer = true }: { setup?: string; offer?: boolean } = {}) {
      const args = shell === 'bash' ? ['--noprofile', '--norc', '-ic'] : ['-dfic']
      return spawnSync(shell, [...args, `
eval "$(sed -n '/^function _adaptive_prompt_edit()/,/^}/p' adaptive.sh)"
eval "$(sed -n '/^function _adaptive_report_cmd_e()/,/^}/p' adaptive.sh)"
source utils/detection.sh
source utils/interactive.sh
has_command() { return 1; }
confirm() { echo "PROMPT: $*"; return 0; }
${setup}
_adaptive_prompt_edit ${offer ? '--offer' : ''} || exit
${offer ? '_adaptive_report_cmd_e' : ''}
has_function edit_prompt
`], {
        cwd: REPO_ROOT,
        encoding: 'utf-8',
        env: { ...process.env, HOME: home, ADAPTIVE_SHELL: REPO_ROOT, INPUTRC: '/dev/null' }
      })
    }

    it('enables prompt editing immediately and restores it in a new shell', () => {
      const result = runPromptEdit()
      expect(result.status).toBe(0)
      expect(result.stdout).toContain('PROMPT: Enable Ctrl+X Ctrl+E')
      expect(result.stderr).toContain('11. Prompt editing')
      expect(result.stderr).toContain('for this and future interactive shells')
      expect(result.stderr).toMatch(/Cmd\+E (shell binding is ready|uses Bash's edit-and-execute binding)/)
      expect(existsSync(join(home, '.adaptive-prompt-edit'))).toBe(true)

      const next = runPromptEdit({ offer: false })
      expect(next.status).toBe(0)
      expect(next.stdout).toBe('')
      expect(next.stderr).not.toContain('11. Prompt editing')
    })

    it('skips the offer when zoxide is installed', () => {
      const result = runPromptEdit({ setup: 'has_command() { [ "$1" = zoxide ]; }' })
      expect(result.stdout).toBe('')
      expect(result.stderr).toContain('skipped the prompt editing offer')
      expect(result.stderr).toContain('zoxide')
      if (shell === 'zsh') {
        expect(result.stderr).toContain('Cmd+E needs a command-line editor bound')
      }
      expect(result.status).toBe(1)
      expect(existsSync(join(home, '.adaptive-prompt-edit'))).toBe(false)
    })

    it('keeps an existing edit_prompt function', () => {
      const result = runPromptEdit({ setup: 'edit_prompt() { :; }; readonly -f edit_prompt > /dev/null' })
      expect(result.stdout).toBe('')
      expect(result.stderr).toContain('is already loaded')
      expect(result.status).toBe(0)
      expect(existsSync(join(home, '.adaptive-prompt-edit'))).toBe(false)
    })

    it('leaves prompt editing disabled when declined', () => {
      const result = runPromptEdit({ setup: 'confirm() { return 1; }' })
      expect(result.status).toBe(1)
      expect(result.stderr).toContain('prompt editing is disabled')
      expect(existsSync(join(home, '.adaptive-prompt-edit'))).toBe(false)
    })
  })
})
