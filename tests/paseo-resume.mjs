// The watcher on recorded provider messages and a fake daemon, offline.
import assert from 'node:assert/strict';
const { limitHit, quotaBack, poll, trustedWorkspaces, PROMPT } = await import(process.argv[2]);
const codex = 'You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at 5:13 PM.';
// as claude code words them (its transcripts, 2.1.303 to 2.1.322)
const claude = [
  "You've hit your 5-hour limit · resets 8:30pm (America/Los_Angeles)",
  "You've hit your session limit · resets 2:40pm (America/Los_Angeles)",
  "You've hit your weekly limit · resets Dec 4, 4pm (America/Los_Angeles)",
];
const limited = (id) => ({ id, provider: 'codex', status: 'error', lastError: codex });

assert.equal(limitHit(limited('a')), codex);
for (const text of claude) {
  assert.equal(limitHit({ provider: 'claude', status: 'error', lastError: text }), text);
}
assert.equal(limitHit({ provider: 'codex', status: 'error', lastError: 'Overloaded' }), null);
assert.equal(limitHit({ provider: 'claude', status: 'error', lastError: 'API Error: 500' }), null);
// already continued, or the model only quoting it
assert.equal(limitHit({ provider: 'codex', status: 'idle', lastError: codex }), null);
assert.equal(limitHit({ provider: 'claude', status: 'idle', lastError: claude[0] }), null);
assert.equal(limitHit({ provider: 'claude', status: 'error', lastError: `Error: ${claude[0]}` }), null);

const report = (...windows) => ({ fetchedAt: '2026-10-26T02:38:03Z', report: { status: 'available', windows } });
const w = (usedPct, summary = true) => ({ id: 'w', summary, usedPct });
assert.equal(quotaBack([report(w(41), w(5))]), true);
assert.equal(quotaBack([report(w(100), w(5))]), false);
assert.equal(quotaBack([report(w(41), w(100))]), false);
// a per-model window (weekly · Fable) isn't the account's
assert.equal(quotaBack([report(w(41), w(100, null))]), true);
// no summary figure: not evidence the quota is back
assert.equal(quotaBack([report()]), false);
assert.equal(quotaBack([report(w(100, null))]), false);
assert.equal(quotaBack([report(w(null))]), false);
assert.equal(quotaBack([{ report: { status: 'unavailable' } }]), false);
assert.equal(quotaBack([]), false);

// the daemon's workspace registry: archived and untrusted ones are left out
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const reg = join(mkdtempSync(join(tmpdir(), 'paseo-resume-')), 'workspaces.json');
writeFileSync(reg, JSON.stringify([
  { workspaceId: 'ok', archivedAt: null },
  { workspaceId: 'gone', archivedAt: '2026-11-01T00:00:00Z' },
  { workspaceId: 'pr', archivedAt: null, untrustedSource: { kind: 'pull_request' } },
]));
assert.deepEqual([...(await trustedWorkspaces(reg))], ['ok']);

// whole polls against a fake daemon: what gets sent
const at = (id, workspaceId = 'ok') => ({ ...limited(id), workspaceId });
const daemon = ({ agents, usedPct = 41, failFor, fresh = (a) => a, pageSize = 200 }) => {
  const sent = [];
  const queries = [];
  return {
    sent,
    queries,
    fetchAgents: async (q) => {
      queries.push(q);
      const all = agents().filter((a) => q.filter.statuses.includes(a.status));
      const from = q.page.cursor ? Number(q.page.cursor) : 0;
      const next = from + pageSize < all.length ? String(from + pageSize) : null;
      return { entries: all.slice(from, from + pageSize).map((agent) => ({ agent })), pageInfo: { nextCursor: next } };
    },
    fetchAgent: async ({ agentId }) => {
      const a = agents().find((x) => x.id === agentId);
      return a ? { agent: fresh(a) } : null;
    },
    listUsageReports: async ({ agentId }) => {
      if (agentId === failFor) throw Error('gone');
      return { reports: [report(w(usedPct), w(5))] };
    },
    sendAgentMessage: async (id, text) => sent.push([id, text]),
  };
};
const trusted = async () => new Set(['ok']);
// quota back: sent, background agents asked for
let d = daemon({ agents: () => [at('a')] });
await poll(d, { trusted });
assert.deepEqual(d.sent, [['a', PROMPT]]);
assert.equal(d.queries[0].includeBackground, true);
// quota still out: nothing sent
d = daemon({ agents: () => [at('b')], usedPct: 100 });
await poll(d, { trusted });
assert.equal(d.sent.length, 0);
// one agent that fails to check doesn't stop the others
d = daemon({ agents: () => [at('bad'), at('e')], failFor: 'bad' });
await poll(d, { trusted });
assert.deepEqual(d.sent, [['e', PROMPT]]);
// an untrusted or unknown workspace is never resumed
d = daemon({ agents: () => [at('p', 'pr'), at('u', null)] });
await poll(d, { trusted });
assert.equal(d.sent.length, 0);
// continued meanwhile (running now): nothing sent
d = daemon({ agents: () => [at('c')], fresh: (a) => ({ ...a, status: 'running' }) });
await poll(d, { trusted });
assert.equal(d.sent.length, 0);
// every page is read
d = daemon({ agents: () => [at('p1'), at('p2'), at('p3')], pageSize: 2 });
await poll(d, { trusted });
assert.deepEqual(d.sent.map(([id]) => id), ['p1', 'p2', 'p3']);
// limited again right after a resume: no second message within the hour
const sentAt = new Map();
let t = 0;
d = daemon({ agents: () => [at('r')] });
await poll(d, { trusted, sentAt, now: () => t });
t = 30 * 60_000;
await poll(d, { trusted, sentAt, now: () => t });
assert.equal(d.sent.length, 1);
t = 61 * 60_000;
await poll(d, { trusted, sentAt, now: () => t });
assert.equal(d.sent.length, 2);
console.log('paseo-resume decisions ok');
