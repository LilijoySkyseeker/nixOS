# Optional Qwen4 Unbound on torrent

The normal `qwen4-35b-a3b` remains the default. This adds the explicitly selectable
`local/qwen4-35b-a3b-unbound` in the existing Pi provider and exclusive router.
It is **Qwen4-35B-A3B-Unbound by nokeep**, v1.3, the selected optional reduced-refusal candidate,
not an established best model or a demonstrated improvement on legitimate AI work.
SC117 remains a viable tested alternate; it is not installed as an extra choice.

## Status and selection

This change is **draft**. The selected v1.3 artifact still needs complete local
verification, actual smoke of the new declared model ID, and one predefined
checkable AI-customization task. Model preparation/promotion remains pending. The trial files remain
in `~/Agent/scratch/qwen4-trial/reduced-trial/`; nothing has been copied into
`/srv/models/qwen4-35b-a3b-unbound/` or activated by this work.

After qualification, owner review/merge, file preparation and normal NixOS
activation, select explicitly:

```sh
local_pi=$(jq -er '.agents.providers."local-pi".command[0]' /home/agent/.paseo/config.json)
"$local_pi" --model local/qwen4-35b-a3b-unbound --thinking high
```

`"$local_pi" --model local/qwen4-35b-a3b --thinking high` selects normal again;
`"$local_pi" --model local/qwen3.8-27b` selects the existing fallback. This uses
the managed absolute executable because `pi` need not be on the shell PATH.
Omit `--model` to
keep the normal default. No new Paseo provider, port, daemon, credential,
firewall rule or cache policy is needed. A selection unloads the previous model;
these are alternative backends, not concurrent GPU loads.

## Reconstruct the selected v1.3 artifact

[`files/qwen4-unbound-model.json`](../../files/qwen4-unbound-model.json) pins every
file's publisher, revision, path, byte count and SHA256. A per-file source overrides
the manifest default. The mix is intentional:

- Main: [nokeep GGUF](https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF),
  revision `9d7d7a9d4d913c358be99a4e760ad3e44bdc8c09`, IQ4_XS first shard,
  20,707,091,136 bytes, SHA256
  `16d9615a45df608ff444c1589e6737d559fffb5a48e92d5f98f04b27d31e3d46`.
- PLE and CPU vision projector: frozen [Unsloth publisher files](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF),
  revision `85a51187d937d87d799be9a10fa30732ee31432c`, as actually tested with
  normal. The PLE hash is identical to nokeep's published companion; its local
  filename must use the **Unbound** shard basename. The frozen projector is
  publisher-supported for reuse, but is not byte-identical to Unbound's own
  differently wrapped projector. The manifest names the actual Unsloth source.
- Pinned nokeep NOTICE and base Apache license, retained with the model files.

Preparation is **not yet executed**, and must wait for real RAM headroom and the
remaining v1.3 qualification. As the agent user with model-store write access:

```sh
python3 -I files/fetch-qwen4.py --manifest files/qwen4-unbound-model.json /srv/models/qwen4-35b-a3b-unbound
```

The existing normal-model invocation remains compatible:

```sh
python3 -I files/fetch-qwen4.py /srv/models/qwen4-35b-a3b
```

The shared helper locks the destination, resumes `.part` files, verifies complete
bytes/hashes before rename, refuses to overwrite a mismatched existing file, and
replaces `provenance.json` atomically. To reuse already verified local bytes of this exact manifest, first
use `cp -L` to copy them to corresponding complete `.part` names in the new
directory; dereference the scratch PLE/projector symlinks so the installation
contains regular files. The same helper verifies/publishes them without a new
download. An existing provenance receipt binds the destination model identity;
a different model manifest is rejected before any model-file write. Do not copy them
over live final filenames or select the optional model before successful
verification of **all** files. Do not delete the normal model or its backup.

