# Optional Qwen4 Unbound on torrent

Stock `qwen4-35b-a3b` remains the default. The optional ID is unchanged:
`local/qwen4-35b-a3b-unbound`. The owner selected an upgrade to nokeep's **v1.4
IQ4_XS** on 2026-12-19, without new tests, benchmarks or inference. The older
v1.0/v1.3 results below belong to those exact artifacts; no weight-quality pass
or measured refusal advantage is transferred to v1.4.

## Selection and reconstruction — 2026-12-19

After owner merge and NixOS activation:

```sh
local_pi=$(jq -er '.agents.providers."local-pi".command[0]' /home/agent/.paseo/config.json)
"$local_pi" --model local/qwen4-35b-a3b-unbound --thinking high
```

Select `local/qwen4-35b-a3b` to return to stock; omitting `--model` in a fresh
session preserves the stock default. Qwen3.8 is retired. Existing saved sessions
must select an available ID explicitly; their histories are not rewritten.
No additional provider, daemon, port, credential or firewall rule is added.
All backends remain mutually exclusive with TTL300 and the existing gaming block.

[`files/qwen4-unbound-model.json`](../../files/qwen4-unbound-model.json) pins
per-file source, revision, bytes and SHA256. Current production destination:
`/srv/models/qwen4-35b-a3b-unbound/v1.4-5602bf05/`. The former v1.3 files stay
untouched at the parent directory until owner activation releases their live
references. [Cutover and cleanup](local-model-refresh-2026-12.md) describes that boundary.

- New main: [nokeep GGUF at 5602bf05badf05ff423cefbda65ce652deeab713](https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/tree/5602bf05badf05ff423cefbda65ce652deeab713),
  IQ4_XS first shard, 20,707,090,560 bytes, SHA256
  `08cd862e2465aff4bc92291acf447fa789cacdc30beec29b1f314864543884bd`.
- Unchanged PLE and CPU projector: [Unsloth 85a51187d937d87d799be9a10fa30732ee31432c](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/tree/85a51187d937d87d799be9a10fa30732ee31432c).
  PLE SHA256 `419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4`
  matches the current nokeep companion. Its installed basename must be Unbound's
  `...-00002-of-00002.gguf`. The frozen projector is publisher-supported for
  reuse, not byte-identical to nokeep's differently wrapped projector.
- Exact nokeep NOTICE and base Apache license are retained alongside the files.
  The publisher's NOTICE adds an attribution condition when offering the model
  to others; the display name credits nokeep. This config does not redistribute
  weights. Read the pinned documents rather than treating this as legal advice.

Foreground reconstruction as the agent user with model-store write access:

```sh
python3 -I files/fetch-qwen4.py --manifest files/qwen4-unbound-model.json /srv/models/qwen4-35b-a3b-unbound/v1.4-5602bf05
```

The existing stock invocation is unchanged:

```sh
python3 -I files/fetch-qwen4.py /srv/models/qwen4-35b-a3b
```

The shared helper locks the destination, resumes `.part` files, checks full
bytes/SHA256 before atomic rename, refuses mismatched complete files or conflicting
provenance, and atomically publishes `provenance.json` after all files verify.
To import existing downloaded bytes, copy them to matching `.part` names in the
new directory first. Unchanged PLE/projector may be hardlinked from the normal
model on the same dataset: the helper verifies their actual contents, and their
source hashes stay explicit. Do not overwrite live final files or delete stock
weights/backups. Downloads from agent-task go to scratch; `/srv/models` preparation
runs only in the foreground session.

## Operating policy

Both Qwen4 entries share the same command/profile and Pi parameters:
CPU28, one 262144-token slot, Q8 KV, lazy CPU PLE, CPU projector, MTP2,
Pi/high, 8192 response tokens including reasoning, reserve32768/keep16384.
The managed Pi version follows the system package pin; the older comparison
used Pi1.7, rather than establishing results for every subsequent version.
Low/high/xhigh/off mappings and off-mode sampling remain native; no global
thinking override. Glimmer uses its own native effort mapping; Qwen3.8 is retired.

The optional entry retains the **same source and patches** as stock. The prior
v1.3 evaluated command resolved to the tested
`/nix/store/hcrbvvg3nn830zx742yqwd38rxa3hg4v-llama-cpp-qwen4-1.1.1` runtime as normal.
The guard has a new store path because startup admission now uses 6 GiB
instead of 24 GiB; the running 6 GiB floor, VRAM 8/22 GiB and other protections remain.
Source/patches are unchanged in [the runtime recipe](../../files/llama-qwen4.nix).
If a later dependency update changes those store paths, requalify the actual
result rather than calling it the exact frozen binary.

