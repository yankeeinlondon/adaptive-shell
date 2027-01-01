import { describe, it, expect } from 'vitest'
import { runBootstrap, type BootstrapRunOptions } from '../helpers/bootstrap'
import { isShellAvailable, runInShell } from '../helpers'

const NOT_REX = { TERM: 'xterm-256color', TERM_PROGRAM: '', REX_BLOCK: '' }

/**
 * A fake host whose systemd units, lingering and Rex node are shell variables.
 * Commands sent through `_bootstrap_exec` update them as the real ones would.
 */
const FAKE_HOST = `
export ADAPTIVE_REX_POLL_SECONDS=0
USER_ENABLED="" SYSTEM_ENABLED="" ACTIVE="" LINGER=no NODE="" SIGNED_IN=1
EXEC="/usr/bin/rex server run --log-format text"
uname() { if [ "$1" = -n ]; then echo "\${HOST_NAME:-Media_Box.home.net}"; else command uname "$@"; fi; }
hash() { :; }
systemctl() {
  local enabled="$SYSTEM_ENABLED" unit
  if [ "$1" = --user ]; then enabled="$USER_ENABLED"; shift; fi
  [ "$1" != -q ] || shift
  case "$1" in
    is-enabled) shift; for unit in "$@"; do [[ " $enabled " != *" $unit "* ]] || return 0; done; return 1 ;;
    is-active) shift; for unit in "$@"; do [[ " $ACTIVE " != *" $unit "* ]] || return 0; done; return 1 ;;
    show) echo "ExecStart={ path=/usr/bin/rex ; argv[]=$EXEC ; ignore_errors=no ; pid=0 }" ;;
  esac
}
loginctl() { echo "Linger=$LINGER"; }
rex() {
  case "$*" in
    'server --help') echo 'Manage the Rex server' ;;
    *'server status'*)
      echo "STATUS QUERIED" >&2
      if [ -n "$NODE" ]; then
        printf '{\\n  "tailscale": {\\n    "state": "running",\\n    "dns_name": "%s.example.ts.net"\\n  }\\n}\\n' "$NODE"
      else
        printf '{\\n  "tailscale": {\\n    "state": "disabled"\\n  }\\n}\\n'
      fi ;;
  esac
}
confirm() { echo "ASKED: $1"; [[ -z "\${DECLINE:-}" || "$1" != *"$DECLINE"* ]]; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  [ "$1" != sudo ] || shift
  case "$*" in
    'sh '*) MOCK_COMMANDS="$MOCK_COMMANDS rex " ;;
    'rex server install') USER_ENABLED="$USER_ENABLED rex.socket" ;;
    'rex server start') ACTIVE="$ACTIVE rex.service" ;;
    'rex server tailscale on --hostname '*) [ "$SIGNED_IN" = 0 ] || NODE="\${OLD_NODE:-$6}" ;;
    'rex server tailscale rename '*) NODE="$5" ;;
    'loginctl enable-linger '*) LINGER=yes ;;
    'systemctl --user enable rex.service') USER_ENABLED="$USER_ENABLED rex.service" ;;
    'systemctl enable rex.service') SYSTEM_ENABLED="$SYSTEM_ENABLED rex.service" ;;
    'cp '*zz-adaptive-tailscale.conf) echo "DROP-IN:"; cat "$2"; EXEC="$(sed -n 's/^ExecStart=\\(..*\\)/\\1/p' "$2")" ;;
  esac
}
report() {
  echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]:-}"
  echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"
  echo "TODO: \${BOOTSTRAP_TODO[*]:-}"
}
`

function runOnFakeHost(script: string, options: Partial<BootstrapRunOptions> = {}) {
  return runBootstrap({
    commands: ['rex', 'systemctl', 'sudo', 'curl'],
    ...options,
    env: { ADAPTIVE_PKG_MANAGER: 'apt', ...options.env },
    script: `${FAKE_HOST}\n${script}`
  })
}

const runRexStep = (setup: string, options: Partial<BootstrapRunOptions> = {}) =>
  runOnFakeHost(`${setup}\nbootstrap_step_rex\nreport`, {
    ...options,
    env: { TERM_PROGRAM: 'rex', ...options.env }
  })

