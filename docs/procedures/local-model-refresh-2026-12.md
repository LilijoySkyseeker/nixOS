# Local model refresh — 2026-12-19

Stock `qwen4-35b-a3b` remains the default, with its existing runtime and profile.
The owner requested three changes together, with **no tests, benchmarks,
inference or discretionary builds**. Required commit/push hooks still apply.

- Add [Muse Glimmer 1.5](local-glimmer.md): official INT4 weights and image
  projector, separate pinned compatible Vulkan runtime, selectable Pi entry.
- Upgrade [optional Unbound](local-qwen4-unbound.md) from v1.3 to v1.4 IQ4_XS,
  retaining its ID and Qwen4 serving parameters. Only the main weights change;
  unchanged publisher-compatible PLE/projector are reused and reverified.
- Remove Qwen3.8 from torrent's router/Pi catalog, caller guidance and active
  fixtures, including its dedicated mid-system template. Saved old sessions
  must explicitly select stock Qwen4 or another available ID. Historical
  Qwen3.8 measurements remain dated evidence, not current setup instructions.

## Preparation, cutover and deletion

New model files are staged and verified before merge. Unbound uses the new
`/srv/models/qwen4-35b-a3b-unbound/v1.4-5602bf05/` directory; no old v1.3 final
file is overwritten. Glimmer uses `/srv/models/muse-glimmer-1.5-30b/`.
Each directory carries the complete pinned manifest as `provenance.json`.
The downloaded main/vision files must match complete bytes and SHA256 before
publication; unchanged Unbound PLE/projector may be hardlinked from stock on the
same model dataset, with actual verification against their publisher hashes.

The implementation does not activate or merge. The owner reviews/merges and
performs the ordinary NixOS switch on torrent. Existing live routes still name
Qwen3.8 and unversioned Unbound v1.3 until that switch: **do not delete them
before activation**, even if `/running` is empty at that instant.

Before removing old disk files, the foreground agent checks the *active*
llama-swap ExecStart/config and Pi catalog, `/v1/models`, `/running`, and visible
native model processes/open maps. Qwen3.8 must no longer be advertised or named
by active configuration; Unbound must resolve to the new versioned directory.
No old backend may remain active. Check symlinks throughout `/srv/models` and
hardlink counts to distinguish dedicated bytes from shared PLE/projector data.
Agent visibility cannot establish whether an unrelated owner process has a
hidden open mapping; unresolved visibility or an active old user postpones
physical deletion for owner confirmation/closure, rather than breaking it.

Once those conditions hold, remove only these obsolete files, not whole trees:

- `/srv/models/qwen3.8-27b/Qwen3.8-27B-UD3.1-Q4_K_M.gguf`
- `/srv/models/qwen3.8-27b/mmproj-F16.gguf`
- The old v1.3 main, PLE basename, `mmproj-BF16.gguf`, LICENSE, NOTICE,
  `provenance.json` and `.fetch.lock` immediately inside
  `/srv/models/qwen4-35b-a3b-unbound/`.

Use `rmdir /srv/models/qwen3.8-27b` only after it is empty. **Keep** the Unbound
parent and its new `v1.4-5602bf05` child, all stock Qwen4 files and the dataset/
backup policy. Unlinking an old hardlink does not delete the bytes still named
by the verified new manifest or stock path. Record released logical sizes and
actual post-cleanup state; ZFS snapshots/backups can retain physical blocks.
Remove verified scratch weight duplicates after production publication.

Deleting old weights intentionally ends immediate *weight* rollback to the
retired model/v1.3. A generation rollback alone does not reconstruct deleted
external files. Unbound v1.3 has an exact manifest in Git history for recovery.
The retained Qwen3.8 configuration records filenames, not a complete pinned
recovery manifest; byte-identical Qwen3.8 reconstruction is not guaranteed
by this procedure after its dedicated files are deleted.
Stock Qwen4 stays installed throughout and remains the default/fallback.
Post-activation deletion is pending on the owner's switch, not a reason to
hold an otherwise complete PR in draft.

## Evidence boundary

File integrity and immutable source pins are verified, and required push hooks
are reported separately. Existing VM/stub fixtures are maintained for the new
catalog and effort mappings, but are **not run** at the owner's request.
Glimmer has no local inference qualification. Unbound v1.4 inherits neither the
v1.0 quality passes nor the v1.3 serving/projection passes. Existing Qwen4
resource/context evidence concerns its unchanged stack, not proof of either
new artifact's quality or desktop performance. No expanded candidate tournament,
new benchmark or optional review cycle is part of this refresh.
