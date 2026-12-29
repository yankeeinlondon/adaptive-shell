import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { hosts, logins } from '../helpers/bootstrap-hosts'
import { isWindows } from '../helpers/platform'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    it('reports that everything is enabled without asking', () => {
      const result = runPqStep('user_key; host_key; bootstrap_step_pq_ssh')
      expect(result.stderr).toContain('already enabled')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([])
    })

    it('changes nothing when declined, and defaults to yes', () => {
      const result = runPqStep('confirm() { echo "ASKED: $#"; return 1; }; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.stdout).toContain('ASKED: 1\n')
      expect(result.calls).toEqual([])
    })

    it('creates both keys and reloads the server when OpenSSH is new enough', () => {
      const result = runPqStep('bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([
        'sudo ssh-keygen -A',
        'sudo /usr/sbin/sshd -T',
        'sudo systemctl reload-or-restart ssh.service',
        expect.stringMatching(/^ssh-keygen -t mldsa44-ed25519 -f \S+\/\.ssh\/id_mldsa44_ed25519$/)
      ])
      expect(result.stdout).toContain('FAILED: \n')
      expect(result.stdout).toContain('id_mldsa44_ed25519.pub to the hosts')
    })

    it('only creates a user key on a host without a server', () => {
      const result = runPqStep('_pq_ssh_sshd() { return 1; }; bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([expect.stringContaining('ssh-keygen -t mldsa44-ed25519')])
    })

    describe('experimental keys from OpenSSH 10.4 and 10.5', () => {
      const experimental = `
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$*" in
    *'sshd -T') printf '%s\\n' "$SETTINGS" ;;
    *'apt-get install'*) [ -n "\${STILL_OLD:-}" ] || SUPPORTED=1 ;;
    'sudo mv '*) shift; "$@" ;;
    'mv '*) "$@" ;;
    'sudo ssh-keygen -A') echo 'ssh-mldsa44-ed25519 NEW' | tee "$ADAPTIVE_SSH_DIR/ssh_host_mldsa44_ed25519_key" > "$ADAPTIVE_SSH_DIR/ssh_host_mldsa44_ed25519_key.pub" ;;
    'ssh-keygen -t mldsa44-ed25519'*) echo new > "\${!#}"; echo 'ssh-mldsa44-ed25519 NEW' > "\${!#}.pub" ;;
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
      })

      it('replaces the keys when OpenSSH was already upgraded', () => {
        const result = runPqStep(`${experimental}${show}`)
        expect(result.calls.join('\n')).not.toContain('apt-get')
        expect(result.stdout).toContain('id_mldsa44_ed25519.pub=ssh-mldsa44-ed25519 NEW')
      })

      it('keeps the keys when no new enough OpenSSH is available', () => {
        const result = runPqStep(`STILL_OLD=1; SUPPORTED=0${experimental}${show}`)
        expect(result.calls.join('\n')).not.toMatch(/mv |ssh-keygen/)
        expect(result.stdout).toContain('id_mldsa44_ed25519.pub=ssh-mldsa44-ed25519@openssh.com OLD')
        expect(result.stdout).toContain('TODO: rerun adaptive_bootstrap for post-quantum SSH once')
      })

      it('keeps the host key of a server older than the client', () => {
        const result = runPqStep(`${experimental}
SETTINGS='PubkeyAcceptedAlgorithms ssh-ed25519,ssh-mldsa44-ed25519@openssh.com'${show}`)
        expect(result.calls.join('\n')).not.toMatch(/sudo mv|systemctl/)
        expect(result.stdout).toContain('ssh_host_mldsa44_ed25519_key.pub=ssh-mldsa44-ed25519@openssh.com OLD')
        expect(result.stdout).toContain('FAILED: post-quantum SSH host key')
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
          expect(result.stderr).toContain('already enabled')
          expect(result.calls).toEqual([])
        })

        it.skipIf(isWindows)('asks for a host key when it names only others', () => {
          const result = runPqStep(`${experimental}${service('-h $HOME/etc-ssh/rsa')}
bootstrap_step_pq_ssh`)
          expect(result.calls).toEqual([])
          expect(result.stdout).toContain('TODO: add an ssh-mldsa44-ed25519 host key to the -h options')
        })

        it.skipIf(isWindows)('checks the settings that the service uses', () => {
          const result = runPqStep(`${experimental}${service('-f /etc/custom_config')}
rm "$ADAPTIVE_SSH_DIR"/ssh_host_*
bootstrap_step_pq_ssh`)
          expect(result.calls.join('\n')).toMatch(/sudo \S+\/opt\/sbin\/sshd -T -f \/etc\/custom_config/)
        })
      })

      it.each([
        ['stops', 'HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com', 'x.conf', false],
        ['ignores a comment', '# HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com', 'x.conf', true],
        ['ignores an inactive file', 'HostKeyAlgorithms ^ssh-mldsa44-ed25519@openssh.com', 'x.conf.105', true]
      ])('%s when sshd settings name the experimental type', (_, line, file, upgrades) => {
        const result = runPqStep(`SUPPORTED=0${experimental}
mkdir "$ADAPTIVE_SSH_DIR/sshd_config.d"; echo '${line}' > "$ADAPTIVE_SSH_DIR/sshd_config.d/${file}"
bootstrap_step_pq_ssh`)
        expect(result.calls.some(call => call.includes('apt-get install'))).toBe(upgrades)
        expect(result.stdout.includes('TODO: remove ssh-mldsa44-ed25519@openssh.com')).toBe(!upgrades)
      })
    })

    it('upgrades from backports on Debian 13', () => {
      const result = runPqStep('trixie; user_key; host_key; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls).toEqual([
        expect.stringMatching(/^sudo tee \S+\/adaptive-trixie-backports\.sources$/),
        'sudo apt-get update',
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove -o Dpkg::Options::=--force-confold -t trixie-backports openssh-client openssh-server',
        'sudo /usr/sbin/sshd -T',
        'sudo systemctl reload-or-restart ssh.service'
      ])
      expect(result.stdout).toContain('INSTALLED: OpenSSH upgrade')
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

    it('stops before creating keys when the upgrade is still too old', () => {
      const result = runPqStep('STILL_OLD=1; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.calls.join('\n')).not.toContain('ssh-keygen')
      expect(result.stdout).toContain('FAILED: \n')
    })

    it('still registers the RSA key on hosts when OpenSSH 10.6 is not packaged', () => {
      const result = runPqStep(`${hosts}
eval "remote_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { if [ "$1" = ssh ]; then remote__bootstrap_exec "$@"; else recording__bootstrap_exec "$@"; fi; }
SUPPORTED=0
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_step_pq_ssh; echo "CODE: $?"
show home`)
      expect(result.stdout).toContain('CODE: 0\n== home\nssh-rsa OLD\nssh-rsa NEW\n')
      expect(result.stdout).toContain('FAILED: \n')
      expect(result.stdout).toContain('once this host')
    })

    it('reports a failed OpenSSH install', () => {
      const result = runPqStep('SUPPORTED=0; bootstrap_step_pq_ssh', { failingCalls: ['apt-get install'] })
      expect(result.calls.join('\n')).not.toContain('ssh-keygen')
      expect(result.stdout).toContain('FAILED: post-quantum SSH\n')
    })

    it('leaves a follow-up where OpenSSH cannot be upgraded safely', () => {
      const result = runPqStep('host_pkg_manager() { echo pacman; }; SUPPORTED=0; bootstrap_step_pq_ssh')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stdout).toContain('TODO: upgrade OpenSSH')
      expect(result.calls).toEqual([])
    })

    it('creates both the post-quantum and the RSA 4096 key', () => {
      const result = runPqStep('host_key; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.calls).toEqual([
        expect.stringMatching(/^ssh-keygen -t rsa -b 4096 -f \S+\/\.ssh\/id_rsa$/),
        expect.stringMatching(/^ssh-keygen -t mldsa44-ed25519 -f \S+\/id_mldsa44_ed25519$/)
      ])
      expect(result.stdout).toContain('INSTALLED: RSA 4096 SSH key post-quantum SSH key')
    })

    it('offers the RSA key when only it is missing', () => {
      const result = runPqStep('user_key; host_key; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.stdout).toContain('ASKED')
      expect(result.calls).toEqual([expect.stringContaining('-t rsa -b 4096')])
    })

    /** Renames, removals and key generation really happen inside the temporary home. */
    const realKeys = `
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  case "$1" in
    chmod|mv|rm|rmdir) "$@" ;;
    ssh-keygen)
      [ -z "\${KEYGEN_FAILS:-}" ] || return 1
      echo new > "\${!#}"
      echo 'ssh-rsa NEW comment' > "\${!#}.pub"
      ;;
  esac
}
user_key; host_key
_ssh_key_bits() { if [ "$(cat "$1" 2> /dev/null)" = old ]; then echo 2048; else echo 4096; fi; }`
    const smallRsaKey = `${realKeys}
