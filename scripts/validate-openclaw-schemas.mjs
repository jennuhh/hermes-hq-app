#!/usr/bin/env node
/**
 * Schema-conformance harness validating HQ's OpenClaw RPC parameter builders directly against the
 * installed OpenClaw 2026.10.2 runtime's compiled TypeBox/AJV `validate*Params` exports.
 *
 * Parses the ES module `export { validateFooParams as alias }` map in OpenClaw dist chunks so it
 * resolves every minified AJV validator cleanly without hardcoding chunk hashes.
 */
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const DIST = process.env.OPENCLAW_DIST || "/Users/me/.bun/install/global/node_modules/openclaw/dist";

if (!fs.existsSync(DIST)) {
  console.error(`OpenClaw dist not found at ${DIST}`);
  process.exit(1);
}

const files = fs.readdirSync(DIST).filter((f) => f.endsWith(".mjs"));
const candidateFiles = files.filter((f) =>
  /^(src-|sessions-|session-placement-validators-|approval-result-validators-)/.test(f)
);

const validators = new Map();
const exportAliasRe = /\b(validate[A-Za-z0-9_]+)\s+as\s+([A-Za-z0-9_$]+)/g;

for (const file of candidateFiles) {
  const fullPath = path.join(DIST, file);
  const src = fs.readFileSync(fullPath, "utf8");
  const aliases = [];
  let m;
  while ((m = exportAliasRe.exec(src)) !== null) {
    aliases.push([m[1], m[2]]);
  }
  if (aliases.length === 0) continue;
  try {
    const mod = await import(pathToFileURL(fullPath).href);
    for (const [origName, exportAlias] of aliases) {
      if (typeof mod[exportAlias] === "function") {
        validators.set(origName, mod[exportAlias]);
      }
    }
  } catch (err) {
    console.warn(`WARN: skipped ${file}: ${err.message}`);
  }
}

