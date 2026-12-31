import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { logins } from '../helpers/bootstrap-hosts'
import { isWindows } from '../helpers/platform'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    describe('SSH config after a key change', () => {
      const setup = `
_bootstrap_exec() { recording__bootstrap_exec "$@" || return; [ "$1" != cp ] || "$@"; }
user_key; host_key
echo 'ssh-rsa NEW' > "$HOME/.ssh/id_rsa.pub"
: > "$HOME/.ssh/id_ed25519_old"
mkdir -p "$HOME/.ssh/conf.d"
cat > "$HOME/.ssh/config" <<'CONFIG'
Include conf.d/*
IdentityFile ~/.ssh/id_rsa

Host rsa-only
    HostName a.lan
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
Host curve
  identityfile="%d/.ssh/id_ed25519"
Host both
  IdentityFile ~/.ssh/id_ed25519
  IdentityFile ~/.ssh/id_rsa
Match host done
  IdentityFile ~/.ssh/id_rsa
  IdentityFile ~/.ssh/id_mldsa44_ed25519
Host custom
  IdentityFile ~/.ssh/work_key
CONFIG
chmod 600 "$HOME/.ssh/config"
cp "$HOME/.ssh/config" "$HOME/original"
printf 'Host extra\\n  IdentityFile ~/.ssh/adaptive-rsa-4096/id_rsa\\n' > "$HOME/.ssh/conf.d/extra"
show() { echo "== config"; cat "$HOME/.ssh/config"; echo "== extra"; cat "$HOME/.ssh/conf.d/extra"; echo "== end"; }`

      it('puts the post-quantum key above id_rsa and replaces keys that are gone', () => {
        const result = runPqStep(`${setup}
bootstrap_pq_ssh_config
show
cmp "$HOME/original" "$HOME"/.local/share/adaptive/ssh/config-backups/*/0-config && echo "BACKED UP"
[ -n "$(find "$HOME/.ssh/config" -perm 600)" ] && echo "MODE KEPT" >&2
ls "$HOME/.ssh/conf.d"`)
        expect(result.stdout).not.toContain('ASKED')
        if (!isWindows) expect(result.stderr).toContain('MODE KEPT')
        expect(result.stdout).toContain(`== config
Include conf.d/*
IdentityFile ~/.ssh/id_mldsa44_ed25519
IdentityFile ~/.ssh/id_rsa

Host rsa-only
    HostName a.lan
    IdentityFile ~/.ssh/id_mldsa44_ed25519
    IdentityFile ~/.ssh/id_rsa
    IdentitiesOnly yes
Host curve
  IdentityFile ~/.ssh/id_mldsa44_ed25519
  IdentityFile ~/.ssh/id_rsa
Host both
  IdentityFile ~/.ssh/id_mldsa44_ed25519
  IdentityFile ~/.ssh/id_rsa
Match host done
  IdentityFile ~/.ssh/id_rsa
  IdentityFile ~/.ssh/id_mldsa44_ed25519
Host custom
  IdentityFile ~/.ssh/work_key
== extra
Host extra
  IdentityFile ~/.ssh/id_mldsa44_ed25519
  IdentityFile ~/.ssh/id_rsa
== end
BACKED UP
extra
`)
        const report = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(report).toContain(`✓ IdentityFile id_mldsa44_ed25519 added above id_rsa
        • all hosts (~/.ssh/config)
        • rsa-only (~/.ssh/config)
    ✓ IdentityFile id_ed25519 → id_mldsa44_ed25519, then id_rsa
        • curve (~/.ssh/config)
    ✓ IdentityFile id_ed25519 → id_mldsa44_ed25519
        • both (~/.ssh/config)
    ✓ IdentityFile adaptive-rsa-4096/id_rsa → id_mldsa44_ed25519, then
      id_rsa
        • extra (~/.ssh/conf.d/extra)
        • backup: ~/.local/share/adaptive/ssh/config-backups/`)
        // a key that does not exist is only reported, since it may be on a drive that is unplugged
        expect(report).toContain("⚠ ~/.ssh/config names work_key, which doesn't exist\n        • for hosts: custom")
        expect(result.stdout).toContain('updated ~/.ssh/config: IdentityFile id_ed25519 → id_mldsa44_ed25519 ')
      })

      it('changes nothing once the config uses the new keys', () => {
        const result = runPqStep(`${setup}
bootstrap_pq_ssh_config > /dev/null 2>&1
echo "-- second run" >&2
bootstrap_pq_ssh_config`)
        expect(result.stderr.split('-- second run')[1]).not.toContain('IdentityFile')
      })

      it('only falls back to id_rsa when this OpenSSH lacks post-quantum support', () => {
        const result = runPqStep(`${setup}\nSUPPORTED=0\nbootstrap_pq_ssh_config\nshow`)
        expect(result.stdout).toContain('Host rsa-only\n    HostName a.lan\n    IdentityFile ~/.ssh/id_rsa\n    IdentitiesOnly yes\nHost curve\n  IdentityFile ~/.ssh/id_rsa\nHost both\n  IdentityFile ~/.ssh/id_rsa\nMatch')
      })

      it('keeps a key that is still in place', () => {
        const result = runPqStep(`${setup}
: > "$HOME/.ssh/id_ed25519"
bootstrap_pq_ssh_config
show`)
        expect(result.stdout).toContain('Host curve\n  identityfile="%d/.ssh/id_ed25519"\nHost both\n  IdentityFile ~/.ssh/id_ed25519\n  IdentityFile ~/.ssh/id_mldsa44_ed25519\n  IdentityFile ~/.ssh/id_rsa\n')
      })

      it.skipIf(isWindows)('reports a file it may not edit and leaves it alone', () => {
        const result = runPqStep(`${setup}
chmod 444 "$HOME/.ssh/conf.d/extra"
# root may write any file, so it is given to another user
[ ! -w "$HOME/.ssh/conf.d/extra" ] || chown 65534 "$HOME/.ssh/conf.d/extra"
bootstrap_pq_ssh_config
show`)
        expect(result.stdout).toContain('== extra\nHost extra\n  IdentityFile ~/.ssh/adaptive-rsa-4096/id_rsa\n')
        expect(result.stderr).toMatch(/can't edit ~\/\.ssh\/conf\.d\/extra, which names/)
        expect(result.stderr).toContain('for hosts: extra')
        expect(result.stdout).toContain('change the IdentityFile lines in ~/.ssh/conf.d/extra to ~/.ssh/id_rsa')
      })

      it('removes the lines of an archived key that was deleted', () => {
        const result = runPqStep(`${setup}
printf 'Host old\\n  IdentityFile ~/.ssh/id_ed25519_old\\n  IdentityFile ~/.ssh/id_rsa\\n' >> "$HOME/.ssh/config"
rm "$HOME/.ssh/id_ed25519_old"
bootstrap_pq_ssh_config
show`)
        expect(result.stdout).toContain('Host old\n  IdentityFile ~/.ssh/id_mldsa44_ed25519\n  IdentityFile ~/.ssh/id_rsa\n')
        expect(result.stderr).toMatch(/IdentityFile id_ed25519_old → id_mldsa44_ed25519/)
      })

      it('puts the config back when OpenSSH rejects the result', () => {
        const result = runPqStep(`${setup}
ssh() { ! grep -q mldsa "$HOME/.ssh/conf.d/extra"; }
bootstrap_pq_ssh_config
cmp "$HOME/original" "$HOME/.ssh/config" && grep -q adaptive-rsa-4096 "$HOME/.ssh/conf.d/extra" && echo RESTORED`)
        expect(result.stdout).toContain('RESTORED')
        expect(result.stderr).toContain('ssh rejected the updated config, so the originals were restored')
        expect(result.stdout).toContain("FAILED: couldn't update ~/.ssh/config")
      })

      it('does nothing while the RSA key is still small', () => {
        const result = runPqStep(`${setup}\nBITS=2048\nbootstrap_pq_ssh_config`)
        expect(result.calls).toEqual([])
      })
    })

    describe('Proxmox cluster authorized_keys', () => {
      const node = `
_bootstrap_exec() { recording__bootstrap_exec "$@" || return; [ "$1" != tee ] || "$@"; }
export ADAPTIVE_PVE_DIR="$HOME/pve"
mkdir -p "$HOME/.ssh" "$ADAPTIVE_PVE_DIR/priv"
CLUSTER="$ADAPTIVE_PVE_DIR/priv/authorized_keys"
printf 'ssh-rsa OTHER root@frank\\nssh-rsa NEW root@monster' > "$CLUSTER"
ln -s "$CLUSTER" "$HOME/.ssh/authorized_keys"
echo 'ssh-rsa NEW root@renamed' > "$HOME/.ssh/id_rsa.pub"
echo 'ssh-mldsa44-ed25519 PQ root@monster' > "$HOME/.ssh/id_mldsa44_ed25519.pub"; : > "$HOME/.ssh/id_mldsa44_ed25519"`

      it('appends the keys the shared file lacks and leaves the rest alone', () => {
        const result = runPqStep(`${node}\nbootstrap_pq_ssh_proxmox\necho "== keys"; cat "$CLUSTER"`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(result.stdout).toContain('ASKED: Add them, leaving the existing keys as they are?')
        expect(plain).toMatch(/Proxmox cluster · \S+\/pve\/priv\/authorized_keys/)
        // the RSA key is already there under another comment
        expect(plain).toContain("this node's new keys aren't in it yet\n        • id_mldsa44_ed25519.pub\n")
        expect(plain).toContain("✓ added, so every node now accepts this node's new keys")
        expect(result.stdout).toContain("== keys\nssh-rsa OTHER root@frank\nssh-rsa NEW root@monster\nssh-mldsa44-ed25519 PQ root@monster\nINSTALLED: added id_mldsa44_ed25519.pub to the Proxmox cluster's authorized_keys\n")
        expect(result.calls).toEqual([expect.stringMatching(/^tee -a \S+\/pve\/priv\/authorized_keys$/)])
      })

      it('also registers a replaced RSA 4096 key', () => {
        const result = runPqStep(`${node}\necho 'ssh-rsa NEWER root@monster' > "$HOME/.ssh/id_rsa.pub"\nbootstrap_pq_ssh_proxmox\ncat "$CLUSTER"`)
        expect(result.stdout).toContain('ssh-rsa NEW root@monster\nssh-mldsa44-ed25519 PQ root@monster\nssh-rsa NEWER root@monster\n')
      })

      it('asks nothing once the keys are listed', () => {
        const result = runPqStep(`${node}\nbootstrap_pq_ssh_proxmox > /dev/null 2>&1\necho "-- second run"\nbootstrap_pq_ssh_proxmox`)
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
        expect(result.stderr).toContain("this node's keys are already in it")
      })

      it.each([
        ['a small RSA key', 'BITS=2048', 'ssh-rsa NEWER'],
        ['a post-quantum key this OpenSSH cannot use', 'SUPPORTED=0', 'mldsa']
      ])('does not register %s', (_, setup, absent) => {
        const result = runPqStep(`${node}\necho 'ssh-rsa NEWER root@monster' > "$HOME/.ssh/id_rsa.pub"\n${setup}\nbootstrap_pq_ssh_proxmox\ncat "$CLUSTER"`)
        expect(result.stdout.split('ASKED')[1]).not.toContain(absent)
      })

      it('says how to add them later when declined', () => {
        const result = runPqStep(`${node}\nconfirm() { return 1; }\nbootstrap_pq_ssh_proxmox`)
        expect(result.calls).toEqual([])
        expect(result.stderr).toContain('declined: rerun adaptive_bootstrap to add them')
      })

      it('reports a cluster file that cannot be written', () => {
        const result = runPqStep(`${node}\n_bootstrap_exec() { return 1; }\nbootstrap_pq_ssh_proxmox`)
        expect(result.stderr).toContain("couldn't write to it: the cluster has no quorum, so it's read-only")
        expect(result.stdout).toContain("FAILED: couldn't add keys to the Proxmox cluster's authorized_keys")
        expect(result.stdout).toContain('TODO: rerun adaptive_bootstrap once the cluster has quorum')
      })

      it('does nothing where authorized_keys is not the cluster file', () => {
        const result = runPqStep(`${node}\nrm "$HOME/.ssh/authorized_keys"; cp "$CLUSTER" "$HOME/.ssh/authorized_keys"\nbootstrap_pq_ssh_proxmox`)
        expect(result.stdout).not.toContain('ASKED')
      })

      it('runs before the authorized_keys report in step 10', () => {
        const result = runPqStep(`${node}\n: > "$HOME/.ssh/id_rsa"; host_key; bootstrap_step_pq_ssh`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain.indexOf('Proxmox cluster')).toBeGreaterThan(-1)
        expect(plain.indexOf('Proxmox cluster')).toBeLessThan(plain.indexOf('Incoming'))
        expect(plain).toContain("added, so every node now accepts this node's new keys")
      })
    })

    describe('authorized_keys', () => {
      // RSA public keys of 4096 and 3072 bits encode to 716 and 544 characters
      const rsa4096 = 'A'.repeat(716)
      const rsa3072 = 'B'.repeat(544)
      const keys = `
mkdir -p "$HOME/.ssh"
cat > "$HOME/.ssh/authorized_keys" <<'KEYS'
# ssh-rsa AAAA a comment
ssh-rsa ${rsa4096} root@frank

ssh-ed25519 BBBB ken@shazam
ssh-rsa ${rsa4096} ken@shazam
ssh-rsa ${rsa4096} ken@shazam
no-pty ssh-rsa ${rsa4096} root@tower
ssh-rsa ${rsa3072} ken@imac
ssh-rsa ${rsa4096} ken@imac
ssh-mldsa44-ed25519 DDDD ken@laptop
ssh-ed25519 EEEE ken@laptop
command="ssh-rsa x",no-pty ecdsa-sha2-nistp256 FFFF deploy key
ssh-ed25519 GGGG
KEYS`

      it('counts each login by its strongest key and lists the older ones', () => {
        const result = runPqStep(`${keys}\nbootstrap_pq_ssh_authorized_keys`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain(`Incoming · ~/.ssh/authorized_keys · 7 logins
    ✓ 1  post-quantum (1 still lists an older key too)
    ✓ 4  RSA 4096 (2 still list an older key too)
        • root@frank, ken@shazam, root@tower, ken@imac
    ✗ 2  older
        • deploy key  ECDSA (limited to one command)
        • line 13     Ed25519 (no comment)
        → to move the older logins, run this on each of their machines:
            • ssh-copy-id -i ~/.ssh/id_rsa.pub `)
        expect(result.stdout).toContain('TODO: move the older logins in ~/.ssh/authorized_keys to RSA 4096 or post-quantum keys')
      })

      it('reads the size of RSA keys and lists hardware keys and certificate authorities apart', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"
{
  echo 'ssh-rsa ${rsa3072} ken@imac'
  echo 'sk-ssh-ed25519@openssh.com HHHH ken@yubikey'
  echo 'cert-authority ssh-rsa ${rsa4096} ops-ca'
} > "$HOME/.ssh/authorized_keys"
bootstrap_pq_ssh_authorized_keys`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain('· 2 logins\n    ⚠ 0  post-quantum\n')
        expect(plain).toContain('✓ 1  hardware key (security keys, not post-quantum)\n        • ken@yubikey  security key, Ed25519\n')
        expect(plain).toContain('✗ 1  older\n        • ken@imac     RSA 3072\n')
        expect(plain).toContain('• trusts certificates from 1 authority: ops-ca')
      })

      it('leaves no follow-up when every login has at least the fallback', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-rsa ${rsa4096} root@frank' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('✓ 1  RSA 4096\n        • root@frank\n')
        expect(result.stdout).toContain('TODO: \n')
      })

      it('follows quoted, unquoted and glob includes', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh/my hosts" "$HOME/.ssh/conf.d"
touch "$HOME/.ssh/my hosts/a" "$HOME/.ssh/my hosts/b" "$HOME/.ssh/conf.d/c" "$HOME/.ssh/plain" "$HOME/.ssh/last"
printf 'Include "~/.ssh/my hosts/*" conf.d/* "%s"\\nInclude = last\\nInclude "unterminated\\n' "$HOME/.ssh/plain" > "$HOME/.ssh/config"
_pq_ssh_config_files | sed "s|$HOME/.ssh/||"`)
        expect(result.stdout).toContain('config\nmy hosts/a\nmy hosts/b\nconf.d/c\nplain\nlast\n')
      })

      it('does not count an experimental post-quantum key', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-mldsa44-ed25519@openssh.com DDDD ken@laptop' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toMatch(/ken@laptop +post-quantum \(experimental\)/)
        expect(result.stdout).toContain('TODO: move the older logins')
      })

      it('only counts the logins when every one has a post-quantum key', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-mldsa44-ed25519 DDDD ken@laptop' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '').trim()).toBe('Incoming · ~/.ssh/authorized_keys · 1 logins\n    ✓ 1  post-quantum')
        expect(result.stdout).toContain('TODO: \n')
      })

      it('counts the logins by their strongest kind of key', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"
{
  echo 'ssh-ed25519 AAAA ken@laptop'
  echo 'ssh-mldsa44-ed25519 DDDD ken@laptop'
  echo "ssh-rsa $(printf 'A%.0s' $(seq 716)) root@pve"
  echo 'ssh-ed25519 BBBB build@ci'
  echo 'ecdsa-sha2-nistp256 CCCC rex@ipad'
} > "$HOME/.ssh/authorized_keys"
bootstrap_pq_ssh_authorized_keys`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain('✓ 1  post-quantum (1 still lists an older key too)\n    ✓ 1  RSA 4096\n')
        expect(plain).toContain('✗ 2  older\n        • build@ci    Ed25519\n        • rex@ipad    ECDSA\n')
      })

      it('says when the file is missing', () => {
        const result = runPqStep('bootstrap_pq_ssh_authorized_keys')
        expect(result.stderr).toContain('no keys, so nobody logs in here with a key')
        expect(result.stdout).toContain('TODO: \n')
      })

      it('is reported as part of step 10', () => {
        const result = runPqStep(`${keys}\nuser_key; host_key; bootstrap_step_pq_ssh`)
        expect(result.stdout).toContain('move the older logins in ~/.ssh/authorized_keys')
      })
    })

    describe('older OpenSSH outside PATH', () => {
      const setup = `
mkdir -p "$HOME/old dir" "$HOME/new"
printf '#!/bin/sh\\necho ssh-ed25519\\n' > "$HOME/old dir/ssh"
printf '#!/bin/sh\\necho ssh-mldsa44-ed25519\\n' > "$HOME/new/ssh"
chmod +x "$HOME/old dir/ssh" "$HOME/new/ssh"`

      it.each([
        ['git config pointing at an old ssh', `git config --global core.sshCommand '"'"$HOME/old dir/ssh"'" -v'`, 'core.sshCommand'],
        ['GIT_SSH_COMMAND pointing at an old ssh', 'export GIT_SSH_COMMAND="$HOME/new/ssh"; git config --global core.sshCommand "\'$HOME/old dir/ssh\'"', null],
        ['GIT_SSH pointing at an old ssh', 'export GIT_SSH="$HOME/old dir/ssh"', 'GIT_SSH'],
        ['git config pointing at a new ssh', 'git config --global core.sshCommand "$HOME/new/ssh -v"', null],
        ['git config naming ssh on PATH', 'git config --global core.sshCommand "ssh -v"', null]
      ])('checks %s', (_, script, setting) => {
        const result = runPqStep(`${setup}; ${script}; bootstrap_pq_ssh_side_channels`, { commands: ['git'] })
        if (setting) {
          expect(result.stdout).toContain(`TODO: point ${setting} at an ssh with post-quantum keys`)
          expect(result.stderr).toMatch(/which\s+has\s+no\s+post-quantum\s+keys/)
        } else {
          expect(result.stdout).toContain('TODO: \n')
        }
      })

      it.each([
        ['Apple\'s agent with an old /usr/bin', '/private/tmp/com.apple.launchd.x/Listeners', 1, true],
        ['Apple\'s agent once /usr/bin supports the keys', '/private/tmp/com.apple.launchd.x/Listeners', 0, false],
        ['another agent', '/Users/me/.ssh/agent.sock', 1, false]
      ])('checks the macOS ssh-agent: %s', (_, sock, applePq, warns) => {
        const result = runPqStep(`
eval "real_$(declare -f _pq_ssh_dir_supported)"
_pq_ssh_dir_supported() { [ "$1" != /usr/bin ] || return ${applePq === 0 ? 0 : 1}; real__pq_ssh_dir_supported "$1"; }
export SSH_AUTH_SOCK='${sock}'
bootstrap_pq_ssh_side_channels`, { host: 'mac' })
        expect(result.stdout.includes('start the newer agent at login')).toBe(warns)
        expect(result.stderr.includes("macOS starts Apple's ssh-agent, which can't hold post-quantum keys")).toBe(warns)
      })
    })
  })
})
