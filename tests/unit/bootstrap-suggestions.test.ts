import { describe, it, expect } from 'vitest'
import { runBootstrap, type BootstrapRunOptions } from '../helpers/bootstrap'

/**
 * Runs the step in a temporary home. LOGIN is the login shell and VERSION the
 * caller's Bash version, empty for zsh. Fake installs create the files.
 */
function runStep(script: string, options: Partial<BootstrapRunOptions> = {}) {
  return runBootstrap({
    commands: ['git', 'curl', 'apt-get', 'sudo'],
    ...options,
    script: `
export ADAPTIVE_SUGGESTIONS_ROOT="$HOME/root" ADAPTIVE_ZSH_SAVEHIST=1000
unset ZDOTDIR
LOGIN=/bin/zsh VERSION="" DECLINE=none
login_shell() { [ -n "$LOGIN" ] && echo "$LOGIN"; }
confirm() { echo "ASKED: $1"; [[ "$1" != "$DECLINE"* ]]; }
_extract_tar_xz() { :; }
put() { mkdir -p "$(dirname "$1")"; : > "$1"; }
plugin() { put "$1/zsh-autosuggestions.zsh"; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *'apt-get install -y zsh-autosuggestions') plugin "$HOME/root/usr/share/zsh-autosuggestions" ;;
    'git clone'*) plugin "\${!#}" ;;
    *'ble.sh --install'*) put "\${!#}/blesh/ble.sh" ;;
  esac
}
${script}
bootstrap_step_suggestions "$VERSION"
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]:-}"
echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"
[ ! -f "$HOME/.adaptive-suggestions" ] || echo "LOADS BLE"
[ ! -f "$HOME/.zshrc" ] || grep -c '^SAVEHIST=' "$HOME/.zshrc"`
  })
}

const BASH = 'LOGIN=/bin/bash VERSION=5.2.1;'
const NOTHING = 'INSTALLED: \nFAILED: \n'

describe('bootstrap_step_suggestions()', () => {
  describe('zsh', () => {
    it('installs the package', () => {
      const result = runStep('')
      expect(result.stdout).toBe('ASKED: Install zsh-autosuggestions?\nINSTALLED: zsh-autosuggestions\nFAILED: \n')
      expect(result.calls.some(call => call.startsWith('git clone'))).toBe(false)
    })

    it('clones the plugin when the package cannot be installed', () => {
      const result = runStep('', { failingCalls: ['apt-get install'] })
      expect(result.stdout).toContain('INSTALLED: zsh-autosuggestions\nFAILED: \n')
      expect(result.calls.at(-1)).toMatch(/^git clone .*\/\.zsh\/zsh-autosuggestions$/)
    })

    it('reports a failed install', () => {
      const result = runStep('', { failingCalls: ['apt-get install', 'git clone'] })
      expect(result.stdout).toContain('INSTALLED: \nFAILED: zsh-autosuggestions\n')
    })

    it('changes nothing when declined', () => {
      const result = runStep('DECLINE=Install')
      expect(result.stdout).toContain(NOTHING)
      expect(result.calls).toEqual([])
    })

    it.each([
      ['~/.zsh', 'plugin "$HOME/.zsh/zsh-autosuggestions"'],
      ['Arch packages', 'plugin "$HOME/root/usr/share/zsh/plugins/zsh-autosuggestions"'],
      ['MacPorts', 'plugin "$HOME/root/opt/local/share/zsh-autosuggestions"']
    ])('finds the plugin in %s', (_, setup) => {
      expect(runStep(setup).stdout).toBe(NOTHING)
    })

    it('counts a plugin manager entry in .zshrc, but not a comment', () => {
      expect(runStep(`echo 'plugins=(git zsh-autosuggestions)' > "$HOME/.zshrc"`).stdout).not.toContain('ASKED')
      expect(runStep(`echo '# zsh-autosuggestions' > "$HOME/.zshrc"`).stdout).toContain('ASKED')
    })

    it('uses zsh when it is the login shell of a Bash caller', () => {
      expect(runStep('VERSION=5.2.1').stdout).toContain('ASKED: Install zsh-autosuggestions?')
    })

    it('offers to save history once when zsh does not', () => {
      const result = runStep(`plugin "$HOME/.zsh/zsh-autosuggestions"; ADAPTIVE_ZSH_SAVEHIST=0
bootstrap_step_suggestions ""`)
      expect(result.stdout).toBe(`ASKED: Save zsh history in ~/.zsh_history?\n${NOTHING}1\n`)
    })
  })

  describe('Bash', () => {
    it.each(['linux', 'mac', 'windows'] as const)('installs ble.sh on %s', host => {
      const setup = host === 'windows' ? 'LOGIN="" VERSION=5.2.1' : BASH
      const result = runStep(setup, { host })
      expect(result.stdout).toBe('ASKED: Install ble.sh?\nINSTALLED: ble.sh\nFAILED: \nLOADS BLE\n')
      expect(result.calls[0]).toContain('https://github.com/akinomyoga/ble.sh/releases/')
    })

    it('does not load ble.sh when the install fails', () => {
      const result = runStep(BASH, { failingCalls: ['curl'] })
      expect(result.stdout).toBe('ASKED: Install ble.sh?\nINSTALLED: \nFAILED: ble.sh\n')
    })

    it('offers to load a copy that nothing loads', () => {
      const result = runStep(`${BASH} put "$HOME/root/usr/share/blesh/ble.sh"`)
      expect(result.stdout).toBe(`ASKED: Load the installed ble.sh in Bash?\n${NOTHING}LOADS BLE\n`)
      expect(result.calls).toEqual([])
    })

    it.each([
      ['set up before', 'put "$HOME/.local/share/blesh/ble.sh"; put "$HOME/.adaptive-suggestions"'],
      ['loaded by .bashrc', `echo 'source ~/x/ble.sh' > "$HOME/.bashrc"`],
      ['Bash 3', 'VERSION=3.2.57']
    ])('asks nothing: %s', (_, setup) => {
      expect(runStep(`${BASH} ${setup}`).stdout).not.toContain('ASKED')
    })
  })
})
