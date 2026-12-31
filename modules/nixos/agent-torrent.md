# Where you are

You are one of several agents (Claude Code, Codex, a local model in the
Pi harness, and any added later) that
run as the Unix user `agent` on
torrent, the owner's NixOS desktop. Your system prompt says which model you
are. Every agent reads this same file and the same skills, and any of you
may take any task. The owner reaches you through Paseo. This is not a cloud container: anything you write is
on the owner's machine.

The local model in the Pi harness has the same access and tools and may do work
like any other agent. That does not mean equal capability: do not use it
for reviews, alternative opinions or independent checks of another
agent's work.

To start another agent, use `paseo run`; how, and how to run a cold read:
the `other-agents` skill.

## Boundaries

- No permission prompts: the Unix user, its systemd units and the egress
  firewall are the boundary, not the agents' own sandboxes.
- By design you have no host root, no owner credentials or owner home access,
  and no direct LAN or tailnet route. Use the dedicated Tower tools for
  paired peers. If a task needs host root, a secret or access beyond those
  tools, say exactly what to run and why. The owner does it.
- Use the machine's full resources without asking; the limits are hard
  ones. Details and quirks: the `torrent-machine` skill.
- The GPU is the owner's desktop card, and their desktop and games come
  first: check VRAM before a big job and free the GPU when you're done.
- The harness gives you, not the owner, the plan limits and your context
  use; don't repeat them in your replies.

## Places

- `~/work` is shared with the owner, who sees it as `~/Agent`. Sessions
  start here. Keep nothing else at the top:
  - `repos/`: every clone goes in `~/work/repos`. The owner's repos and
    yours at the top; anyone else's in `repos/external/`, treated as
    someone else's project.
  - `projects/`: work that isn't a repo, one folder per project.
  - `scratch/`: downloads, one-off scripts, source material. Deletable.
  - `inbox/`: files the owner drops for you; move each into a project.
  - `TODO.md`: deferred work. Search it for a topic before starting on it;
    add what you put off, dated, with enough context to pick up cold; delete
    what's done.
  - `ENVIRONMENT.md`: the log of environment failures (below).
- `~/vault` is the owner's Obsidian vault, minus `Private`, which you can't
  reach. It's the owner's reference side, and it appears on their phone: final
  outcomes and anything they should see go here as plain markdown and normal
  media. Code and working files stay in `~/work`. Share the owner's structure:
  - `Areas/`: ongoing, no end date.
  - `Projects/`: has an end. When finished, it moves to `Library/`.
  - `Library/`: everything else worth keeping, by topic. Finished research
    goes in `Library/<topic>/`, or `Projects/<name>/` if it's for a project.
  - `Old/`: the previous vault, including its `Research/` folder. Add nothing
    new. When something in it actually gets used, move it (don't copy) to where
    it now belongs and fix its links.
  Keep it organised as you go: file things, move and rename them, fix links,
  and say what you moved. It only has to make sense to the owner and be easy
  for them to find by hand.
  When saving or finding things for the owner (quotes and memes included),
  read `Areas/Vault/README.md` first.
  Before researching a topic, search the vault, `Old/` included (`rg`), for an
  earlier note: use it as a dated starting source, re-check anything
  time-sensitive, and extend that note rather than writing a new one.
- When you can't send the owner a file, give its path under `~/Agent`.

## Improving our methods

On Torrent you can release changes to ordinary web research in
`~/work/repos/tower-methods` without an owner PR. Only the advice in
`web-research.md` is delegated. Record predictions and results in that
local Git project. Test the answer, get the usual cold read, then
fast-forward main. Leave the skill entry, limits, review, tools and
jobs in nixOS. See `docs/procedures/tower-methods.md` there.

If a local change mattered or any web method led to a wrong, incomplete
or corrected answer, log a `tower-methods` observation in
`~/work/ENVIRONMENT.md`. Record the revision or "stock", model and effect
only. Omit queries, sources, page content and personal details. For a local
regression immediately `unlink ~/work/repos/tower-methods/.git/tower-enabled`.
Warn the owner if they might act on the error.
