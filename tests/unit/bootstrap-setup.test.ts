import { describe, it, expect, beforeEach, afterEach } from 'vitest'
import { spawnSync } from 'child_process'
import { mkdtempSync, rmSync, writeFileSync, readFileSync, existsSync, mkdirSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { REPO_ROOT, runBootstrap, bootstrapSummary, unwrapped } from '../helpers/bootstrap'

describe('bootstrap.sh', () => {
  describe('JavaScript setup', () => {
    const runJavaScriptStep = `
bootstrap_step_starship() { :; }
bootstrap_step_shell() { :; }
bootstrap_step_build_tools() { :; }
bootstrap_step_core_utils() { :; }
bootstrap_step_uv() { :; }
bootstrap_step_rust() { :; }
_bootstrap_offer_just() { :; }
_bootstrap_offer_luacheck() { :; }
bootstrap_step_neovim() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
bootstrap_step_suggestions() { :; }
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['JavaScript: installed Bun'])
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['JavaScript: installed npm'])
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
      expect(bootstrapSummary(result.stderr)).toMatchObject({ changed: ['JavaScript: installed Node.js'], failed: ["JavaScript: couldn't install npm"] })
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
        expect(bootstrapSummary(plain).failed).toEqual(["JavaScript: couldn't install Node.js 24"])
        expect(unwrapped(plain)).toContain('bin/node is not Node.js 24')
        expect(unwrapped(plain)).not.toContain('comes before')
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
        expect(bootstrapSummary(plain).changed).toEqual(['JavaScript: installed Node.js 24'])
        expect(bootstrapSummary(plain).failed).toEqual([])
        expect(bootstrapSummary(plain).next).toEqual([expect.stringMatching(/^JavaScript: put \S+\/bin before \S+ in PATH to use Node\.js 24$/)])
        expect(unwrapped(plain)).toContain('comes before')
        expect(result.code).toBe(0)
      })

      it('lists each follow-up on its own line with its paths in reverse video', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\n${prefixNode}\n${runJavaScriptStep}` })
        expect(result.stderr).toMatch(/→\S* next\n {8}\S*•\S* JavaScript: put\s+\x1b\[7m\/\S+\/bin\x1b\[27m\s+\x1b\[3mbefore\x1b\[23m\s/)
        expect(result.stderr).toContain('to use \x1b[1mNode.js 24\x1b[0m')

        const paths = runBootstrap({ script: `_bootstrap_highlight_paths 'add ~/.ssh/id_rsa.pub to gh, see /etc/ssh/a*, then (/etc/ssh) or a/b.'` })
        expect(paths.stdout).toBe('add {{REVERSE}}~/.ssh/id_rsa.pub{{NO_REVERSE}} to gh, see {{REVERSE}}/etc/ssh/a*{{NO_REVERSE}}, then (/etc/ssh) or a/b.')
      })

      it('does not reinstall a Node.js 24 that an older node hides', () => {
        const result = runBootstrap({ commands: installed, script: `${oldNode}\n${prefixNode}\n${runJavaScriptStep}` })
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(result.calls).toEqual([])
        expect(result.stdout).toBe('')
        expect(bootstrapSummary(plain)).toEqual({
          changed: [],
          failed: [],
          next: [expect.stringMatching(/^JavaScript: put \S+\/bin before \S+ in PATH to use Node\.js 24$/)]
        })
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['JavaScript: installed Node.js', 'JavaScript: installed npm', 'JavaScript: installed Bun'])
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
_bootstrap_offer_luacheck() { :; }
bootstrap_step_ai_agents() { :; }
bootstrap_step_pq_ssh() { :; }
bootstrap_step_suggestions() { :; }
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
      expect(bootstrapSummary(result.stderr).changed).toEqual(['installed Neovim', 'Neovim: installed Tree-sitter CLI'])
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
        expect(unwrapped(result.stderr)).toContain('left unchanged')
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
})
