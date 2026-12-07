#!/usr/bin/env bash
# Wrapper around Ansible: picks the inventory, loads that environment's .env and
# runs the command from this folder (so ansible.cfg and relative paths work).
#
#   ./run.sh [env] [tool] <args...>
#
#   env    an inventory under inventories/ (home, brico, ...); home if omitted
#   tool   playbook (default) | galaxy | inventory | adhoc
#
# Examples:
#   ./run.sh playbooks/site.yml --check --diff               # same as `home`
#   ./run.sh brico site.yml -e ansible_host=<public-ip>      # "playbooks/" is optional
#   ./run.sh brico bootstrap.yml --update -u almalinux -e ansible_host=<ip>
#                                    ^ upgrade, reboot if needed, drop old kernels
#   ./run.sh home inventory --graph
#   ./run.sh home galaxy collection install ansible.posix
#
# Secrets: inventories/<env> reads .env (home) or .env.<env> (any other); set
# ENV_FILE=path to use another. Values are taken literally (no shell expansion).
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"

usage() { sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-1}"; }

[[ $# -ge 1 ]] || usage
[[ $1 == -h || $1 == --help ]] && usage 0

# First argument is the environment if it names an inventory; otherwise it is
# `home` and the argument belongs to the command.
if [[ -d "inventories/$1" ]]; then
  env_name="$1"; shift
elif [[ $1 != -* && $1 != *.yml && $1 != *.yaml && $1 != */* ]] \
     && [[ $1 != playbook && $1 != galaxy && $1 != inventory && $1 != adhoc ]]; then
  # a bare word that is not an inventory, a tool or a playbook: probably a typo
  echo "Unknown environment '$1'. Available: $(ls inventories | paste -sd' ')" >&2
  exit 2
else
  env_name=home
fi

tool=playbook
case "${1:-}" in
  playbook|galaxy|inventory|adhoc) tool="$1"; shift ;;
esac

case "$tool" in
  playbook)  bin=ansible-playbook ;;
  galaxy)    bin=ansible-galaxy ;;
  inventory) bin=ansible-inventory ;;
  adhoc)     bin=ansible ;;
esac
command -v "$bin" >/dev/null || {
  echo "$bin not found. Install Ansible: sudo dnf install ansible-core" >&2
  exit 127
}

# Load the environment file: KEY=VALUE lines, # comments, optional quotes.
env_file="${ENV_FILE:-$([[ $env_name == home ]] && echo .env || echo ".env.$env_name")}"
if [[ -f $env_file ]]; then
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
    [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    key="${BASH_REMATCH[2]}"; val="${BASH_REMATCH[3]}"
    if [[ $val =~ ^\"(.*)\"[[:space:]]*$ || $val =~ ^\'(.*)\'[[:space:]]*$ ]]; then val="${BASH_REMATCH[1]}"; fi
    export "$key=$val"
  done < "$env_file"
else
  echo "Note: $env_file not found; running without it (secrets will be empty)." >&2
fi

args=()
case "$tool" in
  playbook|inventory|adhoc) args+=(-i "inventories/$env_name") ;;
esac

if [[ $tool == playbook ]]; then
  # Allow `site.yml` for `playbooks/site.yml`; `--update` means -e bootstrap_update=true
  pb=()
  for a in "$@"; do
    if [[ $a == --update ]]; then pb+=(-e bootstrap_update=true); continue; fi
    if [[ ${#pb[@]} -eq 0 && $a == *.yml && ! -f $a && -f "playbooks/$a" ]]; then a="playbooks/$a"; fi
    pb+=("$a")
  done
  set -- "${pb[@]}"
fi

exec "$bin" "${args[@]}" "$@"
