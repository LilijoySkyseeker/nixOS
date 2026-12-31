die() { echo "agent-vm: $*" >&2; exit 1; }
usage() {
  cat >&2 <<'USAGE'
agent-vm init NAME        create a local Git project with a starter guest
agent-vm install NAME     install or replace its OS while stopped, keep /srv
agent-vm start NAME       start an isolated guest until stopped or reboot
  add --agent-network     allow the ordinary agent's IPv4 access for this run
agent-vm ssh NAME [CMD]   run a command or open a root shell in the guest
agent-vm deploy NAME      build the guest from Git's working tree and switch
agent-vm rollback NAME    undo an unpromoted trial or go back one generation
agent-vm stop NAME        clean shutdown (fallback: agent-task stop vm-NAME)
agent-vm status NAME      show the agent task, disks and active guest system
USAGE
  exit 2
}
[[ $(id -un) == agent ]] || die 'Run only as the ordinary agent account.'
[[ ${2:-} =~ ^[a-z][a-z0-9-]{0,30}$ ]] || usage
action=$1 name=$2; shift 2
if [[ $action != ssh && $# != 0 ]]; then
  [[ $action == start && $# == 1 && $1 == --agent-network ]] || usage
fi

umask 077
repo=/home/agent/work/repos/vm-$name
base=/home/agent/.local/state/agent-vm
state=$base/$name
task=vm-$name
target=workshop.invalid
guest="$repo#nixosConfigurations.workshop.config.system.build"
unit="agent-task@$task.service"
active() { systemctl is-active --quiet "$unit"; }
stopped() {
  case $(systemctl show -p ActiveState --value "$unit") in
    inactive|failed) return 0 ;;
    *) return 1 ;;
  esac
}
remote() { ssh -F "$state/ssh_config" "$target" "$@"; }

mkdir -p "$base"
if [[ $action != ssh && $action != status ]]; then
  exec 8>"$base/$name.lock"
  flock -n 8 || die "$name has another operation in progress"
fi

# The task cannot query ZFS. Estimate live usage and leave 2 GiB of
# Homelab's 8 GiB user quota for an update, other agents and Paseo.
if [[ $(</proc/sys/kernel/hostname) == homelab && $action =~ ^(install|start|deploy)$ ]]; then
  used=$(du -sx -B1 /home/agent) || die 'Cannot estimate home usage. Check space and retry.'
  (( ${used%%[[:space:]]*} < 6 * 1024 ** 3 )) ||
    die 'Homelab agent home uses at least 6 GiB. Check the quota and free space first.'
fi

case "$action" in
init)
  [[ ! -e $state ]] || die "$state already exists"
  mkdir "$repo"
  cp "$template"/*.nix "$repo/"
  cp "$lock" "$repo/flake.lock"
  cd "$repo"
  chmod u+w ./*.nix flake.lock
  git init -b main
  git add flake.nix flake.lock machine.nix services.nix
  git commit -m 'Start an independently managed NixOS guest'
  echo "Edit $repo/services.nix, then agent-vm install $name"
  ;;
install)
  stopped || die "Stop $task before replacing its OS"
  [[ -f $repo/flake.lock ]] || die "Expected a pinned guest project in $repo"
  if [[ ! -e $state ]]; then
    fresh=$(mktemp -d "$base/.new.XXXXXXXX")
    trap 'rm -f -- "$fresh/data.raw"; rmdir "$fresh"' EXIT
    truncate -s 512M "$fresh/data.raw"
    mkfs.ext4 -q -L workshop-data "$fresh/data.raw"
    mv -T "$fresh" "$state"
    trap - EXIT
  fi
  cd "$state"
  [[ -s data.raw ]] || die 'Missing /srv disk. Restore it before continuing.'
  # Leave the old OS and its Nix GC root intact, even on a failed install.
  dir=$(mktemp -d system.XXXXXXXX)
  nix build --no-update-lock-file --out-link "$dir/image" "$guest.image"
  [[ -f $dir/image/workshop.img && ! -L $dir/image/workshop.img ]] ||
    die 'Expected a regular workshop.img in the guest output'
  qemu-img create -f qcow2 -F raw -b "$PWD/$dir/image/workshop.img" "$dir/root.qcow2"
  # Leave space for the next system closure without shrinking larger images.
  if (( $(stat -c %s "$dir/image/workshop.img") < 6 * 1024 ** 3 )); then
    qemu-img resize -f qcow2 "$dir/root.qcow2" 6G
  fi
  ln -s "$dir" "$dir/current"
  mv -Tf "$dir/current" os
  echo "Installed $state/$dir. Start with agent-vm start $name"
  ;;
start)
  stopped || die "$task is already running or changing state"
  cd "$state"
  [[ -s os/root.qcow2 && -s os/image/workshop.img && -s data.raw ]] ||
    die 'Incomplete VM. Check both disks and the base image.'
  # Never consult a previous run's endpoint during startup.
  rm -f -- ssh_config
  if [[ $# == 1 ]]; then
    echo 'Agent network enabled. The guest can contact allowed host services and send data out.' >&2
  fi
  agent-task start "$task" -- "$boot" "$@"
  for _ in {1..60}; do
    active || die "Task exited. Check agent-task log $task"
    if [[ -s ssh_config ]] && remote true </dev/null 2>/dev/null; then
      remote 'mountpoint -q /srv' </dev/null ||
        die "Guest reachable but /srv is unavailable. Recover with agent-vm ssh $name"
      echo "$task ready. Run agent-vm ssh $name"
      exit 0
    fi
    sleep 1
  done
  die "No response from $task. Inspect the task before retrying."
  ;;
ssh)
  active || die "$task is stopped"
  remote "$@"
  ;;
deploy)
  active || die "$task is stopped"
  system=$(nix build --no-update-lock-file --out-link "$state/built" --print-out-paths "$guest.toplevel")
  [[ $system =~ ^/nix/store/[a-z0-9]{32}-[-a-zA-Z0-9+._=]+$ ]] ||
    die 'Expected exactly one guest system'
  NIX_SSHOPTS="-F $state/ssh_config" nix copy --no-check-sigs --to "ssh://root@$target" "$system"
  # Try it before changing the boot profile. A new SSH session must work.
  remote "mountpoint -q /srv && $system/bin/switch-to-configuration test" </dev/null
  remote "bash -se -- $system" <<'GUEST'
test "$(readlink -f /run/current-system)" = "$1"
mountpoint -q /srv
nix-env -p /nix/var/nix/profiles/system --set "$1"
"$1/bin/switch-to-configuration" boot
GUEST
  ;;
rollback)
  active || die "$task is stopped"
  remote 'bash -se' <<'GUEST'
profile=/nix/var/nix/profiles/system
# A failed trial may already be running without being selected for boot.
if [[ $(readlink -f /run/current-system) == "$(readlink -f "$profile")" ]]; then
  nix-env -p "$profile" --rollback
fi
"$profile/bin/switch-to-configuration" switch
test "$(readlink -f /run/current-system)" = "$(readlink -f "$profile")"
GUEST
  ;;
stop)
  active || die "$task is stopped"
  # The guest can power off before sshd returns a status.
  timeout 10 ssh -n -F "$state/ssh_config" "$target" 'systemctl poweroff --no-block' ||
    echo 'No shutdown acknowledgement. Checking the host task.' >&2
  for _ in {1..30}; do
    stopped && exit 0
    sleep 1
  done
  die "Still running. Check the guest before requesting an external stop: agent-task stop $task"
  ;;
status)
  agent-task status "$task"
  if [[ -d $repo/.git ]]; then git -C "$repo" status -sb; fi
  if [[ -d $state ]]; then
    du -h --max-depth=1 "$state"
    readlink "$state/os" || echo 'No installed OS'
  fi
  if active; then remote 'readlink -f /run/current-system /nix/var/nix/profiles/system; df -h / /srv'; fi
  ;;
*) usage ;;
esac