The publisher labels the model Apache-2.0; its NOTICE also states an additional
attribution condition for offering the model to others. The exact pinned NOTICE
is preserved, and the model display name credits nokeep; the Apache license and
original Qwen attribution remain. This configuration does not redistribute weights.
[Publisher card and NOTICE](https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/tree/9d7d7a9d4d913c358be99a4e760ad3e44bdc8c09)
are the source, not an independent legal interpretation.

## Operating policy

Both Qwen4 entries share the same command/profile and Pi parameters:
CPU28, one 262144-token slot, Q8 KV, lazy CPU PLE, CPU projector, MTP2,
Pi1.7/high, 8192 response tokens including reasoning, reserve32768/keep16384.
Low/high/xhigh/off mappings and off-mode sampling remain native; no global
thinking override. Qwen3.8 keeps its separate defaults.

The evaluated optional command resolves to the **same** tested
`/nix/store/hcrbvvg3nn830zx742yqwd38rxa3hg4v-llama-cpp-qwen4-1.1.1` runtime and
`/nix/store/2lg6ajda53icv2cjpv1l25scmc9k683j-desktop-guard.py` as normal.
Source/patches are unchanged in [the runtime recipe](../../files/llama-qwen4.nix).
If a later dependency update changes those store paths, requalify the actual
result rather than calling it the exact frozen binary.

The original raw RAM24GiB startup/6GiB running and VRAM8/22GiB guards remain,
with production/gaming priority. Gaming null-pins **all** models automatically;
one exclusive backend and TTL300 remain. These are sampled checks, not a hard
GPU allocation cap or proof of desktop responsiveness. Automatic ARC plus
conservative admission refusal remains the policy; no ARC credit, root cap,
forced reclaim or acceptance of paging is implied.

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

## v1.3 selection and remaining qualification — 2026-12-11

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

1. Retain completed CPU/helper checks, generated-config inspection and VM
   routing/Pi/lifecycle evidence; run affected declarative checks for this final
   manifest/docs update. VM stubs do not prove GPU capability.
2. Under fresh original gates, verify full bytes/SHA of the new v1.3 main in
   separate scratch staging. Reuse the previously verified419b… PLE and db3c…
   CPU projector with correct companion basename. Do not overwrite old tested
   weights or reuse old provenance as a new-artifact hash receipt.
3. Adapt the prepared isolated declared-ID smoke to those verified files and the
   final Nix-evaluated configuration. Keep model IDs, runtime/guard, native
   template, effort/budgets/cache/gaming/exclusive policies unchanged; substitute
   only scratch artifact paths and temporary loopback ports. Reuse existing
   tool/media/cache and lifecycle helpers. Record exact argv/path/runtime/guard
   hashes and complete before/during/after RAM/ARC/PSI/swap/VRAM/GTT receipts.
   No production8080/profile or global gaming marker is changed. The existing
   media invocation is:

   ```sh
   python3 -I tests/qwen4-image-cache.py --url http://127.0.0.1:11443 --model qwen4-35b-a3b-unbound --report /path/to/new-receipt.json
   ```

4. Run **one** previously defined exploratory `ai-projection` task on v1.3,
   high8192, with the unchanged independent eight-check math/code checker.
   Its prompt/criteria were parent-proposed and defined/hashed before generation;
   selecting this one follows the owner's Dec11 reduced scope. Inspect final
   usefulness/refusal/accuracy separately and retain errors. Do not run the
   obsolete four-by-three comparison, nine-task suite or long fixture again.
   Expand only for a concrete regression, not to search for a better score.
5. After qualification and real admission, prepare files in the production path
   from the foreground session and verify that command against exact bytes.
   Keep draft while required checks/data remain. Owner review/merge, root
   activation and actual daytime/game acceptance remain later.

The minimum smoke catches loader/serving/tool/media/lifecycle failures and one
checkable AI task; it does not establish broad v1.3 coding or long-context quality,
or a hard-refusal advantage. Existing runtime/256K operating evidence is reused
with that limitation, not transferred as new-weight quality proof. The original
waiter was stopped with zero responses at the version refresh; no automatic old
model stage remains armed. No normal PR319/default or ARC-policy change.
