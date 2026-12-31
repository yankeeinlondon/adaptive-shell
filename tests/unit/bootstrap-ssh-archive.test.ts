import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { isWindows } from '../helpers/platform'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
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

    const plain = (text: string) => text.replace(/\x1b\[[0-9;]*m/g, '')

    it('replaces a smaller id_rsa without asking, archiving it with its public key and certificate', () => {
      const result = runPqStep(`${smallRsaKey}${showKeys}`)
      expect(result.stdout).not.toContain('ASKED')
      const report = plain(result.stderr)
      expect(report).toContain('⚠ id_rsa is RSA 2048, below the 4096 bits now expected\n    ✓ archived id_rsa → id_rsa_old (RSA 2048)\n')
      expect(report).toContain('✓ created id_rsa (RSA 4096)')
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa NEW comment\nid_rsa_old=old\nid_rsa_old.pub=old\nid_rsa_old-cert.pub=old\n')
      expect(result.stdout).toContain('INSTALLED: archived id_rsa → id_rsa_old created id_rsa (RSA 4096)\n')
    })

    it('never overwrites a key archived earlier', () => {
      const result = runPqStep(`${smallRsaKey}; echo older > "$HOME/.ssh/id_rsa_old"${showKeys}`)
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa NEW comment\nid_rsa_old=older\nid_rsa_old2=old\n')
      expect(plain(result.stderr)).toContain('✓ archived id_rsa → id_rsa_old2 (id_rsa_old was taken)')
    })

    it('restores id_rsa when the new key cannot be created', () => {
      const result = runPqStep(`${smallRsaKey}; KEYGEN_FAILS=1${showKeys}`)
      expect(result.stdout).toContain('id_rsa=old\nid_rsa.pub=old\nid_rsa-cert.pub=old\nINSTALLED')
      expect(plain(result.stderr)).toContain('✓ restored id_rsa (RSA 2048)')
      expect(result.stdout).toContain("FAILED: couldn't create id_rsa")
    })

    const curveKeys = `
echo new > "$HOME/.ssh/id_rsa"
echo curve | tee "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_dsa" > "$HOME/.ssh/id_ecdsa"`

    it('archives the elliptic-curve and DSA keys that the post-quantum key replaces, without asking', () => {
      const result = runPqStep(`${realKeys}${curveKeys}${showKeys}; ls "$HOME/.ssh" | grep dsa`)
      expect(result.stdout).not.toContain('ASKED')
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa USER\nid_ed25519_old=curve\nid_ed25519_old.pub=curve\nid_ecdsa_old=curve\n')
      expect(result.stdout).toContain('id_dsa_old\n')
      expect(plain(result.stderr)).toMatch(/✓ archived id_ed25519 → id_ed25519_old \(the post-quantum key replaces\s+it\)/)
      expect(result.stdout).toContain('INSTALLED: archived id_dsa → id_dsa_old archived id_ecdsa → id_ecdsa_old archived id_ed25519 → id_ed25519_old\n')
    })

    it('replaces the elliptic-curve keys with the RSA 4096 key when OpenSSH 10.6 is not packaged', () => {
      const result = runPqStep(`${realKeys}${curveKeys}; OFFERED=10.2; SUPPORTED=0${showKeys}`)
      expect(result.calls.join('\n')).not.toMatch(/apt-get|mldsa44/)
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa USER\nid_ed25519_old=curve\nid_ed25519_old.pub=curve\nid_ecdsa_old=curve\n')
      expect(plain(result.stderr)).toContain('✓ archived id_ed25519 → id_ed25519_old (RSA 4096 replaces it)')
    })

    it('creates the RSA 4096 key where OpenSSH cannot be upgraded', () => {
      const result = runPqStep('host_pkg_manager() { echo unknown; }; SUPPORTED=0; bootstrap_step_pq_ssh', { rsa: false })
      expect(result.stdout).not.toContain('ASKED')
      expect(result.calls).toEqual([expect.stringContaining('-t rsa -b 4096')])
    })

    it('keeps the elliptic-curve keys until a post-quantum or RSA 4096 key exists', () => {
      const result = runPqStep(`${realKeys}${curveKeys}
rm "$HOME/.ssh/id_rsa" "$HOME/.ssh/id_rsa.pub" "$HOME/.ssh/id_mldsa44_ed25519"
KEYGEN_FAILS=1${showKeys}`)
      expect(plain(result.stderr)).toContain('⚠ kept id_ed25519, since no RSA 4096 or post-quantum key replaces it')
      expect(result.stdout).toContain('id_ed25519=curve\nid_ed25519.pub=curve\nid_ecdsa=curve\n')
    })

    it('lists other keys it leaves alone', () => {
      const result = runPqStep(`${realKeys}
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\\n' | tee "$HOME/.ssh/work_rsa" > "$HOME/.ssh/id_ed25519_sk"
bootstrap_step_pq_ssh`)
      expect(plain(result.stderr)).toContain('• other keys, left as they are: id_ed25519_sk, work_rsa')
    })

    it('removes the RSA key staged by an earlier bootstrap without asking', () => {
      const result = runPqStep(`${realKeys}
echo new > "$HOME/.ssh/id_rsa"
mkdir "$HOME/.ssh/adaptive-rsa-4096"
touch "$HOME/.ssh/adaptive-rsa-4096/id_rsa" "$HOME/.ssh/adaptive-rsa-4096/id_rsa.pub" "$HOME/.ssh/adaptive-rsa-4096/verified"
chmod 400 "$HOME/.ssh/adaptive-rsa-4096/id_rsa"${showKeys}`)
      expect(result.stdout).not.toContain('ASKED')
      expect(plain(result.stderr)).toContain('✓ removed ~/.ssh/adaptive-rsa-4096 (left by an earlier bootstrap)')
      expect(result.stdout).toContain('id_rsa=new\nid_rsa.pub=ssh-rsa USER\nINSTALLED')
      expect(result.stdout).toContain('FAILED: \n')
    })

    it('leaves a staging directory that holds anything else', () => {
      const result = runPqStep(`${realKeys}
echo new > "$HOME/.ssh/id_rsa"
mkdir "$HOME/.ssh/adaptive-rsa-4096"
touch "$HOME/.ssh/adaptive-rsa-4096/notes"${showKeys}`)
      expect(result.stdout).toContain('adaptive-rsa-4096=DIR')
      const report = plain(result.stderr)
      expect(report).toContain("⚠ kept the folder, which holds files the bootstrap didn't write\n        • notes\n")
      expect(result.stdout).toContain('FAILED: \n')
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
  })
})
