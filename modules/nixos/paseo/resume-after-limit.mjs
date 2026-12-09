// paseo-resume: continue a Claude or Codex agent whose turn stopped on a usage limit,
// once a fresh usage report for its account shows the quota back.
// usage: node resume-after-limit.mjs <paseo package>
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const POLL_MS = 5 * 60_000;
// an agent that hits its limit again right after a resume waits this long before
// the next one, so a window the usage report doesn't show can't loop every poll
const RESEND_MS = 60 * 60_000;
export const PROMPT = 'Your usage limit has reset. Continue where you left off.';

// the turn error Paseo keeps for either provider (claude's since getpaseo/paseo#8480):
// codex "You’ve hit your usage limit. Upgrade to Pro (…) or try again at 5:13 PM."
// claude "You've hit your 5-hour limit · resets 8:30pm (America/Los_Angeles)"
const LIMIT = /^You['’]ve hit your [\w -]*limit\b/;

// the limit an agent stopped on, or null
export function limitHit(agent) {
  return agent.status === 'error' && LIMIT.test(agent.lastError ?? '') ? agent.lastError : null;
}

// every summary window of the agent's account (5h, weekly) is under 100% again;
// a report with no summary figure isn't evidence the quota is back
export function quotaBack(reports) {
  const available = reports.filter((r) => r.report?.status === 'available');
  const summaries = available.map((r) => r.report.windows.filter((w) => w.summary));
  return (
    available.length > 0 &&
    summaries.every((ws) => ws.length > 0 && ws.every((w) => Number.isFinite(w.usedPct) && w.usedPct < 100))
  );
}

// workspaces an unattended "continue" may run in: active and not from an
// unapproved pull request. Paseo keeps untrustedSource off the wire, so it's read
// from the daemon's own registry; an agent whose workspace isn't there is skipped
export async function trustedWorkspaces(file = join(homedir(), '.paseo', 'projects', 'workspaces.json')) {
  const records = JSON.parse(await readFile(file, 'utf8'));
  return new Set(records.filter((w) => !w.archivedAt && !w.untrustedSource).map((w) => w.workspaceId));
}

// every agent in error, background ones (subagents, scheduled runs) included
async function erroredAgents(client) {
  const agents = [];
  let cursor;
  do {
    const page = await client.fetchAgents({
      includeBackground: true,
      filter: { statuses: ['error'] },
      sort: [{ key: 'created_at', direction: 'desc' }],
      page: { limit: 200, ...(cursor ? { cursor } : {}) },
    });
    agents.push(...page.entries.map((e) => e.agent));
    cursor = page.pageInfo?.nextCursor ?? undefined;
  } while (cursor);
  return agents;
}

// one pass over the daemon's agents; sentAt remembers each resume across passes
export async function poll(client, { trusted = trustedWorkspaces, sentAt = new Map(), now = Date.now } = {}) {
  const agents = (await erroredAgents(client)).filter(limitHit);
  if (agents.length === 0) return;
  const workspaces = await trusted();
  for (const agent of agents) {
    try {
      const hit = limitHit(agent);
      if (!workspaces.has(agent.workspaceId)) {
        console.log(`${agent.id} not resumed, workspace not trusted: ${hit.slice(0, 120)}`);
        continue;
      }
      if (now() - (sentAt.get(agent.id) ?? -Infinity) < RESEND_MS) continue;
      const { reports } = await client.listUsageReports({ agentId: agent.id, forceRefresh: true });
      if (!quotaBack(reports)) {
        console.log(`${agent.id} waiting: ${hit.slice(0, 120)}`);
        continue;
      }
      // the owner may have continued it while the reports loaded: a message from
      // here would interrupt that turn
      const fresh = (await client.fetchAgent({ agentId: agent.id }))?.agent;
      if (!fresh || limitHit(fresh) !== hit) continue;
      console.log(`${agent.id} resuming: ${hit.slice(0, 120)}`);
      sentAt.set(agent.id, now());
      await client.sendAgentMessage(agent.id, PROMPT);
    } catch (err) {
      console.error(`${agent.id} skipped: ${err?.message ?? err}`);
    }
  }
}

// connect as the CLI's connectToDaemon does for the local instance (PASEO_HOME),
// importing the files that @getpaseo/client/node/lean and
// @getpaseo/server/daemon-files export: the CLI's own dist is bundled into
// hashed chunks since 0.18.2
async function connect(lib, clientId) {
  const { createLeanHostClient } = await import(`${lib}/packages/client/dist/node/lean.js`);
  const { waitForDaemonReady, resolvePaseoHome, readLocalCredentialForTarget } = await import(
    `${lib}/packages/server/dist/server/server/daemon-files.js`
  );
  const home = resolvePaseoHome({ PASEO_HOME: process.env.PASEO_HOME });
  const { listen } = await waitForDaemonReady(home, { timeoutMs: 15_000 });
  const password = process.env.PASEO_PASSWORD || undefined;
  const client = createLeanHostClient(listen, {
    clientId,
    clientType: 'cli',
    ...(password
      ? { password }
      : { localCredential: () => readLocalCredentialForTarget(home, listen) ?? undefined }),
    connectTimeoutMs: 15_000,
    reconnect: { enabled: false },
  });
  try {
    await client.connect();
    return client;
  } catch (err) {
    await client.close().catch(() => {});
    throw err;
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [lib] = process.argv.slice(2);
  const clientId = `cid_${randomUUID().replace(/-/g, '')}`;
  // paseo.service is up before its socket is: retry a failed connect for a minute,
  // so the unit doesn't fail during a switch; then exit and systemd restarts it
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const sentAt = new Map();
  for (let polls = 0; ; polls++) {
    let client;
    for (let tries = 1; !client; tries++) {
      try {
        client = await connect(lib, clientId);
      } catch (err) {
        if (tries >= 12) throw err;
        await sleep(5_000);
      }
    }
    try {
      await poll(client, { sentAt });
      // once, so the journal shows the daemon answered its queries
      if (polls === 0) console.log('watching');
    } finally {
      await client.close().catch(() => {});
    }
    await sleep(POLL_MS);
  }
}
