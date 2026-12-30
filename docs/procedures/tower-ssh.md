# Work on another machine as its ordinary agent

**Goal** — Ask once in one conversation. Run a command or delegate a job
on the appropriate machine and bring the result back without the owner
carrying instructions or output.

**Out of scope** — Owner logins, host administration, private seats, the
VPS, general network access, moving home directories, automatic retries
and permanent tiers of access.

**Done when** — Each paired combination of Torrent, Homelab and ThinkPad
can return the other machine’s live status and run work under its usual
agent limits. A failed connection cannot pass for a result. The owner can
stop access from outside the agent account.

## Temporary trust decision

The owner accepts weaker isolation **between these three ordinary accounts**
while building out the fleet. A job on the laptop can use Torrent's general
workspace, including agent-visible vault folders and signed-in tools.
A compromised worker can change another worker's files and start persistent
tasks there. Anyone who controls a paired host as root can also use its
ordinary agent access to the others. Treat the accounts as one trust
boundary, even across an intermediate machine. Unpairing one edge leaves
other paths possible. Accept that exposure before pairing.

A security posture review is due as this setup matures. Reconsider the
shared accounts, sign-ins and paths between machines. Test revocation and
recovery from a compromised worker before expanding to private or
administrative work. Keep those roles separate throughout.

## Enable one pair

The new generation installs the commands and allows TCP 922 on
`tailscale0`. Access starts **off** on first install. Keep the usual
owner login available throughout. Homelab normally switches overnight.
Both PCs stage for the next boot. Use a convenient restart and check each
running revision. No need to interrupt an agent to pair machines.

On each host, in a trusted owner terminal as root (or prefix the admin
commands with `run0` on a PC), check the following.

```sh
hostname -s
nixos-version --configuration-revision
findmnt -T /nix/var/tower-ssh -o SOURCE,TARGET
tower-ssh-admin status
tailscale status
ss -lnt 'sport = :922'
test ! -e /var/lib/systemd/linger/agent || echo 'Check existing agent linger state'
systemctl is-active "user@$(id -u agent).service"
```

