import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { hosts, fleet, logins, PROMPT } from '../helpers/bootstrap-hosts'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    describe('hosts named in the SSH config', () => {
      it('updates each host with an earlier key and reports the rest', () => {
        const result = runPqStep(`${fleet}
bootstrap_pq_ssh_hosts
show home; show legacy; show plain; show stranger; echo "=="`)
        const stderr = result.stderr
        expect(stderr).toMatch(/4\S* need id_mldsa44_ed25519 and id_rsa/)
        expect(stderr).toContain('home, legacy, plain, stranger')
        expect(result.stdout).toContain('ASKED: Add your new keys to home, legacy, plain, stranger?')

        expect(result.stdout).toContain('== home\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        // a file without a final newline still gets each key on its own line
        expect(result.stdout).toContain('== legacy\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        // keys already present are not added twice
        expect(result.stdout).toContain('== plain\nssh-ed25519 X\nssh-rsa OLD\nssh-rsa NEW\nssh-mldsa44-ed25519 PQ\n==')
        expect(result.stdout).toContain('== stranger\nssh-ed25519 OTHER\n==')

        expect(stderr).toMatch(/home\S* +\S*new keys added and verified \S*\(via id_rsa_old\)/)
        expect(stderr).toMatch(/legacy\S* +\S*new keys added; id_rsa verified/)
        expect(stderr).toMatch(/plain\S* +\S*new keys added and verified\S*\n/)
        expect(stderr).toMatch(/stranger\S* +\S*accepts no key on this machine/)
        expect(stderr).toMatch(/gone\S* unreachable \S*\(connection timed out\)/)
        expect(stderr).toMatch(/modern\S* unreachable/)
        // GitHub has a part of its own
        expect(stderr).not.toMatch(/\bgh\b/)

        for (const alias of ['gone', 'modern']) {
          expect(result.stdout).toContain(`rerun adaptive_bootstrap once ${alias} is reachable`)
        }
        expect(result.stdout).toContain('add ~/.ssh/id_rsa.pub to stranger by hand')
        expect(result.stdout).toContain('FAILED: \n')
      })

      it('verifies each new key on its own', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts`)
        const ssh = logins(result.calls)
        expect(ssh).toHaveLength(3)
        expect(ssh[0]).toMatch(/-o IdentitiesOnly=yes -i \S+\/id_rsa_old -- home sh -c /)
        expect(ssh[0]).toContain('-o PasswordAuthentication=no')
        expect(ssh[1]).toMatch(/-i \S+\/id_mldsa44_ed25519 -o PubkeyAcceptedAlgorithms=ssh-mldsa44-ed25519 -v -E \S+ -- home true$/)
        expect(ssh[2]).toMatch(/-i \S+\/id_rsa -o PubkeyAcceptedAlgorithms=rsa-sha2-512,rsa-sha2-256 -v -E \S+ -- home true$/)
        expect(ssh.every(call => call.includes('-o ControlPath=none'))).toBe(true)
      })

      it('shows a connection closed before authentication and skips key installation', () => {
        const result = runPqStep(`${hosts}
host build-linux 192.168.100.143 '~/.ssh/id_rsa'
_pq_ssh_login() {
  echo 'Connection closed by 192.168.100.143 port 22' >&2
  return 255
}
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/build-linux\S* the connection closed before login/)
        expect(result.stdout).toContain('rerun adaptive_bootstrap once build-linux is reachable')
        expect(result.stdout).not.toContain('ASKED:')
      })

      it('uses PowerShell for Windows OpenSSH and verifies the fallback key', () => {
        const result = runPqStep(`${hosts}
MOCK_COMMANDS+=" iconv base64 "
host build-win win.lan '~/.ssh/id_rsa'
remote build-win 'ssh-rsa OLD\\n'
touch "$HOME/remote/build-win/no-pq"
eval "original_$(declare -f _pq_ssh_login)"
_pq_ssh_login() {
  if [ -n "$4" ]; then
    echo 'debug1: Remote protocol version 2.0, remote software version OpenSSH_for_Windows_9.5' >> "$4"
    original__pq_ssh_login "$@"
    return
  fi
  [[ "$5" == 'powershell.exe -NoProfile -NonInteractive -EncodedCommand '* ]] || return 127
  echo "\${5##* }" | base64 -d | iconv -f UTF-16LE -t UTF-8
  cat >> "$HOME/remote/build-win/.ssh/authorized_keys"
  echo adaptive-added=1
}
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/build-win\S* +\S*new keys added; id_rsa verified/)
        expect(result.stdout).toContain('FAILED: \n')
      })

      it('reports the remote command error and names the failed host in the summary', () => {
        const result = runPqStep(`${hosts}
host build-win win.lan '~/.ssh/id_rsa'
remote build-win 'ssh-rsa OLD\\n'
_pq_ssh_login() {
  if [ -n "$4" ]; then return 255; fi
  echo 'sh: command not found' >&2
  return 127
}
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toMatch(/build-win\S* +\S*the command that adds keys failed \S*\(exit 127\)/)
        expect(result.stderr).toContain('sh: command not found')
        expect(result.stdout).toContain("FAILED: couldn't add keys to build-win")
      })

      it.each(['alternate-private-key', 'reused-connection', 'partial-auth'])('leaves the host pending when verification sees %s', fault => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
touch "$HOME/remote/home/${fault}"
bootstrap_pq_ssh_hosts
cat "$HOME/${PROMPT}"`)
        expect(result.stderr).toContain('keys added, but neither could log in')
        expect(result.stdout).toContain("FAILED: couldn't add keys to home")
        expect(result.stdout).toMatch(/home.*ken@10\.0\.0\.2:22/)
      })

      it('logs in with the archived copy of the key a host names first', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519_old.pub"; : > "$HOME/.ssh/id_ed25519_old"
host modern modern.lan '~/.ssh/id_ed25519'
remote modern 'ssh-ed25519 CURVE\\n'
bootstrap_pq_ssh_hosts
show modern`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_ed25519_old -- modern sh -c/)
        expect(result.calls.join('\n')).toContain('PubkeyAcceptedAlgorithms=ssh-mldsa44-ed25519 ')
        expect(result.stdout).toContain('== modern\nssh-ed25519 CURVE\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        expect(result.stderr).toMatch(/new keys added and verified \S*\(via id_ed25519_old\)/)
      })

      it('never sends or tries an experimental post-quantum key', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-mldsa44-ed25519@openssh.com PQ' | tee "$HOME/.ssh/id_mldsa44_ed25519.pub" > "$HOME/.ssh/id_mldsa44_ed25519_old.pub"
: > "$HOME/.ssh/id_mldsa44_ed25519_old"
host home 10.0.0.2 '~/.ssh/id_mldsa44_ed25519'
remote home 'ssh-rsa OLD\\n'
bootstrap_pq_ssh_hosts
show home`)
        expect(result.calls.join('\n')).not.toContain('mldsa44')
        expect(result.stdout).toContain('== home\nssh-rsa OLD\nssh-rsa NEW\n')
        expect(result.stderr).toContain('id_rsa added and verified')
      })

      it('tries every earlier key before giving up on a host', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519_old.pub"; : > "$HOME/.ssh/id_ed25519_old"
echo 'ssh-rsa WORK' > "$HOME/.ssh/work.pub"; : > "$HOME/.ssh/work"
host home 10.0.0.2 '~/.ssh/work' '~/.ssh/id_mldsa44_ed25519'
remote home 'ssh-rsa WORK\\n'
bootstrap_pq_ssh_hosts`)
        const tried = result.calls.filter(call => call.includes(' sh -c ')).map(call => call.match(/-i \S+\/(\S+) -- home/)?.[1])
        expect(tried).toEqual(['id_rsa_old', 'id_ed25519_old', 'work'])
        expect(result.stderr).toMatch(/new keys added and verified \S*\(via work\)/)
      })

      it('adds the post-quantum key with an RSA 4096 key that was never replaced', () => {
        const result = runPqStep(`${hosts}
rm "$HOME"/.ssh/id_rsa_old*
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa NEW\\n'
bootstrap_pq_ssh_hosts
show home`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_rsa -- home sh -c/)
        expect(result.stdout).toContain('== home\nssh-rsa NEW\nssh-mldsa44-ed25519 PQ\n')
        expect(result.stderr).toMatch(/new keys added and verified\S*\n/)
      })

      it('only asks a git hosting service about the RSA 4096 key, on every run', () => {
        const result = runPqStep(`${hosts}
host gl gitlab.com '~/.ssh/id_rsa'
remote gl 'ssh-rsa NEW\\n'
bootstrap_pq_ssh_hosts
show gl
echo "-- second run"
bootstrap_pq_ssh_hosts`)
        expect(result.calls).toHaveLength(2)
        expect(result.calls[0]).toMatch(/-i \S+\/id_rsa -o PubkeyAcceptedAlgorithms=rsa-sha2-512,rsa-sha2-256 -o BatchMode=yes -v -E \S+ -- gl true$/)
        expect(result.stdout).toContain('== gl\nssh-rsa NEW\n-- second run')
        expect(result.stderr).toMatch(/gl\S* accepts id_rsa/)
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
      })

      it('skips only a host whose settings ssh cannot read', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
host broken bad.lan '~/.ssh/id_rsa'
eval "working_$(declare -f ssh)"
ssh() {
  if [ "\${!#}" = broken ]; then
    echo 'extra.conf: line 9: Bad configuration option: bogus' >&2
    return 255
  fi
  working_ssh "$@"
}
bootstrap_pq_ssh_hosts`)
        expect(result.stderr).toContain("ssh can't read its settings, so it was skipped")
        expect(result.stderr).toContain('extra.conf: line 9: Bad configuration option: bogus')
        expect(result.stdout).toContain("FAILED: couldn't read the SSH settings for broken")
        expect(result.stdout).toContain('ASKED: Add your new keys to home?')
      })
    })
  })
})
