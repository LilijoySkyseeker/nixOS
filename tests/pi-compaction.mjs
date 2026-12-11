// Exercise the installed Pi resolver against its actual managed settings.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [root, settingsPath, modelsPath] = process.argv.slice(2);
const { SettingsManager } = await import(pathToFileURL(join(root, 'dist/core/settings-manager.js')));
const { shouldCompact } = await import(pathToFileURL(join(root, 'dist/core/compaction/compaction.js')));
const { clampMaxTokensToContext } = await import(pathToFileURL(join(root, 'node_modules/@earendil-works/pi-ai/dist/api/simple-options.js')));
const settings = SettingsManager.inMemory(JSON.parse(readFileSync(settingsPath, 'utf8')));
const defaults = SettingsManager.inMemory();
const models = JSON.parse(readFileSync(modelsPath, 'utf8')).providers.local.models;
const qwen4Models = ['qwen4-35b-a3b', 'qwen4-35b-a3b-unbound'].map(id => ({ provider: 'local', ...models.find(m => m.id === id) }));
const fallback = { provider: 'local', ...models.find(m => m.id === 'qwen3.8-27b') };
assert.deepEqual(settings.getCompactionSettings(fallback), defaults.getCompactionSettings(fallback));
assert.equal(fallback.contextWindow, 65536);
for (const qwen4 of qwen4Models) {
  const resolved = settings.getCompactionSettings(qwen4);
  assert.deepEqual(resolved, { enabled: true, reserveTokens: 32768, keepRecentTokens: 16384 });
  assert.equal(shouldCompact(229376, qwen4.contextWindow, resolved), false);
  assert.equal(shouldCompact(229377, qwen4.contextWindow, resolved), true);
  assert.equal(shouldCompact(260000, qwen4.contextWindow, resolved), true);
  assert.equal(qwen4.contextWindow, 262144);
  assert.equal(qwen4.maxTokens, 8192);
  // Exercise appended tool output, not only the preceding reported usage.
  const prior = { role: 'assistant', content: [], timestamp: 1, stopReason: 'toolUse',
    usage: { input: 229376, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 229376 } };
  for (const [burst, expected] of [[16384, 8192], [20481, 8191]]) {
    const history = [prior, { role: 'toolResult', toolCallId: 'read-1', toolName: 'read',
      content: [{ type: 'text', text: 'x'.repeat(Math.floor(burst * 3.5)) }], timestamp: 2 }];
    assert.equal(clampMaxTokensToContext(qwen4, history, qwen4.maxTokens), expected);
  }
}
console.log('Qwen4 preserves response room near its compaction threshold; fallback keeps defaults');
