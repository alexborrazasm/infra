#!/usr/bin/env bash
# Generate a Caddy Basic Auth password hash using the Docker container.
# The password is asked interactively, so it never lands in the shell history
# or in the process list.
set -euo pipefail
cd "$(dirname "$0")/.."

SERVICE="${SERVICE:-caddy}"

read -rsp "Password: " PASS; echo
read -rsp "Repeat password: " PASS2; echo

if [ -z "$PASS" ]; then
    echo "Empty password" >&2
    exit 1
fi

if [ "$PASS" != "$PASS2" ]; then
    echo "Passwords do not match" >&2
    exit 1
fi

echo "Generating Caddy password hash..."

printf '%s\n' "$PASS" | docker compose exec -T "$SERVICE" caddy hash-password

unset PASS PASS2
