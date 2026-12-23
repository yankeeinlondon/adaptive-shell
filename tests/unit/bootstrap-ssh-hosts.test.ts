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
        expect(stderr).toContain('checking which of the 7 host(s)')
        for (const alias of ['home', 'legacy', 'plain', 'stranger']) {
          expect(stderr).toMatch(new RegExp(`•\\S* \\S*${alias}\\S* \\S*\\(ken@`))
        }
        expect(stderr).toMatch(/plain\S* \S*\(ken@plain\.lan:22; only accepts your RSA 4096 key/)
        expect(result.stdout).toContain('ASKED: Log in to these 4 host(s) and add your new keys?')

        expect(result.stdout).toContain('== home\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        // a file without a final newline still gets each key on its own line
        expect(result.stdout).toContain('== legacy\nssh-rsa OLD\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        // keys already present are not added twice
        expect(result.stdout).toContain('== plain\nssh-ed25519 X\nssh-rsa OLD\nssh-rsa NEW\nssh-mldsa44-ed25519 PQ\n==')
        expect(result.stdout).toContain('== stranger\nssh-ed25519 OTHER\n==')

        expect(stderr).toMatch(/home\S*: post-quantum and RSA 4096 keys verified/)
        expect(stderr).toMatch(/legacy\S*: RSA 4096 key verified/)
        expect(stderr).toMatch(/stranger\S*: does not accept any key on this machine/)
        expect(stderr).toMatch(/gone\S*: could not be reached/)
        expect(stderr).toMatch(/modern\S*: could not be reached/)
        // a git hosting service is only checked, never written to
        expect(stderr).toMatch(/gh\S*: \S*does not accept your RSA 4096 key yet/)

        expect(result.stdout).toContain('add ~/.ssh/id_rsa.pub to gh')
        expect(result.stdout).toMatch(/run adaptive_bootstrap again once gone\S* \S*modern can be reached/)
        expect(result.stdout).toMatch(/by hand to stranger/)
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

      it.each(['alternate-private-key', 'reused-connection', 'partial-auth'])('leaves the host pending when verification sees %s', fault => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
touch "$HOME/remote/home/${fault}"
bootstrap_pq_ssh_hosts
cat "$HOME/${PROMPT}"`)
        expect(result.stdout).toContain('FAILED: SSH key update on 1 host(s)')
        expect(result.stdout).toMatch(/home.*ken@10\.0\.0\.2:22/)
        expect(result.stderr).not.toContain('RSA 4096 key verified')
      })

      it('logs in with the archived copy of the key a host names first', () => {
        const result = runPqStep(`${hosts}
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519_old.pub"; : > "$HOME/.ssh/id_ed25519_old"
host modern modern.lan '~/.ssh/id_ed25519'
remote modern 'ssh-ed25519 CURVE\\n'
bootstrap_pq_ssh_hosts
show modern`)
        expect(logins(result.calls)[0]).toMatch(/-i \S+\/id_ed25519_old -- modern sh -c/)
        expect(result.stdout).toContain('== modern\nssh-ed25519 CURVE\nssh-mldsa44-ed25519 PQ\nssh-rsa NEW\n')
        expect(result.stderr).toContain('post-quantum and RSA 4096 keys verified')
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
        expect(result.stderr).toContain('post-quantum and RSA 4096 keys verified')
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
        expect(result.stderr).toContain('post-quantum and RSA 4096 keys verified')
      })

      it('only asks a git hosting service about the RSA 4096 key, on every run', () => {
        const result = runPqStep(`${hosts}
host gh github.com '~/.ssh/id_rsa'
remote gh 'ssh-rsa NEW\\n'
bootstrap_pq_ssh_hosts
show gh
echo "-- second run"
bootstrap_pq_ssh_hosts`)
        expect(result.calls).toHaveLength(2)
        expect(result.calls[0]).toMatch(/-i \S+\/id_rsa -o PubkeyAcceptedAlgorithms=rsa-sha2-512,rsa-sha2-256 -o BatchMode=yes -v -E \S+ -- gh true$/)
        expect(result.stdout).toContain('== gh\nssh-rsa NEW\n-- second run')
        expect(result.stdout).not.toContain('id_rsa.pub to gh')
        expect(result.stdout.split('-- second run')[1]).not.toContain('ASKED')
      })

      it('reports a host-specific config error before making any remote changes', () => {
        const result = runPqStep(`${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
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
        expect(result.stderr).toContain('extra.conf: line 9: Bad configuration option: bogus')
        expect(result.stdout).toContain('FAILED: SSH client configuration for key migration')
        expect(result.stdout).not.toContain('ASKED:')
        expect(result.calls).toEqual([])
      })
    })
  })
})
