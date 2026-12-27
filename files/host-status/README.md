# Host status

Tell me which fleet configuration this machine runs and which one is installed.
A running service can still be unreachable from my phone.

Run `nix run --offline .#job` in this directory. Compare with the output of
`/run/current-system/sw/bin/nixos-version --configuration-revision` and
`/nix/var/nix/profiles/system/sw/bin/nixos-version --configuration-revision`.
Use `agent-task start host-status -- nix run --offline .#job` and
`agent-task log host-status` to check the background path.

## Handoff

The starter prints both revisions. Next, report whether they differ and
whether paseo.service and agent-task-broker.socket are active on this host.
Treat missing information as unknown. Only read local status.

Update this section with what changed, the last test and what remains.
Review the diff, commit and use `agent-project push`. Confirm the revision
with `agent-project status`. Leave credentials, transcripts, logs and
machine-specific notes out of Git. No host changes or scheduled jobs.
