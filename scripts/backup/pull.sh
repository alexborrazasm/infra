#!/usr/bin/env bash
# Keeps a copy of the backups on this machine: for each host, copies the new snapshots
# from the backup server (restic copy over SFTP) into a local repository and checks it.
#
#   scripts/backup/pull.sh [options] [host ...]
#
#   host            hosts to pull (default: every host with backup_password_env in
#                   ansible/inventories/*/host_vars/<host>.yml)
#   --prune         afterwards, apply the retention (forget + prune) on the server
#                   and on the local copy
#   --prune-dry-run same, but only print what would be removed
#
# The rest-server is append-only, so the hosts cannot delete their backups. Pruning
# goes over SFTP, straight to the repository files, with the jailed account: that is
# the only place the repository password is typed, nothing about it is stored on the
# server. Without one of the prune options nothing is ever deleted.
#
# Passwords: the variable each host names in backup_password_env (RESTIC_PASSWORD_CLOUD
# for cloud). It is read from the environment, else from ansible/.env or
# ansible/.env.<inventory> (only that one line: the files are never run as shell code
# and nothing is printed), else asked.
#
# Settings, from the environment:
#   SERVER         SFTP account of the backup server           (default: restic@nas)
#   SERVER_DIR     folder with the repositories, as seen over SFTP   (default: /data)
#   SSH_KEY        private key for that account, if not the default one
#   DEST           where the local repositories go    (default: scripts/backup/repos)
#   KEEP_SERVER    retention for --prune on the server   (default: 7 daily, 4 weekly,
#                  6 monthly, 2 yearly)
#   KEEP_LOCAL     retention for --prune on this machine (default: 1 daily, 4 weekly,
#                  6 monthly, 1 yearly)
#   ENV_FILE       a single .env to read passwords from (default: ansible/.env and every
#                  ansible/.env.<inventory>)
#
# Do not prune around the nightly backup (05:00 Madrid): pruning locks the repository.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$here/../.."
server="${SERVER:-restic@nas}"
server_dir="${SERVER_DIR:-/data}"
dest="${DEST:-$here/repos}"
keep_server="${KEEP_SERVER:---keep-daily 7 --keep-weekly 4 --keep-monthly 6 --keep-yearly 2}"
keep_local="${KEEP_LOCAL:---keep-daily 1 --keep-weekly 4 --keep-monthly 6 --keep-yearly 1}"
# Every inventory has its own host_vars and its own .env (inventories/home -> .env,
# any other -> .env.<name>)
env_files=()
if [ -n "${ENV_FILE:-}" ]; then
  env_files=("$ENV_FILE")
else
  for f in "$repo_root"/ansible/.env "$repo_root"/ansible/.env.*; do
    case "$f" in *.example) continue ;; esac
    [ -f "$f" ] && env_files+=("$f")
  done
fi

# The host_vars file of a host, in whichever inventory it is
host_vars_file() {
  local f
  for f in "$repo_root"/ansible/inventories/*/host_vars/"$1".yml; do
    [ -f "$f" ] && { printf '%s' "$f"; return 0; }
  done
  return 1
}

prune_mode=""
hosts=()
for arg in "$@"; do
  case "$arg" in
    --prune) prune_mode=apply ;;
    --prune-dry-run) prune_mode=dry ;;
    -h|--help) sed -n '2,/^set -/p' "$0" | sed '$d;s/^# \{0,1\}//' ; exit 0 ;;
    -*) echo "unknown option $arg (see --help)" >&2; exit 2 ;;
    *) hosts+=("$arg") ;;
  esac
done

command -v restic >/dev/null || { echo "restic is not installed" >&2; exit 1; }

# The variable that holds the repository password of a host: the one its host_vars
# names in backup_password_env, or RESTIC_PASSWORD_<HOST> when it names none
password_var() {
  local v="" f
  if f="$(host_vars_file "$1")"; then
    v="$(sed -n 's/^backup_password_env:[[:space:]]*["'\'']\{0,1\}\([A-Za-z0-9_]*\).*/\1/p' "$f" | head -n 1)"
  fi
  [ -n "$v" ] || v="RESTIC_PASSWORD_$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
  printf '%s' "$v"
}

# Without arguments: the hosts that say which variable holds their password
if [ "${#hosts[@]}" -eq 0 ]; then
  for f in "$repo_root"/ansible/inventories/*/host_vars/*.yml; do
    [ -f "$f" ] || continue
    name="$(basename "$f" .yml)"
    [ "$name" != example ] || continue
    grep -q '^backup_password_env:' "$f" && hosts+=("$name")
  done
  [ "${#hosts[@]}" -gt 0 ] || { echo "no host to pull: name one, or set backup_password_env in a host_vars file" >&2; exit 1; }
fi

# The value of one variable of the .env, quotes removed (nothing if it is not there)
env_file_value() {
  local f v
  for f in "${env_files[@]}"; do
    v="$(sed -n "s/^$1=//p" "$f" | head -n 1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/")"
    [ -z "$v" ] || { printf '%s' "$v"; return 0; }
  done
}

# Sets RESTIC_PASSWORD (and the FROM one, which `restic copy` reads) for one host
load_password() {
  local var value
  var="$(password_var "$1")"
  value="${!var:-}"
  [ -n "$value" ] || value="$(env_file_value "$var")"
  if [ -z "$value" ]; then
    [ -t 0 ] || { echo "$var is not set and there is no terminal to ask" >&2; exit 1; }
    read -rsp "Repository password of $1 ($var): " value
    echo
  fi
  export RESTIC_PASSWORD="$value"
  export RESTIC_FROM_PASSWORD="$value"
}

# restic options for the SFTP side
sftp_opts=()
[ -z "${SSH_KEY:-}" ] || sftp_opts=(-o "sftp.args=-i $SSH_KEY")

# prune_repo "<keep options>" <restic options>
prune_repo() {
  local keep="$1"; shift
  # shellcheck disable=SC2086
  if [ "$prune_mode" = dry ]; then
    restic "$@" forget $keep --dry-run
  else
    restic "$@" forget $keep --prune
  fi
}

mkdir -p "$dest"
for host in "${hosts[@]}"; do
  remote="sftp:$server:${server_dir%/}/$host"
  local_repo="$dest/$host"
  printf '\n== %s ==\n' "$host"
  load_password "$host"

  if [ ! -f "$local_repo/config" ]; then
    echo "creating the local repository $local_repo"
    restic "${sftp_opts[@]}" -r "$local_repo" init --from-repo "$remote" --copy-chunker-params
  fi

  echo "copying new snapshots"
  restic "${sftp_opts[@]}" -r "$local_repo" copy --from-repo "$remote"

  echo "checking the local copy"
  restic -r "$local_repo" check

  if [ -n "$prune_mode" ]; then
    echo "retention on the server ($prune_mode)"
    prune_repo "$keep_server" "${sftp_opts[@]}" -r "$remote"
    echo "retention on the local copy ($prune_mode)"
    prune_repo "$keep_local" -r "$local_repo"
  fi
done
echo
echo "done"
