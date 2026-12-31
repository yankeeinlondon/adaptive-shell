import { mkdtempSync, mkdirSync, realpathSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathWithLocalBin } from './platform'

/** Variables that change what the scripts, or the tools they call, do */
const HOST_VARIABLES = new RegExp(
  '^(' + [
    '(PVE|PROXMOX|ADAPTIVE|BOOTSTRAP|STARSHIP|XDG|GIT|REX)_.*',
    'AD_COLORS_SETUP', 'BASH_ENV', 'BUN_INSTALL', 'CDPATH', 'COLORTERM', 'DEBUG', 'EDITOR', 'ENV',
    'NO_COLOR', 'SSH_AUTH_SOCK', 'VISUAL', 'ZDOTDIR'
  ].join('|') + ')$'
)

/**
 * Creates an empty directory outside the checkout for one test file to use.
 * The path is unique, so runs side by side never share it, and has no
 * symlinks, so it matches what a shell prints. The caller removes it.
 */
export function makeTestDir(name: string): string {
  return realpathSync(mkdtempSync(join(tmpdir(), `adaptive-${name}-`)))
}

/**
 * Gives the current test process an empty home and none of the host's own
 * settings. Programs on the host's PATH stay available.
 *
 * @returns a function that restores the environment and removes the home
 */
export function enterSandbox(): () => void {
  const original = { ...process.env }
  const home = makeTestDir('home')
  mkdirSync(join(home, '.local', 'bin'), { recursive: true })

  // Tools such as yq may be in the host's ~/.local/bin
  process.env.PATH = pathWithLocalBin()
  for (const name of Object.keys(process.env)) {
    if (HOST_VARIABLES.test(name)) delete process.env[name]
  }
  process.env.HOME = home
  process.env.TERM = 'xterm-256color'

  return () => {
    for (const name of Object.keys(process.env)) {
      if (!(name in original)) delete process.env[name]
    }
    Object.assign(process.env, original)
    rmSync(home, { recursive: true, force: true })
  }
}
