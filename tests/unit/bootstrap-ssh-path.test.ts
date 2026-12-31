import { describe, it, expect } from 'vitest'
import { runPqStep } from '../helpers/bootstrap'

describe('bootstrap.sh', () => {
  describe('bootstrap_step_pq_ssh()', () => {
    describe('OpenSSH precedence on PATH', () => {
      /**
       * `openssh <dir> <old|pq> <tools...>` creates fake OpenSSH tools in
       * $HOME/<dir>. Only the `pq` kind lists the post-quantum key type.
       * Searches PATH plus $EXTRA and leaves the real system out.
       */
      const fakes = `
openssh() {
  local dir="$HOME/$1" kind="$2" tool version=9.9p2
  [ "$kind" = pq ] && version=10.3p1
  shift 2
  mkdir -p "$dir"
  for tool in "$@"; do
    printf '#!/bin/sh\\ncase "$1" in\\n-Q) echo ssh-ed25519; [ %s = pq ] && echo ssh-mldsa44-ed25519 ;;\\n-V) echo "OpenSSH_%s, OpenSSL 3" >&2 ;;\\n*) echo "%s $*" ;;\\nesac\\n' "$kind" "$version" "$dir/$tool" > "$dir/$tool"
    chmod +x "$dir/$tool"
  done
}
_pq_ssh_capable_dir() { real__pq_ssh_capable_dir; }
EXTRA=""
_pq_ssh_extra_dirs() { [ -z "$EXTRA" ] || echo "$EXTRA"; }
# Only the basic utilities, so the host's own OpenSSH stays out of the way
mkdir -p "$HOME/sys"
for util in sh bash grep cat mkdir rm ln chmod head find mv tee env git readlink; do
  printf '#!/bin/sh\\nexec "%s" "$@"\\n' "$(type -P "$util")" > "$HOME/sys/$util"
  chmod +x "$HOME/sys/$util"
done
# The first rm can itself be a wrapper that looks for the next one on PATH, as
# in Claude Code sessions, and would find this one again
printf '#!/bin/sh\\nPATH="%s" exec "%s" "$@"\\n' "$PATH" "$(type -P rm)" > "$HOME/sys/rm"
BASE_PATH="$HOME/sys"
OLD=(ssh ssh-keygen ssh-add ssh-agent scp sftp ssh-keyscan)
SHIM="$HOME/.local/share/adaptive/ssh/bin"`

      it('links the post-quantum tools when an older copy comes first', () => {
        const result = runPqStep(`${fakes}
openssh old old "\${OLD[@]}"; openssh new pq "\${OLD[@]}"
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "ACTIVE: $(type -P ssh) $(type -P ssh-keygen)"
ssh -Q key | grep mldsa
echo "SOURCE: $(cat "$SHIM/../source")"
[ -L "$SHIM/ssh-agent" ] && echo "LINKED"`, { host: 'mac' })
        expect(result.stderr).toContain('/new')
        expect(result.stderr).toMatch(/ssh\S* → \S+\/old\/ssh \S*\(OpenSSH_9\.9p2\)/)
        expect(result.stderr).toContain('OpenSSH_10.3p1')
        expect(result.stdout).toContain('ASKED: Run the SSH tools from')
        expect(result.stdout).toMatch(/ACTIVE: \S+\/adaptive\/ssh\/bin\/ssh \S+\/adaptive\/ssh\/bin\/ssh-keygen/)
        expect(result.stdout).toContain('ssh-mldsa44-ed25519\n')
        expect(result.stdout).toMatch(/SOURCE: \S+\/new\n/)
        expect(result.stdout).toContain('LINKED')
        expect(result.stdout).toContain('INSTALLED: post-quantum SSH tools on PATH')
      })

      it('does not replace the active tools when the candidate rejects the config', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh
openssh new pq ssh
cat >> "$HOME/new/ssh" <<'SSH'
if [ "$1" = -G ]; then
  echo "/example/config: line 4: Bad configuration option: usekeychain" >&2
  exit 255
fi
SSH
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "ACTIVE: $(type -P ssh)"
[ -e "$SHIM" ] || echo "NO SHIMS"`)
        expect(result.stderr).toContain('/example/config: line 4:')
        expect(result.stdout).toMatch(/ACTIVE: \S+\/old\/ssh/)
        expect(result.stdout).toContain('NO SHIMS')
      })

      it('finds a single shadowed tool even when ssh itself is current', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh-keygen; openssh new pq ssh ssh-keygen ssh-add
PATH="$HOME/new:$HOME/old:$BASE_PATH"
openssh first old ssh-keygen
PATH="$HOME/first:$PATH"
bootstrap_pq_ssh_precedence`)
        expect(result.stderr).toMatch(/ssh-keygen\S* → \S+\/first\/ssh-keygen/)
        expect(result.stderr).not.toMatch(/\bssh\S* → /)
        expect(result.stderr).not.toMatch(/ssh-add\S* → /)
      })

      it('follows a hand-made link to the full install it belongs to', () => {
        const result = runPqStep(`${fakes}
openssh old old "\${OLD[@]}"; openssh "brew/opt/openssh/bin" pq "\${OLD[@]}"
mkdir -p "$HOME/local"
ln -s "$HOME/brew/opt/openssh/bin/ssh" "$HOME/local/ssh"
ln -s ../brew/opt/openssh/bin/ssh-keygen "$HOME/local/ssh-keygen"
PATH="$HOME/local:$HOME/old:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "SOURCE: $(cat "$SHIM/../source")"
echo "ACTIVE: $(type -P ssh-add)"`, { host: 'mac' })
        expect(result.stderr).toMatch(/ssh-add\S* → \S+\/old\/ssh-add/)
        expect(result.stderr).toMatch(/scp\S* → \S+\/old\/scp/)
        expect(result.stderr).not.toMatch(/\bssh\S* → /)
        expect(result.stderr).not.toMatch(/ssh-keygen\S* → /)
        expect(result.stdout).toMatch(/SOURCE: \S+\/brew\/opt\/openssh\/bin\n/)
        expect(result.stdout).toMatch(/ACTIVE: \S+\/adaptive\/ssh\/bin\/ssh-add/)
      })

      it('finds an upgrade that is not on PATH at all', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh brew pq ssh ssh-add
EXTRA="$HOME/brew"; PATH="$HOME/old:$BASE_PATH"
bootstrap_pq_ssh_precedence
echo "ACTIVE: $(type -P ssh-add)"`, { host: 'mac' })
        expect(result.stderr).toMatch(/ssh-add\S* → not on PATH/)
        expect(result.stdout).toMatch(/ACTIVE: \S+\/adaptive\/ssh\/bin\/ssh-add/)
      })

      it('leaves a follow-up and changes nothing when declined', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh new pq ssh
PATH="$HOME/old:$HOME/new:$BASE_PATH"
confirm() { return 1; }
bootstrap_pq_ssh_precedence
[ -e "$SHIM" ] || echo "NO SHIMS"`)
        expect(result.stdout).toContain('NO SHIMS')
        expect(result.stdout).toMatch(/TODO: put \S+\/new before older OpenSSH copies in PATH/)
      })

      it.each([
        ['the first copy already supports the keys', 'openssh new pq ssh; openssh old old ssh; PATH="$HOME/new:$HOME/old:$BASE_PATH"'],
        ['no copy supports the keys', 'openssh old old ssh; PATH="$HOME/old:$BASE_PATH"']
      ])('says nothing when %s', (_, setup) => {
        const result = runPqStep(`${fakes}\n${setup}\nbootstrap_pq_ssh_precedence; echo "CODE: $?"`)
        expect(result.stderr).not.toContain('WARN')
        expect(result.stdout).toContain('CODE: 0')
        expect(result.stdout).not.toContain('ASKED')
      })

      it('is satisfied by its own links on the next run', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh new pq ssh
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence > /dev/null 2>&1
confirm() { echo "ASKED AGAIN"; }
bootstrap_pq_ssh_precedence`)
        expect(result.stdout).not.toContain('ASKED AGAIN')
      })

      it('stops using its links once the linked OpenSSH is removed', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh new pq ssh
PATH="$HOME/old:$HOME/new:$BASE_PATH"
bootstrap_pq_ssh_precedence > /dev/null 2>&1
rm -r "$HOME/new"
PATH="$HOME/old:$BASE_PATH"
use_adaptive_editor_paths
echo "ACTIVE: $(type -P ssh)"`)
        expect(result.stdout).toMatch(/ACTIVE: \S+\/old\/ssh\n/)
      })

      it('writes wrapper scripts on Windows and points git at the tools', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh "Program Files/OpenSSH" pq ssh ssh-keygen
PATH="$HOME/old:$BASE_PATH"; EXTRA="$HOME/Program Files/OpenSSH"
user_key
bootstrap_step_pq_ssh
[ -L "$SHIM/ssh" ] || echo "SCRIPT"
"$SHIM/ssh-keygen" -t x`, { host: 'windows' })
        expect(result.stdout).toContain('SCRIPT')
        expect(result.stdout).toMatch(/Program Files\/OpenSSH\/ssh-keygen -t x/)
        expect(result.stdout).toMatch(/TODO: make Git use it: git config --global core\.sshCommand "\S+\/Program Files\/OpenSSH\/ssh"/)
        expect(result.stderr).toContain('already enabled')
      })

      it('records the physical installation path on Windows', () => {
        const result = runPqStep(`${fakes}
openssh new pq "\${OLD[@]}"
MOCK_COMMANDS="$MOCK_COMMANDS cygpath "
cygpath() { [ "$1" = -am ] && echo 'C:/PortableGit/usr/bin'; }
_pq_ssh_install_dir "$HOME/new"`, { host: 'windows' })
        expect(result.stdout).toContain('C:/PortableGit/usr/bin\n')
      })

      it('passes the physical debug log path to a portable Windows client', () => {
        const result = runPqStep(`
MOCK_COMMANDS="$MOCK_COMMANDS cygpath "
cygpath() { [ "$1" = -am ] && echo 'C:/Git/tmp/probe.log'; }
BOOTSTRAP_SSH_BATCH=1 _pq_ssh_login github.com "$HOME/.ssh/id_rsa" rsa-sha2-512 /tmp/probe.log true`, { host: 'windows' })
        expect(result.calls).toHaveLength(1)
        expect(result.calls[0]).toContain('-v -E C:/Git/tmp/probe.log -- github.com true')
      })

      it('fixes precedence instead of upgrading when an upgrade is installed', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh; openssh brew pq ssh
EXTRA="$HOME/brew"; PATH="$HOME/old:$BASE_PATH"
pq_ssh_supported() { real_pq_ssh_supported; }
host_pkg_manager() { echo brew; }
_pq_ssh_sshd() { return 1; }
user_key
bootstrap_step_pq_ssh`, { host: 'mac' })
        expect(result.calls).toEqual([])
        expect(result.stdout).toContain('INSTALLED: post-quantum SSH tools on PATH\n')
        expect(result.stderr).toContain('already enabled')
      })

      it('puts a fresh upgrade first without asking again', () => {
        const result = runPqStep(`${fakes}
openssh old old ssh
EXTRA="$HOME/brew"; PATH="$HOME/old:$BASE_PATH"
pq_ssh_supported() { real_pq_ssh_supported; }
host_pkg_manager() { echo brew; }
pm_install() { _bootstrap_exec "$@" && openssh brew pq ssh ssh-keygen; }
_pq_ssh_sshd() { return 1; }
bootstrap_step_pq_ssh`, { host: 'mac' })
        expect(result.calls).toEqual(['brew openssh', expect.stringContaining('ssh-keygen -t mldsa44-ed25519')])
        expect(result.stdout.match(/ASKED/g)).toHaveLength(1)
        expect(result.stdout).toContain('INSTALLED: post-quantum SSH tools on PATH OpenSSH upgrade')
      })
    })
  })
})