const goldenPath = process.argv[2];
const cases = goldenPath
  ? JSON.parse(fs.readFileSync(goldenPath, "utf8"))
  : [
      { validator: "validateWizardStartParams", expectValid: true, params: { flow: "setup" } },
      { validator: "validateWizardNextParams", expectValid: true, params: { sessionId: "wiz-1" } },
      { validator: "validateWizardCancelParams", expectValid: true, params: { sessionId: "wiz-1", closeInput: true } },
      { validator: "validateConfigPatchParams", expectValid: true, params: { raw: "{}", baseHash: "h1", note: "update", replacePaths: ["a.b"] } },
      { validator: "validateConfigSetParams", expectValid: true, params: { raw: "{}", baseHash: "h1" } },
      // Negative check: unknown key must be rejected by closedObject
      { validator: "validateWizardCancelParams", expectValid: false, params: { sessionId: "wiz-1", bogusKey: true } },

      // Wave 2 — Unified Approvals & Questions
      { validator: "validateApprovalResolveParams", expectValid: true, params: { id: "apr-1", kind: "exec", decision: "allow-once" } },
      { validator: "validateApprovalResolveParams", expectValid: true, params: { id: "apr-2", kind: "system-agent", decision: "deny" } },
      { validator: "validateApprovalResolveParams", expectValid: true, params: { id: "apr-3", kind: "exec", decision: "allow-always", grantExpiresInDays: 30 } },
      { validator: "validateQuestionListParams", expectValid: true, params: {} },
      { validator: "validateQuestionGetParams", expectValid: true, params: { id: "q-1" } },
      { validator: "validateQuestionResolveParams", expectValid: true, params: { id: "q-1", answers: { answers: { q1: ["yes"] } } } },
      { validator: "validateQuestionResolveParams", expectValid: true, params: { id: "q-1", answers: { answers: { k1: ["val"] } }, secretStoreAllowedHosts: ["api.example.com"] } },
      { validator: "validateQuestionResolveParams", expectValid: true, params: { id: "q-1", cancel: true } },

      // Wave 2 — Side Chat (/btw Companion)
      { validator: "validateSessionsCompanionStateParams", expectValid: true, params: { sessionKey: "agent:main:hq-1" } },
      { validator: "validateSessionsCompanionAskParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", question: "What changed?", selectionContext: "line 1" } },
      { validator: "validateSessionsCompanionResetParams", expectValid: true, params: { sessionKey: "agent:main:hq-1" } },

      // Wave 2 — Sessions, Archive, Snooze, Fork, Groups, Workspace
      { validator: "validateSessionsListParams", expectValid: true, params: { limit: 200, archived: true } },
      { validator: "validateSessionsListParams", expectValid: false, params: { limit: 200, includeArchived: true } },
      { validator: "validateSessionsPatchParams", expectValid: true, params: { key: "agent:main:hq-1", snoozedUntil: 1796774400000 } },
      { validator: "validateSessionsPatchParams", expectValid: false, params: { key: "agent:main:hq-1", snoozedUntil: 1796774400000.5 } },
      { validator: "validateSessionsCreateParams", expectValid: true, params: { parentSessionKey: "agent:main:hq-1", fork: true, forkFrom: "last-completed", idempotencyKey: "k-1" } },
      { validator: "validateSessionsGroupsPutParams", expectValid: true, params: { names: ["Work", "Personal"] } },
      { validator: "validateSessionsGroupsRenameParams", expectValid: true, params: { name: "Work", to: "Projects" } },
      { validator: "validateSessionsGroupsDeleteParams", expectValid: true, params: { name: "Projects" } },
      { validator: "validateSessionsGroupsUpdateParams", expectValid: true, params: { name: "Projects", cwd: "/Users/me/repo", worktree: true } },
      { validator: "validateSessionsFilesListParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", search: "README" } },
      { validator: "validateSessionsFilesGetParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", path: "README.md" } },
      { validator: "validateSessionsFilesSetParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", path: "README.md", content: "# hi", expectedHash: "a".repeat(64) } },
      { validator: "validateSessionsFilesRevealParams", expectValid: true, params: { key: "agent:main:hq-1" } },
      { validator: "validateSessionsDiffParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", scope: "uncommitted" } },
      { validator: "validateSessionsStorageParams", expectValid: true, params: {} },
      { validator: "validateSessionsForkParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", entryId: "entry-1" } },
      { validator: "validateSessionsRewindParams", expectValid: true, params: { sessionKey: "agent:main:hq-1", entryId: "entry-1" } },

      // Wave 2 — Cron Jobs
      { validator: "validateCronGetParams", expectValid: true, params: { id: "job-1" } },
      { validator: "validateCronUpdateParams", expectValid: true, params: { id: "job-1", expectedConfigRevision: "rev-abc123", patch: { payload: { kind: "systemEvent", text: "Check inbox" } } } },
      { validator: "validateCronUpdateParams", expectValid: false, params: { id: "job-1", expectedConfigRevision: 4, patch: { enabled: true } } },
      { validator: "validateCronHistoryParams", expectValid: true, params: { id: "job-1", runId: "run-1", limit: 100 } },
      { validator: "validateCronScratchGetParams", expectValid: true, params: { id: "job-1" } },
      { validator: "validateCronScratchSetParams", expectValid: true, params: { id: "job-1", content: "notes", expectedRevision: 2 } },

      // Wave 2 — Import Sessions Catalog
      { validator: "validateSessionsCatalogListParams", expectValid: true, params: { allowPartialResults: true, limitPerHost: 50, search: "refactor" } },
      { validator: "validateSessionsCatalogReadParams", expectValid: true, params: { catalogId: "codex", hostId: "h1", threadId: "t1", limit: 100 } },
      { validator: "validateSessionsCatalogImportParams", expectValid: true, params: { catalogId: "codex", hostId: "h1", threadId: "t1" } },
      { validator: "validateSessionsCatalogContinueParams", expectValid: true, params: { catalogId: "codex", hostId: "h1", threadId: "t1" } },
      { validator: "validateSessionsCatalogArchiveParams", expectValid: true, params: { catalogId: "codex", hostId: "h1", threadId: "t1", confirmNoOtherRunner: true } },
      { validator: "validateSessionsCatalogStartTerminalParams", expectValid: true, params: { catalogId: "codex", hostId: "h1", agentId: "main", cwd: "/Users/me/demo" } },

      // Wave 2 — Themes
      { validator: "validateThemesListParams", expectValid: true, params: {} },
      { validator: "validateThemesGetParams", expectValid: true, params: { id: "claw" } },
      { validator: "validateThemesSetParams", expectValid: true, params: { id: "claw", mode: "dark" } },

      // Wave 3 — Domain 1 (Agents, Files, Workspace, Memory Migrations, Config Schema Lookup, Plugins SetEnabled)
      { validator: "validateAgentsListParams", expectValid: true, params: {} },
      { validator: "validateAgentsCreateParams", expectValid: true, params: { name: "Herald", workspace: "/Users/me/herald", model: "openai/gpt-5", emoji: "🦉" } },
      { validator: "validateAgentsUpdateParams", expectValid: true, params: { agentId: "otto", name: "Otto Prime", model: null } },
      { validator: "validateAgentsDeleteParams", expectValid: true, params: { agentId: "herald", deleteFiles: false } },
      { validator: "validateAgentsFilesListParams", expectValid: true, params: { agentId: "otto" } },
      { validator: "validateAgentsFilesGetParams", expectValid: true, params: { agentId: "otto", name: "SOUL.md" } },
      { validator: "validateAgentsFilesSetParams", expectValid: true, params: { agentId: "otto", name: "SOUL.md", content: "# Soul", expectedHash: "a".repeat(64) } },
      { validator: "validateAgentsFilesSetParams", expectValid: true, params: { agentId: "otto", name: "USER.md", content: "# User", expectedMissing: true } },
      { validator: "validateAgentsFilesSetParams", expectValid: false, params: { agentId: "otto", name: "SOUL.md", content: "# Both", expectedHash: "a".repeat(64), expectedMissing: true } },
      { validator: "validateAgentsWorkspaceListParams", expectValid: true, params: { agentId: "otto", path: "memory", offset: 0, limit: 200 } },
      { validator: "validateAgentsWorkspaceGetParams", expectValid: true, params: { agentId: "otto", path: "memory/2026-10-01.md" } },
      { validator: "validateMigrationsMemoryPlanParams", expectValid: true, params: { agentId: "otto", overwrite: true } },
      { validator: "validateMigrationsMemoryApplyParams", expectValid: true, params: { idempotencyKey: "k-1", agentId: "otto", providerId: "claude", planFingerprint: "b".repeat(64), itemIds: ["item-1"], overwrite: false } },
      { validator: "validateConfigSchemaLookupParams", expectValid: true, params: { path: "plugins.entries.memory-core.config" } },
      { validator: "validatePluginsSetEnabledParams", expectValid: true, params: { pluginId: "memory-wiki", enabled: true } },

      // Wave 4 — Domain 2 (Config Apply/Schema, Secrets, Exec Approvals, Talk/TTS, Models, Setup, Web Search)
      { validator: "validateConfigSchemaParams", expectValid: true, params: {} },
      { validator: "validateConfigApplyParams", expectValid: true, params: { raw: "{}", baseHash: "h1" } },
      { validator: "validateSecretsStoreListParams", expectValid: true, params: {} },
      { validator: "validateSecretsStoreSetParams", expectValid: true, params: { name: "DEMO_API_KEY", value: "demo-secret", kind: "secret", allowedHosts: ["api.example.com"] } },
      { validator: "validateSecretsStoreSetParams", expectValid: true, params: { name: "EMPTY_ENV", value: "", kind: "env" } },
      { validator: "validateSecretsStoreSetParams", expectValid: false, params: { name: "bad-name", value: "x", kind: "env" } },
      { validator: "validateSecretsStoreDeleteParams", expectValid: true, params: { name: "DEMO_API_KEY" } },
      { validator: "validateExecApprovalsGetParams", expectValid: true, params: {} },
      { validator: "validateExecApprovalsSetParams", expectValid: true, params: { file: { version: 1, defaults: { security: "allowlist" } }, baseHash: "h1" } },
      { validator: "validateExecApprovalsNodeGetParams", expectValid: true, params: { nodeId: "node-1" } },
      { validator: "validateExecApprovalsNodeSetParams", expectValid: true, params: { nodeId: "node-1", file: { version: 1 }, baseHash: "h1" } },
      { validator: "validateExecApprovalsNodeSetParams", expectValid: false, params: { nodeId: "node-1", file: { version: 1 }, native: { rules: [] }, baseHash: "h1" } },
      { validator: "validateApprovalHistoryParams", expectValid: true, params: { limit: 40, kind: "exec" } },
      { validator: "validateExecApprovalGrantsListParams", expectValid: true, params: { limit: 100 } },
      { validator: "validateExecApprovalGrantsRevokeParams", expectValid: true, params: { grantId: "grant-1" } },
      { validator: "validateTtsSpeakParams", expectValid: true, params: { text: "Hello from OpenClaw." } },
      { validator: "validateTalkCatalogParams", expectValid: true, params: {} },
      { validator: "validateTalkConfigParams", expectValid: true, params: {} },
      { validator: "validateTalkVoiceGetParams", expectValid: true, params: {} },
      { validator: "validateTalkVoiceSetParams", expectValid: true, params: { voice: "alloy" } },
      { validator: "validateModelsListParams", expectValid: true, params: { includeDefaultModels: true } },
      { validator: "validateModelsAuthStatusParams", expectValid: true, params: { refresh: false } },
      { validator: "validateModelsAuthSetApiKeyParams", expectValid: true, params: { provider: "openai", apiKey: "sk-demo" } },
      { validator: "validateModelsAuthLogoutParams", expectValid: true, params: { provider: "openai", credentialType: "api_key" } },
      { validator: "validateModelsAuthOrderSetParams", expectValid: true, params: { provider: "openai", profileIds: ["p1", "p2"] } },
      { validator: "validateModelsProbeParams", expectValid: true, params: { provider: "openai", timeoutMs: 15000 } },
      { validator: "validateSystemAgentSetupDetectParams", expectValid: true, params: {} },
      { validator: "validateSystemAgentSetupVerifyParams", expectValid: true, params: {} },
      { validator: "validateSystemAgentSetupAuthStartParams", expectValid: true, params: { sessionId: "s-1", authChoice: "openai-oauth" } },
      { validator: "validateSystemAgentSetupActivateStartParams", expectValid: true, params: { sessionId: "s-2", kind: "openai-api-key", modelRef: "openai/gpt-5" } },
      { validator: "validateWebSearchStatusParams", expectValid: true, params: { agentId: "otto", modelProvider: "openai", modelId: "gpt-5" } },
      { validator: "validateWebSearchTestParams", expectValid: true, params: { query: "OpenClaw release", providerId: "brave" } },
    ];

let checked = 0;
let skipped = 0;
let failed = 0;

for (const c of cases) {
  const fn = validators.get(c.validator);
  if (!fn) {
    skipped += 1;
    console.log(`SKIP (validator not found): ${c.validator}`);
    continue;
  }
  const ok = Boolean(fn(c.params));
  checked += 1;
  if (ok !== c.expectValid) {
    failed += 1;
    console.error(`FAIL ${c.validator}: expected ${c.expectValid}, got ${ok}`, { params: c.params, errors: fn.errors });
  } else {
    console.log(`PASS ${c.validator} (expectValid=${c.expectValid})`);
  }
}

console.log(`Schema conformance: ${checked} checked, ${skipped} skipped, ${failed} failed (loaded ${validators.size} validators)`);
if (failed > 0 || checked === 0) process.exit(1);