echo old | tee "$HOME/.ssh/id_rsa" "$HOME/.ssh/id_rsa-cert.pub" > "$HOME/.ssh/id_rsa.pub"`
    const showKeys = `
bootstrap_step_pq_ssh
cd "$HOME/.ssh"
for f in id_rsa id_rsa.pub id_rsa-cert.pub id_rsa_old id_rsa_old.pub id_rsa_old-cert.pub id_rsa_old2 \
  id_ed25519 id_ed25519.pub id_ed25519_old id_ed25519_old.pub id_ecdsa id_ecdsa_old adaptive-rsa-4096; do
  if [ -d "$f" ]; then echo "$f=DIR"; elif [ -e "$f" ]; then echo "$f=$(cat "$f")"; fi
done`

    it('archives a smaller id_rsa with its public key and certificate, then creates the RSA 4096 key', () => {
      const result = runPqStep(`${smallRsaKey}${showKeys}`)
      expect(result.stderr).toMatch(/id_rsa\S* → id_rsa_old/)
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa NEW comment\nid_rsa_old=old\nid_rsa_old.pub=old\nid_rsa_old-cert.pub=old\n')
      expect(result.stdout).toContain('INSTALLED: RSA 4096 SSH key id_rsa archived as id_rsa_old\n')
      expect(result.stdout).toContain("use 'ssh -i ~/.ssh/<key>_old' for hosts that only know an archived key")
    })

    it('never overwrites a key archived earlier', () => {
      const result = runPqStep(`${smallRsaKey}; echo older > "$HOME/.ssh/id_rsa_old"${showKeys}`)
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa NEW comment\nid_rsa_old=older\nid_rsa_old2=old\n')
    })

    it('restores id_rsa when the new key cannot be created', () => {
      const result = runPqStep(`${smallRsaKey}; KEYGEN_FAILS=1${showKeys}`)
      expect(result.stdout).toContain('id_rsa=old\nid_rsa.pub=old\nid_rsa-cert.pub=old\nINSTALLED')
      expect(result.stdout).toContain('FAILED: RSA 4096 SSH key')
      expect(result.stdout).not.toContain('<key>_old')
    })

    it('keeps a smaller id_rsa when declined', () => {
      const result = runPqStep(`${smallRsaKey}; confirm() { return 1; }${showKeys}`)
      expect(result.stdout).toContain('id_rsa=old\nid_rsa.pub=old\nid_rsa-cert.pub=old\nINSTALLED')
      expect(result.calls).toEqual([])
    })

    const curveKeys = `
