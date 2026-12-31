import { describe, it, expect } from 'vitest'
import { runBootstrap, type BootstrapRunOptions } from '../helpers/bootstrap'

const plain = (text: string) => text.replace(/\x1b\[[0-9;]*m/g, '')

/**
 * Runs the Rex offer against a temporary home. A fake Rex is a file whose
 * first line is its version. File edits run for real; other calls only record.
 *
 * Shell variables: PACKAGE (the installed APT package), SYSTEMD, ENABLED,
 * ACTIVE (active user units) and BUSY (the server has sessions).
 */
function runRex(script: string, options: Partial<BootstrapRunOptions> = {}) {
  const result = runBootstrap({
    commands: ['curl', 'sudo', 'systemctl'],
    ...options,
    script: `
export ADAPTIVE_REX_BIN="$HOME/usr/bin/rex" ADAPTIVE_SYSTEMD_DIR="$HOME/system" XDG_RUNTIME_DIR="$HOME/run"
OLD="$HOME/.local/bin/rex"
UNITS="$XDG_CONFIG_HOME/systemd/user"
mkdir -p "$HOME/usr/bin" "$HOME/.local/bin" "$UNITS/rex.service.d" "$HOME/system"
echo 'ID=ubuntu' > "$ADAPTIVE_OS_RELEASE"
PACKAGE="" SYSTEMD=1 ENABLED="" ACTIVE="" BUSY=""
uname() { echo x86_64; }
_rex_package() { [ -n "$PACKAGE" ] && echo "$PACKAGE"; }
_rex_version() { [[ "$1" == "$HOME"/* ]] && head -n 1 "$1"; }
_rex_systemd_running() { [ -n "$SYSTEMD" ]; }
systemctl() {
  case "$*" in
    '--user is-enabled'*) [ -n "$ENABLED" ] ;;
    '--user is-active'*) [[ " $ACTIVE " == *" \${!#} "* ]] ;;
    *) return 1 ;;
  esac
}
old_rex() { echo "$1" > "$OLD"; chmod +x "$OLD"; ln -s rex "$HOME/.local/bin/rex-open"; }
confirm() { echo "ASKED: $1"; [[ "$1" != "\${DECLINE:-none}"* ]]; }
eval "recording_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    'sh '*'--channel'*) echo 1.0.1 > "$ADAPTIVE_REX_BIN"; chmod +x "$ADAPTIVE_REX_BIN"; PACKAGE=rex ;;
    *'server install') ACTIVE="$ACTIVE rex.socket" ;;
    *'--if-idle') [ -z "$BUSY" ] ;;
    'sed '*|'rm '*) "$@" ;;
  esac
}
${script}
_bootstrap_offer_rex
[ -e "$OLD" ] && echo "OLD: present" || echo "OLD: gone"
[ -L "$HOME/.local/bin/rex-open" ] && echo "LINK: present" || echo "LINK: gone"
echo "INSTALLED: \${BOOTSTRAP_INSTALLED[*]:-}"
echo "FAILED: \${BOOTSTRAP_FAILED[*]:-}"
echo "TODO: \${BOOTSTRAP_TODO[*]:-}"
grep -rh '^ExecStart' "$UNITS" "$HOME/system" 2> /dev/null | sed "s#$HOME#HOME#g" | LC_ALL=C sort`
  })
  return {
    ...result,
    stderr: plain(result.stderr),
    asked: result.stdout.split('\n').filter(line => line.startsWith('ASKED: ')).map(line => line.slice(7))
  }
}

const INSTALL = 'Install Rex (terminal multiplexer)?'
const MOVE = 'Move Rex to an apt install?'
const SERVICE = 'Set up Rex as a service that starts with this host?'

// The offer is only for Debian and Ubuntu, and the unit edits need GNU sed
describe.skipIf(process.platform !== 'linux')('bootstrap Rex offer', () => {
  it.each(['fedora', 'linuxmint'])('does nothing on %s', distro => {
    const result = runRex(`echo 'ID=${distro}' > "$ADAPTIVE_OS_RELEASE"; old_rex 1.0.1`)
    expect(result.asked).toEqual([])
    expect(result.calls).toEqual([])
    expect(result.stderr).toBe('')
  })

  it('does nothing on an architecture without a package', () => {
    const result = runRex('uname() { echo armv7l; }')
    expect(result.asked).toEqual([])
    expect(result.calls).toEqual([])
  })

  describe('when Rex is missing', () => {
    it('installs it from the Rex repository and starts it with the host', () => {
      const result = runRex('')
      expect(result.asked).toEqual([INSTALL, SERVICE])
      expect(result.calls[0]).toContain('https://pkgs.superlogical.com/rex/install.sh')
      expect(result.calls[1]).toMatch(/^sh .* --channel stable$/)
      expect(result.calls[2]).toMatch(/\/usr\/bin\/rex server install$/)
      expect(result.calls.slice(3)).toEqual([
        'systemctl --user enable rex.service',
        'systemctl --user start rex.service'
      ])
      expect(result.stdout).toContain('INSTALLED: Rex (apt) Rex service\nFAILED: \nTODO: \n')
    })

    it('changes nothing when declined', () => {
      const result = runRex('DECLINE=Install')
      expect(result.asked).toEqual([INSTALL])
      expect(result.calls).toEqual([])
    })

    it('reports a failed install and does not offer the service', () => {
      const result = runRex('', { failingCalls: ['--channel'] })
      expect(result.asked).toEqual([INSTALL])
      expect(result.stdout).toContain('FAILED: Rex\n')
    })

    it('leaves a server that is already in use for the next boot', () => {
      const result = runRex(`
PACKAGE=rex
systemctl() { return 1; }`)
      expect(result.asked).toEqual([SERVICE])
      expect(result.calls).not.toContain('systemctl --user start rex.service')
      expect(result.stdout).toContain('takes over at the next boot')
    })
  })

  describe('when the unrelated Perl package named rex is installed', () => {
    const REMOVE = 'Remove the Perl rex package?'
    const removal = 'sudo env DEBIAN_FRONTEND=noninteractive apt-get remove -y rex'

    it('warns, removes it, then offers Rex', () => {
      const result = runRex('PACKAGE=other')
      expect(result.stderr).toContain('WARN: the installed rex package is an unrelated Perl automation tool')
      expect(result.asked).toEqual([REMOVE, INSTALL, SERVICE])
      expect(result.calls[0]).toBe(removal)
      expect(result.stdout).toContain('INSTALLED: removed the Perl rex package Rex (apt) Rex service\nFAILED: \n')
    })

    it('changes nothing when declined', () => {
      const result = runRex('PACKAGE=other DECLINE=Remove')
      expect(result.asked).toEqual([REMOVE])
      expect(result.calls).toEqual([])
    })

    it('does not offer Rex when the removal fails', () => {
      const result = runRex('PACKAGE=other', { failingCalls: ['apt-get remove'] })
      expect(result.asked).toEqual([REMOVE])
      expect(result.calls).toEqual([removal])
      expect(result.stdout).toContain("FAILED: couldn't remove the Perl rex package\n")
    })
  })

  it.each([
    ['is already enabled', 'ENABLED=1', 'already set up to start'],
    ['has no running systemd', 'SYSTEMD=', 'systemd is not running']
  ])('does not offer the service when the host %s', (_, setup, message) => {
    const result = runRex(`PACKAGE=rex; ${setup}`)
    expect(result.asked).toEqual([])
    expect(result.calls).toEqual([])
    expect(result.stderr).toContain(message)
  })

  it('leaves the service to the Rex server step in a Rex session', () => {
    const result = runRex('PACKAGE=rex TERM=xterm-rex')
    expect(result.asked).toEqual([])
    expect(result.calls).toEqual([])
  })

  it.each([
    ['changed', 'Rex (moved to apt)', 'moved Rex to apt'],
    ['changed', 'Rex service', 'set up the Rex service'],
    ['failed', 'Rex service start', "couldn't start the Rex service"],
    ['failed', '~/.env permissions', "couldn't set ~/.env to mode 400"]
  ])('words the %s summary entry "%s"', (kind, entry, text) => {
    const result = runBootstrap({ script: `_bootstrap_summary_text ${kind} '${entry}'` })
    expect(result.stdout).toBe(`${text}\n`)
  })

  describe('when Rex was installed another way', () => {
    const service = `
old_rex 1.0.1
ENABLED=1 ACTIVE="rex.service rex.socket"
printf '# runs %s\\nExecStart=%s server run\\n' "$OLD" "$OLD" > "$UNITS/rex.service"
printf 'ExecStart=\\nExecStart=%s server run --tailscale\\n' "$OLD" > "$UNITS/rex.service.d/tailscale.conf"
`

    it('moves the package, the service and its options, then removes the old binary', () => {
      const result = runRex(service)
      expect(result.stderr).toContain('- rex is installed on the system but not using the apt package manager')
      expect(result.asked).toEqual([MOVE])
      expect(result.stdout).toContain('OLD: gone\nLINK: gone\nINSTALLED: Rex (moved to apt)\nFAILED: \nTODO: \n')
      expect(result.stdout).toContain(
        'ExecStart=\nExecStart=HOME/usr/bin/rex server run\nExecStart=HOME/usr/bin/rex server run --tailscale\n'
      )

      const order = ['--channel', 'sed ', 'daemon-reload', 'rm -f', '--if-idle', 'start rex.service']
        .map(part => result.calls.findIndex(call => call.includes(part)))
      expect(order).not.toContain(-1)
      expect(order).toEqual([...order].sort((a, b) => a - b))
    })

    it('never restarts a server that has sessions', () => {
      const result = runRex(`${service} BUSY=1`)
      expect(result.stdout).toContain('OLD: gone')
      expect(result.stdout).toContain("TODO: run 'systemctl --user restart rex.service'")
      expect(result.calls.filter(call => /restart|systemctl --user start/.test(call))).toEqual([])
    })

    it('offers the service after the move when there was none', () => {
      const result = runRex('old_rex 1.0.1')
      expect(result.asked).toEqual([MOVE, SERVICE])
      expect(result.calls.some(call => call.endsWith('/usr/bin/rex server install'))).toBe(true)
    })

    it('keeps the old copy when declined, and still offers the service', () => {
      const result = runRex('old_rex 1.0.1; DECLINE=Move')
      expect(result.asked).toEqual([MOVE, SERVICE])
      expect(result.stdout).toContain('OLD: present')
      expect(result.calls[0]).toMatch(/\.local\/bin\/rex server install$/)
    })

    it.each([
      ['the install', '--channel'],
      ['the service change', 'sed ']
    ])('keeps the old binary when %s fails', (_, failing) => {
      const result = runRex(service, { failingCalls: [failing] })
      expect(result.stdout).toContain('OLD: present\nLINK: present')
      expect(result.stdout).toContain('FAILED: Rex (move to apt)')
      expect(result.stdout).toContain('ExecStart=HOME/.local/bin/rex server run\n')
    })

    it.each([
      ['1.1.0-preview.4', 'preview'],
      ['1.1.0-snapshot.3970', 'snapshot']
    ])('stays on the channel of %s', (version, channel) => {
      const result = runRex(`old_rex ${version}`)
      expect(result.calls.some(call => call.endsWith(`--channel ${channel}`))).toBe(true)
    })

    it('removes a copy that shadows the package without installing again', () => {
      const result = runRex('old_rex 1.0.1; PACKAGE=rex; ENABLED=1')
      expect(result.asked).toEqual([MOVE])
      expect(result.stdout).toContain('OLD: gone')
      expect(result.calls.some(call => call.includes('--channel'))).toBe(false)
    })

    it('leaves a copy from another package manager alone', () => {
      const result = runRex(`
mkdir -p "$HOME/nix/bin"; echo 1.0.1 > "$HOME/nix/bin/rex"; chmod +x "$HOME/nix/bin/rex"
PATH="$HOME/nix/bin:$PATH" ENABLED=1`)
      expect(result.asked).toEqual([])
      expect(result.calls).toEqual([])
      expect(result.stdout).toContain('with the tool that installed it')
    })
  })

  it('repoints %h and prefixed paths, system units, and only exact names', () => {
    const result = runRex(`
old_rex 1.0.1; ENABLED=1
echo 'ExecStart=-%h/.local/bin/rex server run' > "$UNITS/a.service"
echo "ExecStart=$OLD-open x" > "$UNITS/b.service"
echo "ExecStart=/mnt$OLD run" > "$UNITS/c.service"
echo "ExecStart=$OLD" > "$HOME/system/d.service"
eval "mock_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { mock__bootstrap_exec "$@" || return; if [ "$1 $2" = "sudo sed" ]; then shift; "$@"; fi; }`)
    expect(result.stdout).toContain('ExecStart=-HOME/usr/bin/rex server run\n')
    expect(result.stdout).toContain('ExecStart=HOME/.local/bin/rex-open x\n')
    expect(result.stdout).toContain('ExecStart=/mntHOME/.local/bin/rex run\n')
    expect(result.stdout).toContain('ExecStart=HOME/usr/bin/rex\n')
    expect(result.calls).toContain('sudo systemctl daemon-reload')
  })

  it('tells the multiplexer from other programs named rex', () => {
    const result = runBootstrap({
      script: `
file="$HOME/rex"; printf '#!/bin/sh\\ntouch "$HOME/ran"\\n' > "$file"; chmod +x "$file"
_rex_version "$file" || echo "not rex"
[ -e "$HOME/ran" ] || echo "never run"
dpkg-query() { echo "$INFO"; }
INFO='ii |Superlogical <hello@superlogical.com>'; _rex_package
INFO='ii |Ubuntu Developers <x@lists.ubuntu.com>'; _rex_package
INFO='rc |Superlogical <hello@superlogical.com>'; _rex_package || echo "removed"`
    })
    expect(result.stdout).toBe('not rex\nnever run\nrex\nother\nremoved\n')
  })
})
