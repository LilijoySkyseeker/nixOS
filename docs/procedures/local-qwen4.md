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
  Pi medium maps to high. The Qwen3.8 medium mapping is separate.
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
Normal remains the default; the separate optional integration is provisional and draft.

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
marker exists, global VRAM exceeds 8 GiB, or host available RAM is below 24 GiB. The RAM admission threshold covers the
measured roughly 12 GiB available-memory drop plus the running reserve and margin.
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

## ARC-heavy startup disposition

The default remains the conservative raw `MemAvailable` gate: 24 GiB to start,
6 GiB while running. On a warm OpenZFS host this can refuse even when much ARC
is evictable. An ARC-aware accounting prototype passed 22 tests and the affected
VM, but its one natural configuration-reading task coincided with 2.612 GiB
swap-out, 0.384 GiB swap-in and 0.507 seconds full-memory PSI over 71.055 seconds
(peak ten-second pressure average 2.78%). It completed normally and naturally
reclaimed 23.385 GiB ARC; that does not establish desktop-safe reclaim latency.
The original checker rejected a valid provider-qualified fallback alias; its
result and separate adjudication are retained without repeating the model run.

No ARC credit or new knob ships. The tested alternative is archived under
`~/Agent/scratch/qwen4-trial/arc-assessment/` with source, review and counter
receipts, patch/base hashes and `disposition.md`. The raw guard is deliberately
retained as a reclaim-avoidance policy, not a claim that ARC lacks capacity.
No cap, root parameter, owner process or cache was changed. Automatic ARC and
conservative admission are the intentional default. Headroom subsequently
recovered naturally; recurring refusal remains a documented availability
trade-off. The optional cap experiment is future work if that trade-off proves
unacceptable, not a readiness gate for PR319. The separate reduced-model trial
uses the original raw guard and its own coordinated GPU lease.

Least-change default: accept conservative refusal with automatic ARC. A
**48 GiB owner-only cap experiment** is an alternative, not proven sufficient
or selected automatically. It retains more cache than the old Flash-Next-only
16 GiB setting but can increase filesystem reads. At 21:07 on December 7, ARC
had regrown to 60.236 GiB and raw available RAM was 12.744 GiB, below admission.
A lower ARC target may help later ordinary starts; it is not an immediate free-memory
reservation. Do not manufacture pressure, drop caches or load another model to
force a favorable result.

If the owner chooses that temporary experiment, capture the actual old effective
ceiling (the parameter itself may be zero for automatic policy), then:

```sh
arc_previous_effective_max=$(awk '$1 == "c_max" {print $3}' /proc/spl/kstat/zfs/arcstats)
printf 'Record rollback ceiling: %s bytes\n' "$arc_previous_effective_max"
printf '%s\n' 51539607552 | sudo tee /sys/module/zfs/parameters/zfs_arc_max >/dev/null
rg '^(c_max|c_min|c|size)[[:space:]]' /proc/spl/kstat/zfs/arcstats
```

Verify effective `c_max` is 51539607552; successful writing alone is insufficient.
Keep the printed rollback value if closing the shell. Roll back this boot with:

```sh
printf '%s\n' "$arc_previous_effective_max" | sudo tee /sys/module/zfs/parameters/zfs_arc_max >/dev/null
rg '^(c_max|c_min|c|size)[[:space:]]' /proc/spl/kstat/zfs/arcstats
```

Writing zero does not restore the live effective maximum. The tagged setter
applies only nonzero limits and clamps its target. The versioned manual warns
that lowering the limit below resident ARC does not itself shrink it without
memory pressure. No immediate headroom is guaranteed. The explicit prior value
restores the ceiling; an ordinary later reboot restores automatic initialization
if no persistent cap is configured.
Do not unload ZFS. [Tagged setter](https://raw.githubusercontent.com/openzfs/zfs/zfs-2.4.4/module/os/linux/zfs/arc_os.c),
[tagged tuning update](https://raw.githubusercontent.com/openzfs/zfs/zfs-2.4.4/module/zfs/arc.c),
[versioned manual](https://openzfs.github.io/openzfs-docs/man/v2.4/4/zfs.4.html).

Only if ordinary use demonstrates useful starts and acceptable paging/desktop
behavior should a reviewed torrent change persist
`boot.kernelParams = [ "zfs.zfs_arc_max=51539607552" ];`.
Build the host first; the owner handles the live current-boot setting and later
boot activation. Do not add a cache-shrinking service. If the experiment fails,
restore the previous ceiling and keep conservative refusal. No additional cap
or model benchmark matrix is needed merely to make the guard admit.

## Fallback and activation

The owner reviews/merges the PR and performs the normal root rebuild/switch on
torrent. No activation was done by the implementation agent. New local Pi
sessions then default to Qwen4. Existing saved sessions keep their model;
select Qwen4 explicitly when continuing an older session to use the larger
window without deleting its history.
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
The 128K run's roughly 12 GiB available-memory drop informed the 24 GiB startup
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
stopped; production remains Qwen3.8/Pi until that root switch.

Raw fixtures, logs, native sessions and candidate receipts are in
`~/Agent/scratch/qwen4-trial/`; the owner-facing research note is
`Library/Computing/running-local-qwen-well-2026-11.md` in the vault. The normal
baseline decision precedes the reduced-refusal comparison recorded in TODO.md.
