# Tab completion for docker-manage (and its alias dm)
_docker_manage() {
  local cur="${COMP_WORDS[COMP_CWORD]}" cmd="${COMP_WORDS[1]:-}" opts=""
  if [ "$COMP_CWORD" -eq 1 ]; then
    opts="ps recreate down up restart help"
  else
    case "$cmd" in
      down) opts="--hard --dry-run" ;;
      up|restart) opts="--all --hard --dry-run" ;;
      recreate) opts="--dry-run" ;;
    esac
  fi
  # A stack name, from the folders of the stacks
  local d
  if [ "$COMP_CWORD" -ge 2 ] && [ "$cmd" != help ]; then
    for d in "${STACKS_DIR:-/srv/docker}"/*/; do
      d="${d%/}"; opts="$opts ${d##*/} ${d##*/[0-9]*_}"
    done
  fi
  mapfile -t COMPREPLY < <(compgen -W "$opts" -- "$cur")
}
complete -F _docker_manage docker-manage dm
