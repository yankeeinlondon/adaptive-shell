import { describe, it, expect } from 'vitest'
import { runBootstrap } from '../helpers/bootstrap'
import { isShellAvailable } from '../helpers'

/** Copies the history in a temporary home, then runs `after`. */
const copy = (setup: string, after: string) => runBootstrap({
  commands: ['zsh'],
  script: `
unset ZDOTDIR HISTFILE
printf 'HISTFILE=~/.zsh_history HISTSIZE=1000 SAVEHIST=1000\\n' > "$HOME/.zshrc"
# prints each command as zsh reads it back, with its time
zsh_reads() { zsh -fc 'HISTSIZE=1000; fc -R "$HOME/.zsh_history"; zmodload zsh/parameter
print -s newest # $history leaves out the newest entry
for n in \${(kon)history}; do print -r -- "[$history[$n]]"; done'; }
${setup}
copy_bash_history_to_zsh || echo "rc=$?"
${after}`
})

describe.skipIf(!isShellAvailable('zsh'))('copy_bash_history_to_zsh()', () => {
  it('keeps special characters, quotes and backslashes', () => {
    const result = copy(`cat > "$HOME/.bash_history" <<'EOF'
echo "naïve → 日本 🎉"
grep 'a\\|b' file\\
echo %s $HOME !!
EOF`, 'zsh_reads')
    expect(result.stdout.replace(/\\ \]/, '\\]')).toBe(
      '[echo "naïve → 日本 🎉"]\n[grep \'a\\|b\' file\\]\n[echo %s $HOME !!]\n')
    expect(result.stderr).toContain('3')
  })

  it('keeps timestamps and multi-line commands', () => {
    const result = copy(`printf '#1700000000\\nfor i in 1; do\\necho $i\\ndone\\n#1700000009\\nls\\n' > "$HOME/.bash_history"`,
      'zsh_reads; grep -c "^: 17000000" "$HOME/.zsh_history"')
    expect(result.stdout).toBe('[for i in 1; do\necho $i\ndone]\n[ls]\n2\n')
  })

  it('puts Bash commands before the zsh ones and adds nothing twice', () => {
    const result = copy(`printf 'ls\\ncd /tmp\\necho é\\n' > "$HOME/.bash_history"
printf ': 1700000000:0;ls\\n: 1700000001:0;pwd\\n' > "$HOME/.zsh_history"
copy_bash_history_to_zsh`, 'zsh_reads; cat "$HOME/.bash_history"')
    expect(result.stdout).toBe('[cd /tmp]\n[echo é]\n[ls]\n[pwd]\nls\ncd /tmp\necho é\n')
    expect(result.stderr).toContain('zsh already has your Bash history')
  })

  it.skipIf(process.platform === 'win32')('makes the history private', () => {
    expect(copy('echo ls > "$HOME/.bash_history"', 'find "$HOME/.zsh_history" -perm 600 | wc -l | tr -d " "').stdout).toBe('1\n')
  })

  it('uses the HISTFILE of each shell', () => {
    const result = copy(`echo 'HISTFILE=~/z/hist' >> "$HOME/.zshrc"; echo ls > "$HOME/b"; ADAPTIVE_BASH_HISTFILE="$HOME/b"`,
      'cat "$HOME/z/hist"')
    expect(result.stdout).toBe('ls\n')
  })

  it('has zsh save its history when it does not', () => {
    const result = copy('echo "unset SAVEHIST" > "$HOME/.zshrc"; echo ls > "$HOME/.bash_history"',
      'grep -c "^SAVEHIST=" "$HOME/.zshrc"; cat "$HOME/.zsh_history"')
    expect(result.stdout).toBe('1\nls\n')
  })

  it('does nothing without Bash history', () => {
    expect(copy('', 'ls "$HOME/.zsh_history" 2> /dev/null').stdout).toBe('')
  })

  it('runs as part of the switch to zsh', () => {
    const result = runBootstrap({
      commands: ['zsh'],
      script: `
unset ZDOTDIR HISTFILE
login_shell() { echo /bin/bash; }
confirm() { echo "ASKED: $1"; }
set_login_shell() { :; }
echo ls > "$HOME/.bash_history"
bootstrap_step_shell 5.2.1
cat "$HOME/.zsh_history"; echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"`
    })
    expect(result.stdout).toBe('ASKED: Do you want to switch to zsh?\nls\nFAILED: \n')
  })
})
