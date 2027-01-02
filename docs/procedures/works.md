# The Works on Torrent

The [Workshop](agent-vm.md) is a resumable development VM. The Works runs
one published group independently of agent sessions. Switching Torrent to
this configuration opens publication after the host checks its sockets,
Nix access and both launchers. There is no app until the first publication.

**Published VM roots are impermanent.** Each launch starts from the selected
image. Put fixes in Git and republish. Keep experiments in the resumable
Workshop. Only explicitly granted application data may persist separately.
This group has no such storage. For M3, reproduce the service from its
commit and intended inputs in a fresh guest. M4 requires a track record in use.

## Owner controls

Run these locally, even with Paseo down. A freeze or stop also applies to
paired agents. It survives a switch or reboot. Stopping Paseo alone leaves
this group running.

| Command | Effect |
| --- | --- |
| `works status` | Grant, selected and previous image hashes, pending work and VM process state. Pipes get JSON. |
| `sudo works freeze` | Cancel publication and keep the selected release running. |
| `sudo works rollback` | Freeze and swap the whole group to the previous image after testing it. |
| `sudo works stop` | Block publication, stop both guests and break connections. Discard temporary writes. |
| `sudo works start` | Start the selected image again. Publication stays frozen. |
| `sudo works resume` | Accept fresh releases. |
| `sudo works emergency-stop` | Disable the entire group across activations, even if the keeper cannot start. |

If ordinary requests are busy, `sudo works status` uses the owner socket.
After a lost reply, inspect the current hash before retrying. A second
rollback can swap the releases back. **Cleanup pending** means that the
displayed selection took effect and the host is still checking VM exit,
clearing old connections or removing old pins. Check the journal if it persists.

The emergency stop leaves a root-owned marker and closes every socket.
Check `systemctl list-units 'works*'` and `sudo journalctl -u 'works*'`.
After repair, **only to restore the prior grant**, run
`sudo rm /nix/var/works.inhibit && sudo systemctl start works.target`.
If storage fails, a stop can take effect without being saved. Repeat the
command after freeing space, before restarting the keeper or rebooting.
To withdraw the grant in configuration, set `myWorks.enable = false` after stopping.

## Publish as an ordinary agent

Anyone who can act as `agent` here can replace every app, see requests and
change answers. This includes paired peers. Use general inputs suitable
for every local Nix store reader. Keep credentials, private data, privileged
consumers and independent recovery copies outside this group.

Build the release from its own Git project. See [the test image](../../tests/works-boot.nix).
Use a BIOS-bootable x86_64 raw disk named `works.img`, at most 5 GiB.
Allow HTTP on 10.0.2.15/24 port 8080. Answer `GET /healthz` with HTTP 200
within 90 seconds. The guest gets one vCPU, 768 MiB RAM, a 512 MiB
temporary overlay and one Unix forward. No external network, shared host
filesystem or persistent data disk.

```sh
generation=$(works status | jq -er .generation) || exit 1
# Build the image in the release project.
works publish --expect "$generation" ./result/works.img
curl -fsS --max-time 5 --unix-socket /run/works.sock http://localhost/healthz
```

A stale generation means check what changed before republishing. A
candidate boots alongside the old VM. New connections briefly see it
during the second health check.
Failure restores the old route. During rollback and automatic recovery the
host checks the route directly and resets the proxy, even if the owner
disconnects. Check the actual application too. A guest can report healthy
and still be wrong.

The host keeps the selected and previous images pinned in the Nix store,
plus a candidate during publication. The keeper records its selection in
`/nix/var/works`. It tries up to three automatic starts per selection or
keeper restart. Keep source and rebuild instructions separately. Once
`/var/lib/works/initialized` exists, a missing selection blocks startup.
Restore the saved selection and images with publication disabled. Losing
both directories looks like a first install, so disable `myWorks.enable`
before rebuilding a machine from scratch if the grant should stay closed.
