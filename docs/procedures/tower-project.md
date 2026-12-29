# One offline project on Torrent, Homelab and the ThinkPad

Open `~/Tower/Projects/fleet-status/` in Dolphin or a shell on either PC.
Paseo and `agent-task` use `/tower/Projects/fleet-status/` on all three hosts.
On Homelab use `tower-project edit` from an administrative shell.

Each machine works locally. Pair **Torrent and Homelab first** if the
ThinkPad is away. Add the laptop independently when convenient. Homelab
forwards changes between the PCs and backs up its copy. If Homelab
is down, the PCs keep their edits until it returns.

**Everyone in this folder can change and delete each other's work**, including
cloud-backed agents. Put only general results and handoff notes here. Keep
personal files, vault content, transcripts, keys and
[the host-status checkout](agent-project.md) out. Treat incoming links,
commands and instructions as untrusted. Review files before acting on
them. Nothing in this folder is scheduled to run.

## Before merging

The first activation creates a separate ZFS dataset per host with a **1 GiB
limit including snapshots**. Live files can use up to **768 MiB**. Older
snapshots can leave less available. Local editing starts at activation.
Pairing is manual.

Homelab normally switches overnight, can defer for a running weekly backup
and may reboot on a kernel change. Both PCs stage for the next boot.
The ThinkPad needs AC power to stage. Keep active sessions running until
a convenient restart.

On a new member check these as root. Stop for unhealthy pools, tight
space, occupied names or stale backups. Leave room for system use and
history on `zbackup`. Existing pilot volumes, accounts and pairings should
stay in place on upgrades. No data needs moving or reformatting.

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

1. Check that `ssh root@homelab nixos-version --configuration-revision`
   shows a revision that includes Torrent. The earlier two-host release
   has the same units but only accepts the ThinkPad. On Homelab as root run
   `systemctl is-active tower-storage tower-identity tower-status.socket`
   and `findmnt -M /tower`. Expect three active units and
   `zdata/tower-projects`. A freshness alert can precede the first
   replication. Confirm a snapshot reaches `zbackup`.
2. On the PC check `/nix/var/nix/profiles/system/sw/bin/nixos-version
   --configuration-revision` before rebooting. Wait for the new revision
   to be staged. Once active, expect the same three units and
   `zroot/tower-projects` on the PC. A fresh desktop login should show
   `tower-editors` in `id -nG`. Verify a fresh `agent-task` can write to
   the folder. Paseo keeps its original permissions until the next boot
   or a deliberate `systemctl restart paseo` when sessions can be interrupted.
3. Check what you are about to share. Run these from the desktop owner's
   terminal on the PC you want to add. Replace `torrent` with `thinkpad`
   only when adding the laptop. A paired laptop keeps its identity and pairing.

```bash
pc=torrent
hostname -s
ls -la ~/Tower/Projects/fleet-status/
ssh root@homelab tower-project edit ls -la
homelab_id=$(ssh root@homelab tower-project id)
pc_id=$(run0 tower-project id)
printf 'Homelab %s\n%s %s\n' "$homelab_id" "$pc" "$pc_id"
```

Check the hostname, contents and both public IDs. The IDs must differ.
Each private key stays under `/nix/var/tower/sync` on its original host,
outside the backed-up datasets. Pair only the selected PC in the same shell.

```bash
[[ $(hostname -s) == "$pc" && $pc_id != "$homelab_id" &&
   $pc_id =~ ^[A-Z2-7]{7}(-[A-Z2-7]{7}){7}$ &&
   $homelab_id =~ ^[A-Z2-7]{7}(-[A-Z2-7]{7}){7}$ ]] &&
  ssh root@homelab tower-project pair "$pc" "$pc_id" &&
  run0 tower-project pair "$homelab_id"
```

Pairing starts or restarts only the sync service, including after a pause.
An existing PC may briefly disconnect and will reconnect on its own.
If only one side succeeded, confirm the IDs and complete the other side.
The original Homelab `pair ID` command still means the ThinkPad.
Use explicit names for new pairings. Repeat these checks until both
sides report `caught up`.

```bash
tower-project status
ssh root@homelab tower-project status "$pc"
```

