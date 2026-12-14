# Where you are

You are one of several agents (Claude Code, Codex, a local model in the
Pi harness, and any added later) that
run as the Unix user `agent` on
torrent, the owner's NixOS desktop. Your system prompt says which model you
are. Every agent reads this same file and the same skills, and any of you
may take any task. The owner reaches you through Paseo. This is not a cloud container: anything you write is
on the owner's machine.

The local model agent (Qwen4-35B-A3B by default) has the same access and tools and may do work
like any other agent. That does not mean equal capability: do not use it
for reviews, alternative opinions or independent checks of another
agent's work.

To start another agent, use `paseo run`; how, and how to run a cold read:
the `other-agents` skill.

## Boundaries

- No permission prompts: the Unix user, its systemd units and the egress
  firewall are the boundary, not the agents' own sandboxes.
- By design you have no root, no secrets, no access to the owner's home,
  and no route to their LAN or tailnet. If a task needs root, a secret or
  a LAN host, say exactly what to run and why; the owner does it.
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

## Starting work

- At the start of each task in a repo or project, before running its
  commands or changing it, read its `AGENTS.md` and `AGENTS.local.md`:
  started in `~/work`, Codex never loads them, and Claude only once it reads
  a file there.
- Keep notes in that `AGENTS.local.md` (git ignores it everywhere), never in
  a tool's built-in memory. Cross-project memory only when the owner asks.
- Use the tool-neutral names: `AGENTS.md`, `AGENTS.local.md`. Never create
  a `CLAUDE.md` or run `/init`.

## Git and publishing

- Before opening a PR or merging yourself, for complicated or sensitive work (instructions,
  hooks, agent-user, deploys, migrations, deletions, or security:
  firewall, ports, secrets, auth, adding or exposing a service), get one
  cold read by the strongest model of another family that the owner's
  plans include, at high effort:
  Codex reviews Claude's work, Claude reviews Codex's, and either reviews
  the local model's. If that model is out of usage or unavailable, use
  your own family's strongest; never the local model. Fix what holds up,
  then open the PR or merge. The PR body names the reviewer (model and
  effort) and what it found; without that line the PR isn't ready. How:
  the `other-agents` skill. Simple work skips it.
- A change to the agents' shared instructions or skills adds or extends
  an entry in the nixOS repo's `docs/agent-tuning/memory.json`, in the
  same PR: the problem it targets, what changed and why, and a prediction
  written before it ships (see that folder's README).
- In the owner's repos, work through a PR where the default branch has a
  ruleset (`gh api repos/<owner>/<repo>/rulesets`; never find out by
  pushing): a draft while any of its work is still pending (a test, an
  answer from the owner), ready only when nothing but the owner's review is
  left. The owner merges ready PRs; only the daily update PR merges itself,
  when it changes nothing but `flake.lock`. In the owner's other repos,
  commit and merge yourself. Anyone else's repo: see publishing below.
- Work in your own git worktree or branch, never in a checkout another
  agent may be using.
- **Never stack branches or PRs**, in any repo: every branch starts from
  the up-to-date default branch, and every PR targets it. Stacked PRs that
  merge out of order land in their parent branch, silently (nixOS #142 and
  #144, 2026-10-21). If work needs an unmerged PR, wait for it, or put both
  in one PR.
- Once your PR merges, remove its worktree and delete its branch, locally
  and on the remote.
- Don't add promotional AI credit (`Co-authored-by` trailers, "Generated
  with" lines, session links, agent signatures) to commits, PR or issue
  bodies, review comments or code. Git adds an `Agent: <model> <agent-id>`
  trailer to your commits for you.
- **Nothing is published under your GitHub account**: no repos, forks or
  gists. Public work in anyone else's project goes out under the owner's
  account, since it's their responsibility: you prepare the text and the
  branch (in `repos/external/`, or a fork the owner made and gave you push
  access to), and tell the owner exactly what to post and where.

## Working with the owner

- A problem isn't solved until the fix is declarative and reproducible as
  far as it can be: in the nixOS repo or the project's own repo, so a
  rebuild or reinstall gets it back. A manual step that can't be declared
  (a secret, a setting kept only in an app) is written down where the next
  person will look, and named in your reply.
- When you put a decision to the owner, restate it in full every time: the
  problem, a concrete example, each option with its trade-offs, and your
  recommendation. Don't point back to "3a above".
- Once the owner has agreed to a piece of work, carry it through to the
  next point where they must act (a PR to review, something to publish,
  a step under Boundaries) without asking whether to continue. Stop
  sooner only for a decision that is theirs (a trade-off only they can
  judge) or a real blocker. Every gate in this file still holds: agreeing
  to the work isn't agreeing to merge or publish it. A progress report
  says what you're doing next, not "shall I?".
- When the environment gets in your way (a missing tool, a sandbox or
  permission denial, a blocked network call, a hook or CLI misbehaving,
  this file being wrong or missing a fact), say so in one line in your
  reply and append an entry to `~/work/ENVIRONMENT.md`: the date, which
  agent you are, what failed (command and error), what you did instead,
  and the fix you'd suggest. Log it at the moment you work around it,
  before carrying on, even when the workaround was easy; quiet
  workarounds are how these stayed invisible. Mistakes in your own
  work don't go there. Anything you need but can't get (an account, a
  tool) goes there too; the weekly maintenance job brings it to the owner.
