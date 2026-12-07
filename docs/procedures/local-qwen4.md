# Local Qwen4 on torrent

Goal: useful private, uncapped agent work on the existing 7900 XTX, with the
owner's desktop and games taking priority. No hardware change, training, cloud
fallback or desktop rendering move. Qwen3.8 stays available.

## Selected stack

- Qwen4-35B-A3B Unsloth IQ4_XS, publisher revision
  `85a51187d937d87d799be9a10fa30732ee31432c`.
- llama.cpp Vulkan 1.1.1, source
  `1579b02545274244eb159d204218d8dfab37baf0`, with the empty XML argument fix
  from [upstream PR33772](https://github.com/ggml-org/llama.cpp/pull/33772).
  The source and patch live in `files/llama-qwen4.nix` and
  `files/qwen-empty-parameter.patch`. Remove the override once nixpkgs includes
  this model support and the parser fix.
- CPU experts in the first 16 layers, lazy CPU embedding table, Q8 KV,
  one slot, 32K context, native MTP with at most two draft tokens. Vision
  projector on the CPU. The embedded model template is used as shipped. Its
  native high default is left implicit so client off-mode requests do not conflict with a forced high
  server setting.
- Pi 1.7, native high effort, 8192 output tokens. Qwen4 supports low/high/xhigh/off;
  Pi medium maps to high. The Qwen3.8 medium mapping is separate.
- Qwen4 alone has a Pi compaction override: reserve 12288 / keep 4096. This
  allows up to 8192 response tokens, including reasoning, plus Pi's 4096-token
  context margin. This fixes the earlier retention-budget failure in ordinary
  multi-turn sessions; a single huge user message can still exhaust context.

Thinking and non-thinking sampling follow the
[Qwen model card](https://huggingface.co/Qwen/Qwen4-35B-A3B).
The 32K/8K limits are desktop operating choices, not the model's native limits.

## Model files and reconstruction

Files are outside the Nix store, in `/srv/models/qwen4-35b-a3b/`, on the existing
backed-up models dataset. `files/qwen4-model.json` pins each original publisher
path, byte count and SHA256. No Strata conversion is needed for this stack.
Reconstruct after reinstall, as the agent user with model-store write access:

```sh
python3 -I files/fetch-qwen4.py /srv/models/qwen4-35b-a3b
```

The downloader resumes `.part` files, verifies complete bytes before renaming,
and refuses to overwrite an existing file that fails verification. Keep the
manifest with the model files as `provenance.json`. A destination lock serializes
concurrent fetches through verification/publication; provenance is replaced
atomically, so an interrupted recheck preserves the previous receipt. Do not remove the dataset,
its homelab backup, or the Qwen3.8 directory.

## Desktop and gaming behavior

llama-swap remains on `127.0.0.1:8080`; its default exclusive group loads one
model at a time. After 300 idle seconds it kills the child and frees its VRAM.
The existing gamemode start hook blocks loads before unloading, and the end
hook lifts the block. Every model, including Qwen4, gets a null gaming-profile
pin automatically. Games must run through `gamemoderun`, as before.

An immutable parent of the Qwen4 process also declines loading when the gaming
marker exists, global VRAM exceeds 8 GiB, or host available RAM is below 8 GiB.
It allows up to three seconds for VRAM readings to settle after router unload
before declining; gaming and low RAM still decline immediately.
It stops its child at global VRAM above 22 GiB, host RAM below 6 GiB, gaming, or
unreadable runtime resource counters. This uses the trial's observed operating
envelope, without adding another permanent daemon. Its one-second sampling is
not a GPU allocation cap: it cannot prevent a short allocation peak or prove
that the owner's desktop feels responsive. The existing service also uses
CPUWeight=20 so offloaded experts yield CPU time under contention.

The quiet-night desktop held only about 0.62 GiB. Earlier ordinary desktop use
held 6.44 GiB. Do not present quiet total VRAM as a daytime total. Before adopting
the change permanently, the owner must judge a real daytime session and confirm
that starting a game unloads it promptly. If responsiveness is poor, stop the
local session and unload rather than increasing the limit:

```sh
curl -fsS -X POST http://127.0.0.1:8080/api/models/unload
```

## Fallback and activation

The owner reviews/merges the PR and performs the normal root rebuild/switch on
torrent. No activation was done by the implementation agent. New local Pi
sessions then default to Qwen4. Existing saved sessions keep their model.
Explicit fallback, through the same exclusive router:

```sh
pi --model local/qwen3.8-27b --thinking medium
```

A NixOS generation rollback restores the previous declared service, Pi model
catalog and default model. The merged settings can retain the unused Qwen4
compaction override; it does not apply to Qwen3.8. The old weights and model ID
remain present throughout. There is no new service, port, credential, firewall rule or manual app setting.

## Measured selection, 2026-12-07

One run per finite fixture; these are local observations, not general accuracy
estimates. The quiet matched IQ4 short comparison used CPU16/32K/high/8192,
no MTP, and Pi 1.7 versus FreeHand 0.1.3:

| Stack | Independent checks | Total agent time |
| --- | --- | --- |
| llama.cpp IQ4 + Pi | 9/9 | 323.407 s |
| llama.cpp IQ4 + FreeHand | 9/9 | 832.117 s |
| Strata IQ4/4096 expert slots + Pi | 8/9 | 760.167 s |

Strata's task 7 generated an infinite loop in `_clean_value` (index never
increments); the agent timed out 600 s and its independent check 60 s. The eight
passes sum 159.982 s, but dropping the failed task would give a misleading speed
comparison. A 6400-slot load exceeded its trial guard; 4096 fit (~11.25 GiB growth,
zero evicted VRAM in captured process snapshots). Its derived representation
includes BF16 conversions and extra runtime quantization; the one failure does
not establish their causal role. No permanent Strata package/service is kept.

IQ3_XXS also passed 9/9 for both harnesses, but its early timing overlapped builds
and downloads. IQ4 is a conservative precision choice at a similar bounded GPU
budget, not a demonstrated quality win over IQ3.

The patched final-source MTP comparison used two independently checked coding
tasks and tool-call continuation. MTP off: 123.020 s, 1/2 checks; on: 106.510 s, 2/2.
The no-MTP rate limiter ignored elapsed refill in `wait_time`; retain this real
failure alongside the original 9/9. Both tool continuations passed. Peak global
VRAM was 13.157 GiB off versus 14.088 GiB on. MTP process snapshot showed
14,123,448 KiB resident/requested VRAM and 0 evicted; GTT was 328,488 KiB. Different
stochastic outputs limit speed and quality inferences from these two runs.

## Long sessions, capacity and lifecycle

At matched 32K settings, Pi completed all three successive mdtool feature
phases with cumulative independent checks and a normal final handoff. Eight
real compactions occurred; for example, one reduced the next model input from
21,346 estimated pre-compaction tokens to 13,832 provider-reported input tokens.
Peak provider input was 22,166 tokens. No Pi response hit the output limit.
Peak global VRAM over the long comparison was 14.276 GiB.

FreeHand completed the first phase faster (103.378 s versus Pi's 142.314 s),
but failed to complete phase two after filling the context. Its last call used
32,594 input plus 174 output tokens, then reported incomplete length. No
compaction or reducing transcript edit occurred. Its remaining active budget
was over 1481 seconds; this was not a wall timeout. Both clients retained their
native context-management policies.

The observer initially crashed on FreeHand's valid ACK with a null persistent
summary. The saved sessions were continued, without rerunning completed work.
That pulse's exact wall time and exit status remain unknown, with a conservative
120-second budget charge. The charge did not decide FreeHand's failure. There
is no clean aggregate paired long-run speed comparison. These diagnostic
archive pulses test context management, not normal production latency.

A separate 64K server probe recalled three exact values from 54,984 tokenized
input tokens and answered the cached continuation correctly. Its global VRAM
peak was 14.839 GiB. A Pi probe with a giant first user turn then failed: its
57,642-token input plus ACK could not be compacted, the following coding turn
hit length twice, and its independent rate-limiter check failed. Pi retains the
single current user message rather than splitting it; there was nothing older
to summarize. The failure is preserved, not replaced by a passing rerun.

Keep 32K as the conservatively verified operating capacity. The raw 64K result
proves capacity for that lookup, not sustained client usability. This does not
prove 32K optimal or establish that the giant-turn limit is unique to 64K.
Context includes instructions, history, reasoning, tools and response room;
it is not an allowance for a full-window document plus unrestricted work.

The exact declared model ID, immutable guard and promoted files were exercised
through a temporary llama-swap instance. The real 300-second TTL released VRAM
to the desktop baseline. The final guard recheck observed 664,453,120 bytes
about 302 seconds after the last completed response, with a configured 300-second
TTL. Saved sessions also resumed after backend reload. Gaming-profile
activation plus unload removed the running backend and blocked both model IDs
with 404. Ending that profile allowed Qwen4 to reload; switching to Qwen3.8 and
back answered correctly, with the previous PID gone and only one model backend
at each ready state. These tests used the isolated router, not real games or a
production switch. The VM also exercised the declared gamemode marker/hooks.

CPU vision read the expected three image lines; off mode and a mid-conversation
system message worked. Over-context input was rejected with 400 and a following
high-effort tool/continuation succeeded. One off-mode READY request returned a
false refusal after an image/context sequence; its cause remains unexplained,
including a possible cache/state issue. Fixed greedy READY requests both fresh
and after over-context returned READY. Do not erase the original miss.

## Verification and owner action

The final pinned package builds with all 59 upstream tests passing. Ten
CPU-only guard tests cover refusal, real child termination/reaping, startup
cancellation, SIGTERM escalation, stopping before logging and bounded VRAM
release lag. Three fetcher tests cover concurrent resume/publication, preserving
a mismatching existing file and interruption before provenance replacement. The local-ai VM checks real request
model/effort/response fields, the installed Pi settings resolver and context
threshold, fallback defaults, gaming and the existing service lifecycle. All
four host closures and `nix flake check --no-build` pass. No production activation
or owner-perceived daytime responsiveness was tested.

Cold review: GPT-6.1 Sol, high effort, found the forced-high/off conflict,
global fallback-effort leakage, stale request capture and lifecycle coverage
gaps; these were fixed and checked. A focused GPT-6.2 Astra high-effort cold
review confirmed the caller skill/configuration match and requested a falsifiable
routing prediction; P6 in `docs/agent-tuning/memory.json` now states explicit
model/budget pass/fail criteria before shipping. The requested final Fable 5.2
cross-family review could not run because it required usage credits. Under the
unavailable-reviewer fallback, a full GPT-6.2 Astra high-effort cold code review
and focused follow-up found startup cancellation and concurrent-publication
races, diagnostic-before-shutdown and non-atomic provenance. These were fixed
in Sol with deterministic regression checks. Review models made no edits.

After reviewing and merging the PR, the owner activates on torrent with:

```sh
sudo nixos-rebuild switch --flake github:LilijoySkyseeker/nixOS/master#torrent
```

Then run one normal daytime local session and a `gamemoderun` game to judge
responsiveness and unload latency. The guard is sampled, not a hard allocation
cap; acceptance of how the desktop feels remains the owner's decision. The
prepared files need no additional download. All temporary trial units are
stopped; production remains Qwen3.8/Pi until that root switch.

Raw fixtures, logs, native sessions and candidate receipts are in
`~/Agent/scratch/qwen4-trial/`; the owner-facing research note is
`Library/Computing/running-local-qwen-well-2026-11.md` in the vault. The normal
baseline decision precedes the reduced-refusal comparison recorded in TODO.md.
