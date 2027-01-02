# Administer a NixOS guest

Use `agent-vm` for general work where a project needs its own OS, packages
and services. Ordinary agents have root in their guests. Use `agent-task`
alone for a simple job. A physical host change still goes through the
fleet repository.

For a stateless service that should keep running with its authors offline,
see [The Works on Torrent](works.md).

## First boot

Run as `agent` on Torrent, the ThinkPad or Homelab. Prefer Torrent for
large builds. Check available storage, the shared agent memory budget
and laptop power before starting. The two smaller hosts share 3 GiB of
RAM across agent jobs. On Homelab keep to one small, low-churn guest.
The agent has an 8 GiB home quota that `df` alone cannot verify. There,
`install`, `start` and `deploy` stop when `du -sx` estimates at least 6 GiB
in the agent home. This leaves room for other work at the time of the
check only. The agent cannot read the actual ZFS counters. A guest can
still grow enough to prevent Paseo from starting.

```sh
hostname
agent-task ls
df -h /home/agent /nix
systemctl show agent.slice -p MemoryCurrent -p MemoryMax
agent-vm init pilot
agent-vm install pilot
agent-vm start pilot
agent-vm ssh pilot 'hostname; id; df -h / /srv'
```

Expect `workshop`, uid 0 and a separate disk at `/srv`. Names start
with a lowercase letter and may include lowercase letters, digits and
hyphens, up to 31 characters. Each name refers to a local VM. A matching
name elsewhere does not imply shared data.

- `init` commits a starter in `~/work/repos/vm-pilot` without a remote.
  Its flake starts with the fleet's unstable pin. Maintain its lock
  independently. Review an existing project before using it in place of
  the starter. With a reviewed checkout at that path, skip `init`.
- `install` builds a bootable guest and selects a **fresh OS**. Only the
  first install in a new state directory creates an empty 512 MiB
  application disk. Missing data in an existing directory stops the install.
  The sparse OS disk starts at 6 GiB or the size of the image if larger.
- `start` uses one virtual CPU and 768 MiB of guest RAM inside the existing
  agent slice. The task can outlive the conversation. A guest reboot exits
  QEMU. After either guest or host reboot, run `start` again.

## Change a service

Edit `services.nix` in the guest repository. For a simple trial, add this
inside its attribute set.

```nix
services.nginx = {
  enable = true;
  virtualHosts.localhost.locations."/version".return = "200 hello";
};
```

Keep persistent application data on `/srv`. The guest permits recovery
logins if that mount fails. Make dependent units wait for the mount and
fail closed. For example, for a site serving files from `/srv` add
`systemd.services.nginx = { requires = [ "srv.mount" ]; after = [ "srv.mount" ]; };`.
Commit new files so Nix sees them. The build also sees uncommitted edits
to tracked files.

```sh
agent-vm deploy pilot
agent-vm ssh pilot 'systemctl is-active nginx && curl -fsS http://localhost/version'
agent-vm status pilot
agent-vm rollback pilot
agent-vm stop pilot
```

`deploy` builds as an ordinary Nix client, copies the closure to the
guest and tries it with `switch-to-configuration test`. It opens a new
SSH session and checks the active system and `/srv` before setting the
guest boot profile. If the trial breaks login, stop the task and start
again to boot the prior system. This cannot undo data changes, and a
successful login does not prove that the application or next boot works.

After a partial failure, check the running and selected systems (the two
store paths in `status`) and verify the actual service before retrying.
If a failed trial is running, `rollback` returns to the selected system.
When the paths already match, it goes back one profile generation.
It leaves files, databases and Git as they are. Reconcile the project
before the next deploy.

## When a service is finished

Ordinary restarts keep both disks. Experiment freely in the development
guest. A service that still needs its hand edits can be **M2 Usable**.
Before calling it **M3 Finished**, commit the setup, lock file, data
requirements and recovery steps. Prove the result in a separate guest.
Reinstalling the development guest would still reuse its entire `/srv`.

For the example above, commit the working version in `vm-pilot`. Check
capacity first. If a second guest would crowd the original, wait or use
another authorized machine with the reviewed project. Check that
`git rev-parse HEAD` in both projects matches the intended commit. Git
history and data stay local unless you explicitly transfer them.

```bash
(
  set -eu
  src="$HOME/work/repos/vm-pilot"
  rev=$(git -C "$src" rev-parse --verify 'HEAD^{commit}')
  name="trial-$(cut -c1-12 /proc/sys/kernel/random/uuid)"
  dst="$HOME/work/repos/vm-$name"
  state="$HOME/.local/state/agent-vm/$name"
  echo "Checking $rev in $name"
  test ! -e "$state" && test ! -L "$state" || exit 1
  test ! -e "$dst" && test ! -L "$dst" || exit 1
  git clone --no-local --no-checkout "$src" "$dst"
  git -C "$dst" switch --detach "$rev"
  agent-vm install "$name"
  stop_trial() {
    if systemctl is-active --quiet "agent-task@vm-$name.service"; then
      agent-vm stop "$name" || agent-task stop "vm-$name"
    fi
  }
  trap stop_trial EXIT
  agent-vm start "$name"
  reply=$(agent-vm ssh "$name" 'curl -fsS --retry 20 --retry-delay 1 \
    --retry-connrefused --max-time 3 --retry-max-time 30 http://localhost/version')
  test "$reply" = hello
)
```

