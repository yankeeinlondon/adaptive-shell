import { describe, it, expect } from 'vitest'
import { runPqStep, type HostKind } from '../helpers/bootstrap'
import { hosts, fleet, logins, PROMPT } from '../helpers/bootstrap-hosts'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    describe('hosts named in the SSH config', () => {
      it('checks every host again on the next run and offers those that still need keys', () => {
        const result = runPqStep(`${fleet}
bootstrap_pq_ssh_hosts > /dev/null 2>&1
BOOTSTRAP_TODO=() BOOTSTRAP_FAILED=()
echo "-- second run"; echo "-- second run" >&2
bootstrap_pq_ssh_hosts`)
        const second = result.stdout.split('-- second run')[1]
        const report = result.stderr.split('-- second run')[1]
        // legacy cannot use the post-quantum key it was given, so only stranger is left
        expect(second).toContain('ASKED: Add your new keys to stranger?')
        expect(second).toContain('add ~/.ssh/id_rsa.pub to stranger by hand')
        expect(report).toMatch(/2\S* accept id_mldsa44_ed25519\S*\n.*home, plain/)
        expect(report).toMatch(/legacy\S* accepts id_rsa \S*\(has the post-quantum key, but its OpenSSH can't\s+use\s+it\)/)
        expect(report).toMatch(/gone\S* unreachable/)
      })

      describe('after a failed attempt', () => {
        const rerun = (between: string, setup = '') => {
          const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
host stranger stranger.lan '~/.ssh/id_rsa'
remote stranger 'ssh-ed25519 OTHER\\n'
${setup}
bootstrap_pq_ssh_hosts > /dev/null 2>&1
${between}
echo "-- second run"
bootstrap_pq_ssh_hosts
echo "RECORD: $(cut -d' ' -f1 "$HOME/.adaptive-initialized" 2> /dev/null)"`)
          expect(result.stdout).not.toContain('\\033')
          return result.stdout.split('-- second run')[1].replace(/\x1b\[[0-9;]*m/g, '')
        }

        it('says so, defaults to No and asks about new hosts separately', () => {
          const second = rerun(`remote home 'ssh-rsa OLD\\n'`)
          expect(second.match(/ASKED: .*/g)).toEqual([
            'ASKED: Add your new keys to home?',
            'ASKED: Add your new keys to stranger? (prior attempt was unsuccessful) n'
          ])
          expect(second).toContain('RECORD: ssh-failed.stranger=refused')
        })

        it('forgets the failure once the keys are added', () => {
          const second = rerun(`remote stranger 'ssh-rsa OLD\\n'`)
          expect(second).toContain('(prior attempt was unsuccessful) n')
          expect(second).toMatch(/RECORD: *\n/)
        })

        it('forgets the failure when the host accepts the key by other means', () => {
          const second = rerun(`remote stranger 'ssh-mldsa44-ed25519 PQ\\n'`)
          expect(second).not.toContain('ASKED')
          expect(second).toMatch(/RECORD: *\n/)
        })

        it('does not count a declined offer', () => {
          const second = rerun('confirm() { echo "ASKED: $*"; }', 'confirm() { return 1; }')
          expect(second).toContain('ASKED: Add your new keys to stranger?\n')
        })

        it('still adds keys to new hosts when the retry is declined', () => {
          const second = rerun(`remote home 'ssh-rsa OLD\\n'
confirm() { [ "\${2:-y}" = y ]; }
show() { :; }`)
          expect(second).toContain('add your new keys to stranger: rerun adaptive_bootstrap')
          expect(second).toContain('RECORD: ssh-failed.stranger=refused')
          expect(second).toContain('added the new keys to home')
        })
      })

      it('notices a host that stopped accepting the keys', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts > /dev/null 2>&1
remote home 'ssh-rsa OLD\\n'
echo "-- second run"
bootstrap_pq_ssh_hosts
show home`)
        const second = result.stdout.split('-- second run')[1]
        expect(second).toContain('ASKED: Add your new keys to home?')
        expect(second).toContain('== home\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
      })

      it('reports a host that starts accepting the post-quantum key it was given', () => {
        const result = runPqStep(`${hosts}
host legacy 10.0.0.3 '~/.ssh/id_rsa'
remote legacy 'ssh-rsa OLD\\n'
touch "$HOME/remote/legacy/no-pq"
bootstrap_pq_ssh_hosts > /dev/null 2>&1
rm "$HOME/remote/legacy/no-pq"
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/legacy\S* accepts id_mldsa44_ed25519/)
      })

      it('asks nothing when every host accepts the post-quantum key, even if the login cannot finish', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
host locked 10.0.0.4 '~/.ssh/id_rsa'
remote home 'ssh-mldsa44-ed25519 PQ\\n'
remote locked 'ssh-mldsa44-ed25519 PQ\\n'
touch "$HOME/remote/locked/partial-auth"
bootstrap_pq_ssh_hosts`)
        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls).toHaveLength(2)
        expect(result.calls.every(call => call.includes('-o BatchMode=yes'))).toBe(true)
      })

      it('is satisfied with the post-quantum key when the RSA fallback cannot be verified', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
touch "$HOME/remote/home/other-rsa"
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/home\S* +\S*id_mldsa44_ed25519 added and verified \S*\(its sshd refuses RSA/)
        expect(result.stdout).toContain('FAILED: \n')
      })

      it('offers an updated host again after the keys change', () => {
        const result = runPqStep(`${hosts}
host legacy 10.0.0.3 '~/.ssh/id_rsa'
remote legacy 'ssh-rsa OLD\\n'
touch "$HOME/remote/legacy/no-pq"
bootstrap_pq_ssh_hosts > /dev/null 2>&1
echo 'ssh-mldsa44-ed25519 PQ2' > "$HOME/.ssh/id_mldsa44_ed25519.pub"
echo "-- second run"
bootstrap_pq_ssh_hosts`)
        expect(result.stdout.split('-- second run')[1]).toContain('ASKED: Add your new keys to legacy?')
      })

      it('writes the prompt for every host when declined', () => {
        const result = runPqStep(`${fleet}
confirm() { return 1; }
bootstrap_pq_ssh_hosts
cat "$HOME/${PROMPT}"`)
        expect(logins(result.calls)).toEqual([])
        for (const alias of ['home', 'legacy', 'plain', 'stranger']) {
          expect(result.stdout).toContain(`- \`${alias}\` (ken@`)
        }
        expect(result.stdout).not.toContain('- `gh`')
        expect(result.stdout).toContain('ssh -o ControlPath=none -o IdentitiesOnly=yes -i <earlier key> <alias>')
        expect(result.stderr).toContain('rerun adaptive_bootstrap later, or give an AI agent')
        expect(result.stdout).toMatch(/add your new keys to home, legacy, plain, stranger: rerun adaptive_bootstrap, or give an AI agent \S+update-authorized-keys\.md/)
      })

      it('only adds the RSA key when this OpenSSH lacks post-quantum support', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
SUPPORTED=0
bootstrap_pq_ssh_hosts
show home`)
        expect(result.stdout).toContain('== home\nssh-rsa OLD\nssh-rsa NEW\n')
        expect(result.stderr).toMatch(/home\S* +\S*id_rsa added and verified/)
      })

      it('does nothing while the RSA key is still small', () => {
        const result = runPqStep(`${fleet}\nBITS=2048\nbootstrap_pq_ssh_hosts`)
        expect(result.stdout).not.toContain('ASKED')
        expect(result.calls).toEqual([])
      })

      it('logs in with the most recently retired key', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-rsa OLD' > "$HOME/.ssh/id_rsa_old2.pub"; : > "$HOME/.ssh/id_rsa_old2"
echo 'ssh-rsa OLDEST' > "$HOME/.ssh/id_rsa_old.pub"
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_rsa_old2 -- home/)
      })

      it('runs as part of step 10 on macOS, Linux and Windows', () => {
        const run = (host: HostKind) => runPqStep(`${fleet}
user_key; host_key
_pq_ssh_sshd() { return 1; }
confirm() { echo "ASKED: $*"; return 1; }
bootstrap_step_pq_ssh`, { host })
        for (const host of ['mac', 'linux', 'windows'] as HostKind[]) {
          expect(run(host).stdout).toContain('ASKED: Add your new keys to home, legacy, plain, stranger?')
        }
      })

      it('reads Windows SSH config aliases with CRLF line endings', () => {
        const result = runPqStep(`
mkdir -p "$HOME/.ssh/conf.d"
printf 'Include conf.d/*.conf\\r\\nHost first\\r\\n' > "$HOME/.ssh/config"
printf 'Host second\\r\\n' > "$HOME/.ssh/conf.d/extra.conf"
_pq_ssh_config_hosts`, { host: 'windows' })
        expect(result.stdout.split('\nINSTALLED')[0].split('\n')).toEqual(['first', 'second'])
      })

      it('reads host aliases from the config and the files it includes', () => {
        const result = runPqStep(`
mkdir -p "$HOME/.ssh/conf.d"
cat > "$HOME/.ssh/config" <<'CONFIG'
Include conf.d/*.conf
  host alpha beta "gamma"
Host *.lan !secret
Host=delta
Host alpha
Match host epsilon
    HostName example.com
CONFIG
printf 'Host zeta\\nHost w?\\n' > "$HOME/.ssh/conf.d/extra.conf"
_pq_ssh_config_hosts`)
        expect(result.stdout.split('\nINSTALLED')[0].split('\n')).toEqual(['alpha', 'beta', 'gamma', 'delta', 'zeta'])
      })
    })
  })
})
