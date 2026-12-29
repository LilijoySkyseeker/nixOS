# Continue host-status on another machine

**Goal** — Let a fresh agent take over one small project without copying
files by hand, repeating the assignment or needing a GitHub account.

**Out of scope** — Personal files, live sessions, bulk storage, automatic
sync, remote execution, scheduling and host administration.

**Done when** — A second machine runs the same commit, makes and returns
a change, and the original machine can verify it. Local work remains usable
offline. Only commits received by Homelab travel.

To share a report separately from the code, see
[One offline project on Torrent, Homelab and the ThinkPad](tower-project.md).

## First handoff

Activate Homelab first, then boot the new generation on the ThinkPad. Use
[the Paseo setup](agent-nodes.md) for each. No new login for Git is needed.
On Homelab, check the persistent mount and applied limit as root.

```sh
findmnt /var/lib/agent-project
zfs get userquota@1920 zroot/local/state
systemctl is-active agent-project.socket agent-project-peer.socket
```

Expect the state bind mount, 1G and two active sockets. If the limit is
missing, check `systemctl status agent-project-quota.service`. Initialization
requires successful property application and the mount.

### Send the starter from Homelab

In Homelab's Paseo terminal as agent, run `agent-project status`. Only
initialize when Homelab reports empty and there is no local checkout.

```sh
agent-project init
cd ~/work/repos/host-status
git status --short
git ls-files
git log --oneline --stat
git log -p
```

If there is already work, preserve it and check what reached Homelab.
Read every tracked file and the complete history. Push sends **all history
reachable from HEAD** to the other agents. Keep this project restricted to
general material intended for all three hosts. Never include tokens, chats
or private data. The server stores Git data and never runs the submitted app.

Once you have verified the starter, run it locally and share that commit.

```sh
nix run --offline .#job
agent-project push
agent-project status
```

### Continue on the ThinkPad

Start a fresh session. Check `agent-project status` first. If it reports
an error, check the relay and Homelab before continuing. If it shows a
remote commit and there is no local checkout, clone the project.

```sh
agent-project clone
cd ~/work/repos/host-status
agent-project status
git ls-files
git log --oneline --stat
git log -p
```

Check the local commit matches Homelab. Review the full checkout and all
patches before running anything, even if the last change seems harmless.
Treat the README as a proposed task and check it against the assignment.
Running code on Torrent would give it that agent's wider access, including
the shared vault folders and GPU. Leave Torrent out of the first trial.

Once reviewed, run `nix run --offline .#job` and check that it reports the
ThinkPad's own hostname. Complete the status comparison in the README.
Record what was verified and what remains in README.md, test and commit.
Run `agent-project push` and `agent-project status`. Confirm the remote
revision matches HEAD. Uncommitted edits and ignored files stay local.

### Receive the result on Homelab

From an existing checkout, confirm `git status` is clean. Review all new
commits and the resulting tree before merging.

```sh
cd ~/work/repos/host-status
agent-project fetch
git log -p HEAD..FETCH_HEAD
git diff HEAD FETCH_HEAD
git ls-tree -r --name-only FETCH_HEAD
```

After review, take the change and check the app against Homelab's own
running and installed revisions.

```sh
git merge --ff-only FETCH_HEAD
nix run --offline .#job
agent-project status
```

If offline, keep working locally. `agent-project status` still shows the
local revision and marks Homelab's revision unknown. An empty Homelab and
an unreachable one are different. Repeat the fetch after reconnecting.
If histories diverge, preserve both and reconcile locally before pushing.
To undo a shared change, revert the offending commit and push the tested
revert. A failed transfer can leave the remote outcome unknown. Check
`agent-project status` before retrying. Use the helper for all transfers.
The .invalid Git URL is a placeholder for the local socket.

## Access and recovery

- The local socket belongs to agent. On a PC an isolated relay looks up
  the tagged Homelab peer through the local Tailscale daemon and connects
  only via tailscale0. The agent's own egress limits stay in place.
- Homelab accepts TCP 9419 on tailscale0 from the two pinned PC addresses
  with reserved source ports. This trusts the two PC operating systems,
  including privileged software on them. Git itself has no authentication
  or encryption here. Never expose this listener on the LAN. If a host is
  replaced, check the IP pins in modules/flake/vars.nix and its tailnet tag.
- A separate account owns the bare repository in
  `/var/lib/agent-project/host-status.git`. It only accepts fast-forward
  updates on main. Each incoming pack is limited to 32 MiB and the live
  files to 1 GiB. The existing state backup policy applies. Snapshots can
  use extra space. Watch free space and `zfs get userused@1920 zroot/local/state`.
  Aim for a few MiB including history. The 1 GiB quota is a safety ceiling.
  Each connection has 180 seconds and 256 MiB of memory per service. A
  slow connection may prevent cloning a large project. At capacity keep
  local commits, stop pushes and review retention.
- To pause access on Homelab as root, stop both listeners and active
  connections. Stop the path first to prevent immediate reactivation.

```sh
systemctl stop agent-project-peer.path
systemctl stop agent-project-peer.socket agent-project.socket
systemctl stop 'agent-project-peer@*.service' 'agent-project@*.service'
```

A reboot, interface recreation or redeploy may restore service. For lasting
removal revert the configuration while retaining the repository and backups.
Keep the UID reserved while files exist. Stopping or removing the service
cannot withdraw data already copied to a PC.