echo new > "$HOME/.ssh/id_rsa"
echo curve | tee "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_ed25519.pub" > "$HOME/.ssh/id_ecdsa"`

    it('archives the elliptic-curve keys that the post-quantum key replaces', () => {
      const result = runPqStep(`${realKeys}${curveKeys}${showKeys}`)
      expect(result.stdout).toContain('ASKED: Archive the SSH keys that your post-quantum key replaces?')
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa USER\nid_ed25519_old=curve\nid_ed25519_old.pub=curve\nid_ecdsa_old=curve\n')
      expect(result.stdout).toContain('INSTALLED: id_ecdsa archived as id_ecdsa_old id_ed25519 archived as id_ed25519_old\n')
    })

    it('replaces the elliptic-curve keys with the RSA 4096 key when OpenSSH 10.6 is not packaged', () => {
      const result = runPqStep(`${realKeys}${curveKeys}; SUPPORTED=0${showKeys}`)
      expect(result.calls.join('\n')).toContain('apt-get install')
      expect(result.calls.join('\n')).not.toContain('mldsa44')
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa USER\nid_ed25519_old=curve\nid_ed25519_old.pub=curve\nid_ecdsa_old=curve\n')
      expect(result.stdout).toContain('FAILED: \n')
      expect(result.stdout).toContain('once this host')
    })

    it('offers the RSA 4096 key in place of the elliptic-curve keys where OpenSSH cannot be upgraded', () => {
      const result = runPqStep(`${realKeys}${curveKeys}; host_pkg_manager() { echo pacman; }; SUPPORTED=0${showKeys}`)
      expect(result.stdout).toContain('ASKED: Use an RSA 4096 key in place of your elliptic-curve keys')
      expect(result.calls.join('\n')).not.toMatch(/apt-get|ssh-keygen/)
      expect(result.stdout).toContain('id_ed25519_old=curve\nid_ed25519_old.pub=curve\nid_ecdsa_old=curve\n')
      expect(result.stdout).toContain('TODO: upgrade OpenSSH')
    })

    it('creates the RSA 4096 key where OpenSSH cannot be upgraded', () => {
      const result = runPqStep('host_pkg_manager() { echo pacman; }; SUPPORTED=0; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.stdout).toContain('ASKED: Create an RSA 4096 key until post-quantum keys are available?')
      expect(result.calls).toEqual([expect.stringContaining('-t rsa -b 4096')])
    })

    it('keeps the elliptic-curve keys until a post-quantum or RSA 4096 key exists', () => {
      const result = runPqStep(`${realKeys}${curveKeys}
