# Local Qwen4 on torrent

Goal: useful private, uncapped agent work on the existing 7900 XTX, with the
owner's desktop and games taking priority. No hardware change, training, cloud
fallback or desktop rendering move. Qwen3.8 was retired in the
[December refresh](local-model-refresh-2026-12.md); stock Qwen4 remains the default.

## Selected stack

- Qwen4-35B-A3B Unsloth IQ4_XS, publisher revision
  `85a51187d937d87d799be9a10fa30732ee31432c`.
- llama.cpp Vulkan 1.1.1, source
  `1579b02545274244eb159d204218d8dfab37baf0`, with the empty XML argument fix
  from [upstream PR33772](https://github.com/ggml-org/llama.cpp/pull/33772).
  The source and patches live in `files/llama-qwen4.nix`,
  `files/qwen-empty-parameter.patch` and `files/qwen4-media-rewind.patch`.
  Remove the override once nixpkgs includes the model support, parser fix and
  verified safe multimodal rewind handling.
- CPU experts in the first 28 layers, lazy CPU embedding table, Q8 KV,
  one slot, 256K context, native MTP with at most two draft tokens. Vision
  projector on the CPU. The embedded model template is used as shipped. Its
  native high default is left implicit so client off-mode requests do not conflict with a forced high
  server setting.
- Pi 1.7, native high effort, 8192 output tokens. Qwen4 supports low/high/xhigh/off;
  Pi medium maps to high.
- Qwen4 alone has a Pi compaction override: reserve 32768 / keep 16384. The
  threshold is 229376 tokens, with room for an 8192-token response, Pi's
  4096-token safety margin and bounded tool bursts. Recent useful history and
  summaries remain; compaction is enabled. A single huge current turn can still
  exhaust context because Pi cannot summarize away that turn.

Thinking and non-thinking sampling follow the
[Qwen model card](https://huggingface.co/Qwen/Qwen4-35B-A3B).
The 256K/8K limits are measured operating choices, not the model's native limits.
The response ceiling includes reasoning; the completed capacity runs did not
hit it. It is not a claim that every task or xhigh response fits within 8192 tokens.

Optional reduced-refusal model: [Unbound qualification and selection](local-qwen4-unbound.md).
Normal remains the default. Glimmer is also selectable; see the
[December refresh](local-model-refresh-2026-12.md).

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
its homelab backup. Retired Qwen3.8 data is removed only after activation
releases its live route, as described in the refresh procedure.

## Desktop and gaming behavior

llama-swap remains on `127.0.0.1:8080`; its default exclusive group loads one
model at a time. After 300 idle seconds it kills the child and frees its VRAM.
The existing gamemode start hook blocks loads before unloading, and the end
hook lifts the block. Every model, including Qwen4, gets a null gaming-profile
pin automatically. Games must run through `gamemoderun`, as before.

An immutable parent of the Qwen4 process also declines loading when the gaming
marker exists, global VRAM exceeds 8 GiB, or host available RAM is below 6 GiB. Startup and running use the same 6 GiB
floor; warm reclaimable ARC is cache capacity, not an extra 24 GiB reservation.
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

## ARC-heavy startup disposition — 2026-12-11

Both normal and optional Qwen4 use the existing 6 GiB raw `MemAvailable` floor
at startup and while running. The earlier additional 24 GiB startup threshold is
removed at the owner's direction: warm reclaimable ARC alone is not evidence
that a model cannot fit. Some swap-out alone is not failure. This changes
admission for both entries, not the normal default model or inference runtime.
Startup VRAM 8 GiB / running 22 GiB, gaming, production priority, exclusivity and child
cleanup remain. No ARC credit/formula, root cap, sysctl or cache policy changes.
We do not count the entire ARC as instantly free, including dirty/pinned memory.

The owner-authorized v1.3 trial used a scratch guard with a 6 GiB startup/running floor,
otherwise the original guard. It completed tool/media/cache/serving and one
independently checked AI task. Download and first smoke together coincided with
9.754 GiB global swap-out, 3.918 GiB swap-in and 4.315 s full-memory PSI. Sampled first
smoke peaked 19.078 GiB VRAM, minimum 10.922 GiB available RAM and 107316 kB model
VmSwap; no resource interruption. ARC shrank naturally; shared global counters
do not establish model causality or owner desktop responsiveness. Detailed
qualification and continuation receipts: [optional-model procedure](local-qwen4-unbound.md).

The declared guard has the same 6 GiB startup/running threshold and unchanged
other protections as that temporary trial; the new Nix-store path is recorded
separately. No model run is repeated just for that equivalent threshold expression.
Actual daytime/game acceptance remains the owner's observation after activation.
The superseded ARC-credit prototype/48GiB cap proposal stays archived in
`~/Agent/scratch/qwen4-trial/arc-assessment/`; it is not shipped or required.

## Selection and activation

The owner merges and performs the normal root rebuild/switch on torrent.
No activation is performed by the implementation agent. New local Pi sessions
continue to default to stock Qwen4. Saved sessions retain their selected model;
select `local/qwen4-35b-a3b` explicitly when continuing a retired Qwen3.8 session.
Optional Unbound and Glimmer use the same exclusive router; selecting stock
again unloads the optional backend. [Refresh and cleanup](local-model-refresh-2026-12.md)
describes model-file retention and the limits of generation rollback after deletion.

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


A fresh normal-model short control completed on **2026-12-07 at 21:47 PST**
for the separate reduced-model comparison. Under CPU28/256K/high/8192/MTP2
and the original raw RAM guard it passed **8/9 independent checks**. Task 8's
rate limiter computed `wait_time()` from stale tokens without accounting for
elapsed refill. It handed off normally with no length response; its own nine
tests passed after revision, but the independent idle-refill check failed.
This is a retained coding miss, not a clean nine-task pass or evidence that
context size or MTP caused it. The earlier CPU16/32K 9/9 and the three passing
256K long-session checks are separate observations. Receipts:
`~/Agent/scratch/qwen4-trial/reduced-trial/results.jsonl`,
`normal-t8-failure.json` and `runs/normal/short/t8/`.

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

The earlier 32K recommendation was superseded when the owner reported repeated
compaction and rework with deployed Qwen3.8/64K. The giant-first-turn failure is
not evidence against larger ordinary multi-turn windows. Both receipts remain.

### Capacity and compaction follow-up

Read-only production metadata established that Paseo still invoked Pi 1.5.2,
with Qwen3.8 context 65536, desired response 32768, and no compaction override.
Its installed defaults reserve 16384 and keep recent 20000. The provider also
clamps response room independently of the compaction threshold. Whole-turn
retention can leave considerably more history than the target. In one saved
session, four compactions changed estimated pre-compaction tokens to the next
provider input as follows: 50153→24555, 54636→36272, 55867→33168 and
32884→31930. The last followed a length-stopped response, so recovery happened
below the ordinary threshold. Tool output and replayed reasoning dominated the
history. These are metadata observations, not a semantic assessment of private
summaries; no private transcript contents are in the receipts or this report.

The [official configuration](https://huggingface.co/Qwen/Qwen4-35B-A3B/blob/main/config.json)
and [model card](https://huggingface.co/Qwen/Qwen4-35B-A3B/blob/main/README.md)
advertise 1048576 native positions; the pinned GGUF header agrees. No extended
RoPE configuration is used. Main layers alternate three recurrent layers with
one sparse-attention layer, with a separate MTP block. The pinned
[llama.cpp memory construction](https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/src/llama-model.cpp)
allocates their recurrent, attention and indexer memories separately. Treating
this as dense KV for every layer would misestimate the cost.

A raw 128K/CPU16 probe passed three-position recall at 97996 actual input tokens
and cached continuation, but its 16.276 GiB quiet global peak projects to about
22.10 GiB with the historical daytime-minus-night desktop difference. That
projection is too close to the 22 GiB sampled stop. CPU28 preserves the same
weights and Q8 cache precision while moving more expert work to host memory.
It is a latency/headroom trade-off, not a new quantization.

The larger-window comparison is Pi-only. The matched Pi/FreeHand comparison
above used CPU16/32K; FreeHand exhaustion there does not establish how it would
behave at 256K. No matched 256K harness-superiority claim is made.

Matched CPU28 multi-turn results (one fresh case per window):

| Window | Cumulative checks | Compactions | Peak provider input | Active time | Global VRAM peak |
| --- | --- | --- | --- | --- | --- |
| 128K | All three passed | 2 | 97241 | 1321.679 s | 11.436 GiB |
| 256K | All three passed | 0 | 185206 | 1039.598 s | 14.149 GiB |

Neither case had a length response. Coding phases totaled 518.174 s at 128K
and 587.419 s at 256K; the remaining 803.505 / 452.178 s were reference turns,
including the 128K compactions. The apparent total saving comes from those
controlled pressure turns, not faster coding in this observation. Generated code and call counts differed,
so the observed times do not isolate a context-size speedup. The 256K case
avoided compaction while preserving all cumulative behavior. It is the highest
completed profile in this bounded comparison, not proof of global optimality
or that native 1M is a desktop allowance. Actual 256K compaction was not reached;
the same token policy was exercised at 128K and checked through Pi's resolver.

Raw lookup and continuation, with the model loaded before cold-prefix timing:

| Window / CPU expert layers | Actual input | Cold prefix + reply | Cached continuation | Global VRAM peak |
| --- | --- | --- | --- | --- |
| 128K / 16 | 97996 | 132.246 s | 0.904 s | 16.276 GiB |
| 128K / 28 | 97996 | 186.863 s | 0.989 s | 11.448 GiB |
| 256K / 28 | 185004 | 394.776 s | 1.035 s | 14.143 GiB |

Both 128K rows use the identical prompt hash. CPU28 saved 4.828 GiB global
VRAM but took 41.3% longer on that cold-prefix observation. Increasing CPU28
from 128K to 256K added 2.695 GiB observed raw peak. No KV placement/precision
change was needed. Raw CPU28 process RSS peaked at 23.23 GiB (128K) and
21.40 GiB (256K); mapped-file residency and prior cache state differ, so this
is not a host-RAM scaling law. The early CPU16 detailed host monitor began
mid-prefill; its full GPU peak is corroborated by the outer trial monitor.
Large cold histories can take several minutes to prefill after idle unload;
the one-second cached lookup is not a coding-turn latency promise. The larger
window buys retained working state, with that reload/CPU trade-off.

The 256K multi-turn peak projects to about 19.97 GiB with the historical
6.44-minus-0.62 GiB desktop difference, leaving about 2 GiB below the sampled
stop. That is an estimate, not a concurrent daytime measurement. Session peak
process RSS was 31.73 GiB at 128K and 26.84 GiB at 256K, largely mapped files;
minimum available host RAM was 40.24 and 45.03 GiB respectively, with no process
swap observed. These different workloads do not isolate a host-RAM scaling law.
The 128K run's roughly 12 GiB available-memory drop informed the former 24 GiB startup
admission threshold. More CPU experts buy GPU margin at the cost of CPU work;
the existing service's CPUWeight 20 preserves desktop priority under contention.

The representative workload starts a fresh unsolved Markdown CLI and checks
three successive feature sets cumulatively. Between them, separate turns read
32 bounded public Python-source/compiler-output packets through real file tools.
The same packets, prompts, budgets and independent checks apply at each window.
This exercises substantial realistic-type tool history rather than one giant
user message. It is a controlled capacity test, not normal production latency or
a general model accuracy estimate. Every captured request requested 8192 output
tokens and enabled reasoning preservation. Replay was observed in both runs. The 128K compactions freed roughly 78K tokens each;
previous features remained correct afterward. This is evidence against an
immediate compact/retry loop on this workload, not proof that all private task
state is preserved or that no task will repeat work.

The outer runner's POST to the legacy GET-only unload endpoint failed after
the successful 128K case. It stopped before starting 256K; the corrected runner
started only the pending fresh case. No completed phase was rerun and no wall
time is missing. Raw and session receipts remain under `capacity/` in the trial
folder, including manifests and resource/request metadata.

Context includes instructions, history, reasoning, tools and response room.
It is not an allowance for a full-window document plus unrestricted work.

The exact declared model ID, immutable guard and promoted files were exercised
through a temporary llama-swap instance. The real 300-second TTL released VRAM
to the desktop baseline. The CPU28/256K/24-GiB-admission recheck observed 664,453,120 bytes
at the first poll 301.125 seconds after the last completed response, with a
configured 300-second TTL. A copied large saved text session also resumed after backend reload: 185813
uncached input tokens, 185883 peak input, normal handoff in 433.968 seconds,
zero length responses and a passing cumulative independent check. All 14
source/test/document hashes stayed unchanged. Gaming-profile
activation plus unload removed the running backend and blocked both model IDs
with 404. Ending that profile allowed Qwen4 to reload; switching to Qwen3.8 and
back answered correctly, with the previous PID gone and only one model backend
at each ready state. These tests used the isolated router, not real games or a
production switch. The VM also exercised the declared gamemode marker/hooks.

CPU vision read the expected three image lines; off mode and a mid-conversation
system message worked. Over-context input was rejected with 400 and a following
high-effort tool/continuation succeeded. The earlier off-mode READY refusal was reproduced during final 256K
verification. Fresh and text-predecessor READY passed; image-predecessor READY
failed with and without a following 400, with MTP both on and off. Disabling
cache for that request restored READY. A same-mode high-image/high-READY control
passed with cached tokens, but does not establish general immunity. The
comparison implicates image-related prefix reuse, not MTP or the 400 alone;
the deeper state defect has not been established.

A narrow native fallback fully reprocesses a hybrid prompt containing actual
media when reuse would rewind it. Text-only checkpoint reuse and full appended
conversations remain enabled. `tests/qwen4-image-cache.py` with its public fixture
passed against the final package: image rewind and image-plus-400 both returned
READY with zero cached tokens, text continuation reused 13 tokens and a real
replayed image/assistant conversation reused 177 tokens. Native component tests
cover those decisions, including media starting at token zero and a multimodal-capable prompt with no
actual media. Retained failures are in `capacity/{behavior-256,recovery-controls}.json`;
passing final receipt is `capacity/image-cache-fixed.json`. This is a local
correctness fallback until upstream passes the reproducer, not global no-cache.
A long media rewind can require expensive full prefill, including when replayed
logical history diverges; long-image rewind latency has not been measured.
Run it only against an isolated router because it unloads between cases:

```sh
python3 -I tests/qwen4-image-cache.py --url http://127.0.0.1:11443 --report /path/to/new-receipt.json
```

## Verification and owner action

The final pinned package, including both local patches, builds with all 59
CTest tests passing. Added server-component cases exercise safe
multimodal rewind decisions. Ten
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
in Sol with deterministic regression checks. Review models made no edits. A further focused Astra/high capacity review found
no blocker and requested an appended-tool-result clamp test and more precise
reasoning/time claims; those corrections are included. The focused media-fallback review also found
the token-zero media lookup edge and requested a complete-history append cache
assertion. Both were corrected, rebuilt and checked; no further broad review
cycle or repeated capacity fixture was needed.

Verification provenance is explicit in `capacity/runtime-provenance.json` in
the trial folder. Raw/matched coding runs used the parser-patched runtime before
the media fallback. The large text reload and 300-second TTL used the first
media fallback build. The final map-accessor refinement passed all 59 CTest
tests, the strengthened real image regression, tool continuation and the exact
router gaming/fallback/reload smoke. Its text-only and lifecycle paths are
equivalent, so the completed large reload and TTL timing were not repeated.

After reviewing and merging the PR, the owner activates on torrent with:

```sh
sudo nixos-rebuild switch --flake github:LilijoySkyseeker/nixOS/master#torrent
```

Then run one normal daytime local session and a `gamemoderun` game to judge
responsiveness and unload latency. The guard is sampled, not a hard allocation
cap; acceptance of how the desktop feels remains the owner's decision. The
prepared files need no additional download. All temporary trial units are
stopped. This was the original pre-activation handoff; current selected IDs and
subsequent upgrades are in the December refresh procedure.

Raw fixtures, logs, native sessions and candidate receipts are in
`~/Agent/scratch/qwen4-trial/`; the owner-facing research note is
`Library/Computing/running-local-qwen-well-2026-11.md` in the vault. The normal
baseline decision precedes the reduced-refusal comparison recorded in TODO.md.
