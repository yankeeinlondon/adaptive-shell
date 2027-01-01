import { describe, it, expect } from 'vitest'
import { readFileSync, rmSync, writeFileSync } from 'fs'
import { join } from 'path'
import { runInShell, isShellAvailable, makeTestDir } from '../helpers'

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

  describe('warn_archived_ssh_keys()', () => {
    const shells = (['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell))
    const run = (shell: 'bash' | 'zsh', files: string[], interactive = true) => runInShell(shell, `
home="$(mktemp -d)"; mkdir "$home/.ssh"
for name in ${files.join(' ')}; do : > "$home/.ssh/$name"; done
${shell === 'bash' ? 'bash --noprofile --norc' : 'zsh -df'} ${interactive ? '-ic' : '-c'} '
HOME="$1"; source ./utils/env.sh
logc() { echo "$*"; }
warn_archived_ssh_keys; echo "rc=$?"' _ "$home" 2>/dev/null
rm -rf "$home"`)

    it.each(shells)('names the archived private keys and nothing else (%s)', shell => {
      const { stdout } = run(shell, ['id_rsa', 'id_rsa.pub', 'id_mldsa44_ed25519', 'id_rsa_old', 'id_rsa_old.pub',
        'id_rsa_old2', 'id_ed25519_old', 'id_ed25519_old-cert.pub'])
      expect(stdout).toContain('archived SSH keys in ~/.ssh: {{BOLD}}id_rsa_old, id_rsa_old2, id_ed25519_old{{RESET}}\n')
      expect(stdout).toContain('{{BOLD}}adaptive_bootstrap{{RESET}} checks your hosts and offers to delete them')
    })

    it.each(shells)('says nothing without archived keys (%s)', shell => {
      expect(run(shell, ['id_rsa', 'id_rsa.pub', 'id_mldsa44_ed25519']).stdout).toBe('rc=0')
    })

    it.each(shells)('says nothing in a non-interactive shell (%s)', shell => {
      expect(run(shell, ['id_rsa_old'], false).stdout).toBe('rc=0')
    })
  })

  it.each((['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell)))(
    'loads again in a shell that has an older version (%s)', shell => {
      const functions = [...readFileSync(join(REPO_ROOT, 'adaptive.sh'), 'utf-8').matchAll(/^\s+(\w+)$/gm)].map(match => match[1])
      const defined = [...readFileSync(join(REPO_ROOT, 'utils/env.sh'), 'utf-8').matchAll(/^function (\w+)\(\)/gm)].map(match => match[1])
      const called = defined.filter(name => functions.includes(name))
      expect(called).toContain('warn_exported_secrets')
      for (const name of called) {
        const result = runInShell(shell, `source ./utils/env.sh; unset -f ${name}; __ENV_SH_LOADED=1; source ./utils/env.sh; typeset -f ${name} > /dev/null`)
        expect(result.code, name).toBe(0)
      }
    })

  describe('warn_exported_secrets()', () => {
    const shells = (['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell))
    const run = (shell: 'bash' | 'zsh', files: Record<string, string>, interactive = true) => {
      const home = makeTestDir('exported-secrets')
      try {
        for (const [name, content] of Object.entries(files)) writeFileSync(join(home, name), content)
        return runInShell(shell, `
${shell === 'bash' ? 'bash --noprofile --norc' : 'zsh -df'} ${interactive ? '-ic' : '-c'} '
HOME="$1"; unset ZDOTDIR; source ./utils/env.sh
logc() { echo "$*"; }
warn_exported_secrets; echo "rc=$?"' _ '${home}' 2>/dev/null`).stdout
      } finally {
        rmSync(home, { recursive: true, force: true })
      }
    }

    it.each(shells)('names the exports of each file without their values (%s)', shell => {
      const stdout = run(shell, {
        '.zshrc': 'export GH_TOKEN=s3cret\n  export EDITOR=vi OPENAI_API_KEY="s3cret"\n',
        '.bashrc': '[ -n "$X" ] && export NPM_TOKEN=s3cret\ndeclare -x A_API_KEY=s3cret\nB_TOKEN=s3cret; export B_TOKEN\n'
      })
      expect(stdout).toContain('~/.zshrc{{RESET}} exports what look like secrets: GH_TOKEN, OPENAI_API_KEY\n')
      expect(stdout).toContain('~/.bashrc{{RESET}} exports what look like secrets: NPM_TOKEN, A_API_KEY, B_TOKEN\n')
      expect(stdout).toContain('{{BOLD}}~/.env{{RESET}}')
      expect(stdout).not.toContain('s3cret')
    })

    it.each(shells)('ignores comments, other exports and unexported variables (%s)', shell => {
      expect(run(shell, {
        '.zshrc': '# export GH_TOKEN=x\nexport EDITOR=vi\nLOCAL_TOKEN=x\nexport NOTE="my TOKEN here"\necho "export FAKE_TOKEN"\n'
      })).toBe('rc=0')
    })

    it.each(shells)('says nothing without startup files or in a non-interactive shell (%s)', shell => {
      expect(run(shell, {})).toBe('rc=0')
      expect(run(shell, { '.zshrc': 'export GH_TOKEN=x\n' }, false)).toBe('rc=0')
    })
  })

  it('adaptive.sh never assigns a shell name to SHELL', () => {
    const source = readFileSync(join(REPO_ROOT, 'adaptive.sh'), 'utf-8')
    expect(source).not.toMatch(/(^|[\s;])(export\s+)?SHELL=/m)
  })
})
