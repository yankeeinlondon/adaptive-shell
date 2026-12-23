import { join } from 'path'
import { runInShell } from './shell-runner'

/** Project root for absolute path references */
const PROJECT_ROOT = process.cwd()

/** Path to permanent fixtures */
const FIXTURES_DIR = join(PROJECT_ROOT, 'tests', 'fixtures', 'lang-py')

/**
 * Helper to run shell script in a test directory while sourcing scripts from project root
 */
export function runInTestDir(shell: 'bash' | 'zsh', testDir: string, script: string) {
  return runInShell(shell, `
    export ADAPTIVE_SHELL="${PROJECT_ROOT}"
    source "${PROJECT_ROOT}/utils/detection.sh"
    source "${PROJECT_ROOT}/utils/filesystem.sh"
    source "${PROJECT_ROOT}/utils/lang-py.sh"
    ${script}
  `, { cwd: testDir })
}

/** Path of a permanent fixture */
export const fixture = (name: string) => join(FIXTURES_DIR, name)
