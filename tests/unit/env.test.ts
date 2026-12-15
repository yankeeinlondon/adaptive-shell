import { describe, it, expect } from 'vitest'
import { readFileSync } from 'fs'
import { join } from 'path'
import { runInShell, isShellAvailable } from '../helpers'

const REPO_ROOT = process.cwd()
const hasSsh = runInShell('bash', 'type -P ssh').code === 0

describe('env.sh', () => {
  describe('repair_shell_var()', () => {
    const shells = (['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell))

    it.each(shells)('turns a bare shell name into its path (%s)', shell => {
      const result = runInShell(shell, 'source ./utils/env.sh; SHELL=sh; repair_shell_var; echo "$SHELL"; sh -c \'echo "child: $SHELL"\'')
      expect(result.code).toBe(0)
      expect(result.stdout).toMatch(/^\/\S*\/sh\nchild: \/\S*\/sh$/)
    })

    it.each(shells)('leaves an absolute or empty SHELL alone (%s)', shell => {
      const result = runInShell(shell, 'source ./utils/env.sh; SHELL=/no/such/zsh; repair_shell_var; echo "$SHELL"; SHELL=; repair_shell_var; echo "[$SHELL]"')
      expect(result.stdout).toBe('/no/such/zsh\n[]')
    })

    it.each(shells)('fails without changing a name it cannot find (%s)', shell => {
      const result = runInShell(shell, 'source ./utils/env.sh; SHELL=no-such-shell-xyz; repair_shell_var; echo "$? $SHELL"')
      expect(result.stdout).toBe('1 no-such-shell-xyz')
    })

    it.skipIf(!hasSsh)('lets ssh evaluate Match exec again', () => {
      const result = runInShell('bash', `
source ./utils/env.sh
config="$(mktemp)"
printf 'Match exec "true"\\n  Port 2222\\n' > "$config"
export SHELL=sh
ssh -F "$config" -G example.invalid > /dev/null 2>&1 && echo "bare: ok" || echo "bare: failed"
repair_shell_var
ssh -F "$config" -G example.invalid | grep '^port '
rm -f "$config"`)
      expect(result.stdout).toBe('bare: failed\nport 2222')
    })
  })

  it('adaptive.sh never assigns a shell name to SHELL', () => {
    const source = readFileSync(join(REPO_ROOT, 'adaptive.sh'), 'utf-8')
    expect(source).not.toMatch(/(^|[\s;])(export\s+)?SHELL=/m)
  })
})