describe('Rex detection', () => {
  describe.each(['bash', 'zsh'] as const)('is_rex() in %s', shell => {
    it.skipIf(!isShellAvailable(shell)).each([
      ['TERM_PROGRAM', { TERM_PROGRAM: 'rex' }, 0],
      ['TERM, which SSH passes on', { TERM: 'xterm-rex' }, 0],
      ['REX_BLOCK', { REX_BLOCK: 'block:1' }, 0],
      ['another terminal', { TERM_PROGRAM: 'WezTerm' }, 1]
    ])('checks %s', (_label, terminal, expectedCode) => {
      const variables = Object.entries({ ...NOT_REX, ...terminal })
        .map(([name, value]) => `export ${name}="${value}"`).join('\n')
      const result = runInShell(shell, `export ADAPTIVE_SHELL="${process.cwd()}"
source "$ADAPTIVE_SHELL/utils/rex.sh"
${variables}
is_rex`)

      expect(result.code).toBe(expectedCode)
    })
  })

  it.each([
    ['the multiplexer', 'Manage the Rex server', 0],
    ['the unrelated Perl tool', '(R)?ex, the friendly automation framework', 1]
  ])('rex_installed() recognizes %s', (_label, help, expectedCode) => {
    expect(runOnFakeHost(`rex() { echo '${help}'; }; rex_installed`).code).toBe(expectedCode)
  })

  it.each([
    ['no units', '', 1],
    ['a user socket', 'USER_ENABLED=rex.socket', 0],
    ['a shared system service', 'SYSTEM_ENABLED=rex.service', 0],
    ['a service that runs without being enabled', 'ACTIVE=rex.service', 0]
  ])('runs_rex_server() with %s', (_label, setup, expectedCode) => {
    expect(runOnFakeHost(`${setup}\nruns_rex_server`).code).toBe(expectedCode)
  })

  it('runs_rex_server() finds an OpenRC service', () => {
    const script = `rc-update() { echo '                  rex | default'; }; runs_rex_server`

    expect(runOnFakeHost(script, { commands: ['rc-service', 'rc-update'] }).code).toBe(0)
  })

  it.each([
    ['a connected node', 'USER_ENABLED=rex.socket ACTIVE=rex.service NODE=box', 0],
    ['Tailscale off', 'USER_ENABLED=rex.socket ACTIVE=rex.service', 1],
    ['no service', 'NODE=box', 1]
  ])('runs_rex_server_with_tailscale() with %s', (_label, setup, expectedCode) => {
    expect(runOnFakeHost(`${setup}\nruns_rex_server_with_tailscale`).code).toBe(expectedCode)
  })

  it('runs_rex_server_with_tailscale() does not wake a server that waits on its socket', () => {
    const result = runOnFakeHost('USER_ENABLED=rex.socket ACTIVE=rex.socket NODE=box\nruns_rex_server_with_tailscale')

    expect(result.code).toBe(1)
    expect(result.stderr).not.toContain('STATUS QUERIED')
  })

  it.each([
    ['only the socket is enabled', 'USER_ENABLED=rex.socket LINGER=yes', 1],
    ['the account does not linger', 'USER_ENABLED=rex.service', 1],
    ['the service is enabled and lingers', 'USER_ENABLED=rex.service LINGER=yes', 0],
    ['the system service is enabled', 'SYSTEM_ENABLED=rex.service', 0],
    ['Tailscale would not come back', 'USER_ENABLED=rex.service LINGER=yes ACTIVE=rex.service NODE=box', 1],
    ['only the Tailscale name is set', 'USER_ENABLED=rex.service LINGER=yes ACTIVE=rex.service NODE=box EXEC="$EXEC --tailscale-hostname box"', 1],
    ['Tailscale comes back', 'USER_ENABLED=rex.service LINGER=yes ACTIVE=rex.service NODE=box EXEC="$EXEC --tailscale --tailscale-hostname box"', 0]
  ])('rex_server_starts_with_machine() when %s', (_label, setup, expectedCode) => {
    expect(runOnFakeHost(`${setup}\nrex_server_starts_with_machine`).code).toBe(expectedCode)
  })
})

