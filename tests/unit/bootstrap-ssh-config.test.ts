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
        expect(result.stdout).toContain('ASKED: Update their IdentityFile lines to use your new keys?')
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
        expect(result.stdout).toContain('INSTALLED: SSH config updated for the new keys')
      })

      it('asks nothing once the config uses the new keys', () => {
        const result = runPqStep(`${setup}
bootstrap_pq_ssh_config > /dev/null 2>&1
echo "-- second run"
bootstrap_pq_ssh_config`)
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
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

      it('changes nothing when declined', () => {
        const result = runPqStep(`${setup}
confirm() { return 1; }
bootstrap_pq_ssh_config
cmp "$HOME/original" "$HOME/.ssh/config" && echo UNCHANGED`)
        expect(result.calls).toEqual([])
        expect(result.stdout).toContain('UNCHANGED')
        expect(result.stdout).toContain('TODO: point the IdentityFile lines in your SSH config at your new keys')
      })

      it('puts the config back when OpenSSH rejects the result', () => {
        const result = runPqStep(`${setup}
ssh() { ! grep -q mldsa "$HOME/.ssh/conf.d/extra"; }
bootstrap_pq_ssh_config
cmp "$HOME/original" "$HOME/.ssh/config" && grep -q adaptive-rsa-4096 "$HOME/.ssh/conf.d/extra" && echo RESTORED`)
        expect(result.stdout).toContain('RESTORED')
        expect(result.stdout).toContain('FAILED: SSH client configuration SSH config update')
      })

      it('does nothing while the RSA key is still small', () => {
        const result = runPqStep(`${setup}\nBITS=2048\nbootstrap_pq_ssh_config`)
        expect(result.stdout).not.toContain('ASKED')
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
        expect(result.stdout).toMatch(/ASKED: Add this node's new keys to \S+\/pve\/priv\/authorized_keys\?/)
        // the RSA key is already there under another comment
        expect(result.stderr).toContain("lacks this node's id_mldsa44_ed25519.pub")
        expect(result.stdout).toContain('== keys\nssh-rsa OTHER root@frank\nssh-rsa NEW root@monster\nssh-mldsa44-ed25519 PQ root@monster\nINSTALLED: Proxmox cluster authorized_keys\n')
        expect(result.calls).toEqual([expect.stringMatching(/^tee -a \S+\/pve\/priv\/authorized_keys$/)])
      })

      it('also registers a replaced RSA 4096 key', () => {
        const result = runPqStep(`${node}\necho 'ssh-rsa NEWER root@monster' > "$HOME/.ssh/id_rsa.pub"\nbootstrap_pq_ssh_proxmox\ncat "$CLUSTER"`)
        expect(result.stdout).toContain('ssh-rsa NEW root@monster\nssh-mldsa44-ed25519 PQ root@monster\nssh-rsa NEWER root@monster\n')
      })

      it('asks nothing once the keys are listed', () => {
        const result = runPqStep(`${node}\nbootstrap_pq_ssh_proxmox > /dev/null 2>&1\necho "-- second run"\nbootstrap_pq_ssh_proxmox`)
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
      })

      it.each([
        ['a small RSA key', 'BITS=2048', 'ssh-rsa NEWER'],
        ['a post-quantum key this OpenSSH cannot use', 'SUPPORTED=0', 'mldsa']
      ])('does not register %s', (_, setup, absent) => {
        const result = runPqStep(`${node}\necho 'ssh-rsa NEWER root@monster' > "$HOME/.ssh/id_rsa.pub"\n${setup}\nbootstrap_pq_ssh_proxmox\ncat "$CLUSTER"`)
        expect(result.stdout.split('ASKED')[1]).not.toContain(absent)
      })

      it('leaves a follow-up when declined', () => {
        const result = runPqStep(`${node}\nconfirm() { return 1; }\nbootstrap_pq_ssh_proxmox`)
        expect(result.calls).toEqual([])
        expect(result.stdout).toMatch(/TODO: add this node's id_mldsa44_ed25519\.pub to \S+authorized_keys/)
      })

      it('reports a cluster file that cannot be written', () => {
        const result = runPqStep(`${node}\n_bootstrap_exec() { return 1; }\nbootstrap_pq_ssh_proxmox`)
        expect(result.stderr).toContain('without quorum is read-only')
        expect(result.stdout).toContain('FAILED: Proxmox cluster authorized_keys')
      })

      it('does nothing where authorized_keys is not the cluster file', () => {
        const result = runPqStep(`${node}\nrm "$HOME/.ssh/authorized_keys"; cp "$CLUSTER" "$HOME/.ssh/authorized_keys"\nbootstrap_pq_ssh_proxmox`)
        expect(result.stdout).not.toContain('ASKED')
      })

      it('runs before the authorized_keys report in step 10', () => {
        const result = runPqStep(`${node}\n: > "$HOME/.ssh/id_rsa"; host_key; bootstrap_step_pq_ssh`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain('added id_mldsa44_ed25519.pub')
        expect(plain).not.toContain('root@monster')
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

      it('separates logins on the RSA 4096 fallback from those with anything weaker', () => {
        const result = runPqStep(`${keys}\nbootstrap_pq_ssh_authorized_keys`)
        const plain = result.stderr.replace(/\x1b\[[0-9;]*m/g, '')
        expect(plain).toContain(`still relies on older keys for these logins; the machines may have newer keys that were never added here:
        • ken@shazam (ssh-ed25519, RSA 4096)
        • ken@imac (RSA under 4096 bits, RSA 4096)
        • deploy key (ecdsa-sha2-nistp256)
        • unnamed key on line 13 (ssh-ed25519)
`)
        expect(plain).toContain(`use the RSA 4096 fallback, without a post-quantum key:
        • root@frank
        • root@tower
`)
        expect(plain).not.toContain('ken@laptop')
        expect(result.stdout).toContain('TODO: move 4 login(s) in ~/.ssh/authorized_keys to post-quantum or RSA 4096 keys')
      })

      it('leaves no follow-up when every login has at least the fallback', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-rsa ${rsa4096} root@frank' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        expect(result.stderr).toContain('use the RSA 4096 fallback')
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
        expect(result.stderr).toContain('experimental post-quantum')
        expect(result.stdout).toContain('TODO: move 1 login(s)')
      })

      it('only counts the logins when every one has a post-quantum key', () => {
        const result = runPqStep(`mkdir -p "$HOME/.ssh"; echo 'ssh-mldsa44-ed25519 DDDD ken@laptop' > "$HOME/.ssh/authorized_keys"; bootstrap_pq_ssh_authorized_keys`)
        expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '').trim()).toBe('- logins in ~/.ssh/authorized_keys: 1 post-quantum, 0 RSA 4096, 0 older')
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
        expect(result.stderr.replace(/\x1b\[[0-9;]*m/g, '')).toContain('logins in ~/.ssh/authorized_keys: 1 post-quantum, 1 RSA 4096, 2 older')
      })

      it('says nothing when the file is missing', () => {
        const result = runPqStep('bootstrap_pq_ssh_authorized_keys')
        expect(result.stderr).toBe('')
        expect(result.stdout).toContain('TODO: \n')
      })

      it('is reported as part of step 10', () => {
        const result = runPqStep(`${keys}\nuser_key; host_key; bootstrap_step_pq_ssh`)
        expect(result.stdout).toContain('TODO: move 4 login(s)')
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
          expect(result.stdout).toContain(`TODO: point ${setting} at a post-quantum ssh`)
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
        expect(result.stdout.includes('run the post-quantum ssh-agent')).toBe(warns)
      })
    })
  })
})
