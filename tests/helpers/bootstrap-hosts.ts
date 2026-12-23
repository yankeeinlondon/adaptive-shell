/**
 * Each remote host is a directory under $HOME/remote holding its own
 * ~/.ssh/authorized_keys; the real append command runs against it.
 * A missing directory is unreachable, and `no-pq` marks an OpenSSH
 * that predates the post-quantum key. `host <alias> <hostname>
       * <identityfile...>` writes what `ssh -G` resolves for an alias.
 */
export const hosts = `
mkdir -p "$HOME/.ssh"
echo 'ssh-rsa OLD' > "$HOME/.ssh/id_rsa_old.pub"; : > "$HOME/.ssh/id_rsa_old"
echo 'ssh-rsa NEW' > "$HOME/.ssh/id_rsa.pub"; : > "$HOME/.ssh/id_rsa"
echo 'ssh-mldsa44-ed25519 PQ' > "$HOME/.ssh/id_mldsa44_ed25519.pub"; : > "$HOME/.ssh/id_mldsa44_ed25519"
DEFAULTS="~/.ssh/id_rsa ~/.ssh/id_ecdsa ~/.ssh/id_ecdsa_sk ~/.ssh/id_ed25519 ~/.ssh/id_ed25519_sk"
host() {
  local alias="$1" name="$2" file
  shift 2
  mkdir -p "$HOME/g"
  { echo "user ken"; echo "hostname $name"; echo "port 22"; for file in "$@"; do echo "identityfile $file"; done; } > "$HOME/g/$alias"
  echo "Host $alias" >> "$HOME/.ssh/config"
}
remote() {
  mkdir -p "$HOME/remote/$1/.ssh"
  printf "$2" > "$HOME/remote/$1/.ssh/authorized_keys"
}
ssh() { [ "$1" = -G ] && { [ "\${!#}" = git@github.com ] || cat "$HOME/g/\${!#}"; }; }
ssh-keygen() {
  local kind blob
  read -r kind blob < "\${!#}" || return 1
  printf '4096 SHA256:%s test (%s)\\n' "$blob" "$kind"
}
_bootstrap_exec() {
  recording__bootstrap_exec "$@" || return
  [ "$1" = ssh ] || return 0
  shift
  local key="" alias="" accepted debug_log="" fingerprint
  while [ $# -gt 0 ]; do
    case "$1" in
      -i) key="$2"; shift 2 ;;
      -o) shift 2 ;;
      -E) debug_log="$2"; shift 2 ;;
      -T|-v|--) shift ;;
      *) alias="$1"; shift; break ;;
    esac
  done
  local home="$HOME/remote/$alias"
  if [ ! -d "$home" ]; then echo "ssh: connect to host $alias port 22: Operation timed out" >&2; return 255; fi
  accepted="$(cat "$key.pub")"
  if [ -e "$home/no-pq" ] && [ "\${key##*/}" = id_mldsa44_ed25519 ] || ! grep -qxF "$accepted" "$home/.ssh/authorized_keys"; then
    echo "$alias: Permission denied (publickey)." >&2
    return 255
  fi
  if [ -n "$debug_log" ]; then
    fingerprint="\${accepted#* }"
    if [ -e "$home/other-rsa" ] && [[ "$key" == */id_rsa ]]; then
      fingerprint=OTHER
    fi
    if [ ! -e "$home/reused-connection" ]; then
      printf 'debug1: Server accepts key: %s RSA SHA256:%s explicit\\r\\n' "$key" "$fingerprint" >> "$debug_log"
      [ ! -e "$home/partial-auth" ] || return 255
      if [ -e "$home/alternate-private-key" ]; then
        printf 'debug1: Trying private key: another-key\\r\\n' >> "$debug_log"
      fi
      printf 'Authenticated to %s ([10.0.0.2]:22) using "publickey".\\r\\n' "$alias" >> "$debug_log"
    fi
  fi
  HOME="$home" sh -c "$*"
}
show() { echo "== $1"; cat "$HOME/remote/$1/.ssh/authorized_keys"; }`

export const fleet = `${hosts}
host home 10.0.0.2 '~/.ssh/id_rsa'
host legacy 10.0.0.3 '%d/.ssh/id_rsa'
host plain plain.lan $DEFAULTS
host gone gone.lan '~/.ssh/id_rsa'
host stranger stranger.lan '~/.ssh/id_rsa'
host modern modern.lan '~/.ssh/id_ed25519'
host gh github.com '~/.ssh/id_rsa'
remote home 'ssh-rsa OLD\\n'
remote legacy 'ssh-rsa OLD'
touch "$HOME/remote/legacy/no-pq"
remote plain 'ssh-ed25519 X\\nssh-rsa OLD\\nssh-rsa NEW\\n'
remote stranger 'ssh-ed25519 OTHER\\n'
remote gh ''`

/** The ssh calls made after the unattended checks. */
export const logins = (calls: string[]) => calls.filter(call => call.startsWith('ssh ') && !call.includes('BatchMode=yes'))

export const PROMPT = '.local/share/adaptive/ssh/update-authorized-keys.md'