describe('bootstrap_step_rex()', () => {
  it('does nothing outside a Rex session', () => {
    const result = runRexStep('', { env: { TERM_PROGRAM: 'WezTerm' } })

    expect(result.calls).toEqual([])
    expect(result.stdout).not.toContain('ASKED')
    expect(result.stderr).toContain('not a Rex session')
  })

  it.each([
    ['ACTIVE=rex.service NODE=box EXEC="rex server run --tailscale"', 'is on the tailnet as box.example.ts.net'],
    ['ACTIVE=rex.service', 'is not on the tailnet'],
    ['', "'s tailnet status is unknown"]
  ])('reports tailnet status without prompting for a boot service with %s', (setup, message) => {
    const result = runRexStep(`USER_ENABLED=rex.service LINGER=yes ${setup}`)

    expect(result.stderr).toContain(message)
    expect(result.calls).toEqual([])
    expect(result.stdout).not.toContain('ASKED')
  })

  it('installs the server with a node named after the host and makes both start at boot', () => {
    const result = runRexStep('', { commands: ['systemctl', 'sudo', 'curl'] })

    expect(result.stdout).toContain('ASKED: Install the Rex server?')
    expect(result.stdout).toContain('ASKED: Give it its own Tailscale node, media-box-rex?')
    expect(result.calls[0]).toContain('https://pkgs.superlogical.com/rex/install.sh')
    expect(result.calls).toContain('rex server install')
    expect(result.calls.some(call => call.startsWith('sudo loginctl enable-linger '))).toBe(true)
    expect(result.calls).toContain('systemctl --user enable rex.service')
    expect(result.stdout).toContain(`DROP-IN:
[Service]
ExecStart=
ExecStart=/usr/bin/rex server run --log-format text --tailscale --tailscale-hostname media-box-rex`)
    expect(result.stdout).toContain('INSTALLED: set the Rex server to start with the machine')
    expect(result.stdout).toMatch(/^FAILED: $/m)
    expect(result.stdout).toMatch(/^TODO: $/m)
  })

  it('renames a node that kept an older name', () => {
    const result = runRexStep('OLD_NODE=rex')

    expect(result.calls.at(-1)).toBe('rex server tailscale rename media-box-rex')
    expect(result.stdout).toContain('INSTALLED: set the Rex server to start with the machine')
  })

  it('leaves a follow-up when the node still has to sign in', () => {
    const result = runRexStep('SIGNED_IN=0')

    expect(result.stdout).toContain('TODO: sign the Rex node media-box-rex in to Tailscale with: rex server tailscale login')
    expect(result.stdout).toContain('INSTALLED: set the Rex server to start with the machine')
  })

  it('still starts the server at boot when the Tailscale node is declined', () => {
    const result = runRexStep('DECLINE=Tailscale')

    expect(result.calls.some(call => call.includes('tailscale'))).toBe(false)
    expect(result.calls).toContain('systemctl --user enable rex.service')
    expect(result.stdout).toContain('INSTALLED: set the Rex server to start with the machine')
  })

  it('changes nothing when the install is declined', () => {
    const result = runRexStep('DECLINE=Install')

    expect(result.calls).toEqual([])
    expect(result.stdout).not.toContain('Tailscale')
  })

  it('reports a failed install without configuring anything', () => {
    const result = runRexStep('', { commands: ['systemctl', 'curl'], failingCalls: ['curl'] })

    expect(result.calls).toHaveLength(1)
    expect(result.stdout).toContain('FAILED: couldn\'t install Rex')
  })

  it('reports a server that will not start at boot and keeps its node name', () => {
    const result = runRexStep('USER_ENABLED=rex.socket ACTIVE=rex.service LINGER=yes NODE=traefik-rex')

    expect(result.stderr).toContain('not set up to start with the machine')
    expect(result.stdout).toContain('ASKED: Start the Rex server with the machine?')
    expect(result.stdout).toContain('--tailscale --tailscale-hostname traefik-rex')
    expect(result.calls.some(call => call.includes('rename'))).toBe(false)
    expect(result.stdout).toContain('INSTALLED: set the Rex server to start with the machine')
  })

  it('offers to turn on a node that a restart turned off', () => {
    const result = runRexStep('USER_ENABLED=rex.socket LINGER=yes; mkdir -p "$HOME/.local/state/rex/tsnet"; unset XDG_STATE_HOME')

    expect(result.stdout).toContain('ASKED: Turn its Tailscale node back on as media-box-rex?')
    expect(result.stdout).toContain('--tailscale-hostname media-box-rex')
  })

  it.each(['restart', 'server stop'])('never runs a %s, which would end the sessions', command => {
    const result = runRexStep('USER_ENABLED=rex.socket ACTIVE=rex.service NODE=rex')

    expect(result.calls.some(call => call.includes(command))).toBe(false)
  })

  describe('on macOS, where only the user can make the Rex app open at login', () => {
    const MAC_HOST = `
_rex_mac_service() { echo 'state = running'; }
osascript() { echo "$LOGIN_ITEM"; }
defaults() { echo "$APP_TAILSCALE"; }
LOGIN_ITEM=no APP_TAILSCALE=0
`
    const runOnMac = (setup: string, commands = ['rex', 'osascript', 'defaults']) =>
      runRexStep(`${MAC_HOST}\n${setup}`, { host: 'mac', commands, env: { ADAPTIVE_PKG_MANAGER: 'brew' } })

    it.each([
      ['is not a login item', 'LOGIN_ITEM=no', 'Rex does not open at login', 'TODO: turn on'],
      ['cannot be checked', 'LOGIN_ITEM=', "couldn't check whether Rex opens at login", 'TODO: make sure']
    ])('warns without asking when the app %s', (_label, setup, warning, todo) => {
      const result = runOnMac(setup)

      expect(result.stderr).toContain(warning)
      expect(result.stdout).toContain(todo)
      expect(result.stdout).toContain('Open Rex at login')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([])
    })

    it('does not ask when the app runs but rex is not on PATH', () => {
      const result = runOnMac('', ['osascript', 'defaults'])

      expect(result.stdout).toContain('TODO: turn on')
      expect(result.stdout).not.toContain('ASKED')
    })

    it('has no follow-up when the app opens at login', () => {
      const result = runOnMac('LOGIN_ITEM=yes')

      expect(result.stderr).toContain('Rex opens at login')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stdout).toMatch(/^TODO: $/m)
    })

    it.each([
      ['warns when the app would not turn Tailscale back on', 0, /^TODO: turn Tailscale on/m],
      ['accepts a node that the app turns on', 1, /^TODO: $/m]
    ])('%s', (_label, enabled, todo) => {
      expect(runOnMac(`LOGIN_ITEM=yes NODE=box APP_TAILSCALE=${enabled}`).stdout).toMatch(todo)
    })

    it('only asks about the install, which it can do itself', () => {
      const result = runOnMac(
        `_rex_mac_service() { return 1; }
eval "mac_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { mac__bootstrap_exec "$@" || return; [ "$1" != brew ] || MOCK_COMMANDS="$MOCK_COMMANDS rex "; }`,
        ['osascript', 'defaults']
      )

      expect(result.stdout.match(/^ASKED: .*$/gm)).toEqual(['ASKED: Install the Rex server?'])
      expect(result.calls).toEqual(['brew install --cask rex-app'])
      expect(result.stdout).toContain('TODO: turn on')
    })

    it.each([
      ['yes', 0, 0],
      ['no', 0, 1],
      ['', 0, 1]
    ])('rex_server_starts_with_machine() with login item "%s"', (item, tailscale, expectedCode) => {
      const result = runOnFakeHost(
        `${MAC_HOST}\nLOGIN_ITEM=${item} APP_TAILSCALE=${tailscale}\nrex_server_starts_with_machine`,
        { host: 'mac', commands: ['rex', 'osascript', 'defaults'] }
      )

      expect(result.code).toBe(expectedCode)
    })

    it.skipIf(process.platform !== 'darwin')('reads the real login items without a permission prompt', () => {
      const result = runInShell('bash', `export ADAPTIVE_SHELL="${process.cwd()}"
source "$ADAPTIVE_SHELL/utils/rex.sh"
_mac_opens_at_login com.example.not-an-app`)

      expect(result.code).toBe(1)
    })
  })

  it('passes the Tailscale flags to the Windows service', () => {
    const result = runRexStep('', { host: 'windows', env: { ADAPTIVE_PKG_MANAGER: 'winget' } })

    expect(result.calls).toContain('rex server install -- --tailscale --tailscale-hostname media-box-rex')
  })

  it.each([
    ['mac', 'brew', 'brew install --cask rex-app'],
    ['windows', 'winget', 'winget install --exact --id Superlogical.RexServer.Preview --source rex'],
    ['linux', 'nix', 'profile add https://pkgs.superlogical.com/rex/nix/stable.tar.gz']
  ] as const)('installs on %s with %s', (host, manager, expectedCall) => {
    const result = runOnFakeHost('install_rex_for_host', {
      host,
      commands: [],
      env: { ADAPTIVE_PKG_MANAGER: manager }
    })

    expect(result.calls.some(call => call.includes(expectedCall))).toBe(true)
  })

  it('keeps the node name a valid DNS label', () => {
    const result = runOnFakeHost(`HOST_NAME="-${'a'.repeat(80)}"; _rex_node_name`)

    expect(result.stdout.trim()).toBe(`${'a'.repeat(58)}-rex`)
  })
})
