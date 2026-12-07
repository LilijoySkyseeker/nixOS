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
  projector on the CPU. The embedded model template is used as shipped. Its native high default is
  left implicit so client off-mode requests do not conflict with a forced high
  server setting.
- Pi 1.7, native high effort, 8192 output tokens. Qwen4 supports low/high/xhigh/off;
  Pi medium maps to high. The Qwen3.8 medium mapping is separate.
- Qwen4 alone has a Pi compaction override: reserve 12288 / keep 4096. This
  allows up to 8192 response tokens, including reasoning, plus Pi's 4096-token
  context margin and avoids
  the earlier 32K one-token-output failure.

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
manifest with the model files as `provenance.json`. Do not remove the dataset,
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
remain present throughout. There
is no new service, port, credential, firewall rule or manual app setting.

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

Raw fixtures, logs, native sessions and candidate receipts are in
`~/Agent/scratch/qwen4-trial/`; the owner-facing research note is
`Library/Computing/running-local-qwen-well-2026-11.md` in the vault. The normal
baseline decision precedes the reduced-refusal comparison recorded in TODO.md.
