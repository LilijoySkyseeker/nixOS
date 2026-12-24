# Radio Planner on torrent

Open the HTTPS address for port 4187 shown by `tailscale serve status` on
torrent. Append `?first` for a fresh comparison. The operator can check
Serve from the host. The agent can check the application locally.

## Release from the private project

As `agent`, run these in the private flake checkout after testing the change.

```sh
nix build
radio-planner-release ./result
```

A plain build leaves the served version alone. The release command runs
the candidate on a temporary private socket and checks the package ID on
the study response. A failed candidate leaves the running process alone.
On success it pins the package, selects it for boot and restarts only the
app. A second check on the live socket must identify that same package.
If that fails the command attempts to restore the old selection and
reports failure. Use `radio-planner-release rollback` to return to the
last working build. Reload Firefox after an update.

## First boot and recovery

The nightly pull-deploy stages the host configuration for the next boot.
The operator needs to boot that generation once. When the service is
absent the same release command can stage a tested package for that boot.
Without a selected build only the local activation socket waits. The first
release starts the service and the HTTPS session.

The agent keeps the verified pair in `~/.local/state/radio-planner/verified`
and Nix garbage collection roots in the adjacent `roots` directory. On a
fresh installation restore the private checkout and run the two commands
above. Only the service configuration is part of the public system flake.
The package includes the study, so users who can read the local Nix store
can also read the study.

## Access and checks

- [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve)
  applies the existing grants. Members and the tagged PCs and homelab can
  reach this study. The app has no additional login. Review access before
  loading sensitive locations or adding tailnet members.
- The agent chooses the code served to the browser. Use a trusted build.
  The app runs unprivileged with a read-only store, a private network and
  an inherited listener. A developer reusing a TCP port cannot take over
  the published URL.
- The operator can inspect `systemctl status radio-planner{.socket,.service,-serve.service}`
  and `tailscale serve status`. To take down just this route, stop
  `radio-planner-serve.service`. Starting it again reopens the foreground
  Serve session. A reboot brings back the declared configuration.

The agent can check the local endpoint without contacting Tailscale.

```sh
curl -fsS --max-time 20 --unix-socket /run/radio-planner.sock http://localhost/api/study -o /dev/null
```
