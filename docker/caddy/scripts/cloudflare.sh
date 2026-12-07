#!/usr/bin/env bash
# Downloads the current Cloudflare IP ranges and says whether they changed since the last
# run. The ranges go in the (cloudflare-only) snippet of the Caddyfile: when this prints
# [CHANGED], paste the printed line there and reload Caddy.
#
#   scripts/cloudflare.sh
#
# The last list is kept in cloudflare_current.txt, next to this script.
set -euo pipefail

current_file="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/cloudflare_current.txt"

ipv4=$(curl -fsS https://www.cloudflare.com/ips-v4)
ipv6=$(curl -fsS https://www.cloudflare.com/ips-v6)

# One line, sorted, ready to paste after `not remote_ip`
new_list=$(printf '%s\n%s\n' "$ipv4" "$ipv6" | sort | tr '\n' ' ' | sed 's/ $//')
old_list=""
[[ -f "$current_file" ]] && old_list=$(cat "$current_file")

echo "$new_list"

if [[ "$new_list" != "$old_list" ]]; then
  echo "[CHANGED]"
  echo "$new_list" > "$current_file"
else
  echo "[UNCHANGED]"
fi
