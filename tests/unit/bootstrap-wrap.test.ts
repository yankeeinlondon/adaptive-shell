import { readFileSync } from 'fs'
import { join } from 'path'
import { describe, expect, it } from 'vitest'
import { isShellAvailable, runInShell } from '../helpers'
import { REPO_ROOT, runBootstrap } from '../helpers/bootstrap'

const plain = (output: string) => output.replace(/\x1b\[[0-9;]*m/g, '')

/** Runs a script with a terminal width and returns what it reported. */
const report = (script: string, columns = 30) => {
  const result = runBootstrap({ script: `terminal_columns() { echo ${columns}; }\n${script}` })
  return { stderr: plain(result.stderr), stdout: result.stdout }
}

describe('bootstrap report wrapping', () => {
  it('aligns wrapped lines with the text of a bullet', () => {
    expect(report('log_report "    - {{BOLD}}one{{RESET}} two three four five six seven"').stderr).toBe(
      '    - one two three four five\n      six seven\n'
    )
    expect(report('log_report "    {{DIM}}•{{RESET}} one two three four five six seven"').stderr).toBe(
      '    • one two three four five\n      six seven\n'
    )
  })

  it.each((['bash', 'zsh'] as const).filter((shell) => isShellAvailable(shell)))('works in a %s that loaded an older text.sh', (shell) => {
    const result = runInShell(
      shell,
      'source ./utils/text.sh; unset -f wrap_text terminal_columns; __TEXT_SH_LOADED=1; log_report "    - one"'
    )
    expect(plain(result.stderr)).toBe('- one')
  })

  it('keeps blank lines before a heading', () => {
    expect(report('log_report "\\n{{BOLD}}1. Prompt{{RESET}}"').stderr).toBe('\n1. Prompt\n')
  })

  it('indents and wraps a question only when asked to', () => {
    const question = 'confirm "Do you want to change this long setting?" <<< y'
    expect(report(question).stderr).toBe('    Do you want to change this\n    long setting? (Y/n) ')
    expect(report(`REPORT_PROMPT_INDENT=; ${question}`).stderr).toBe('Do you want to change this long setting? (Y/n) ')
  })

  it('wraps the output of a command and keeps its exit code', () => {
    const result = report(`
noisy() { echo 'one two three four five six'; echo 'back\\nslash {{RED}}' >&2; return 3; }
_bootstrap_output noisy; echo "rc=$?"`, 26)
    expect(result.stderr).toBe('      one two three four\n        five six\n      back\\nslash {{RED}}\n')
    expect(result.stdout).toBe('rc=3\n')
  })

  it('prints nothing for a silent command', () => {
    expect(report('_bootstrap_output true').stderr).toBe('')
  })

  it('prints every status bullet through log_report', () => {
    expect(readFileSync(join(REPO_ROOT, 'utils/bootstrap.sh'), 'utf-8')).not.toMatch(/\blogc " /)
  })
})