rm "$HOME/.ssh/id_rsa" "$HOME/.ssh/id_rsa.pub" "$HOME/.ssh/id_mldsa44_ed25519"
KEYGEN_FAILS=1${showKeys}`)
      expect(result.stderr).toContain('keeping the elliptic-curve keys')
      expect(result.stdout).toContain('id_ed25519=curve\nid_ed25519.pub=curve\nid_ecdsa=curve\n')
    })

    it('removes the RSA key staged by an earlier bootstrap', () => {
      const result = runPqStep(`${realKeys}
echo new > "$HOME/.ssh/id_rsa"
mkdir "$HOME/.ssh/adaptive-rsa-4096"
touch "$HOME/.ssh/adaptive-rsa-4096/id_rsa" "$HOME/.ssh/adaptive-rsa-4096/id_rsa.pub" "$HOME/.ssh/adaptive-rsa-4096/verified"
chmod 400 "$HOME/.ssh/adaptive-rsa-4096/id_rsa"${showKeys}`)
      expect(result.stdout).toContain('ASKED: Remove the staged RSA key?')
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa USER\nINSTALLED')
      expect(result.stdout).toContain('FAILED: \n')
    })

    it('leaves a staging directory that holds anything else', () => {
      const result = runPqStep(`${realKeys}
echo new > "$HOME/.ssh/id_rsa"
mkdir "$HOME/.ssh/adaptive-rsa-4096"
touch "$HOME/.ssh/adaptive-rsa-4096/notes"${showKeys} 2> /dev/null`)
      expect(result.stdout).toContain('adaptive-rsa-4096=DIR')
      expect(result.stdout).toContain('FAILED: staged RSA key removal')
    })

    it('still creates the RSA key when the OpenSSH upgrade fails', () => {
      const result = runPqStep('SUPPORTED=0; bootstrap_step_pq_ssh', { rsa: false, failingCalls: ['apt-get install'] })
      expect(result.calls.filter(call => call.startsWith('ssh-keygen'))).toEqual([expect.stringContaining('-t rsa -b 4096')])
      expect(result.stdout).toContain('FAILED: post-quantum SSH\n')
    })

    describe('file permissions', () => {
      const setup = `
