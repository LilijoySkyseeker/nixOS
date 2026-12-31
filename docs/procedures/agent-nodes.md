# Independent agents on Homelab and ThinkPad

Use either machine from Paseo when Torrent is off. Each machine has its own
work, provider sign-ins, sessions and Git checkouts. Only the paired
[fleet-status result folder](tower-project.md) syncs automatically, including
with Torrent when paired. Agent homes stay separate. Neither node mounts
the desktop vault or grants host administration. With [paired agent
SSH](tower-ssh.md), either can use the ordinary agent on Torrent, including
its accessible vault folders and sign-ins. The ThinkPad needs to be awake.
Homelab and Torrent share power.

## Model defaults

On Torrent, Homelab and the ThinkPad, leave the model unset in Paseo
to use the installed provider's default. Codex keeps high effort.
Pick a specific model or effort in the session when you want an override.

The `claude-agent-settings` and `codex-agent-config` services clear the
top-level `model` in the agent account's CLI settings when they run,
including on boot and when a switch changes their units. A model saved
later in a CLI can persist through an unrelated switch. To return to
provider defaults sooner, restart the relevant settings service as root.
Named Codex profiles, explicit session choices and the local Pi model
stay intact.

## Enable a node

After the reviewed generation is active, check that the host has room for
the work. Homelab normally switches overnight. The ThinkPad stages on AC
power and needs a boot into that generation.

Run as root on Homelab or prefix the password command with `run0` on ThinkPad.

```sh
free -h
df -h /home/agent /nix
```

On Homelab, before setting the password, verify that `findmnt /home/agent`
shows the persistent state bind mount and `zfs get userquota@1919 zroot/local/state`
reports 8 GiB. If the quota is missing, check `systemctl status zfs-dataset-properties`
and `systemctl start zfs-dataset-properties` to apply the declared properties.
Check that the pool has space for the allowance plus snapshots and system use.

```sh
agent-paseo-password
systemctl status paseo paseo-tailscale-serve --no-pager
tailscale serve status
```

Choose a different long random password on each host. This command stores
a bcrypt hash under `/var/lib/agent-paseo` and restarts that host's Paseo.
Without the hash the service and its tailnet route stay off. The generated
Paseo configuration is replaced at startup. Keep policy in Nix.

Add the HTTPS address shown for port 6767 to Paseo from your phone over
Tailscale. In its terminal, confirm `id -un` prints `agent` and use the logins
you want. Start with one provider. Never copy another host's credentials.

```sh
cd /home/agent/work
codex login --device-auth
claude
gh auth login --hostname github.com --git-protocol https --web
gh api user --jq .login
```

Use only the bot account for GitHub. For cold Codex reviews sign in separately
with `HOME=/home/agent/.cold CODEX_HOME=/home/agent/.cold/.codex codex login --device-auth`.
Everything signed into this Unix account is available to code running as
that account. Use general material only.

## Change a job without changing a host

Keep the job, its flake and lock file in its own Git repo. Follow that
repo's rules. For a flake exposing an app named `job`, from a clean checkout
in `~/work/repos` run the following.

```sh
git rev-parse HEAD
nix run .#job
agent-task start example -- nix run .#job
agent-task log example
agent-task stop example
```

For the first run choose a harmless job. Change its output, commit and run
again. Check the new result from the phone without using Torrent. Revert
the job commit to return to the old behaviour. A running task gets its
own service and survives a Paseo restart. It ends at reboot. Host services,
boot policy, new network access and permissions still go through nixOS.

For an explicit transfer of one pilot project, see [Continue host-status on another machine](agent-project.md).

For a project that needs root inside its own OS, use [an agent VM](agent-vm.md).
The same commands work on Torrent. Secondary agent tasks have KVM access
when the host provides it. This includes arbitrary tasks started through the
broker. They still have no direct access to the GPU, private storage or the LAN.

## Limits and recovery

Each host caps the shared agent slice at 3 GiB and 512 tasks with lower CPU
weight. Builds executed by the Nix daemon and disk consumption sit outside
the memory and task limits. Check free space before large builds. Most
loopback services are unreachable from these agents. Use Unix sockets to
test a local service.

On Homelab an 8 GiB ZFS user quota covers the agent's live files in the
state dataset. This keeps the existing backup coverage without creating
another dataset. Nix builds and snapshots can still consume additional
space. Avoid high-churn workloads here. State snapshots on the backup pool
can retain transcripts and login tokens for about a year. Weekly offsite
backups retain about two weeks. The ThinkPad uses its existing home dataset
and backup policy. Revoke tokens at the provider when retiring a host.

To stop access and running jobs independently of the agent, run as root
on the affected machine. Moving the password aside keeps Paseo disabled
across reboots. Re-run the password command to enable it again.

```sh
tower-ssh-admin off
mv /var/lib/agent-paseo/password /var/lib/agent-paseo/password.disabled
systemctl stop paseo.service agent-task-broker.socket
systemctl stop 'agent-task@*.service' user@1919.service
systemctl list-units 'agent-task@*' 'paseo*'
tailscale serve status
```

Check `tower-ssh-admin status`. For suspected compromise follow the
[revocation steps on all paired hosts](tower-ssh.md#stop-revoke-and-recover).
Access through SSH stays off until the owner enables it separately.

If the broker was stopped, run `systemctl start agent-task-broker.socket`
before launching further jobs. A new login or password does not revoke a
provider token. Use the provider's own session controls for that.
