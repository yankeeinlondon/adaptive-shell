import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { isWindows } from '../helpers/platform'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    const plain = (text: string) => text.replace(/\x1b\[[0-9;]*m/g, '')

    it('reports that everything is in place without asking', () => {
      const result = runPqStep('user_key; host_key; bootstrap_step_pq_ssh')
      expect(plain(result.stderr)).toContain(`    Keys
    ✓ OpenSSH 10.6, with post-quantum keys
    ✓ sshd has a post-quantum host key
    ✓ id_mldsa44_ed25519, with id_rsa (RSA 4096) as the fallback
`)
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([])
    })

    it('creates both keys and reloads the server without asking when OpenSSH is new enough', () => {
      const result = runPqStep('bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([
        'sudo ssh-keygen -A',
        'sudo /usr/sbin/sshd -T',
        'sudo systemctl reload-or-restart ssh.service',
        expect.stringMatching(/^ssh-keygen -q -t mldsa44-ed25519 -f \S+\/\.ssh\/id_mldsa44_ed25519$/)
      ])
      expect(result.stdout).not.toContain('ASKED')
      const report = plain(result.stderr)
      expect(report).toContain('✓ sshd has a post-quantum host key and was reloaded\n')
      expect(report).toContain('• passphrase for the new id_mldsa44_ed25519 (empty for none; ssh-agent can')
      expect(report).toContain('✓ created id_mldsa44_ed25519\n')
      expect(result.stdout).toContain('INSTALLED: gave sshd a post-quantum host key created id_mldsa44_ed25519\n')
      expect(result.stdout).toContain('FAILED: \n')
    })

    it('only creates a user key on a host without a server', () => {
      const result = runPqStep('_pq_ssh_sshd() { return 1; }; bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([expect.stringContaining('ssh-keygen -q -t mldsa44-ed25519')])
      expect(plain(result.stderr)).toContain('Incoming · no SSH server installed')
    })

    describe('experimental keys from OpenSSH 10.4 and 10.5', () => {
      const experimental = `
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *'sshd -T') printf '%s\\n' "$SETTINGS" ;;
    *'apt-get install'*) [ -n "\${STILL_OLD:-}" ] || SUPPORTED=1 ;;
    'sudo mv '*|'sudo cp '*|'sudo cat '*) shift; "$@" ;;
    'mv '*) "$@" ;;
    'sudo ssh-keygen -A') echo 'ssh-mldsa44-ed25519 NEW' | tee "$ADAPTIVE_SSH_DIR/ssh_host_mldsa44_ed25519_key" > "$ADAPTIVE_SSH_DIR/ssh_host_mldsa44_ed25519_key.pub" ;;
    'ssh-keygen -q -t mldsa44-ed25519'*) echo new > "\${!#}"; echo 'ssh-mldsa44-ed25519 NEW' > "\${!#}.pub" ;;
  esac
}
user_key; host_key
echo 'ssh-mldsa44-ed25519@openssh.com OLD' | tee "$HOME/.ssh/id_mldsa44_ed25519.pub" > "$ADAPTIVE_SSH_DIR/ssh_host_mldsa44_ed25519_key.pub"
`
      const show = `
bootstrap_step_pq_ssh
cd "$HOME"
LC_ALL=C # the locale decides the order of a glob
for f in .ssh/id_mldsa44*.pub etc-ssh/*.pub; do echo "$f=$(cat "$f")"; done`

      it('upgrades OpenSSH, then replaces the user and host keys', () => {
        const result = runPqStep(`SUPPORTED=0${experimental}${show}`)
        const joined = result.calls.join('\n')
        expect(joined.indexOf('apt-get install')).toBeGreaterThan(-1)
        expect(joined.indexOf('apt-get install')).toBeLessThan(joined.indexOf('mv '))
        expect(joined).toContain('reload-or-restart')
        expect(result.stdout).toContain(`.ssh/id_mldsa44_ed25519.pub=ssh-mldsa44-ed25519 NEW
.ssh/id_mldsa44_ed25519_old.pub=ssh-mldsa44-ed25519@openssh.com OLD
etc-ssh/ssh_host_mldsa44_ed25519_key.pub=ssh-mldsa44-ed25519 NEW
etc-ssh/ssh_host_mldsa44_ed25519_key_old.pub=ssh-mldsa44-ed25519@openssh.com OLD
`)
        expect(result.stdout).toContain('FAILED: \n')
        const report = plain(result.stderr)
        expect(report).toContain('⚠ OpenSSH 10.2 has no post-quantum keys')
        expect(report).toContain('✓ sshd has a new post-quantum host key (replacing its experimental one)')
        expect(report).toContain('✓ archived id_mldsa44_ed25519 → id_mldsa44_ed25519_old (experimental)')
      })

      it('replaces the keys when OpenSSH was already upgraded', () => {
        const result = runPqStep(`${experimental}${show}`)
        expect(result.calls.join('\n')).not.toContain('apt-get')
        expect(result.stdout).toContain('id_mldsa44_ed25519.pub=ssh-mldsa44-ed25519 NEW')
        expect(plain(result.stderr)).toContain('⚠ OpenSSH 10.6, but your post-quantum keys are the old experimental type')
      })

      it('keeps the keys when no new enough OpenSSH is available', () => {
        const result = runPqStep(`OLD_VERSION=10.5; OFFERED=10.5; SUPPORTED=0${experimental}${show}`)
        expect(result.calls.join('\n')).not.toMatch(/mv |ssh-keygen|apt-get/)
        expect(result.stdout).toContain('id_mldsa44_ed25519.pub=ssh-mldsa44-ed25519@openssh.com OLD')
        const report = plain(result.stderr)
        expect(report).toContain('⚠ OpenSSH 10.5 only has the experimental post-quantum key type')
        expect(report).toContain("10.6 has the final type, which Ubuntu's sources don't offer yet")
        expect(report).toContain('✓ kept id_mldsa44_ed25519 (experimental; only for OpenSSH 10.4 or 10.5)')
        expect(result.stdout).toContain("rerun adaptive_bootstrap once Ubuntu's sources offer OpenSSH 10.6")
      })

      it('keeps the host key of a server older than the client', () => {
        const result = runPqStep(`${experimental}
_pq_ssh_sshd_version() { echo 10.2; }
SETTINGS='PubkeyAcceptedAlgorithms ssh-ed25519,ssh-mldsa44-ed25519@openssh.com'${show}`)
        expect(result.calls.join('\n')).not.toMatch(/sudo mv|systemctl/)
        expect(result.stdout).toContain('ssh_host_mldsa44_ed25519_key.pub=ssh-mldsa44-ed25519@openssh.com OLD')
        expect(plain(result.stderr)).toContain('⚠ sshd is OpenSSH 10.2, older than ssh (10.6)')
        expect(result.stdout).toContain('upgrade /usr/sbin/sshd to OpenSSH 10.6')
      })

      describe('with a service that runs its own OpenSSH build', () => {
        const service = (options: string) => `
eval "$(sed -n '/^function _pq_ssh_sshd()/,/^}/p' "$ADAPTIVE_SHELL/utils/bootstrap-ssh.sh")"
mkdir -p "$HOME/opt/sbin"; printf '#!/bin/sh\\n' > "$HOME/opt/sbin/sshd"; chmod 755 "$HOME/opt/sbin/sshd"
echo 'ssh-mldsa44-ed25519 NEW' > "$HOME/etc-ssh/custom.pub"; : > "$HOME/etc-ssh/custom"
systemctl() {
  [ "$1" = show ] || return 0
  [ "$4" = ssh.service ] || { echo ExecStart=; return; }
  echo "ExecStart={ path=$HOME/opt/sbin/sshd ; argv[]=$HOME/opt/sbin/sshd -D ${options} \\$SSHD_OPTS ; ignore_errors=no ; pid=1 }"
}
echo 'ssh-mldsa44-ed25519 NEW' > "$HOME/.ssh/id_mldsa44_ed25519.pub"
echo "SSHD: $(_pq_ssh_sshd)"`

        it.skipIf(isWindows)('accepts the host key it names', () => {
          const result = runPqStep(`${experimental}${service('-h $HOME/etc-ssh/rsa -h $HOME/etc-ssh/custom')}
bootstrap_step_pq_ssh`)
          expect(result.stdout).toMatch(/SSHD: \S+\/opt\/sbin\/sshd\n/)
          expect(plain(result.stderr)).toContain('✓ sshd has a post-quantum host key\n')
          expect(result.calls).toEqual([])
        })

        it.skipIf(isWindows)('asks for a host key when it names only others', () => {
          const result = runPqStep(`${experimental}${service('-h $HOME/etc-ssh/rsa')}
bootstrap_step_pq_ssh`)
          expect(result.calls).toEqual([])
          expect(plain(result.stderr)).toContain('⚠ the SSH service lists its host keys itself, without a post-quantum one')
          expect(result.stdout).toMatch(/TODO: add -h \S+ssh_host_mldsa44_ed25519_key to the SSH service's ExecStart line/)
        })

        it.skipIf(isWindows)('checks the settings that the service uses', () => {
          const result = runPqStep(`${experimental}${service('-f /etc/custom_config')}
rm "$ADAPTIVE_SSH_DIR"/ssh_host_*
bootstrap_step_pq_ssh`)
          expect(result.calls.join('\n')).toMatch(/sudo \S+\/opt\/sbin\/sshd -T -f \/etc\/custom_config/)
        })
      })

      const setting = (line: string, file = 'x.conf') => `
echo 'Include sshd_config.d/*.conf' > "$ADAPTIVE_SSH_DIR/sshd_config"
mkdir "$ADAPTIVE_SSH_DIR/sshd_config.d"; echo '${line}' > "$ADAPTIVE_SSH_DIR/sshd_config.d/${file}"`
      const conf = 'echo "== conf"; cat "$ADAPTIVE_SSH_DIR/sshd_config.d/x.conf"'

      it('removes the experimental type from the settings before upgrading, with one question', () => {
        const result = runPqStep(`OLD_VERSION=10.5; SUPPORTED=0${experimental}${setting('PubkeyAcceptedAlgorithms +ssh-ed25519,ssh-mldsa44-ed25519@openssh.com')}
bootstrap_step_pq_ssh; ${conf}
cat "$HOME"/.local/share/adaptive/ssh/sshd-backups/*/x.conf`)
        const calls = result.calls.join('\n')
        expect(result.stdout.match(/ASKED/g)).toHaveLength(1)
        expect(result.stdout).toContain('ASKED: Upgrade OpenSSH to 10.6 and update that setting?')
        expect(calls.indexOf('sshd -t')).toBeLessThan(calls.indexOf('apt-get install'))
        expect(result.stdout).toContain('== conf\nPubkeyAcceptedAlgorithms +ssh-ed25519\nPubkeyAcceptedAlgorithms +ssh-ed25519,ssh-mldsa44-ed25519@openssh.com\n')
        const report = plain(result.stderr)
        expect(report).toContain('⚠ OpenSSH 10.5 only has the experimental post-quantum key type')
        expect(report).toMatch(/• this setting would stop sshd 10\.6 from starting:\n +• \S+sshd_config\.d\/x\.conf:1\n +PubkeyAcceptedAlgorithms/)
        expect(report).toContain('✓ removed ssh-mldsa44-ed25519@openssh.com from x.conf:1')
        expect(report).toContain('✓ upgraded OpenSSH 10.5 → 10.6 (only the OpenSSH packages changed)')
      })

      it('drops a setting that only named the experimental type', () => {
        const result = runPqStep(`SUPPORTED=0${experimental}${setting('HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com')}
bootstrap_step_pq_ssh; ${conf}; echo "== end"`)
        expect(result.stdout).toContain('== conf\n== end')
        expect(result.calls.some(call => call.includes('apt-get install'))).toBe(true)
      })

      it('puts the setting back and keeps OpenSSH when the current sshd rejects the edit', () => {
        const result = runPqStep(`SUPPORTED=0${experimental}${setting('HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com')}
bootstrap_step_pq_ssh; ${conf}`, { failingCalls: ['sshd -t'] })
        expect(result.calls.some(call => call.includes('apt-get'))).toBe(false)
        expect(result.stdout).toContain('== conf\nHostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com\n')
        const report = plain(result.stderr)
        expect(report).toContain('⚠ kept OpenSSH 10.2: sshd 10.2 rejected the edited setting')
        expect(report).toContain('• the setting was restored from its backup')
        expect(report).toContain('✓ kept id_mldsa44_ed25519 (experimental; only for OpenSSH 10.4 or 10.5)')
      })

      it('changes nothing when the upgrade is declined', () => {
        const result = runPqStep(`SUPPORTED=0${experimental}${setting('HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com')}
confirm() { echo "ASKED: $*"; return 1; }
bootstrap_step_pq_ssh; ${conf}`)
        expect(result.calls.join('\n')).not.toMatch(/apt-get|sshd -t|cp /)
        expect(result.stdout).toContain('== conf\nHostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com\n')
        expect(result.stdout).toContain('rerun adaptive_bootstrap to upgrade OpenSSH to 10.6')
      })

      it.each([
        ['a comment', '# HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com', 'x.conf'],
        ['a file sshd does not include', 'HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com', 'x.conf.105']
      ])('upgrades without asking when only %s names the experimental type', (_, line, file) => {
        const result = runPqStep(`SUPPORTED=0${experimental}${setting(line, file)}
bootstrap_step_pq_ssh`)
        expect(result.calls.some(call => call.includes('apt-get install'))).toBe(true)
        expect(result.stdout).not.toContain('ASKED')
      })
    })

  })
})
