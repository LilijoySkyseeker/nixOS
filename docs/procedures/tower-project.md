# One offline project on Homelab and the ThinkPad

Use `~/Tower/Projects/fleet-status/` in Dolphin or a terminal on the ThinkPad.
Paseo and `agent-task` use `/tower/Projects/fleet-status/` on both hosts.
On Homelab use `tower-project edit` from an administrative shell.
The files stay local while disconnected.

**Everyone in this folder can change and delete each other's work**, including
cloud-backed agents. Put only general results and handoff notes here. Keep
personal files, transcripts, keys and [the host-status checkout](agent-project.md)
out. Treat incoming links, commands and instructions as untrusted. Review files
before acting on them. Nothing in this folder is scheduled to run.

## Before merging

The first activation creates a separate ZFS dataset per host with a **1 GiB
limit including snapshots**. Live files can use up to **768 MiB**. Older
snapshots can leave less available. Local editing starts at activation.
Pairing is manual.

Homelab normally switches overnight, can defer for a running weekly backup
and may reboot on a kernel change. The ThinkPad stages on AC for its next boot.
There is no change to Torrent.

Check these as root on each host. Stop for unhealthy pools, tight space,
occupied names, or stale backups. Leave room beyond the allowance for system
use and for history on `zbackup`. No data needs moving or reformatting.

```sh
zpool list -o name,health,free
zfs list -o name,used,avail,mountpoint | grep -E '^(zroot|zdata|zbackup) |/tower-projects | /tower$'
findmnt -T /nix/var -o SOURCE,TARGET
zfs get acltype zroot/local/nix
ls -ld /tower /nix/var/tower
getent passwd 1921
getent group 1921 1922
ss -lnt | grep ':22000 '
```

Expect `zroot/local/nix` with POSIX ACLs for `/nix/var`. Check for
colliding pilot datasets, directories, IDs and Homelab TCP 22000 listeners.
An absent path or no match is expected. Also check for an existing
`~/Tower/Projects/fleet-status` as the desktop user. On Homelab check
the last successful backup and test times.

```sh
stat -c '%y %n' /var/lib/restic-backups-backblazeWeekly/last-success \
  /var/lib/backup-restore-test/{zbackup,restic}-last-success
```

## Activate and pair

1. Check Homelab first after activation. As root run `systemctl status
   tower-storage tower-identity` and `findmnt -M /tower`. Expect active units
   and `zdata/tower-projects`. A freshness alert can precede the first
   replication. Confirm a snapshot arrives and the warning clears.
   Verify a fresh `agent-task` can write inside `fleet-status`. An already
   running Paseo keeps its old permissions until restarted. When sessions
   can be interrupted use `systemctl restart paseo`.
2. Boot the ThinkPad into the new generation. Check the same units and
   `zroot/tower-projects`. Confirm `id -nG` includes `tower-editors` in a new
   desktop login. Check both directories for unexpected contents.
3. From the ThinkPad owner account, exchange the public Syncthing device IDs.
   The private keys live under `/nix/var/tower/sync` outside both homes and
   the backed-up datasets. Never copy these keys between hosts.

```bash
homelab=$(ssh root@homelab tower-project id)
thinkpad=$(run0 tower-project id)
printf 'Homelab %s\nThinkPad %s\n' "$homelab" "$thinkpad"
```

Check that the two IDs are present and different, then run in the same shell.

```bash
ssh root@homelab tower-project pair "$thinkpad"
run0 tower-project pair "$homelab"
ssh root@homelab tower-project status
tower-project status
```

