---
name: other-agents
description: How to start another agent (a subagent of any family) through Paseo, and how to run a cold read with no local instructions. Use whenever you delegate work to another agent, want a second opinion or review from a different model family, before a PR for complicated or sensitive work, or when a reviewer must see only the brief.
---

# Other agents

**Another agent.** `paseo run --provider claude "<brief>"` runs it as your
subagent, so the owner sees it in Paseo; use `codex` for the other family.
The defaults are right; don't add flags. Subagents report back by themselves: when a child's turn ends, errors or needs permission, its last reply reaches you as a message, so never poll; only add `--no-wait`, to carry on meanwhile.

**Briefs.** Say what it's for (the goal, one level above the task itself),
what's in, what's out and when it's done.

**Cold reads** (outside Paseo). Start with the reviewer family in your
global instructions. Use the latest release
each CLI offers at high effort.

- Claude reviews Codex. Try Fable, then Opus.
- Codex reviews Claude. Try Astra, then Sol.
- Either can review the local model. Never use it as a reviewer.

If a model is missing, needs extra credits or is out of usage, try the
next choice in that family. Only when both are unavailable, try the other
family in its listed order. If neither can review, report the blocker.
A command error or empty reply needs fixing. Only a substantive review
counts. Record the model that actually reviewed and assess its findings.

Never say who wrote the work or what you expect in the brief.

**Claude.** Run in the repo. Safe mode disables local instructions.
Use the alias `fable`, changing it to `opus` on fallback. Check
`is_error`, read `result` and get the resolved model from `modelUsage`.

```sh
claude -p --safe-mode --disable-slash-commands --model fable --effort high --output-format json --tools Read,Grep,Glob -- "<brief>" < /dev/null
```

For a document, run from an empty folder with `--tools "" -- "<brief>"`
and embed the document in the brief.

It reads only the folder it starts in. For files outside it (a diff, a
vault note such as `Security.md`, a store path), add `--add-dir <folder>`
before `--`, naming the folder that holds them: put a diff in a fresh
`mktemp -d` folder rather than adding all of `/tmp`. With `--tools ""`
nothing is read, so embed those files in the brief.

**Codex.** Start outside the repo to avoid loading its skills. The
reviewer can read anywhere and write nowhere. Give absolute paths or
embed the document. Run this block together, changing `astra` to `sol`
on fallback. An empty selection after a successful lookup means that
model is missing.

```bash
set -eo pipefail
export HOME=/home/agent/.cold CODEX_HOME=/home/agent/.cold/.codex
cd "$(mktemp -d)"
line=astra
model=$(codex debug models |
  jq -r --arg suffix "-$line" '.models[] | select(.visibility=="list") | .slug | select(endswith($suffix))' |
  sort -Vr | sed -n '1p')
codex exec --ephemeral --skip-git-repo-check -m "${model:?no listed model}" -c model_reasoning_effort=high -- "<brief>" < /dev/null
```