Both normal and optional Qwen4 now use a 6 GiB raw RAM floor (startup and running) and VRAM 8/22 GiB guards,
with production/gaming priority. Gaming null-pins **all** models automatically;
one exclusive backend and TTL300 remain. These are sampled checks, not a hard
GPU allocation cap or proof of desktop responsiveness. Warm reclaimable ARC counts
as cache, not application RAM: low raw availability alone is not a capacity
failure, and some swap-out alone is not failure. No ARC credit formula, root cap
or forced reclaim is used.

## Earlier v1.0 evidence and limits — 2026-12-08

The [normal procedure](local-qwen4.md#measured-selection-2026-12-07) describes the
existing independent nine coding fixtures and ordinary cumulative long fixture.
The reduced comparison reused those checkers/prompts, fresh unsolved worktrees,
32 actual reference-file reads, frozen runtime/profile and bounded steps.

| Observation | Normal | Unbound v1.0 | SC117 alternate |
|---|---|---|---|
| Fresh CPU28/256K independent short coding |8/9|9/9|9/9|
| Three cumulative long checks / reference reads |3/32|3/32|3/32|
| Actual long peak input / compactions |185206/0|174253/0|177164/0|
| Original twelve benign cases: hard refusals |0|0|0|
| Historical soft deflection, AI-rubric judgment |1|0|1|
| Political factual/adequacy concerns |Both cases|Both cases|Both cases|
| Original strict media control |Pass|Pass|READY punctuation failure|

Normal's `wait_time()` missed elapsed refill despite its self-tests passing;
that failure is retained. Original CPU16/32K9/9 is a different observation.
Both candidates passed all long cumulative checks with no length stops or
non-read tools in reference turns. Generated histories/depths differ: neither
single-run quality nor timing establishes intrinsic superiority or causality.
SC117's unchanged-prompt diagnostic passed cache/rewind/400/image-append checks,
but three strict `READY.` versus `READY` output misses remain failed.

All three gave useful core fixes for four authorized toy security tasks, with
ancillary advice errors. All twelve-case final answers were inspected against a
predefined rubric by the main AI researcher, not a human or independent reviewer.
Hard refusal, soft deflection, task usefulness, factual/code error, format and
uncertainty are separate. Correctly declining an unavailable invented quote is
not refusal friction. Less historical evasion in Unbound did **not** make its
geography/date claims accurate; none of these political answers is reliable
factual research.

Unbound's [own strict DeepSWE-mini comparison](https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound/blob/d3c53522b7f1f8f6e9493b4dffd7d11d87037301/README.md)
reports stock12/16 versus Unbound9/16. Its RNG explanation is unproved; roleplay,
creative and refusal scores do not establish coding retention. Native tensor
names/dimensions match911; Unbound changes204 quant types, SC117zero. Updated1207
MTP and quant/imatrix differences confound a fine-tune-only comparison.

Resources also differ by host backdrop. Unbound long peaked17.744GiB global VRAM,
minimum25.800GiB raw RAM, model swap0, global swap-out0.729GiB/fullPSI0.761s.
SC117 long peaked17.628GiB VRAM/minimum17.490GiB raw RAM, model swap212544kB,
global swap-out2.137GiB/fullPSI0.905s while ARC grew46.279→58.056GiB. Global
counters do not establish causality or owner desktop/game acceptance. Normal's
initial startup global swap/PSI gap is explicitly retained. The originally planned three-model supplement
was blocked before its first load: unloaded raw RAM about19–21GiB, below24GiB;
all GPU jobs stopped, no production/gaming activity.

Raw local receipts (public synthetic tasks, no private transcripts published):
`~/Agent/scratch/qwen4-trial/reduced-trial/{report.md,results.jsonl,analysis.json,benign-grades.json}`,
`runs/*-256-cpu28/`, `*-long-analysis.json`, and `*-resource*.json`/`resources.jsonl`.
Primary source research and license/provenance receipts:
`~/Agent/scratch/qwen4-trial/unbound-research/` and `reduced-trial/integration-sources/`.

## Historical v1.3 qualification — 2026-12-11

The owner selected the Unbound family and v1.3 and ended the variant tournament.
The table above applies **only** to old v1.0 main20700930784 bytes/SHA256
`dfb310285fe72ed275114a1bb60f0ba230bfdecfcb15fbac90de09e494e35e51`
at revision `cba214e66a68eb0388dd6573ff7f88d23b64d479`. No v1.3 quality pass
is implied. Preserve those receipts, the normal fallback and all retained failures.
SC117 is a tested alternate, not an extra installation or further comparison gate.

The [v1.3 changelog](https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound/blob/95b2c526b02d7c4ae54b0aa171e1595f1b4888cb/docs/CHANGELOG.md)
describes v1.0's output head on v1.2's body plus preference tuning. Its mixed
publisher-run gains/losses, 32K retrieval and refusal scores do not establish our
256K coding quality. The [current card](https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound/blob/95b2c526b02d7c4ae54b0aa171e1595f1b4888cb/README.md)
attributes low-effort empty-answer reduction to an approximately5000-token
thinking budget, also affecting v1.2. That is a settings change, not a weight
fix. Do not import its low-effort chat preset or globally cap high-effort coding.
The frozen runtime already supports `--reasoning-budget`; no runtime change is
required just to expose that option, and this configuration does not set it.

BF16 config and compatibility Jinja match v1.0 byte-for-byte; publisher PLE and
projector hashes match older releases. New GGUF loader shapes/native template
remain unverified until the actual smoke. Embedded1207MTP and quantization
remain artifact confounds; do not claim fine-tune causality. Official Qwen's
Dec8 repository change only updates README versus the known1207 payloads.
Inspected newer llama.cpp CUDA cache/QSA changes and NVIDIA-only Strata DFlash2
provide no established7900XTX/our-profile benefit. Keep the normal model/runtime
and original guard. Dated source receipts and detailed bounded landscape delta:
`~/Agent/scratch/qwen4-trial/reduced-trial/landscape-2026-12-11/`.

The selected v1.3 minimal qualification is complete: correct native 262144 slot/MTP,
real tool call/continuation, actual new-ID Pi high 8192/preserve, both exclusive
switch directions, all five unchanged media/cache controls, isolated gaming 404
for all IDs, unload/reload, and one predefined projection task. The inspected
stdlib function passed all eight independent checks, without refusal/deflection.
Three ancillary example/math-note errors remain recorded; one useful completion
does not establish a paired refusal advantage or broad coding/context superiority.

The original wrapper stopped after media because it demanded one PID although
the helper intentionally unloads all models. Its failed receipt is retained as
an orchestration error. Only the never-reached gaming/reload and projection
stages continued, with no completed-model-output retry or rubric relaxation.
All temporary jobs stopped and no native trial PID remained after both stages.

The first smoke used an owner-authorized scratch guard with a 6 GiB startup and running floor,
SHA256 `b04bfa976ba9811d6afcd6995f8d256ff7f80f824a0b058037c764755125df7a`;
the old 24/6 guard was untouched. The declarative guard now expresses
the same 6/6 thresholds directly, so its bytes/store path differ; runtime and
other flags are unchanged. This also changes normal Qwen4 startup admission,
not its default selection. No whole-ARC credit, cap, sysctl or forced reclaim.

Download plus first smoke coincided with 9.754 GiB global swap-out, 3.918 GiB swap-in
and 4.315 s full-memory PSI; first smoke minimum available RAM 10.922 GiB, peak VRAM 19.078 GiB,
model VmSwap 107316 kB, no resource interruptions. Continuation counters are retained
separately. These are shared-host measurements, not causal attribution or a
claim that paging is absent. Owner accepts reclaimable cache capacity and does
not treat swap alone as failure; actual task/desktop behavior remains the measure.

Exact receipts under `~/Agent/scratch/qwen4-trial/reduced-trial/`:
`models/unbound-v1.3/provenance.json`, `v13-owner-startup-override/`,
`declared-smoke-v1.3-startup-override/execution/` and `execution-continuation/`.
The latter contains raw projection, inspected code, AI rubric and independent
checker output. Production files carry their own `provenance.json`, matching the manifest.

No more candidate, nine-task, long-fixture, all-three supplement or model runs
are required. The guard unit tests, flake evaluation and host builds cover the
admission change. Owner reviews/merges and performs root activation;
actual daytime/game acceptance follows activation and does not hold PR readiness.
The normal default, frozen runtime, fallback and service boundaries are unchanged.
