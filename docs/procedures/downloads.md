# Homelab downloads

Give Homelab an HTTP(S) link, magnet or .torrent file from a phone, a PC
or an agent. Once it returns a job ID the submitting device can go offline.
Find the result in the existing bulk share. Torrents seed automatically.

## Enable once after deployment

The download service stays off without its own Mullvad profile and web
password. In an owner terminal on Torrent or the ThinkPad, check the
deployed revision, both pools, the target directory and the existing Serve
routes. No public port, DNS change or general VPN on Homelab is needed.

```sh
ssh root@homelab 'nixos-version --configuration-revision
command -v downloads-setup
findmnt -T /storage-bulk
zpool list zdata zbackup
ls -la /storage-bulk/Downloads
tailscale serve status'
```

Expect `zdata/storage/storage-bulk` mounted at `/storage-bulk`, spare space
on both pools, HTTPS port 8443 available on Homelab and no Downloads
directory on first use. If an existing folder occupies that name, inspect
and move it first. Setup refuses to take ownership of existing user files.

In the [Mullvad WireGuard generator](https://mullvad.net/en/account/wireguard-config),
make a **new device key** for Homelab. Choose one Linux exit, IPv4 endpoint,
IPv4 tunnel address and the standard DNS. Save the single .conf directly to
`$XDG_RUNTIME_DIR/mullvad.conf` (temporary storage). Never put it in the
repo, the vault, an agent conversation or a backed-up download folder.

```sh
ssh root@homelab downloads-setup < "$XDG_RUNTIME_DIR/mullvad.conf"
```

Save the printed username and random password in the password manager.
After successful setup remove the temporary profile. The helper stores
only a password digest and an age-encrypted profile under the persistent
root-only `/var/lib/downloads-config`. Only Homelab's SSH host key
decrypts that profile. A reinstall with a new host key needs a fresh
profile. Re-running setup rotates the tunnel and retains the password.
To replace a lost password, run `ssh root@homelab downloads-setup password`.

## Use from Firefox

With Tailscale connected, open [Homelab Downloads](https://homelab.taila4ae6c.ts.net:8443/).
Confirm the address against `tailscale serve status`. Sign in as
`downloads`. Wait for **Mullvad verified** before first use.

- **Desktop** — Copy a direct link, paste anywhere on the page, then press
  Enter or Queue. Use the .torrent button for a local torrent file.
- **Android** — [Add a Firefox home screen shortcut](https://support.mozilla.org/en-US/kb/add-website-shortcut-your-home-screen-android).
  Copy the link, open Downloads, tap Paste and confirm Queue. If Firefox
  offers its own Paste prompt, use that or touch and hold in the link field.
  Firefox for Android [doesn't register web share targets](https://github.com/mdn/browser-compat-data/blob/main/manifests/webapp/share_target.json).
  On browsers that do, sharing only fills in a draft.
- **Transfer options** lets you pick files before starting a multi-file
  torrent or supply a SHA-256 digest for a direct link. A magnet must find
  peers before the file list appears. A login page is not a direct link.
  Browser cookies stay on your device.
- **Ready** includes seeding jobs. Open **Location & files** to find the
  folder in Dolphin under `~/storage-bulk/Downloads/` or in the phone's
  existing SMB connection under `storage-bulk/Downloads/`. Each job has
  its own folder ending in its ID. Personal jobs are hidden from agents
  until you share a finished result. This does not restrict existing bulk
  share readers.
- Stop seeding before moving files. Copying is fine. A moved or changed
  payload stops seeding. Restore the original file at the original path
  and use **Recheck & seed**. Never edit a file in use by a seed.
  Cancel discards unfinished work. Clear entry removes the queue record,
  leaving completed files. To delete a result, remove the contents in
  the file manager, then clear the entry to remove its empty wrapper.

## Agents

The agent on Homelab uses `downloads` directly. Other machines use their
existing [paired Tower SSH link](tower-ssh.md). Only the owner can enable
that broader ordinary-account access. No pairing is needed for the web UI.
On a paired PC use the returned job ID and file number.

```sh
tower-ssh homelab downloads list
tower-ssh homelab downloads add < link.txt
tower-ssh homelab downloads torrent --pick < example.torrent
tower-ssh homelab downloads status "$id"
tower-ssh homelab downloads select "$id" 1,3
tower-ssh homelab downloads get "$id" 1 > result.part
```

Status returns JSON including selected file numbers. A repeated source
in the same queue returns the existing job. After a lost receipt, check
the queue before resubmitting. Use `--sha256 HEX` with add for a known
digest. The offset option resumes retrieval of the same file.

```sh
tower-ssh homelab downloads get "$id" 1 --offset "$(stat -c %s result.part)" >> result.part
```

Check exit status, size and the source's digest when available before
renaming locally. A local file is untrusted input. Agents share one queue
and can use pause, resume, restart (HTTP from zero), cancel, stop, seed
and forget for their jobs. An owner-shared result is read-only. Revoking
it blocks new reads. Existing transfers or copies cannot be recalled.

## Limits and privacy

Three downloads at once, unlimited download rate, 1 MiB/s aggregate
torrent upload. Personal jobs go first when a slot opens. A stalled
torrent gives waiting jobs a turn after three minutes. Personal and
agent torrents use separate sessions and split the upload limit when
both are active. Under Limits, adjust concurrency, per-job download speed,
upload speed and the defaults for future seeds. The initial target is
one copy uploaded or 24 hours from completion, whichever comes first.
A manual seed request starts another allowance. A torrent can upload
during download. [Mullvad has no incoming port forwarding](https://mullvad.net/en/blog/removing-the-support-for-forwarded-ports).
A peer has to be reachable for an outbound connection to work.

The worker checks for 20 GiB free space and has a 1 TiB ZFS user quota
on the bulk dataset. This counts space used by partials and finished files, including
files moved within the dataset that still belong to UID 1923. The free
space reading is for the filesystem. ZFS compression and delayed quota
accounting can affect the totals. Snapshots and replication still
follow the bulk policy. Deleting a file may not immediately reclaim space.
Check both pools before large batches.

```sh
ssh root@homelab 'zpool list zdata zbackup
zfs get userused@1923,userquota@1923 zdata/storage/storage-bulk
systemctl status downloads-net downloads downloads-serve --no-pager
ip -n downloads route
ip netns exec downloads wg show dl-mullvad latest-handshakes'
```

Only WireGuard has an Internet route in the worker's network namespace.
Traffic to private networks is rejected except for the tunnel DNS resolver.
IPv6 is disabled for the worker. Profile hooks and custom DNS are ignored.
The worker has no network administration capabilities. A periodic check
of Mullvad's HTTPS endpoint reports the last observed exit, with up to
about a minute of delay. It does not enforce routing. **Unconfirmed**
can mean the probe itself failed. Check the handshake and the profile.
With no tunnel, no external transfer can fall back to Homelab's ordinary
connection. Tailnet controls and shares keep their normal routes.

Mullvad hides the home IP from peers. The destination still sees its own
links, account identifiers and requests. The private queue needs original
URLs until completion and torrent metadata while reseeding remains possible.
Those records live in `/nix/var/downloads` on Homelab, outside shares and
backups. They survive reboot. Losing that disk loses the queue and seed
history. Only unfinished bytes go in `Downloads/.homelab-parts`. Bulk
snapshots can retain both unfinished and finished files. Never share a
private tracker or signed URL with agents unless they are intended recipients.

## Recovery and verification

Restart the worker with `systemctl restart downloads` as root on Homelab.
Recreate a missing interface with `systemctl restart downloads-net downloads`.
After a restart, torrents recheck local pieces. A dropped HTTP connection
frees its slot and retries automatically, backing off up to five minutes.
HTTP ranges need a matching validator or expected digest. If unsafe to
resume, the UI asks for a restart from zero. For a failed job, fix the
cause and retry. If a save failed while moving a completed file into
the share, Retry finishes the move. Check the queue after a power loss.

To turn everything off, stop the route, both sockets, the worker and
the namespace. Move the encrypted profile out of the watched path to keep
it off after a reboot. Revoke the dedicated key at Mullvad if retiring it.

```sh
systemctl stop downloads-serve downloads-web.socket downloads-agent.socket downloads downloads-net
mv /var/lib/downloads-config/mullvad.age /var/lib/downloads-config/disabled.age
```

The [VM check](../../tests/downloads.py) runs offline with a WireGuard peer,
test HTTPS origin, tracker, separate BitTorrent clients, ZFS, NFS and SMB.
Run `nix build --no-link .#checks.x86_64-linux.downloads -L`. The test uses
a stand-in for Serve. For live acceptance submit a known file on cellular,
close Firefox, then verify its digest via Dolphin and SMB. Submit a public
test torrent from an agent, watch uploaded bytes and check that stopping
the seed keeps the result. Inspect the VPN indicator and confirm the
same queue after the next normal reboot. No production outage is needed.
