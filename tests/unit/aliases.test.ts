import { describe, it, expect, beforeAll, afterAll } from 'vitest'
import { mkdtempSync, rmSync, writeFileSync, chmodSync } from 'fs'
import { join } from 'path'
import { tmpdir } from 'os'
import { runInShell, isShellAvailable } from '../helpers'

const shells = (['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell))

/**
 * A stand-in for `eza` that prints each argument it receives and, when stdin
 * is not a terminal, whatever it reads from stdin.
 */
const FAKE_EZA = `#!/bin/sh
for arg in "$@"; do printf 'arg:%s\\n' "$arg"; done
if [ ! -t 0 ]; then printf 'stdin:%s\\n' "$(cat)"; fi
`

describe('aliases.sh', () => {
  let fakeBinDir: string

  beforeAll(() => {
    fakeBinDir = mkdtempSync(join(tmpdir(), 'adaptive-fake-eza-'))
    const fakeEzaPath = join(fakeBinDir, 'eza')
    writeFileSync(fakeEzaPath, FAKE_EZA)
    chmodSync(fakeEzaPath, 0o755)
  })

  afterAll(() => {
    rmSync(fakeBinDir, { recursive: true, force: true })
  })

  /** Sources aliases.sh with the fake eza first on PATH and runs `script`. */
  function runWithFakeEza(shell: 'bash' | 'zsh', script: string) {
    return runInShell(shell, `
      # On Windows the directory is C:\\..., whose colon would split PATH, so
      # let the shell print its own form of it
      export PATH="$(cd '${fakeBinDir}' && pwd):$PATH"
      source ./reports/aliases.sh
      ${script}
    `, { timeout: 10000 })
  }

  describe('__eza()', () => {
    it.each(shells)('adds "." and detaches stdin when no path is given (%s)', shell => {
      const result = runWithFakeEza(shell, `printf 'from-stdin\\n' | __eza -A`)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('arg:-A\narg:.\nstdin:')
    })

    it.each(shells)('keeps an explicit path and still detaches stdin (%s)', shell => {
      const result = runWithFakeEza(shell, `printf 'from-stdin\\n' | __eza -A fixes`)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('arg:-A\narg:fixes\nstdin:')
    })

    it.each(shells)('does not count option values as paths (%s)', shell => {
      const result = runWithFakeEza(shell, `
        printf 'x' | __eza -lTL 3 --icons=always --hyperlink --group
        printf 'x' | __eza --sort name --hyperlink always --color-scale age size
      `)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe([
        'arg:-lTL', 'arg:3', 'arg:--icons=always', 'arg:--hyperlink', 'arg:--group', 'arg:.', 'stdin:',
        'arg:--sort', 'arg:name', 'arg:--hyperlink', 'arg:always', 'arg:--color-scale', 'arg:age', 'arg:size', 'arg:.', 'stdin:',
      ].join('\n'))
    })

    it.each(shells)('treats a word after an optional-value flag as a path when it is not a value (%s)', shell => {
      const result = runWithFakeEza(shell, `printf 'x' | __eza --icons src`)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('arg:--icons\narg:src\nstdin:')
    })

    it.each(shells)('does not count the value of --absolute as a path (%s)', shell => {
      const result = runWithFakeEza(shell, `
        for value in on off follow; do printf 'x' | __eza --absolute "$value"; done
        printf 'x' | __eza --absolute src
      `)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe([
        'arg:--absolute', 'arg:on', 'arg:.', 'stdin:',
        'arg:--absolute', 'arg:off', 'arg:.', 'stdin:',
        'arg:--absolute', 'arg:follow', 'arg:.', 'stdin:',
        'arg:--absolute', 'arg:src', 'stdin:',
      ].join('\n'))
    })

    it.each(shells)('treats everything after -- as a path (%s)', shell => {
      const result = runWithFakeEza(shell, `
        printf 'x' | __eza -A -- -dash
        printf 'x' | __eza --icons -- always
        printf 'x' | __eza -A --
      `)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe([
        'arg:-A', 'arg:--', 'arg:-dash', 'stdin:',
        'arg:--icons', 'arg:--', 'arg:always', 'stdin:',
        'arg:-A', 'arg:--', 'arg:.', 'stdin:',
      ].join('\n'))
    })

    it.each(shells)('passes stdin through untouched with --stdin (%s)', shell => {
      const result = runWithFakeEza(shell, `printf 'from-stdin' | __eza --stdin`)
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('arg:--stdin\nstdin:from-stdin')
    })
  })

  describe('aliases_for_env()', () => {
    it.each(shells)('maps the ls-style aliases to __eza when eza is installed (%s)', shell => {
      const result = runWithFakeEza(shell, 'aliases_for_env')
      expect(result.code).toBe(0)
      const pairs = result.stdout.split('|')
      for (const short of ['ls', 'la', 'll', 'ld', 'lt']) {
        const target = pairs[pairs.indexOf(short) + 1]
        expect(target).toMatch(/^__eza /)
      }
    })
  })
})
