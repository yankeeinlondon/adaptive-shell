import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { hosts, logins } from '../helpers/bootstrap-hosts'
import { isWindows } from '../helpers/platform'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    const plain = (text: string) => text.replace(/\x1b\[[0-9;]*m/g, '')

    it('upgrades from backports on Debian 13', () => {
      const result = runPqStep('trixie; user_key; host_key; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([
        expect.stringMatching(/^sudo tee \S+\/adaptive-trixie-backports\.sources$/),
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove -o Dpkg::Options::=--force-confold -t trixie-backports openssh-client openssh-server',
        'sudo /usr/sbin/sshd -T',
        'sudo systemctl reload-or-restart ssh.service'
      ])
      expect(result.stdout).toContain('INSTALLED: upgraded OpenSSH to 10.6')
    })

    it.each([
      ['uses enabled backports', 'Suites: trixie-backports', false],
      ['ignores commented-out backports', '# deb http://deb.debian.org/debian trixie-backports main', true]
    ])('%s', (_, source, adds) => {
      const result = runPqStep(`trixie; echo '${source}' > "$ADAPTIVE_APT_DIR/sources.list.d/x.sources"; user_key; SUPPORTED=0; bootstrap_step_pq_ssh`)
      expect(result.calls.some(call => call.includes('tee'))).toBe(adds)
    })

    it('does not add backports on other releases', () => {
      const result = runPqStep('user_key; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls.join('\n')).not.toContain('backports')
    })

    describe('when the package sources lack OpenSSH 10.6', () => {
      const curve = `
mkdir -p "$HOME/.ssh"; echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519.pub"; : > "$HOME/.ssh/id_ed25519"
eval "real_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { real__bootstrap_exec "$@" || return; [ "$1" != mv ] || "$@"; }
OFFERED=10.2; SUPPORTED=0`

      it('reports it before asking anything, keeps RSA 4096 and archives Ed25519 without asking', () => {
        const result = runPqStep(`${curve}; bootstrap_step_pq_ssh; ls "$HOME/.ssh"`)
        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls.join('\n')).not.toContain('apt-get')
        expect(plain(result.stderr)).toContain(`    Keys
    ⚠ OpenSSH 10.2 has no post-quantum keys
        • they need OpenSSH 10.6, which Ubuntu's sources don't offer yet
        → rerun adaptive_bootstrap once they do
    ✓ id_rsa is RSA 4096, the fallback until then
    ✓ archived id_ed25519 → id_ed25519_old (RSA 4096 replaces it)
`)
        expect(result.stdout).toContain('id_ed25519_old\nid_ed25519_old.pub\n')
        expect(result.stdout).toContain("TODO: rerun adaptive_bootstrap once Ubuntu's sources offer OpenSSH 10.6")
      })

      it('still adds the RSA key to hosts', () => {
        const result = runPqStep(`${hosts}
eval "remote_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { if [ "$1" = ssh ]; then remote__bootstrap_exec "$@"; else recording__bootstrap_exec "$@"; fi; }
OFFERED=10.2; SUPPORTED=0
confirm() { echo "ASKED: $*"; [[ "$1" != Delete* ]]; }
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_step_pq_ssh; echo "CODE: $?"
show home`)
        expect(result.stdout).toContain('ASKED: Add your new keys to home?')
        expect(result.stdout).toContain('CODE: 0\n== home\nssh-rsa OLD\nssh-rsa NEW\n')
        expect(result.stdout).toContain('FAILED: \n')
      })
    })

    it('reports an upgrade that still lacks post-quantum keys', () => {
      const result = runPqStep('STILL_OLD=1; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls.join('\n')).not.toContain('ssh-keygen')
      expect(plain(result.stderr)).toContain('⚠ apt installed OpenSSH 10.2, still without post-quantum keys')
      expect(result.stdout).toContain('FAILED: \n')
    })

    it('asks first when the upgrade would change more than OpenSSH', () => {
      const result = runPqStep("ALSO_CHANGES=$'Inst libssl3\\nInst openssh-sftp-server\\n'; SUPPORTED=0; user_key; bootstrap_step_pq_ssh")
      expect(plain(result.stderr)).toContain('• apt would also change libssl3')
      expect(result.stdout).toContain('ASKED: Upgrade OpenSSH and these 1 packages?')
    })

    describe('a failed upgrade', () => {
      it('reports the reason with the log and carries on with the RSA key', () => {
        const result = runPqStep(`SUPPORTED=0
_pq_ssh_logged() { recording__bootstrap_exec "$@"; echo 'E: Unable to locate package openssh-client' >> "$(_pq_ssh_log_file)"; return 100; }
bootstrap_step_pq_ssh`, { rsa: false })
        const report = plain(result.stderr)
        expect(report).toContain('✗ the upgrade failed: apt reported an error\n        • Unable to locate package openssh-client\n        • log: ~/.local/share/adaptive/logs/openssh-upgrade.log\n')
        expect(result.calls.filter(call => call.startsWith('ssh-keygen'))).toEqual([expect.stringContaining('-t rsa -b 4096')])
        expect(result.stdout).toContain("FAILED: couldn't upgrade OpenSSH\n")
      })

      it('waits up to two minutes for apt while another program holds its lock', () => {
        const result = runPqStep(`SUPPORTED=0
_pq_ssh_logged() {
  recording__bootstrap_exec "$@"
  echo 'E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 4121 (unattended-upgr)' >> "$(_pq_ssh_log_file)"
  return 100
}
bootstrap_step_pq_ssh`)
        const report = plain(result.stderr)
        expect(report).toContain('• waiting for unattended-upgr (process 4121) to finish…')
        expect(report).toContain('✗ the upgrade failed: another program is using apt')
        expect(report).toContain('→ rerun adaptive_bootstrap once it finishes')
        // a try every 5 seconds for 2 minutes, and the first
        expect(result.calls.filter(call => call.includes('apt-get update'))).toHaveLength(25)
      })

      it('says when sudo refused', () => {
        const result = runPqStep(`SUPPORTED=0
_pq_ssh_logged() { echo 'sudo: 3 incorrect password attempts' >> "$(_pq_ssh_log_file)"; return 1; }
bootstrap_step_pq_ssh`)
        expect(plain(result.stderr)).toContain('✗ the upgrade failed: the upgrade needs root access, and sudo refused it\n        • 3 incorrect password attempts\n')
      })
    })

    describe('on Arch, which only upgrades everything at once', () => {
      const arch = `
host_pkg_manager() { echo pacman; }
MOCK_COMMANDS="$MOCK_COMMANDS checkupdates "
_pq_ssh_package_query() { case "$*" in *checkupdates*) printf '%s' "$UPDATES" ;; esac; }
SUPPORTED=0`

      it('upgrades without asking when only OpenSSH is out of date', () => {
        const result = runPqStep(`${arch}; UPDATES=$'openssh 10.2-1 -> 10.6-1\\n'; bootstrap_step_pq_ssh`)
        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls).toContain('sudo pacman -Syu --noconfirm')
        expect(plain(result.stderr)).toContain('(the rest of the system was current)')
      })

      it('lists the risks and asks when more would change', () => {
        const result = runPqStep(`${arch}; UPDATES=$'openssh 10.2-1 -> 10.6-1\\nlinux 6.1 -> 6.2\\nglibc 1 -> 2\\n'
confirm() { echo "ASKED: $*"; return 1; }
bootstrap_step_pq_ssh`)
        const report = plain(result.stderr)
        expect(report).toContain('• that upgrades 3 packages, including the kernel')
        expect(report).toContain('• the new kernel takes effect after a reboot')
        expect(report).toContain('• sshd restarts, but open SSH sessions, including this one, stay up')
        expect(result.stdout).toContain('ASKED: Upgrade all 3 packages with pacman -Syu?')
        expect(result.calls.join('\n')).not.toContain('pacman')
        expect(report).toContain('✓ id_rsa is RSA 4096, the fallback until then')
      })
    })

    it('leaves a follow-up where the bootstrap cannot upgrade OpenSSH', () => {
      const result = runPqStep('host_pkg_manager() { echo unknown; }; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stdout).toContain('TODO: upgrade OpenSSH to 10.6 yourself, then rerun adaptive_bootstrap')
      expect(result.calls).toEqual([])
    })

    it('creates both the post-quantum and the RSA 4096 key without asking', () => {
      const result = runPqStep('host_key; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.calls).toEqual([
        expect.stringMatching(/^ssh-keygen -q -t mldsa44-ed25519 -f \S+\/id_mldsa44_ed25519$/),
        expect.stringMatching(/^ssh-keygen -q -t rsa -b 4096 -f \S+\/\.ssh\/id_rsa$/)
      ])
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stdout).toContain('INSTALLED: created id_mldsa44_ed25519 created id_rsa (RSA 4096)')
    })

    it('reports an unreadable key as 0 bits', () => {
      const result = runPqStep('real__ssh_key_bits "$HOME/nope"')
      expect(result.stdout).toMatch(/^0\n/)
    })

    it('explains why Windows stays on RSA 4096, and still archives Ed25519', () => {
      const result = runPqStep(`SUPPORTED=0
git() { echo 'git version 2.47.1.windows.1'; }
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519.pub"; : > "$HOME/.ssh/id_ed25519"
bootstrap_step_pq_ssh`, { host: 'windows' })
      const report = plain(result.stderr)
      expect(report).toContain('⚠ no post-quantum keys yet: Git for Windows 2.47 has OpenSSH 10.2')
      expect(report).toContain('replacing Git while Git Bash\n          runs can break this session')
      expect(report).toContain('→ close Git Bash, update Git for Windows, rerun adaptive_bootstrap')
      expect(report).toContain('~/.local/share/adaptive/ssh/portable-git')
      expect(report).toContain('✓ archived id_ed25519 → id_ed25519_old (RSA 4096 replaces it)')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls.join('\n')).not.toMatch(/apt-get|ssh-keygen/)
    })

    it('creates outgoing post-quantum and RSA keys on Windows without touching the server', () => {
      const result = runPqStep('bootstrap_step_pq_ssh', { host: 'windows', rsa: false })
      expect(result.calls).toEqual([
        expect.stringMatching(/^ssh-keygen -q -t mldsa44-ed25519 -f \S+\/id_mldsa44_ed25519$/),
        expect.stringMatching(/^ssh-keygen -q -t rsa -b 4096 -f \S+\/\.ssh\/id_rsa$/)
      ])
      expect(plain(result.stderr)).not.toContain('Incoming')
    })

    it('names other systems it does not support', () => {
      const result = runPqStep('is_linux() { return 1; }; os() { echo freebsd; }; bootstrap_step_pq_ssh')
      expect(result.stderr).toContain('freebsd')
      expect(result.calls).toEqual([])
    })

    const mac = `
eval "$(sed -n '/^function _pq_ssh_sshd()/,/^}/p' "$ADAPTIVE_SHELL/utils/bootstrap-ssh.sh")"
host_pkg_manager() { echo brew; }
MOCK_COMMANDS="$MOCK_COMMANDS brew "
SUPPORTED=0
pm_install() { _bootstrap_exec "$@" && SUPPORTED=1; }
mkdir -p "$HOME/.ssh"`

    it('upgrades outgoing logins on macOS and reports on its server', () => {
      const result = runPqStep(`${mac}
bootstrap_step_pq_ssh`, { host: 'mac' })
      expect(result.calls).toEqual(['brew openssh', expect.stringContaining('ssh-keygen -q -t mldsa44-ed25519')])
      const report = plain(result.stderr)
      expect(report).toContain('✓ upgraded OpenSSH 10.2 → 10.6')
      expect(result.stdout).not.toContain('ASKED')
    })

    it.each([
      ['recommends a newer macOS this Mac can run', '26.2', '26.1', '• macOS 26.2 is available for this Mac (you have 26.1)'],
      ['explains when this Mac runs the newest macOS it can', '15.7', '15.7', 'is the newest macOS this']
    ])('%s', (_, newest, current, text) => {
      const result = runPqStep(`${mac}
_pq_ssh_client_version() { echo 9.9; }
_pq_ssh_mac_remote_login() { return 0; }
_pq_ssh_mac_newest_release() { echo ${newest}; }
sw_vers() { echo ${current}; }
_pq_ssh_mac_server_report`, { host: 'mac' })
      const report = plain(result.stderr)
      expect(report).toContain("⚠ sshd is Apple's OpenSSH 9.9, so incoming logins can't be post-quantum")
      expect(report).toContain(text)
    })

    it('says when Remote Login is off', () => {
      const result = runPqStep(`${mac}\n_pq_ssh_mac_remote_login() { return 1; }\n_pq_ssh_mac_server_report`, { host: 'mac' })
      expect(plain(result.stderr)).toContain('✓ Remote Login is off, so no incoming logins')
    })

    it('adds IgnoreUnknown UseKeychain when the upgraded client rejects Apple\'s option', () => {
      const result = runPqStep(`${mac}
printf 'Host *\\n  UseKeychain yes\\n' > "$HOME/.ssh/config"
eval "real_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { real__bootstrap_exec "$@" || return; [ "$1" != cp ] || "$@"; }
ssh() {
  [ "$1" = -G ] || return 0
  [ "$SUPPORTED" -eq 0 ] && return 0
  grep -q IgnoreUnknown "$HOME/.ssh/config" && return 0
  echo "$HOME/.ssh/config: line 2: Bad configuration option: usekeychain" >&2
  return 255
}
bootstrap_step_pq_ssh
echo "== config"; cat "$HOME/.ssh/config"`, { host: 'mac' })
      const report = plain(result.stderr)
      expect(report).toContain('⚠ OpenSSH 10.6 rejected ~/.ssh/config')
      expect(report).toContain('• UseKeychain is an Apple-only option')
      expect(report).toContain('✓ added "IgnoreUnknown UseKeychain" to the top of ~/.ssh/config')
      expect(report).toContain('✓ OpenSSH 10.6 accepts the config')
      expect(result.stdout).toContain('== config\nIgnoreUnknown UseKeychain\nHost *\n  UseKeychain yes\n')
      expect(result.stdout).not.toContain('ASKED')
    })

    it('reports malformed included configuration before changing SSH', () => {
      const result = runPqStep(`
printf 'Include "%s"\\n' "$HOME/.ssh/extra.conf" > "$HOME/.ssh/config"
echo 'ssh-mldsa44-ed25519 AAAA' > "$HOME/.ssh/extra.conf"
ssh() { command ssh -F "$HOME/.ssh/config" "$@"; }
_bootstrap_exec() { if [ "$1" = chmod ]; then "$@"; else recording__bootstrap_exec "$@"; fi; }
bootstrap_step_pq_ssh`)
      expect(result.stderr).toMatch(/extra\.conf:\s+line 1:\s+Bad\s+configuration\s+option:\s+ssh-mldsa44-ed25519/)
      expect(plain(result.stderr)).toContain("✗ ssh can't read your SSH config")
      expect(result.stdout).toContain("FAILED: couldn't read the SSH config")
      expect(result.stdout).not.toContain('ASKED:')
      expect(result.calls).toEqual([])
    })

    describe('the SSH server', () => {
      it('shows why sshd rejects its configuration and does not reload it', () => {
        const result = runPqStep(`user_key
eval "real_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  case "$*" in *'sshd -T') echo '/etc/ssh/sshd_config line 17: Bad configuration option: Foo' >&2; return 255 ;; esac
  real__bootstrap_exec "$@"
}
bootstrap_step_pq_ssh`)
        expect(result.calls.join('\n')).not.toContain('systemctl')
        const report = plain(result.stderr)
        expect(report).toContain("✗ sshd rejects its configuration, so it wasn't reloaded\n        • /etc/ssh/sshd_config line 17: Bad configuration option: Foo\n")
        expect(result.stdout).toContain("FAILED: couldn't reload sshd")
      })

      it('offers to allow the keys in a setting that leaves them out', () => {
        const result = runPqStep(`user_key
SETTINGS=$'HostKey /etc/ssh/ssh_host_mldsa44_ed25519_key\\nPubkeyAcceptedAlgorithms ssh-ed25519'
printf 'Port 22\\nPubkeyAcceptedAlgorithms ssh-ed25519\\n' > "$ADAPTIVE_SSH_DIR/sshd_config"
eval "real_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { real__bootstrap_exec "$@" || return; case "$1 $2" in 'sudo cat'|'sudo cp') shift; "$@" ;; esac; }
bootstrap_step_pq_ssh
echo "== config"; cat "$ADAPTIVE_SSH_DIR/sshd_config"`)
        const report = plain(result.stderr)
        expect(report).toMatch(/⚠ sshd's settings leave out post-quantum keys\n +• \S+sshd_config:2\n +PubkeyAcceptedAlgorithms ssh-ed25519\n/)
        expect(result.stdout).toContain('ASKED: Add ssh-mldsa44-ed25519 to that setting and reload sshd?')
        expect(result.stdout).toContain('== config\nPort 22\nPubkeyAcceptedAlgorithms ssh-ed25519,ssh-mldsa44-ed25519\n')
        expect(report).toContain('✓ sshd allows post-quantum keys and was reloaded')
      })

      it('only reports settings it cannot find the line for', () => {
        const result = runPqStep("user_key; SETTINGS='HostKey /etc/ssh/ssh_host_mldsa44_ed25519_key'$'\\n''PubkeyAcceptedAlgorithms ssh-ed25519'; bootstrap_step_pq_ssh")
        expect(result.calls.join('\n')).not.toContain('systemctl')
        expect(result.stdout).not.toContain('ASKED')
        expect(result.stdout).toContain("allow ssh-mldsa44-ed25519 in sshd's settings")
      })

      it.each([
        ['is not running', 'systemctl() { return 1; }', "✓ sshd has a post-quantum host key (sshd isn't running; it will use the key\n      when it starts)"],
        ['has no service manager the bootstrap knows', 'has_command() { [ "$1" != systemctl ] && [ "$1" != rc-service ] && { [ "$1" = sudo ] || command -v "$1" > /dev/null; }; }', '→ restart sshd so it uses the key']
      ])('creates the host key when sshd %s', (_, setup, text) => {
        const result = runPqStep(`user_key; ${setup}; bootstrap_step_pq_ssh`)
        expect(plain(result.stderr)).toContain(text)
      })

      it('says how to find out why a reload failed', () => {
        const result = runPqStep('user_key; bootstrap_step_pq_ssh', { failingCalls: ['reload-or-restart'] })
        const report = plain(result.stderr)
        expect(report).toContain("✗ couldn't reload sshd")
        expect(report).toContain('→ see journalctl -u ssh.service')
      })
    })

    it.each([
      ['ssh-mldsa44-ed25519', 0],
      ['ssh-mldsa44-ed25519@openssh.com', 1],
      ['ssh-mldsa44-ed25519-cert-v01@openssh.com', 1],
      ['ssh-ed25519', 1]
    ])('detects support from the key type %s', (type, code) => {
      const result = runPqStep(`ssh() { echo ${type}; }; real_pq_ssh_supported; echo "CODE: $?"`)
      expect(result.stdout).toContain(`CODE: ${code}`)
    })
  })
})