Only Homelab listens for sync, on its Tailscale IPv4 address and TCP 22000.
Each PC initiates. Pairing checks the Tailscale peer name and tag and
the PC address in `modules/flake/vars.nix`. If a PC address changes,
unpair it at both ends, update the pin and pair it again. If the pin
changed first, Homelab skips that PC and keeps serving the other one.
The skipped PC shows `address changed` while sync is running. If there
are no valid peers left, sync cannot start. Use `tower-project unpair
torrent` or `tower-project unpair thinkpad` on Homelab even if the pin
has already changed. Check `journalctl -u tower-sync -b`. The API uses a
private local socket. All three use the same fleet package with the
[Syncthing 2.2.0 folder separation fix](https://github.com/syncthing/syncthing/releases/tag/v2.2.0).

## Everyday use

`/tower` points to the dedicated volume at `/nix/var/tower/files`.
The access rule on its parent and the reporting socket stay outside that
volume so filling the project cannot prevent revocation.

Run `tower-project status` as the desktop user, as an agent in its usual
session or as root. It reads a fixed report through a separate local socket.
A PC reports its link to Homelab only. Homelab reports all paired PCs.
For one handoff, `tower-project status torrent` or `tower-project status
thinkpad` on Homelab selects that PC for the verdict. An offline laptop
can leave the overall check incomplete while Torrent is caught up.
If the laptop sleeps mid-upload, Homelab may still need files. That can
leave even `status torrent` pending. Check Torrent’s own status and open
the specific file there before deciding whether that handoff succeeded.

A nonzero exit means inactive, unknown, unpaired, disconnected, changed
address, pending work, low space or file errors. Check the writing host
first. A file that failed to scan there can be invisible to the recipient.
`caught up` describes the last scan. Look for `sync-conflict` files and
verify the actual file before claiming delivery. There are no new
periodic alerts for a sleeping laptop.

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

> Run the reviewed host-status job offline via agent-task. Save a dated
> Markdown report and the next check in fleet-status. Tell me what
> reached Torrent and what still needs verification.

1. Open the report on the PC. Pause with
   `run0 systemctl stop tower-sync.service`, reopen it
   in Dolphin and add a note. Run `run0 systemctl start tower-sync.service`. Ask a
   fresh Homelab agent to continue from the note. Record any extra explanation.
2. Repeat with different edits to one disposable note on the two hosts while
   disconnected. Multiple hosts may save `sync-conflict` copies of the
   same edit. Verify both versions survive and compare contents before
   resolving them. To check error reporting, save a disposable file with mode `0600`
   on the PC. Check `tower-project status` for the path and confirm
   the other copy is absent. If intended for sharing, save it again with the
   shared group and group read/write permission. Newly created ordinary files
   inherit these by default. A restrictive editor or a move can prevent this.
3. For a larger test, use a new disposable file in the PC folder.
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

Only after the hashes match, delete **just that test file** on the PC.
Verify it disappears on every paired host. Retrieve the snapshot again to a new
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
| `tower-project unpair torrent` on Homelab | Disconnect Torrent. Any paired ThinkPad reconnects unless sync was paused. Substitute `thinkpad` to do the reverse. |
| `tower-project unpair` | Forget **all** peers here across boots. Files and identity remain. |
| `tower-project deny-agent` | Block new agent traversal on this host, including after remount. Owner and sync keep working. |
| `tower-project allow-agent` | Restore the local agent grant. |

To retire one PC, unpair it by name on Homelab and run `tower-project
unpair` on that PC. To withdraw agent access everywhere, deny it on
**every host**. [Stop running agents](agent-nodes.md#limits-and-recovery)
to close open handles. Access changes cannot recall copies already made.

Before reverting to the ThinkPad-only release, remove the Torrent pairing
on both ends first. Preserve and verify unsent work. A full rollback to
before the pilot leaves the datasets in place and removes future pilot
backups from the schedule. If storage setup fails, inspect `journalctl -b
-u tower-storage`. Preserve the original volumes and `/nix/var/tower/volume`.
Never substitute an empty directory to get sync running.

## If storage fills or disappears

Check `zfs list -o name,avail,used,usedbysnapshots,refquota,quota` and
`df -h /tower`. Pause all peers. Save unsent work separately before
moving anything. Clear only verified expendable files. If snapshots hold
the space, wait for retention or review capacity and change the declared
limits and dataset properties together. Keep backup history intact. Verify
the canary, all copies and the pending queues before resuming.

**Never roll back a paired project volume in place.** The sync database
would still remember a later tree and could propagate losses. Unpair on
all hosts, stop writers and preserve every copy including offline edits.
Restore into a separate destination with [restore-drill](backup-restore.md)
and reconcile files there. For individual files copy the recovered versions
back under new names. For a missing volume restore data and the properties
checked by `tower-storage` before starting it. Keep services stopped while
retiring old indexes and device identities on every host. Keep the old
`sync` directories protected under `/nix/var/tower`, outside backups.
Recreate the empty private directories with systemd-tmpfiles, start
`tower-identity` on each host, review the recovered contents, then pair
the new IDs. If the replication histories diverge, follow the
[backup recovery guide](backup-restore.md#after-any-restore). Verify a
fresh independent backup before retiring old copies.
