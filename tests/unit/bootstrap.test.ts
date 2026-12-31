import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { spawnSync } from 'child_process'
import { mkdtempSync, rmSync, writeFileSync, readFileSync, existsSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { isShellAvailable } from '../helpers'
import { REPO_ROOT, runBootstrap, bootstrapSummary } from '../helpers/bootstrap'
import { PROMPT } from '../helpers/bootstrap-hosts'
import { isWindows } from '../helpers/platform'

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
_bootstrap_offer_luacheck() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
bootstrap_step_suggestions() { :; }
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['installed Rust', 'Rust: installed cargo-binstall', 'installed just'])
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['installed just'])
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

  describe('luacheck', () => {
    it.each([
      ['apt', 'apt-get install -y lua-check'],
      ['brew', 'brew install luacheck'],
      ['pacman', 'pacman -S --needed --noconfirm luacheck']
    ])('asks %s for its package first', (manager, expectedCall) => {
      const result = runBootstrap({
        uid: 0,
        env: { ADAPTIVE_PKG_MANAGER: manager },
        script: 'install_luacheck_for_host'
      })

      expect(result.calls.some(call => call.endsWith(expectedCall))).toBe(true)
    })

    it('does not install an upstream binary that cannot run on the host', () => {
      const result = runBootstrap({
        commands: ['curl'],
        env: { ADAPTIVE_PKG_MANAGER: 'dnf' },
        failingCalls: ['--version'],
        script: `uname() { echo x86_64; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { [ "$1" != mkdir ] || command "$@"; recording__bootstrap_exec "$@"; }
install_luacheck_for_host`
      })

      expect(result.code).toBe(1)
      expect(result.calls.some(call => call.endsWith('/releases/latest/download/luacheck'))).toBe(true)
      expect(result.calls.some(call => call.startsWith('mv '))).toBe(false)
    })

    it.each([true, false])('only offers it when missing (installed: %s)', installed => {
      const result = runBootstrap({
        commands: installed ? ['luacheck'] : [],
        script: 'confirm() { echo ASKED; return 1; }; _bootstrap_offer_luacheck'
      })

      expect(result.code).toBe(0)
      expect(result.calls).toEqual([])
      expect(result.stdout.trim()).toBe(installed ? '' : 'ASKED')
    })
  })

  it('keeps key=value state for later runs', () => {
    const result = runBootstrap({
      script: `
_bootstrap_state_get a || echo none
_bootstrap_state_set a.b 'x=1 2'; _bootstrap_state_set a one; _bootstrap_state_set a two
_bootstrap_state_get a; _bootstrap_state_get a.b; _bootstrap_state_get b || echo none
_bootstrap_state_set a; cat "$HOME/.adaptive-initialized"`
    })
    expect(result.stdout).toBe('none\ntwo\nx=1 2\nnone\na.b=x=1 2\n')
  })

  describe('Nala', () => {
    const coreUtils = ['curl', 'git', 'wget', 'fzf', 'gh', 'eza', 'dust', 'jq', 'fx', 'rg']
    const runCoreStep = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
_bootstrap_offer_rex() { :; }
bootstrap_step_uv() { :; }
bootstrap_step_javascript() { :; }
bootstrap_step_rust() { :; }
_bootstrap_offer_just() { :; }
_bootstrap_offer_luacheck() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
bootstrap_step_suggestions() { :; }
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['Core utilities: installed Nala', 'Core utilities: installed fzf (fuzzy finder)'])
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
      expect(bootstrapSummary(result.stderr).failed).toEqual(["Core utilities: couldn't install Nala"])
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
_bootstrap_offer_luacheck() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
bootstrap_step_suggestions() { :; }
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['Python: installed uv'])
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
      expect(bootstrapSummary(result.stderr).failed).toEqual(["Python: couldn't install uv"])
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
      expect(result.stderr).toContain('14. Prompt editing')
      expect(result.stderr).toContain('for this and future interactive shells')
      expect(result.stderr).toMatch(/Cmd\+E (shell binding is ready|uses Bash's edit-and-execute binding)/)
      expect(existsSync(join(home, '.adaptive-prompt-edit'))).toBe(true)

      const next = runPromptEdit({ offer: false })
      expect(next.status).toBe(0)
      expect(next.stdout).toBe('')
      expect(next.stderr).not.toContain('14. Prompt editing')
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