The fallback can cut power to the disposable guest if SSH fails. Keep a
bounded readiness wait when adapting the check. For a stateful service,
restore only the documented inputs into the fresh data disk. Use a safe
copy or synthetic example and check its contents through the application.
Keep the original disks untouched.

Record the revision, inputs, result and any untested limits in the
project. The host's Nix cache can mask unavailable sources. If the check
fails, diagnose why and retry from clean state. After shutdown, retire
the disposable guest's checkout and state once you have confirmed their
identity and no longer need them. Keep the development guest available
for comparison.

**M4 Proven** takes a track record under real conditions. For a backup
service, include a successful restore and verification of the contents.

## Control and recovery

QEMU runs as `agent`. The guest gets two virtual disks, a fresh SSH public
key and a virtual network isolated by default. The host reaches guest SSH through a
private Unix socket. There is no host TCP listener, filesystem share, SSH
agent forwarding or default internet route. To pass in an approved input,
use `agent-vm ssh pilot 'cat >/srv/example' <example`. Keep secrets and
private files out. A VM can change all its own data and misrepresent its
own status. Treat results as untrusted input.

For general work authorized to use the ordinary account's network,
`agent-vm start pilot --agent-network` enables user-mode IPv4 networking
for this run. A guest can then send out anything it holds and reach
permitted local services, including via QEMU's host alias. This is
broader than public web access. Check the contents of both disks first.
There is no new host TCP listener. The next plain `start` is isolated.

The ordinary agent account can control every VM it runs. Anyone able to
start an agent task can use KVM directly, including via paired agent SSH.
The launcher hides nested virtualization from the guest. An agent can
choose another launcher. The host enforces permissions,
network filtering and the shared resource limits. The ThinkPad and Homelab
expose KVM to agent tasks, leaving it out of their Paseo services. A machine
with virtualization disabled cannot start a guest.

**Stop.** Prefer `agent-vm stop pilot`. If SSH breaks, `agent-task stop
vm-pilot` requests a virtual power button press. The owner can independently
run `systemctl stop agent-task@vm-pilot.service` as host root. Check
`systemctl is-active agent-task@vm-pilot.service`. When stopping the task,
systemd gives a responding guest about ten seconds to shut down before
terminating QEMU. An unresponsive guest can lose writes. Homelab's 03:00
update can reboot the host after a kernel change. The VM stays off.
Restart running guests to pick up a host QEMU update.

**Revoke.** Stopping one instance permits another start. To withdraw
authority, use the [fleet stop procedure](tower-ssh.md#if-one-host-may-be-compromised)
and keep agents off while removing the grant. Disabling a link alone
leaves running tasks alive. The host-side QEMU control socket
(`power.sock`) is powerful. Keep it private to this account.

**Inspect.** Check `agent-task log vm-pilot` and `agent-vm status pilot`.
Under `~/.local/state/agent-vm/pilot`, `boot.log` holds up to the first
128 KiB of the latest serial output. Treat it as untrusted text.
The `os` link selects a `system.*` directory. Each contains a disk overlay
and a Nix GC root for its exact base image. Keep them at their original
paths. Old directories retain space until deliberately retired. Check
`os` and verify recovery before removing an obsolete one.

**Storage.** Check both guest and host free space if a build, copy or write
fails. Host quota errors can surface as I/O errors in the guest. Check
the guest's generations before removing any to free space. In a guest
root shell `nix-collect-garbage` preserves rooted generations. Keep a
working rollback. After a large cleanup, `agent-vm ssh pilot 'fstrim -v /
&& fstrim -v /srv'` lets the host reclaim unused blocks. Snapshots can
retain both disks after deletion and use space outside the live quota.
On Homelab the owner can inspect the counters with
`zfs get userused@1919,userquota@1919 zroot/local/state`.

**Recover.** A failed `/srv` mount leaves a recovery shell via
`agent-vm ssh pilot`. Check `systemctl status srv.mount`. Stop the guest
before copying `data.raw`. Preserve the original and check a separate
copy with `e2fsck -fn` as an unprivileged user. Restore a known good
copy as needed. Installing a fresh OS cannot fix a damaged data disk.

After restoring a host, recover the Git project and `data.raw`. Use
`install` to build a fresh OS before starting. An old overlay needs its
exact original base, which may be absent from a home backup. Never attach
it to a rebuilt image just because the Nix store path matches.

After a clean stop, `agent-vm install pilot` and `agent-vm start pilot`
replace the OS while reattaching `/srv`. Guest root can erase either disk.
Keep an independent, verified backup for anything valuable. A running VM
captured by an existing host snapshot may need crash recovery. The tool
does not move data or Git history between machines.