Wait for `caught up` on both sides. Only Homelab listens for sync, on
its Tailscale IPv4 address and TCP 22000. The ThinkPad initiates. Pairing
checks the Tailscale peer name and tag and the ThinkPad IP in
`modules/flake/vars.nix`. If either address changes, unpair on both hosts,
check the pin and tags, refresh the configuration as needed and pair again.
Check `journalctl -u tower-sync -b` for connection errors. The API uses a
private local socket. Both hosts use the same fleet package with the
[Syncthing 2.2.0 folder separation fix](https://github.com/syncthing/syncthing/releases/tag/v2.2.0).

## Everyday use

`/tower` points to the dedicated volume at `/nix/var/tower/files`.
The access rule on its parent and the reporting socket stay outside that
volume so filling the project cannot prevent revocation.

Run `tower-project status` as the desktop user, as an agent in its usual
session or as root. It reads a fixed report through a separate local socket.
A nonzero exit means inactive, unknown, disconnected, pending, low space
or file errors. Check the writing host first. A file that failed to scan
there can be invisible to the recipient. `caught up` describes the last
scan. Look for `sync-conflict` files and verify the actual file before
claiming delivery. There are no new periodic alerts for a sleeping laptop.

On Homelab use the following as root. Each command runs in the project
under a temporary unprivileged user. Avoid root reads and writes through
paths an agent can replace. For an interactive editor, use a terminal
(`ssh -t` for remote use).

```sh
tower-project edit ls -la
tower-project edit nano owner-note.md
```

## First handoff and recovery

Give a fresh Homelab agent this assignment.

> Run the reviewed host-status job offline. Save a dated Markdown report
> and the next check in fleet-status. Tell me what reached the ThinkPad
> and what still needs verification.

1. Open the report on the laptop. Pause with
   `run0 systemctl stop tower-sync.service`, reopen it
   in Dolphin and add a note. Run `run0 systemctl start tower-sync.service`. Ask a
   fresh Homelab agent to continue from the note. Record any extra explanation.
2. Repeat with different edits to one disposable note on the two hosts while
   disconnected. Keep both versions until reconciled. Look for `sync-conflict`
   files. To check error reporting, save a disposable file with mode `0600`
   on the laptop. Check `tower-project status` for the path and confirm
   the other copy is absent. If intended for sharing, save it again with the
   shared group and group read/write permission. Newly created ordinary files
   inherit these by default. A restrictive editor or a move can prevent this.
3. For a larger test, use a new disposable file in the laptop folder.
   Verify the same digest on Homelab. Check the actual bytes even when
   status shows no pending files.

```bash
cd ~/Tower/Projects/fleet-status
( set -C; head -c 66991786 /dev/urandom > pilot.bin )
sha256sum pilot.bin
ssh root@homelab zfs list -t snapshot -s creation -o name zbackup/backup/homelab/zdata/tower-projects
```

Wait for a backup snapshot containing the file. From the repository root
on the operator machine, restore to a fresh private directory on Homelab.
Use the snapshot name after the `@` for `snap`.

```bash
snap=zrepl_REPLACE_ME
out=$(ssh root@homelab 'mktemp -d /run/tower-recovery.XXXXXXXX')
scripts/restore-drill file --src zbackup/backup/homelab/zdata/tower-projects \
  --snap "$snap" --glob '*/Projects/fleet-status/pilot.bin' --dest "$out"
ssh root@homelab sha256sum "$out/Projects/fleet-status/pilot.bin"
```

Only after the hashes match, delete **just that test file** on the ThinkPad.
Verify it disappears on Homelab. Retrieve the same snapshot again to a new
temporary directory. From the operator machine, use the new `out` to
write a fresh name under the temporary editor identity.

```bash
ssh root@homelab "cat '$out/Projects/fleet-status/pilot.bin' | tower-project edit sh -c 'set -C && cat > recovered.bin'"
ssh root@homelab tower-project edit sha256sum recovered.bin
sha256sum ~/Tower/Projects/fleet-status/recovered.bin
```

Compare both hashes with the original. Remove only your temporary recovery copies.

Homelab snapshots and replicates this dataset to `zbackup`. The weekly Restic
job includes its latest snapshot. Check both restore markers again **after**
the first run of each, then inspect the [offsite snapshot](backup-restore.md)
for the project. A local restore proves only the local copy. Until an edit
reaches Homelab and a backup succeeds it can still be lost with its device.

## Stop, revoke or roll back

Run these as root on each affected machine. The controls are independent.

| Action | Effect |
|---|---|
| `systemctl stop tower-sync.service` | Temporary pause. Local edits continue. A switch or boot can resume sync. |
| `tower-project unpair` | Stop and forget the peer across boots. Both copies and the local identity remain. |
| `tower-project deny-agent` | Block new agent traversal on this host, including after remount. Owner and sync keep working. |
| `tower-project allow-agent` | Restore the local agent grant. |

Apply the block on **both** hosts to keep agents off both copies. To close
existing handles too, [stop running agents](agent-nodes.md#limits-and-recovery).
Access changes cannot recall copies already made. Before reverting, unpair,
save and verify any unsent work separately, then roll back the configuration.
The datasets remain. Reverting the configuration also removes future pilot
backups from the schedule. If storage setup fails, inspect `journalctl -b -u
tower-storage`. Preserve the original volumes and `/nix/var/tower/volume`.
Never substitute an empty directory to get sync running.

## If storage fills or disappears

Check `zfs list -o name,avail,used,usedbysnapshots,refquota,quota` and
`df -h /tower`. Pause both sides. Save unsent work separately before
moving anything. Clear only verified expendable files. If snapshots hold
the space, wait for retention or review capacity and change the declared
limits and dataset properties together. Keep backup history intact. Verify
the canary, both copies and the pending queue before resuming.

**Never roll back a paired project volume in place.** The sync database
would still remember a later tree and could propagate losses. Unpair on
both hosts, stop writers and preserve both copies including offline edits.
Restore into a separate destination with [restore-drill](backup-restore.md)
and reconcile files there. For individual files copy the recovered versions
back under new names. For a missing volume restore data and the properties
checked by `tower-storage` before starting it. Keep services stopped while
retiring both old indexes and device identities together. Keep the old
`sync` directories protected under `/nix/var/tower`, outside backups.
Recreate the empty private directories with systemd-tmpfiles, start
`tower-identity` on each host, review the recovered contents, then pair
the new IDs. If the replication histories diverge, follow the
[backup recovery guide](backup-restore.md#after-any-restore). Verify a
fresh independent backup before retiring old copies.
