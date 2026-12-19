# Muse Glimmer 1.5 on torrent

Optional model ID: `muse-glimmer-1.5-30b`, Pi `local/muse-glimmer-1.5-30b`.
Stock Qwen4 stays the default. The owner requested source-informed configuration
and verified file staging **without tests, benchmarks or inference**. No local
speed, quality, tool, image or long-context pass is claimed for this model.

## Files and native support

Use Meta's [official GGUF release](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF/tree/916bf4e6737f6e99751310a7d4c569f21da516aa),
revision `916bf4e6737f6e99751310a7d4c569f21da516aa`. Its Q4_K file preserves the
trained INT4 codes, apart from FP16 offset rounding, rather than applying an
ordinary post-training four-bit quantization. The separate INT4 perception
projector provides image input. [Publisher quantization notes](https://dev.meta.ai/docs/muse-glimmer/quantization).

[`files/glimmer-model.json`](../../files/glimmer-model.json) pins every byte count
and SHA256, including Apache LICENSE and USAGE_POLICY.md:

| File | Bytes | SHA256 |
|---|---:|---|
| `Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf` | 15,686,273,440 | `ded20b3bb3e98b9872a53e6e4c59b4b2e4c77d793c9559ac5c534d415addeb91` |
| `mmproj-Muse-Glimmer-1.5-30B-INT4.gguf` | 1,664,293,760 | `7b7ccaf0d05732d42c6c41add16616086cffdf426c7c55b9460db82429da2827` |

Foreground reconstruction, using the existing manifest-aware downloader:

```sh
python3 -I files/fetch-qwen4.py --manifest files/glimmer-model.json /srv/models/muse-glimmer-1.5-30b
```

The helper name is historical; its manifest supplies all model-specific paths
and identity. Its existing stock Qwen CLI is unchanged. It locks/resumes,
verifies complete hashes, and atomically publishes files and provenance. Model
weights stay outside the Nix store. Agent-task downloads go to scratch; only a
foreground agent session has `/srv/models` write access.

Glimmer uses a **separate** Vulkan runtime in
[`files/llama-glimmer.nix`](../../files/llama-glimmer.nix), pinned to upstream
[`1e74fb875eed5e6f99507beaf1b2b3912c804268`](https://github.com/ggml-org/llama.cpp/tree/1e74fb875eed5e6f99507beaf1b2b3912c804268).
It includes the merged [1.5 vision/video change, PR35153](https://github.com/ggml-org/llama.cpp/pull/35153).
The [hybrid 4-bit-global/FP16-SWA cache PR35154](https://github.com/ggml-org/llama.cpp/pull/35154)
was still open when selected; no unmerged patch is applied. Qwen's frozen runtime
and its model-specific patches are unchanged. The runtime recipe also pins the
four private Shaderc/SPIRV/glslang source archives named by this upstream
revision, unpacking them locally so sandboxed configuration does not fetch
network dependencies. Its inherited vendor test/check phase and test targets
are explicitly disabled for the owner-requested no-test preparation.

## Desktop profile and Pi

The dense model has 52 language blocks, two KV heads and 128-dimensional heads;
every fourth block uses global attention, the others a 2048-token local window.
Its advertised native context is 1M. This desktop profile uses **one 256K slot**,
FP16 K/V cache (the publisher's baseline), flash attention, `-ngl 40`, mmap and
fit disabled. This runtime counts the output layer in `-ngl 40`: 39 language blocks plus
output are on GPU, and thirteen language blocks remain on CPU; the vision projector also
runs on CPU, with the publisher's 4096 image-token ceiling. No speculative
drafter is installed or enabled: the published DFlash example is not evidence
of a beneficial AMD desktop setup. [Official deployment guide](https://dev.meta.ai/docs/muse-glimmer/deploy)
and [getting started](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B/blob/4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa/GETTING_STARTED.md).

The full 256K global FP16 cache is about 3.25 GiB before local-window cache,
alignment and buffers; CPU-layer placement also moves their KV cache to CPU.
Language weights total about 14.6 GiB before placement. The partial GPU placement
is a conservative desktop choice, **not a measured fit guarantee**. Dense CPU
layers affect every generated token and can reduce speed considerably. The
shared guard remains the final sampled protection: 6 GiB raw RAM at startup
and running, 8 GiB startup / 22 GiB running global VRAM, gaming cancellation and
child cleanup. ARC policy and sysctls are untouched. It is not a hard allocation
cap or a claim about desktop responsiveness.

Sampling follows the [model card](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-GGUF/blob/916bf4e6737f6e99751310a7d4c569f21da516aa/README.md):
temperature 1, top-p .95, top-k64, no minimum-p filter. The embedded template
and native ATEM tool parser are used. The server defaults to **high** effort;
Pi sends native low/medium/high/xhigh via `chat_template_kwargs.reasoning_effort`.
Off/minimal are hidden because the 1.5 template only accepts those four values;
Qwen's `enable_thinking` and `preserve_thinking` kwargs are not inherited.
No global reasoning-budget override is set.

Pi advertises text/images, context262144 and response8192 (reasoning included),
with reserve32768 / keep16384 for compaction, matching its actual serving slot.
The 8192 ceiling can truncate lengthy high/xhigh answers. Video support exists
upstream but Pi's configured input path is text/images; no video/audio UI or
transcription change is claimed.

After owner merge/activation:

```sh
local_pi=$(jq -er '.agents.providers."local-pi".command[0]' /home/agent/.paseo/config.json)
"$local_pi" --model local/muse-glimmer-1.5-30b --thinking high
```

Fresh sessions without `--model` still use stock Qwen4. All choices share the
existing loopback8080 exclusive router, TTL300, null gaming pins and unload
hooks. No new daemon, port, credential or firewall rule is added.
