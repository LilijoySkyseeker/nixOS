# desk

**Goal** — See the next trip, upcoming plans and weather at a glance at the desk.

**Out of scope** — Editing, home controls and interactions beyond switching panes.

**Done when** — The fleet builds and updates the Pi, it boots straight into a readable display, recovers from network outages, marks old information and returns to automatic selection after an idle hour.

## Hardware

The owner has a Pi 5 behind a small HDMI touchscreen with a Z3 board and apparent USB touch (December 2026). Verify the native mode and touch mapping on first boot.

## Installation

Build on torrent with ARM emulation active. The first build may compile the Pi kernel. Use a clean merged revision for automatic updates. A test build from a branch deliberately stays on that branch until manually switched to master.

```sh
nix build .#nixosConfigurations.desk.config.system.build.sdImage
ls result/sd-image/
```

Run `caligula burn result/sd-image/*.img.zst` on torrent. Verify the spare SD card by model and capacity before confirming the write. It will erase the card. Mount the second, ext4 partition at /mnt/desk. On torrent, create a private directory on the card and set a local console password hash.

```sh
run0 install -d -m 700 /mnt/desk/var/lib/desk
run0 sh -c 'umask 077 && openssl passwd -6 > /mnt/desk/var/lib/desk/root.hash'
run0 nano /mnt/desk/var/lib/desk/settings.json
```

Use this shape with the desired coordinates, BART platform stop ID, westbound Muni stop code, route and destination, [511 API token](https://511.org/open-data/token) and [Google secret iCal URL](https://support.google.com/calendar/answer/37648). Omit unavailable feeds. Keep the card physically secure, as it holds these credentials in plaintext. Never put them in the repository or the image.

```json
{
  "latitude": 37.77,
  "longitude": -122.42,
  "platform": "replace",
  "west": "replace",
  "route": "replace",
  "destination": "replace",
  "token": "replace",
  "calendar": "replace"
}
```

Unmount the card and boot with Ethernet or provision Wi-Fi before unmounting. For Wi-Fi, save a NetworkManager keyfile under /etc/NetworkManager/system-connections/ on the card with root ownership and mode 0600. No remote login is enabled. For recovery, edit the card offline. The local root password is for console maintenance. After a settings change restart desk-data or reboot.

Verify HDMI, touch on each right-hand button, local time, calendar recurrence, BART destinations and the bus direction. Disconnect the network for four minutes and check that live times disappear, then reconnect and check recovery. Confirm that a tap holds its pane until one hour after the last tap. Otherwise a timed event starting within three hours wins, followed by any forecast rain or showers in the remaining local hours today, then transit.

## Checks

From this directory run `TZ=America/Los_Angeles node test.js` and `python -B -m unittest` with the Python packages in configuration.nix. Check the deployed services with `journalctl -u desk-data -u cage-tty1 -u pull-deploy`.

Desk accepts the Pi project's signed cache for kernel updates. The other hosts keep their existing trust settings. The footer warns if the fleet deployment marker is over two days old. Use a clean merged revision for the final image. If a test image remains on a branch, reflash the merged image or run `nixos-rebuild switch --flake github:LilijoySkyseeker/nixOS/master#desk` on its console to rejoin updates.

The module revision is pinned for separate review. Its NixOS 26.11 input tracks channel fixes independently. Include that channel and the vendor kernel in the fleet security check. A Pi cache miss can still require a local build. Verify kernel substitution before changing the pin.