Expect `zroot/local/nix` outside backups, no listener before first use,
and each peer visible by its own name and `tag:HOST`. Check that tailnet
policy permits TCP 922 between the selected hosts in both directions.
Expect no [lingering user manager](https://www.freedesktop.org/software/systemd/man/latest/loginctl.html)
for `agent` and an inactive or masked user service. Check any existing
exceptions before enabling. PC addresses are pinned in
`modules/flake/vars.nix`. Resolve mismatches before pairing.

Start with Torrent and Homelab. Run `tower-ssh-admin id` on both. Each
prints one line containing its name, public client key and public server
key. Read it from that host over a trusted owner connection. Check the
names and distinct keys. Never take an ID from an agent or shared file.

On Torrent type `tower-ssh-admin pair ` and paste the **whole Homelab
line** after the space. On Homelab repeat with Torrent's line. For example,
with placeholders for the two public values on each line, run on Torrent

```sh
tower-ssh-admin pair homelab CLIENT_KEY_FROM_HOMELAB SERVER_KEY_FROM_HOMELAB
```

and on Homelab

```sh
tower-ssh-admin pair torrent CLIENT_KEY_FROM_TORRENT SERVER_KEY_FROM_TORRENT
```

Run `tower-ssh-admin on` and `tower-ssh-admin status` on both. Expect a
listening inbound socket and one outbound socket per paired peer. This
choice persists across boots. To add the ThinkPad, exchange its public
line with each of the other hosts in turn. Pairing on an enabled host
starts that link immediately. Run `on` on the ThinkPad too.

## Verify and use

From an ordinary agent terminal on Torrent, check the destination,
identity, and a real read-only result. Repeat for each desired direction
with the appropriate peer. Verify the reverse direction independently.

```sh
tower-ssh homelab hostname
tower-ssh homelab id -un
tower-ssh homelab /run/current-system/sw/bin/nixos-version --configuration-revision
tower-ssh homelab systemctl is-active paseo.service agent-task-broker.socket
```

Expect `homelab`, `agent`, a revision, and two active units on a running
node. Compare with a local check. Commands start in `/home/agent/work`.
Arguments, stdin, stdout, stderr and the program's exit status travel
over SSH. For a pipeline use `tower-ssh homelab bash -c '…'` explicitly.
Check the [SSH client result](https://man.openbsd.org/ssh#EXIT_STATUS).
A missing link returns 255. Treat a client exit of 255 as uncertain,
including when the remote command itself can return 255. The server
journal can show 255 on disconnect even after the client got an answer.

For longer work give the destination a unique job name. Check the final
exit line with `tower-ssh homelab agent-task log NAME`. For permitted
delegation give the helper a unique title and count it against the tab
limit. For example, a short request on a signed-in node could use

```sh
tower-ssh homelab paseo run --provider codex --no-notify --title check-home-01 --json -- 'Run hostname and report its output only.'
```

Read `agentId` and check for `completed`. The receipt can omit the answer.
Retrieve the actual response, substituting the returned ID.

```sh
tower-ssh homelab paseo logs ID --filter text --tail 6 --json |
  jq -er '[.items[] | select(.type=="assistant_message")] | last | .text | select(length>0)'
```

Verify the answer before reporting it. Archive your temporary helper with
`tower-ssh homelab paseo archive ID --json` when finished. Before relying
on delegation **to Torrent**, repeat the same harmless check from a paired
node with `torrent` and a fresh title. Its daemon setup differs from the
Homelab VM. Use a signed-in provider only for an authorized request.

After a timeout or lost connection, check `agent-task ls`, the job log, or
`paseo ls --global --all` on the destination. Check for effects before
repeating work.

## Stop, revoke and recover

Run as root on the affected host. Use `run0` on a PC.

```sh
tower-ssh-admin off
tower-ssh-admin status
```

This disables both directions on this machine, ends its active SSH
connections and leaves the pairs recorded. Allow five seconds for sessions
to stop, then check `status` again. Expect no active link units.
If the helper is unavailable, remove the enable marker first and stop
the sockets immediately.

```sh
rm -f /nix/var/tower-ssh/enabled
systemctl stop 'tower-ssh-*.socket'
```

A handoff to `agent-task` or Paseo can keep running. To stop a particular
task as root on the destination use `systemctl stop agent-task@NAME.service`.
To interrupt a specific Paseo session use `paseo stop ID` in the ordinary
agent terminal.

For a routine removal use `tower-ssh-admin unpair HOST` at **both ends**,
substituting the opposite name. It turns all local links off first.
Use `on` to resume remaining pairs. Unpair and enrol again after an address
or identity change. Leave links off before reverting to an older generation.

### If one host may be compromised

Turn links off **on all three** and isolate affected hosts. Stop agent
work and shared-folder sync from independent root terminals on all three.
This interrupts sessions.

```sh
tower-ssh-admin off
systemctl stop tower-sync.service paseo.service agent-task-broker.socket
if [ "$(hostname -s)" = torrent ]; then systemctl stop paseo-resume.service; fi
loginctl disable-linger agent
systemctl stop agent.slice "user-$(id -u agent).slice"
systemctl list-units 'tower-ssh-*' 'agent-task@*' 'paseo*'
ps -u agent -o pid,unit,comm
```

Investigate any remaining agent processes. Also [pause the Git transfer
service on Homelab](agent-project.md) and check [shared folder
access](tower-project.md#stop-revoke-or-roll-back). A switch or reboot can
start independent services again. Keep affected hosts isolated through
recovery. See [node shutdown](agent-nodes.md#limits-and-recovery) for the
additional password step on Homelab and ThinkPad. Torrent uses a separate
managed Paseo password.

Check jobs, persistent changes, copied files and provider sign-ins on each
host. Revoke affected tokens separately. Once the accounts are clean, remove
stale pairs at both ends. To replace a host's keys, with links off and all
its peers unpaired, move its `/nix/var/tower-ssh/keys` directory to a new
root-only quarantine directory on the same local dataset. Run
`tower-ssh-admin id` to generate fresh keys. Verify and pair again.

## What grants access

The normal login daemon still denies `agent`. The dedicated
[systemd listener](https://www.freedesktop.org/software/systemd/man/latest/systemd.socket.html)
is bound to `tailscale0`. The agent reaches only fixed peers via local
sockets. A separate relay verifies the peer's name, tag and enrolled
address. The server checks the source address, reserved source port and
paired key. A dedicated [OpenSSH configuration](https://man.openbsd.org/sshd_config)
disables forwarding, TTYs and root login. The server runs as `agent`
inside the destination's task sandbox. A shell can use everything already
available to that account, including its tools for contacting other peers.

Root controls enrolment and activation under `/nix/var/tower-ssh`.
Treat both the client key and the server key supplied to the running
service as copyable by the ordinary agent. Do not reuse them elsewhere.
A reinstall that loses this state requires manual enrolment. No provider
credentials are required for direct commands.
