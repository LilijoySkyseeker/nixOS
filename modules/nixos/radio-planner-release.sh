# Ordinary builds leave the live pair alone. Keep each selected output
# rooted independently of result and publish both choices in one rename.
if [[ $# != 1 || $(id -un) != agent ]]; then
  echo 'usage as agent: radio-planner-release RESULT | rollback' >&2
  exit 2
fi
umask 077
mkdir -p "$state/roots"
exec 9>"$state/lock"
flock 9

current=""
previous=""
if [[ -s $state/verified ]]; then
  read -r current previous < "$state/verified"
fi
if [[ $1 == rollback ]]; then
  release=$previous
else
  release=$(readlink -e -- "$1")
fi
if [[ ! $release =~ ^/nix/store/[^/]+$ || ! -x $release/bin/radio-planner ]]; then
  echo 'no usable Radio Planner package for this selection' >&2
  exit 1
fi

# Test the real listener before changing the boot selection or stopping the
# old build. The first installation can be staged before the host reboots.
check_candidate() (
  tmp=$(mktemp -d)
  systemd-socket-activate --inetd -l "$tmp/http" "$run" "$release" 9>&- &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || :; wait "$pid" || :; unlink "$tmp/http"; rmdir "$tmp"' EXIT
  for _ in {1..100}; do
    [[ ! -S $tmp/http ]] || break
    sleep 0.02
  done
  "$probe" "$tmp/http" "$release"
)
check_candidate
nix build --offline --out-link "$state/roots/${release##*/}" "$release"

select_pair() {
  printf '%s %s\n' "$1" "$2" > "$state/verified.new"
  mv -T "$state/verified.new" "$state/verified"
}

restart_planner() {
  # Same UID, one cgroup. The first connection can start an idle unit.
  pkill --signal TERM --cgroup /agent.slice/radio-planner.service || [[ $? == 1 ]] || return 1
  "$probe" "$socket" "$1"
}

if [[ $release != "$current" ]]; then
  select_pair "$release" "$current"
fi
if [[ ! -S $socket ]]; then
  echo 'Staged for next boot. No live socket to check.' >&2
elif ! restart_planner "$release"; then
  if [[ -n $current ]]; then
    echo "Live check failed. Restoring $current." >&2
    select_pair "$current" "$previous"
    restart_planner "$current"
  else
    unlink "$state/verified"
    pkill --signal TERM --cgroup /agent.slice/radio-planner.service || :
  fi
  if [[ $release != "$current" && $release != "$previous" ]]; then
    unlink "$state/roots/${release##*/}"
  fi
  exit 1
fi

if [[ -n $previous && $release != "$current" && $release != "$previous" ]]; then
  unlink "$state/roots/${previous##*/}"
fi
echo "$release"
