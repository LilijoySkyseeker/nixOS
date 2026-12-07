// Exercise the installed Pi resolver against its actual managed settings.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [root, settingsPath, modelsPath] = process.argv.slice(2);
const { SettingsManager } = await import(pathToFileURL(join(root, 'dist/core/settings-manager.js')));
const { shouldCompact } = await import(pathToFileURL(join(root, 'dist/core/compaction/compaction.js')));
const settings = SettingsManager.inMemory(JSON.parse(readFileSync(settingsPath, 'utf8')));
const defaults = SettingsManager.inMemory();
const models = JSON.parse(readFileSync(modelsPath, 'utf8')).providers.local.models;
const qwen4 = { provider: 'local', ...models.find(m => m.id === 'qwen4-35b-a3b') };
const fallback = { provider: 'local', ...models.find(m => m.id === 'qwen3.8-27b') };
const resolved = settings.getCompactionSettings(qwen4);
assert.deepEqual(resolved, { enabled: true, reserveTokens: 12288, keepRecentTokens: 4096 });
assert.deepEqual(settings.getCompactionSettings(fallback), defaults.getCompactionSettings(fallback));
assert.equal(shouldCompact(20480, qwen4.contextWindow, resolved), false);
assert.equal(shouldCompact(20481, qwen4.contextWindow, resolved), true);
assert.equal(shouldCompact(30000, qwen4.contextWindow, resolved), true);
assert.equal(qwen4.maxTokens, 8192);
console.log('Qwen4 resolves its token override and compacts before context pressure; fallback keeps defaults');
