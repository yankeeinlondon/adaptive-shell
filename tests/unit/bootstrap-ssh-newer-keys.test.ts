import { spawnSync } from 'child_process'
import { describe, it, expect } from 'vitest'
import { runPqStep, type HostKind } from '../helpers/bootstrap'
import { hosts } from '../helpers/bootstrap-hosts'
import { isWindows } from '../helpers/platform'

const RSA_4096 = 'A'.repeat(716)

/**
 * `peer` is a host with a real, archived Ed25519 key, so signatures are made
 * and checked by the real ssh-keygen. This host lists that key.
 */
const peer = `${hosts}
unset -f ssh-keygen
AUTH="$HOME/.ssh/authorized_keys"
host peer 10.0.0.2 '~/.ssh/id_rsa'
remote peer 'ssh-mldsa44-ed25519 PQ\\n'
PEER="$HOME/remote/peer/.ssh"
ssh-keygen -q -t ed25519 -N '' -C '' -f "$PEER/id_ed25519_old"
read -r _ OLD_BLOB _ < "$PEER/id_ed25519_old.pub"
: > "$PEER/id_mldsa44_ed25519"; echo 'ssh-mldsa44-ed25519 PEERPQ build@peer' > "$PEER/id_mldsa44_ed25519.pub"
: > "$PEER/id_rsa"; echo 'ssh-rsa ${RSA_4096} build@peer' > "$PEER/id_rsa.pub"
listed() { printf '%s' "$1ssh-ed25519 $OLD_BLOB old name" > "$AUTH"; }
listed ''
run() { bootstrap_pq_ssh_newer_authorized_keys; echo "CODE: $?"; echo "== file"; cat "$AUTH"; echo "== end"; }
`

/** Lets the append to authorized_keys go through. */
const TEE = `eval "ssh_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { if [ "$1" = tee ]; then "$@"; else ssh__bootstrap_exec "$@"; fi; }
`

const run = (script: string, host: HostKind = 'linux') => {
  const result = runPqStep(`${peer}\n${script}`, { host })
  const file = result.stdout.split('== file\n')[1]?.split('== end')[0].trimEnd().split('\n') ?? []
  return { ...result, file }
}

// Newer keys are only collected on macOS and Linux
describe.skipIf(isWindows)('bootstrap.sh', () => {
  it('parses with the system Bash, which is 3.2 on macOS', () => {
    const result = spawnSync('/bin/bash', ['-n', 'utils/bootstrap.sh'], { encoding: 'utf-8' })
    expect(result.stderr).toBe('')
    expect(result.status).toBe(0)
  })

  describe('bootstrap_pq_ssh_newer_authorized_keys()', () => {
    it.each(['linux', 'mac'] as const)('adds the newer keys a listed key signed (%s)', host => {
      const result = run(`${TEE}run; bootstrap_pq_ssh_authorized_keys; confirm() { echo "ASKED AGAIN"; }; run`, host)
      expect(result.stdout).toContain('ASKED: Add the newer keys of these 1 machine(s)')
      expect(result.file).toHaveLength(3)
      expect(result.file[0]).toMatch(/^ssh-ed25519 \S+ old name$/)
      expect(result.file.slice(1)).toEqual(['ssh-mldsa44-ed25519 PEERPQ old name', `ssh-rsa ${RSA_4096} old name`])
      expect(result.stderr).not.toContain('still relies on older keys')
      expect(result.stdout).not.toContain('ASKED AGAIN')
      expect(result.stdout).toContain('INSTALLED: newer keys in authorized_keys')
    })

    it('keeps the restrictions of the listed key', () => {
      const result = run(`${TEE}listed 'from="10.0.0.0/8",command="echo hi there" '; run`)
      expect(result.file[1]).toBe('from="10.0.0.0/8",command="echo hi there" ssh-mldsa44-ed25519 PEERPQ old name')
      expect(result.file[2]).toMatch(/^from="10\.0\.0\.0\/8",command="echo hi there" ssh-rsa /)
    })

    it.each([
      ['holds only the public half of a listed key', 'rm "$PEER/id_ed25519_old"'],
      ['signs with another key while showing the listed public key', `ssh-keygen -q -t ed25519 -N '' -f "$HOME/evil"; cat "$HOME/evil" > "$PEER/id_ed25519_old"`],
      ['has no key that is listed here', 'echo "ssh-ed25519 OTHER old name" > "$AUTH"'],
      ['is only listed as a certificate authority', `listed 'cert-authority '`],
      ['has a listed key behind a passphrase', `ssh-keygen -q -p -P '' -N secret -f "$PEER/id_ed25519_old" > /dev/null`],
      ['cannot be reached', 'rm -r "$HOME/remote/peer"'],
      ['has no newer keys', 'rm "$PEER"/id_mldsa44_ed25519* "$PEER"/id_rsa*']
    ])('adds nothing when the host %s', (_, setup) => {
      const result = run(`${TEE}${setup}; run`)
      expect(result.stdout).toContain('CODE: 0')
      expect(result.stdout).not.toContain('ASKED')
      expect(result.file).toHaveLength(1)
    })

    it('leaves out an RSA key under 4096 bits and an experimental key', () => {
      const result = run(`${TEE}echo 'ssh-rsa SHORT' > "$PEER/id_rsa.pub"
echo 'ssh-mldsa44-ed25519@openssh.com EXP' > "$PEER/id_mldsa44_ed25519.pub"; run`)
      expect(result.file).toHaveLength(1)
    })

    it('leaves a follow-up when declined', () => {
      const result = run(`${TEE}confirm() { return 1; }; run`)
      expect(result.file).toHaveLength(1)
      expect(result.stdout).toContain('TODO: add the newer keys of 1 machine(s)')
    })

    it('reports a file it could not write', () => {
      const result = run('run')
      expect(result.stdout).toContain('CODE: 1')
      expect(result.stdout).toContain('FAILED: newer keys in authorized_keys')
    })

    it('asks no host when every login already has a post-quantum key', () => {
      const result = run(`echo 'ssh-mldsa44-ed25519 X ken@laptop' > "$AUTH"; run`)
      expect(result.calls).toEqual([])
    })
  })
})
