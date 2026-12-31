import { describe, it, expect } from 'vitest'
import { runBootstrap, type HostKind } from '../helpers/bootstrap'

const QUESTION = 'ASKED: Set ~/.env to mode 400?'

/** Runs the step in a temporary home; `chmod` runs for real unless it is set to fail. */
function runStep(script: string, options: { host?: HostKind, failingCalls?: string[] } = {}) {
  return runBootstrap({
    ...options,
    script: `
confirm() { echo "ASKED: $1"; [ -z "\${DECLINE:-}" ]; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { recording__bootstrap_exec "$@" && "$@"; }
env_file() { echo 'GH_TOKEN=x' > "$HOME/.env"; chmod "$1" "$HOME/.env"; }
${script}
bootstrap_step_env_file
[ -z "$(find -L "$HOME/.env" -perm 400 2> /dev/null)" ] || echo "MODE: 400"
echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"
ls -A "$HOME" | grep adaptive-mode`
  })
}

describe('bootstrap_step_env_file()', () => {
  it('asks nothing without ~/.env', () => {
    const result = runStep('')
    expect(result.stdout).toBe('FAILED: \n')
    expect(result.stderr).toContain('no ~/.env')
  })

  it('asks nothing on Windows', () => {
    expect(runStep('env_file 644', { host: 'windows' }).stdout).not.toContain('ASKED')
  })

  describe.skipIf(process.platform === 'win32')('with POSIX modes', () => {
    it('leaves mode 400 alone', () => {
      const result = runStep('env_file 400')
      expect(result.stdout).toBe('MODE: 400\nFAILED: \n')
      expect(result.calls).toEqual([])
    })

    it.each(['644', '600', '440'])('offers to correct mode %s', mode => {
      expect(runStep(`env_file ${mode}`).stdout).toBe(`${QUESTION}\nMODE: 400\nFAILED: \n`)
    })

    it('changes nothing when declined', () => {
      const result = runStep('env_file 644; DECLINE=1')
      expect(result.stdout).toBe(`${QUESTION}\nFAILED: \n`)
      expect(result.calls).toEqual([])
    })

    it('corrects the file behind a symlink', () => {
      const result = runStep('env_file 644; mkdir "$HOME/dots"; mv "$HOME/.env" "$HOME/dots/env"; ln -s dots/env "$HOME/.env"')
      expect(result.stdout).toBe(`${QUESTION}\nMODE: 400\nFAILED: \n`)
    })

    it('skips a filesystem that does not keep modes', () => {
      const result = runStep('env_file 644; chmod() { :; }')
      expect(result.stdout).toBe('FAILED: \n')
      expect(result.stderr).toContain('does not store POSIX modes')
    })

    it('reports a failed change', () => {
      const result = runStep('env_file 644', { failingCalls: ['chmod 400'] })
      expect(result.stdout).toBe(`${QUESTION}\nFAILED: ~/.env permissions\n`)
    })
  })
})
