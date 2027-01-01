import { createHash } from 'crypto'
import { readdirSync, readFileSync } from 'fs'
import { join } from 'path'
import { describe, expect, it } from 'vitest'
import { isShellAvailable, runInShell } from '../helpers'
import { REPO_ROOT } from '../helpers/bootstrap'

const list = (dir: string) =>
  readdirSync(join(REPO_ROOT, dir))
    .filter((name) => name.endsWith('.sh'))
    .map((name) => `${dir}/${name}`)

const guarded = ['utils.sh', ...list('utils'), ...list('reports')]
  .map((file) => {
    const source = readFileSync(join(REPO_ROOT, file), 'utf-8')
    return { file, source, variable: source.match(/^(__\w+_LOADED)=/m)?.[1] ?? '' }
  })
  .filter(({ variable }) => variable)

/** Fingerprint of the names of all functions that a file defines. */
const fingerprint = (source: string) => {
  const names = [...source.matchAll(/^[ \t]*(?:function[ \t]+([A-Za-z_][\w-]*)|([A-Za-z_][\w-]*)[ \t]*\(\))/gm)]
    .map((match) => match[1] ?? match[2])
  return createHash('sha256').update([...new Set(names)].sort().join('\n')).digest('hex').slice(0, 8)
}

const topLevel = (source: string) =>
  [...source.matchAll(/^(?:function[ \t]+)?([A-Za-z_][\w-]*)[ \t]*\(\)/gm)].map((match) => match[1])

describe('source guards', () => {
  it('finds the guarded files', () => {
    expect(guarded.length).toBeGreaterThan(25)
  })

  it.each(guarded)('$file has a guard that matches its functions', ({ file, source, variable }) => {
    const id = fingerprint(source)
    const hint = `The functions in ${file} changed. Set both values in its source guard to "${id}".`
    expect(source, hint).toContain(`[[ "\${${variable}:-}" == "${id}" ]] && declare -f "`)
    expect(source, hint).toContain(`\n${variable}="${id}"\n`)
    const anchor = source.match(/_LOADED:-\}" == "\w+" \]\] && declare -f "([\w-]+)"/)?.[1]
    expect(topLevel(source), 'the guard must check a function of its own file').toContain(anchor)
  })

  it.each(
    (['bash', 'zsh'] as const).filter((shell) => isShellAvailable(shell)).flatMap((shell) => guarded.map((entry) => ({ shell, ...entry })))
  )('$file gets new functions in a $shell that loaded an older version', ({ shell, file, source, variable }) => {
    const names = [...new Set(topLevel(source))]
    // The last function stands for one that the older version did not have
    const added = names[names.length - 1]
    const result = runInShell(
      shell,
      `source ./${file}; unset -f ${added}; ${variable}=1; source ./${file}; declare -f ${added} > /dev/null && echo loaded`
    )
    expect(result.stdout).toContain('loaded')
  })
})
