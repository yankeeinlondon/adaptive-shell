import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'
import { hosts } from '../helpers/bootstrap-hosts'

const plain = (text: string) => text.replace(/\x1b\[[0-9;]*m/g, '')

/**
 * An Ed25519 key that is about to be archived, and a signed-in `gh` whose
 * account lists the keys in $REGISTERED. `gh ssh-key add` fails with $GH_ERROR.
 */
const github = `
MOCK_COMMANDS="$MOCK_COMMANDS gh git "
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519.pub"; : > "$HOME/.ssh/id_ed25519"
eval "real_$(declare -f _bootstrap_exec)"
_bootstrap_exec() {
  real__bootstrap_exec "$@" || return
  case "$1" in
    mv | git | tee) "$@" ;;
    gh) [ -z "$GH_ERROR" ] || { echo "$GH_ERROR"; return 1; } ;;
  esac
}
REGISTERED='ssh-ed25519 CURVE'
GH_ERROR=''
gh() {
  case "$*" in
    'auth status'*) return 0 ;;
    'api user/keys'*) printf '%s\\n' "$REGISTERED" ;;
  esac
}
`

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh() and GitHub', () => {
    it('notes that GitHub uses a key being archived, then offers to add id_rsa.pub with gh', () => {
      const result = runPqStep(`${github}
bootstrap_step_pq_ssh`)
      const report = plain(result.stderr)
      expect(report).toContain('⚠ GitHub logs you in with id_ed25519 (offered below)')
      expect(report.indexOf('GitHub logs you in')).toBeLessThan(report.indexOf('Outgoing'))
      expect(report).toContain('\n    GitHub\n')
      expect(result.stdout).toContain('ASKED: Add id_rsa.pub to your GitHub account with gh?')
      expect(result.calls).toContainEqual(expect.stringMatching(/^gh ssh-key add \S+\/\.ssh\/id_rsa\.pub --type authentication --title \S+ \(RSA 4096\)$/))
      expect(report).toMatch(/✓ added id_rsa\.pub as "\S+ \(RSA 4096\)"/)
    })

    it('says so when GitHub already accepts id_rsa', () => {
      const result = runPqStep(`${github}
REGISTERED=$'ssh-ed25519 CURVE\\nssh-rsa USER'
bootstrap_step_pq_ssh`)
      const report = plain(result.stderr)
      expect(report).not.toContain('GitHub logs you in')
      expect(report).toContain('✓ GitHub accepts id_rsa')
      expect(result.stdout).not.toContain('ASKED')
    })

    it('says how to give gh access when it lacks the scope to add keys', () => {
      const result = runPqStep(`${github}
GH_ERROR='HTTP 404: This API operation needs the "admin:public_key" scope'
bootstrap_step_pq_ssh`)
      expect(plain(result.stderr)).toContain('→ gh needs more access to add keys. Run:\n            • gh auth refresh -s admin:public_key,admin:ssh_signing_key')
    })

    it('links to the GitHub settings when gh is not installed', () => {
      const result = runPqStep(`${github}
MOCK_COMMANDS="\${MOCK_COMMANDS/ gh / }"
export BOOTSTRAP_SSH_GITHUB_PROBE=1
_pq_ssh_probe() { [ "$2" = "$HOME/.ssh/id_ed25519" ] && echo accepted || echo refused; }
bootstrap_step_pq_ssh`)
      const report = plain(result.stderr)
      expect(report).toContain('⚠ GitHub logs you in with id_ed25519 (offered below)')
      expect(report).toContain("→ gh isn't installed, so add ~/.ssh/id_rsa.pub at\n            • https://github.com/settings/keys")
      expect(result.stdout).toMatch(/TODO: .*add ~\/\.ssh\/id_rsa\.pub to GitHub/)
    })

    it('offers to sign commits with id_rsa when git signs with a key being archived', () => {
      const result = runPqStep(`${github}
REGISTERED='ssh-rsa USER'
git config --global gpg.format ssh
git config --global user.signingkey '~/.ssh/id_ed25519.pub'
git config --global gpg.ssh.allowedSignersFile '~/.ssh/allowed_signers'
git config --global user.email me@example.com
bootstrap_step_pq_ssh
echo "== signing: $(git config --global user.signingkey)"
cat "$HOME/.ssh/allowed_signers"`)
      const report = plain(result.stderr)
      expect(report).toContain('⚠ git signs commits with id_ed25519 (offered below)')
      expect(result.stdout).toContain('ASKED: Sign commits with id_rsa, and add it to GitHub as a signing key?')
      expect(report).toContain('✓ git signs with id_rsa\n        • user.signingkey = ~/.ssh/id_rsa.pub\n')
      expect(result.stdout).toContain('== signing: ~/.ssh/id_rsa.pub\nme@example.com ssh-rsa USER\n')
      expect(result.calls).toContainEqual(expect.stringMatching(/^gh ssh-key add \S+id_rsa\.pub --type signing --title /))
    })
  })

  describe('bootstrap_step_pq_ssh() and archived keys', () => {
    const fleet = `${hosts}
eval "remote_$(declare -f _bootstrap_exec)"
_bootstrap_exec() { case "$1" in rm|cp) recording__bootstrap_exec "$@"; "$@" ;; ssh) remote__bootstrap_exec "$@" ;; *) recording__bootstrap_exec "$@" ;; esac; }
user_key; host_key
host home 10.0.0.2 '~/.ssh/id_rsa'
printf '  IdentityFile ~/.ssh/id_rsa_old\\n  IdentityFile ~/.ssh/id_rsa\\n' >> "$HOME/.ssh/config"
remote home 'ssh-mldsa44-ed25519 PQ\\nssh-rsa NEW\\n'`

    it('offers to delete an archived key no host needs, and removes it from the config', () => {
      const result = runPqStep(`${fleet}
bootstrap_step_pq_ssh
ls "$HOME/.ssh" | grep _old || echo "no archived keys"
echo "== config"; cat "$HOME/.ssh/config"`)
      const report = plain(result.stderr)
      expect(report).toMatch(/Archived keys\n    • id_rsa_old is still in ~\/\.ssh \(no host in ~\/\.ssh\/config needs it any\s+more\)/)
      expect(result.stdout).toContain('ASKED: Delete id_rsa_old?')
      expect(result.stdout).toContain('no archived keys\n')
      expect(result.stdout).toContain('== config\nHost home\n  IdentityFile ~/.ssh/id_mldsa44_ed25519\n  IdentityFile ~/.ssh/id_rsa\nINSTALLED')
      expect(report).toContain('✓ removed IdentityFile id_rsa_old')
    })

    it('keeps archived keys while a host still needs the new keys', () => {
      const result = runPqStep(`${fleet}
remote home 'ssh-rsa OLD\\n'
confirm() { echo "ASKED: $*"; [ "$1" != "Add your new keys to home?" ]; }
bootstrap_step_pq_ssh`)
      expect(result.stdout).not.toContain('ASKED: Delete')
    })

    it('keeps keys it archived during this run', () => {
      const result = runPqStep(`${fleet}
rm "$HOME/.ssh/id_rsa_old" "$HOME/.ssh/id_rsa_old.pub"
echo 'ssh-ed25519 CURVE' > "$HOME/.ssh/id_ed25519.pub"; : > "$HOME/.ssh/id_ed25519"
_bootstrap_exec() { case "$1" in mv|rm|cp) recording__bootstrap_exec "$@"; "$@" ;; ssh) remote__bootstrap_exec "$@" ;; *) recording__bootstrap_exec "$@" ;; esac; }
bootstrap_step_pq_ssh`)
      expect(plain(result.stderr)).toContain('archived id_ed25519')
      expect(result.stdout).not.toContain('ASKED: Delete')
    })
  })
})