_bootstrap_exec() { [ "$1" != chmod ] || "$@"; }
user_key; host_key
cd "$HOME/.ssh"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\\n' | tee id_rsa id_rsa_old > id_mldsa44_ed25519
echo 'ssh-rsa AAAA' > id_rsa.pub
echo 'Host *' > config
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\\n' > "$HOME/linked"
ln -s "$HOME/linked" id_link
chmod 600 id_* config`
      const show = `
for f in *; do [ -n "$(find "$f" -perm 400)" ] && echo "400: $f"; done
[ -z "$(find "$HOME/linked" -perm 400)" ] && echo "linked target untouched"`

      const protectedKeys = '400: id_mldsa44_ed25519\n400: id_rsa\n400: id_rsa_old\nlinked target untouched\n'

      it('leaves modes alone on Windows, where Git Bash cannot store them', () => {
        const result = runPqStep(`${setup}; bootstrap_step_pq_ssh`, { host: 'windows' })
        expect(result.stderr).not.toContain('mode 400')
        expect(result.stdout).not.toContain('SSH file permissions')
      })

      it.skipIf(isWindows)('protects private keys and nothing else', () => {
        const result = runPqStep(`${setup}; bootstrap_step_pq_ssh${show}`)
        expect(result.stdout).toContain(protectedKeys)
        expect(result.stderr).toContain('mode 400')
      })

      it.skipIf(isWindows)('also protects keys after setup makes changes', () => {
        const result = runPqStep(`${setup}; rm -f "$ADAPTIVE_SSH_DIR"/*; bootstrap_step_pq_ssh${show}`)
        expect(result.stdout).toContain('ASKED')
        expect(result.stdout).toContain(protectedKeys)
      })

      it.skipIf(isWindows)('says nothing when they are already protected', () => {
        const result = runPqStep(`${setup}; chmod 400 id_rsa id_rsa_old id_mldsa44_ed25519; bootstrap_step_pq_ssh`)
        expect(result.stderr).not.toContain('mode 400')
      })

      it.skipIf(isWindows)('protects files even when setup is declined', () => {
        const result = runPqStep(`${setup}; rm id_rsa; confirm() { return 1; }; bootstrap_step_pq_ssh${show}`)
        expect(result.stdout).toContain('400: id_mldsa44_ed25519\n')
      })

      it.skipIf(isWindows)('sets the config, its includes and the key lists to 600', () => {
        const result = runPqStep(`${setup}
mkdir conf.d
printf 'Include conf.d/*\\nInclude %s\\n' "$HOME/outside" > config
touch conf.d/work authorized_keys known_hosts notes "$HOME/outside" "$HOME/shared"
ln -s "$HOME/shared" authorized_keys2
chmod 664 config conf.d/work authorized_keys notes id_rsa.pub "$HOME/outside" "$HOME/shared"
chmod 400 known_hosts
_ssh_protect_files
find . "$HOME/outside" "$HOME/shared" -type f -perm 600 | sort | sed 's/^/600: /'
find . "$HOME/outside" "$HOME/shared" -type f -perm 664 | sed "s|$HOME/||;s/^/664: /" | sort
_ssh_protect_files`)
        expect(result.stdout).toContain('600: ./authorized_keys\n600: ./conf.d/work\n600: ./config\n600: ./id_mldsa44_ed25519.pub\n664: ./id_rsa.pub\n664: ./notes\n664: outside\n664: shared\n')
        expect(result.stderr.match(/mode 600/g)).toHaveLength(1)
      })

      it.skipIf(isWindows)('repairs a config that ssh rejects before reading it', () => {
        const result = runPqStep(`${setup}
chmod 666 config
ssh() { [ -z "$(find "$HOME/.ssh/config" -perm 666)" ] || { echo 'Bad owner or permissions' >&2; return 255; }; }
bootstrap_step_pq_ssh`)
        expect(result.stderr).not.toContain('Bad owner')
        expect(result.stdout).toContain('FAILED: \n')
      })
    })

    it('reports an unreadable key as 0 bits', () => {
      const result = runPqStep('real__ssh_key_bits "$HOME/nope"')
      expect(result.stdout).toMatch(/^0\n/)
    })

    it('leaves a follow-up for an older Windows client', () => {
      const result = runPqStep('SUPPORTED=0; bootstrap_step_pq_ssh', { host: 'windows' })
      expect(result.stderr).toContain('install a current Git for Windows')
      expect(result.stdout).toContain('TODO: upgrade OpenSSH')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([])
    })

    it('creates outgoing post-quantum and RSA keys on Windows without touching the server', () => {
      const result = runPqStep('bootstrap_step_pq_ssh', { host: 'windows', rsa: false })
      expect(result.calls).toEqual([
        expect.stringMatching(/^ssh-keygen -t rsa -b 4096 -f \S+\/\.ssh\/id_rsa$/),
        expect.stringMatching(/^ssh-keygen -t mldsa44-ed25519 -f \S+\/id_mldsa44_ed25519$/)
      ])
      expect(result.stdout).toContain('INSTALLED: RSA 4096 SSH key post-quantum SSH key')
    })

    it('names other systems it does not support', () => {
      const result = runPqStep('is_linux() { return 1; }; os() { echo freebsd; }; bootstrap_step_pq_ssh')
      expect(result.stderr).toContain('freebsd')
      expect(result.calls).toEqual([])
    })

    const mac = `
eval "$(sed -n '/^function _pq_ssh_sshd()/,/^}/p' "$ADAPTIVE_SHELL/utils/bootstrap-ssh.sh")"
host_pkg_manager() { echo brew; }
SUPPORTED=0
pm_install() { _bootstrap_exec "$@" && SUPPORTED=1; }
mkdir -p "$HOME/.ssh"`

    it('sets up outgoing logins on macOS without touching its server', () => {
      const result = runPqStep(`${mac}; bootstrap_step_pq_ssh`, { host: 'mac' })
      expect(result.calls).toEqual(['brew openssh', expect.stringContaining('ssh-keygen -t mldsa44-ed25519')])
      expect(result.stderr).toContain('accepting logins is not yet implemented on macOS')
      expect(result.stdout).not.toContain('UseKeychain')
    })

    it('reports how to handle UseKeychain rejected by the upgraded client', () => {
      const result = runPqStep(`${mac}
ssh() {
  [ "$SUPPORTED" -eq 0 ] && return 0
  echo "/example/config: line 1: Bad configuration option: usekeychain" >&2
  return 255
}
bootstrap_step_pq_ssh`, { host: 'mac' })
      expect(result.stdout).toContain('IgnoreUnknown UseKeychain')
      expect(result.calls).toEqual(['brew openssh'])
    })

    it('reports malformed included configuration before changing SSH', () => {
      const result = runPqStep(`
printf 'Include "%s"\\n' "$HOME/.ssh/extra.conf" > "$HOME/.ssh/config"
echo 'ssh-mldsa44-ed25519 AAAA' > "$HOME/.ssh/extra.conf"
ssh() { command ssh -F "$HOME/.ssh/config" "$@"; }
_bootstrap_exec() { if [ "$1" = chmod ]; then "$@"; else recording__bootstrap_exec "$@"; fi; }
bootstrap_step_pq_ssh`)
      expect(result.stderr).toMatch(/extra\.conf: line 1: Bad configuration option: ssh-mldsa44-ed25519/)
      expect(result.stdout).toContain('FAILED: SSH client configuration')
      expect(result.stdout).not.toContain('ASKED:')
      expect(result.calls).toEqual([])
    })

    it('does not reload a server that rejects its configuration', () => {
      const result = runPqStep('user_key; bootstrap_step_pq_ssh', { failingCalls: ['sshd -T'] })
      expect(result.calls.join('\n')).not.toContain('systemctl')
      expect(result.stdout).toContain('FAILED: post-quantum SSH host key')
    })

    it('reports an sshd_config that excludes the keys', () => {
      const result = runPqStep("user_key; SETTINGS='PubkeyAcceptedAlgorithms ssh-ed25519'; bootstrap_step_pq_ssh")
      expect(result.calls.join('\n')).not.toContain('systemctl')
      expect(result.stdout).toContain('TODO: allow ssh-mldsa44-ed25519 in sshd_config')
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
