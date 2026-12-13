#!/usr/bin/env node
/**
 * Schema-conformance harness validating HQ's OpenClaw RPC parameter builders directly against the
 * installed OpenClaw 2026.10.2 runtime's compiled TypeBox/AJV `validate*Params` exports.
 *
 * Parses the ES module `export { validateFooParams as alias }` map in OpenClaw dist chunks so it
 * resolves every minified AJV validator cleanly without hardcoding chunk hashes.
 */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const DIST = process.env.OPENCLAW_DIST || path.join(os.homedir(), ".bun/install/global/node_modules/openclaw/dist");

if (!fs.existsSync(DIST)) {
  console.error(`OpenClaw dist not found at ${DIST}`);
  process.exit(1);
}

const files = fs.readdirSync(DIST).filter((f) => f.endsWith(".mjs"));
const candidateFiles = files.filter((f) =>
  /^(src-|sessions-|session-placement-validators-|approval-result-validators-|skill-library-)/.test(f)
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

      // HQ's command drawer, full session directory and grouped chat creation.
      { validator: "validateCommandsListParams", expectValid: true, params: { agentId: "otto", sessionKey: "agent:otto:main", scope: "text", includeArgs: true } },
      { validator: "validateSessionsListParams", expectValid: true, params: { limit: 100, offset: 100, archived: "all", includeGlobal: true, includeUnknown: true, includeDerivedTitles: true } },
      { validator: "validateSessionsListParams", expectValid: true, params: { agentId: "otto", limit: 30, rowMode: "compact", includeDerivedTitles: true } },
      { validator: "validateSessionsListParams", expectValid: true, params: { rowMode: "compact", archived: "all", includeActivitySummary: true, activityPulseBoundaries: [1000, 2000, 3000], sortBy: "activity", includePeople: true, involvingProfileId: "p1", limit: 100 } },
      { validator: "validateSessionsUsageParams", expectValid: true, params: { limit: 1000, includeContextWeight: true, range: "30d", agentScope: "all", mode: "specific", timeZone: "America/Chicago" } },
      { validator: "validateSessionsUsageParams", expectValid: true, params: { limit: 1000, includeContextWeight: true, startDate: "2026-11-01", endDate: "2026-11-07", agentId: "otto", creatorKey: "p1", mode: "utc", groupBy: "family" } },
      { validator: "validateSessionsCreateParams", expectValid: true, params: { agentId: "otto", key: "agent:otto:hq-1", idempotencyKey: "k-1", category: "Work", cwd: "/demo", worktree: true, displayName: "Demo" } },
      { validator: "validateSessionsPatchParams", expectValid: true, params: { key: "agent:otto:main", expectedSessionId: "demo-1", thinkingLevel: "high", fastMode: "ultrafast", verboseLevel: "full", reasoningLevel: "stream", responseUsage: "tokens" } },
      { validator: "validateSessionsPatchParams", expectValid: true, params: { key: "agent:otto:main", thinkingLevel: null, fastMode: null, verboseLevel: null, reasoningLevel: null, responseUsage: null } },

      { validator: "validateSessionsPatchManyParams", expectValid: true, params: { targets: [{ key: "agent:otto:hq-1", expectedSessionId: "demo" }], patch: { archived: true } } },
      { validator: "validateChatSendParams", expectValid: true, params: { sessionKey: "agent:otto:main", message: "/think high", agentId: "otto", idempotencyKey: "demo-1" } },
      { validator: "validateChatHistoryParams", expectValid: true, params: { sessionKey: "agent:otto:main", limit: 100, offset: 100 } },
      { validator: "validateChatAbortParams", expectValid: true, params: { sessionKey: "agent:otto:main", runId: "demo-1" } },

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
      { validator: "validateCronListParams", expectValid: true, params: { includeDisabled: true, limit: 200, offset: 200 } },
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
      { validator: "validateAgentsUpdateParams", expectValid: true, params: { agentId: "wren", avatar: "data:image/png;base64,AAAA" } },
      { validator: "validateAgentsUpdateParams", expectValid: true, params: { agentId: "wren", avatar: "🧭" } },
      { validator: "validateAgentIdentityParams", expectValid: true, params: { agentId: "wren" } },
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

      // Wave 5 — Domain 3 (Workboard plugin enable, Dashboards & Progress Cards, Activity/Audit/Task Suggestions/Artifacts, Custodian, Meetings, Profile/Users/GitHub)
      { validator: "validatePluginsSetEnabledParams", expectValid: true, params: { pluginId: "workboard", enabled: true } },
      { validator: "validatePluginsSetEnabledParams", expectValid: true, params: { pluginId: "logbook", enabled: true } },
      { validator: "validatePluginsSetEnabledParams", expectValid: false, params: { id: "workboard", enabled: true } },
      { validator: "validateSessionsListParams", expectValid: true, params: { hasBoard: true, archived: "all", rowMode: "compact", limit: 50 } },
      { validator: "validateBoardGetParams", expectValid: true, params: { sessionKey: "agent:otto:main", agentId: "otto" } },
      { validator: "validateBoardUpdateParams", expectValid: true, params: { sessionKey: "agent:otto:main", ops: [{ kind: "tab_create", tabId: "overview", title: "Overview" }] } },
      { validator: "validateBoardWidgetPutParams", expectValid: true, params: { sessionKey: "agent:otto:main", name: "status-card", title: "Status", content: { kind: "html", html: "<div>ok</div>" } } },
      { validator: "validateBoardWidgetGrantParams", expectValid: true, params: { sessionKey: "agent:otto:main", name: "status-card", decision: "granted", revision: 1, instanceId: "inst-1" } },
      { validator: "validateBoardWidgetGrantParams", expectValid: false, params: { sessionKey: "agent:otto:main", name: "status-card", decision: "grant", revision: 1, instanceId: "inst-1" } },
      { validator: "validateBoardWidgetGrantParams", expectValid: false, params: { sessionKey: "agent:otto:main", name: "status-card", decision: "granted", revision: 0, instanceId: "inst-1" } },
      { validator: "validateBoardWidgetGrantParams", expectValid: false, params: { sessionKey: "agent:otto:main", name: "status-card", decision: "granted", revision: 1 } },
      { validator: "validateBoardEventParams", expectValid: true, params: { ticket: "ticket-abc", payload: { ok: true } } },
      { validator: "validateBoardDataReadParams", expectValid: true, params: { ticket: "ticket-abc", bindingId: "health" } },
      { validator: "validateBoardActionParams", expectValid: true, params: { ticket: "ticket-abc", action: "cron.trigger", jobId: "job-1" } },
      { validator: "validateBoardPromptAuthorizeParams", expectValid: true, params: { ticket: "ticket-abc" } },
      { validator: "validateProgressCardGetParams", expectValid: true, params: { sessionKey: "agent:otto:main", agentId: "otto" } },
      { validator: "validateProgressCardPutParams", expectValid: true, params: { sessionKey: "agent:otto:main", markdown: "# Progress", expectedRevision: 1 } },
      { validator: "validateProgressCardRefreshParams", expectValid: true, params: { sessionKey: "agent:otto:main", idempotencyKey: "k-progress-1" } },
      { validator: "validateAuditActivityListParams", expectValid: true, params: { kind: "tool_action", status: "failed", limit: 60 } },
      { validator: "validateAuditRunInspectParams", expectValid: true, params: { runId: "run-1", decisionLimit: 30, executionLimit: 25 } },
      { validator: "validateAuditRunInspectParams", expectValid: true, params: { executionId: "exec-1", decisionLimit: 30 } },
      { validator: "validateTaskSuggestionsListParams", expectValid: true, params: {} },
      { validator: "validateTaskSuggestionsAcceptParams", expectValid: true, params: { taskId: "task-1", mode: "worktree", cwd: "/Users/me/project" } },
      { validator: "validateTaskSuggestionsAcceptParams", expectValid: false, params: { id: "task-1" } },
      { validator: "validateTaskSuggestionsDismissParams", expectValid: true, params: { taskId: "task-1" } },
      { validator: "validateTaskSuggestionsDismissParams", expectValid: false, params: { id: "task-1" } },
      { validator: "validateArtifactsListParams", expectValid: true, params: { sessionKey: "agent:otto:main", type: "image", limit: 4 } },
      { validator: "validateArtifactsListParams", expectValid: true, params: { sessionKey: "agent:otto:main" } },
      { validator: "validateArtifactsListParams", expectValid: false, params: { limit: 50 } },
      { validator: "validateArtifactsDownloadParams", expectValid: true, params: { sessionKey: "agent:otto:main", artifactId: "art-1" } },
      { validator: "validateArtifactsDownloadParams", expectValid: true, params: { sessionKey: "agent:ivy:notes", agentId: "ivy", artifactId: "image-1" } },
      { validator: "validateSystemAgentChatParams", expectValid: true, params: { sessionId: "hq-custodian-1" } },
      { validator: "validateSystemAgentChatParams", expectValid: true, params: { sessionId: "hq-custodian-1", message: "Check health" } },
      { validator: "validateSystemAgentChatParams", expectValid: true, params: { sessionId: "hq-custodian-1", wizardAnswer: { stepId: "step-1", value: "yes" } } },
      { validator: "validateSystemAgentChatParams", expectValid: true, params: { sessionId: "hq-custodian-1", wizardCancel: { stepId: "step-1" } } },
      { validator: "validateSystemAgentChatHistoryParams", expectValid: true, params: { limit: 60 } },
      { validator: "validateSystemChangesListParams", expectValid: true, params: { limit: 30 } },
      { validator: "validateTranscriptsStatusParams", expectValid: true, params: {} },
      { validator: "validateTranscriptsListParams", expectValid: true, params: { limit: 40, query: "standup" } },
      { validator: "validateTranscriptsGetParams", expectValid: true, params: { selector: "sel-1", includeUtterances: true, limit: 100 } },
      { validator: "validateTranscriptsSummarizeParams", expectValid: true, params: { selector: "sel-1" } },
      { validator: "validateTranscriptsExportParams", expectValid: true, params: { selector: "sel-1", format: "markdown" } },
      { validator: "validateUsersSelfParams", expectValid: true, params: {} },
      { validator: "validateUsersSetDisplayNameParams", expectValid: true, params: { profileId: "u-1", displayName: "Otto" } },
      { validator: "validateUsersSetAvatarParams", expectValid: true, params: { profileId: "u-1", mime: "image/jpeg", avatarBase64: "AAAA" } },
      { validator: "validateUsersPrefsGetParams", expectValid: true, params: { keys: ["git.coauthor.enabled"] } },
      { validator: "validateUsersPrefsSetParams", expectValid: true, params: { entries: { "git.coauthor.enabled": true } } },
      { validator: "validateUsersPersonalFileGetParams", expectValid: true, params: { agentId: "otto" } },
      { validator: "validateUsersPersonalFileSetParams", expectValid: true, params: { agentId: "otto", content: "Prefer concise replies.", expectedHash: null } },
      { validator: "validateUsersGitHubStatusParams", expectValid: true, params: {} },
      { validator: "validateUsersGitHubAuthorizeStartParams", expectValid: true, params: {} },
      { validator: "validateUsersGitHubDisconnectParams", expectValid: true, params: {} },
      { validator: "validateToolsGitHubStatusParams", expectValid: true, params: { agentId: "otto", selectedScope: "system" } },
      { validator: "validateToolsGitHubConfigureParams", expectValid: true, params: { scope: "system", agentId: "otto", mode: "inherit" } },
      { validator: "validateUsersListModelAccountsParams", expectValid: true, params: {} },
      { validator: "validateUsersSelectModelAccountParams", expectValid: true, params: { profileId: "u-1", authProfileId: "auth-1" } },
      { validator: "validateUsersUnlinkAuthProfileParams", expectValid: true, params: { profileId: "u-1", provider: "openai" } },
      { validator: "validateUsersListParams", expectValid: true, params: {} },
      { validator: "validateUsersSetRoleParams", expectValid: true, params: { profileId: "u-1", role: null } },
      { validator: "validateUsersLinkEmailParams", expectValid: true, params: { email: "otto@example.com", targetProfileId: "u-1" } },
      { validator: "validateUsersMergeParams", expectValid: true, params: { sourceProfileId: "u-2", targetProfileId: "u-1" } },
      { validator: "validateUsersListChannelIdentitiesParams", expectValid: true, params: { profileId: "u-1" } },
      { validator: "validateUsersLinkChannelIdentityParams", expectValid: true, params: { profileId: "u-1", identity: { channelId: "telegram", accountId: "default", senderId: "12345" } } },
      { validator: "validateUsersUnlinkChannelIdentityParams", expectValid: true, params: { profileId: "u-1", identity: { channelId: "telegram", accountId: "default", senderId: "12345" } } },

      // Wave 6 (Domain 4): Skills, Library, Tools, Workshop, Plugins, MCP, Channels, WhatsApp QR
      { validator: "validateSkillsStatusParams", expectValid: true, params: { agentId: "otto" } },
      { validator: "validateSkillsSearchParams", expectValid: true, params: { query: "deploy", limit: 25 } },
      { validator: "validateSkillsDetailParams", expectValid: true, params: { slug: "@otto/deploy" } },
      { validator: "validateSkillsInstallParams", expectValid: true, params: { source: "clawhub", slug: "@otto/deploy", timeoutMs: 90000 } },
      { validator: "validateSkillsUpdateParams", expectValid: true, params: { skillKey: "deploy", enabled: true } },
      { validator: "validateSkillsUpdateParams", expectValid: true, params: { skillKey: "deploy", apiKey: "" } },
      { validator: "validateSkillsUpdateParams", expectValid: false, params: { skillKey: "deploy", agentId: "otto", enabled: true } },
      { validator: "validateSkillsUpdateParams", expectValid: true, params: { source: "clawhub", all: true, agentId: "otto" } },
      { validator: "validateSkillsUpdateParams", expectValid: true, params: { source: "clawhub", slug: "deploy", agentId: "otto" } },
      { validator: "validateSkillsSecurityVerdictsParams", expectValid: true, params: { agentId: "otto" } },
      { validator: "validateSkillsSkillCardParams", expectValid: true, params: { skillKey: "deploy", agentId: "otto" } },
      { validator: "validateSkillsCuratorStatusParams", expectValid: true, params: {} },
      { validator: "validateSkillsCuratorStatusParams", expectValid: false, params: { agentId: "otto" } },
      { validator: "validateSkillsLibraryListParams", expectValid: true, params: { scope: "all" } },
      { validator: "validateSkillsLibraryReadParams", expectValid: true, params: { skillId: "11111111-1111-4111-8111-111111111111" } },
      { validator: "validateSkillsLibrarySaveParams", expectValid: true, params: { expectedRevision: null, slug: "code-review", content: "# Review" } },
      { validator: "validateSkillsLibraryMutateParams", expectValid: true, params: { skillId: "11111111-1111-4111-8111-111111111111", expectedRevision: "b".repeat(64), action: "enable" } },
      { validator: "validateToolsCatalogParams", expectValid: true, params: { agentId: "otto", includePlugins: true } },
      { validator: "validateToolsEffectiveParams", expectValid: true, params: { sessionKey: "agent:otto:main", agentId: "otto" } },
      { validator: "validateSkillsProposalsListParams", expectValid: true, params: { agentId: "otto" } },
      { validator: "validateSkillsProposalsListParams", expectValid: false, params: { agentId: "otto", includeResolved: true } },
      { validator: "validateSkillsProposalInspectParams", expectValid: true, params: { proposalId: "prop-1", agentId: "otto" } },
      { validator: "validateSkillsProposalEventsListParams", expectValid: true, params: { proposalId: "prop-1", agentId: "otto", limit: 30 } },
      { validator: "validateSkillsWorkshopReadParams", expectValid: true, params: { name: "triage", agentId: "otto" } },
      { validator: "validateSkillsWorkshopReadParams", expectValid: false, params: { skillName: "triage", agentId: "otto" } },
      { validator: "validateSkillsProposalCreateParams", expectValid: true, params: { agentId: "otto", name: "triage", description: "Bug triage helper", content: "# Triage" } },
      { validator: "validateSkillsProposalCreateParams", expectValid: false, params: { skillName: "triage", reason: "old", content: "# Triage" } },
      { validator: "validateSkillsProposalUpdateParams", expectValid: true, params: { agentId: "otto", skillName: "triage", content: "# Triage v2" } },
      { validator: "validateSkillsProposalReviseParams", expectValid: true, params: { proposalId: "prop-1", expectedRevisionHash: "a".repeat(64), content: "# Revised" } },
      { validator: "validateSkillsProposalRequestRevisionParams", expectValid: true, params: { proposalId: "prop-1", expectedRevisionHash: "a".repeat(64), instructions: "Make shorter", sessionKey: "agent:otto:main", idempotencyKey: "k-rev-1" } },
      { validator: "validateSkillsProposalRequestRevisionParams", expectValid: false, params: { proposalId: "prop-1", expectedRevisionHash: "a".repeat(64), instructions: "Make shorter" } },
      { validator: "validateSkillsProposalDecisionParams", expectValid: true, params: { proposalId: "prop-1", expectedRevisionHash: "a".repeat(64) } },
      { validator: "validateSkillsProposalActionParams", expectValid: true, params: { proposalId: "prop-1", expectedRevisionHash: "a".repeat(64), reason: "Check later" } },
      { validator: "validateSkillsProposalEvaluateParams", expectValid: true, params: { proposalId: "prop-1", expectedRevisionHash: "a".repeat(64) } },
      { validator: "validatePluginsListParams", expectValid: true, params: {} },
      { validator: "validatePluginsCatalogBrowseParams", expectValid: true, params: { pageSize: 40, category: "productivity" } },
      { validator: "validatePluginsCatalogBrowseParams", expectValid: false, params: { limit: 25, category: "productivity" } },
      { validator: "validatePluginsCatalogCategoriesParams", expectValid: true, params: {} },
      { validator: "validatePluginsCatalogGetParams", expectValid: true, params: { id: "workboard" } },
      { validator: "validatePluginsInspectParams", expectValid: true, params: { pluginId: "workboard" } },
      { validator: "validatePluginsInstallParams", expectValid: true, params: { source: "clawhub", packageName: "@openclaw/workboard", enable: true, mode: "install" } },
      { validator: "validatePluginsInstallParams", expectValid: true, params: { source: "official", pluginId: "workboard", enable: true, mode: "install" } },
      { validator: "validatePluginsInstallParams", expectValid: true, params: { source: "clawhub", packageName: "@openclaw/workboard", enable: true, mode: "update", acknowledgeInstallPolicyWarning: true, acknowledgeCapabilities: { reviewToken: "tok-1" } } },
      { validator: "validatePluginsUninstallParams", expectValid: true, params: { pluginId: "workboard", keepFiles: false } },
      { validator: "validatePluginsReloadParams", expectValid: true, params: { plugins: [{ pluginId: "workboard" }] } },
      { validator: "validatePluginsReloadParams", expectValid: false, params: { pluginId: "workboard" } },
      { validator: "validatePluginsRefreshParams", expectValid: true, params: {} },
      { validator: "validatePluginsCredentialsInspectParams", expectValid: true, params: { pluginId: "workboard", path: ["plugins", "entries", "workboard", "config", "apiKey"], baseHash: "hash-1", reveal: false } },
      { validator: "validatePluginsCredentialsInspectParams", expectValid: false, params: { pluginId: "workboard" } },
      { validator: "validatePluginsSkillsReadParams", expectValid: true, params: { source: "installed", pluginId: "workboard", skillName: "triage" } },
      { validator: "validatePluginsUiDescriptorsParams", expectValid: true, params: {} },
      { validator: "validateChannelsStatusParams", expectValid: true, params: { probe: false } },
      { validator: "validateChannelsStatusParams", expectValid: true, params: { probe: true, timeoutMs: 30000, channel: "whatsapp" } },
      { validator: "validateChannelsStartParams", expectValid: true, params: { channel: "whatsapp", accountId: "default" } },
      { validator: "validateChannelsStopParams", expectValid: true, params: { channel: "whatsapp", accountId: "default" } },
      { validator: "validateChannelsLogoutParams", expectValid: true, params: { channel: "whatsapp", accountId: "default" } },
      { validator: "validateChannelsPairingListParams", expectValid: true, params: {} },
      { validator: "validateChannelsPairingApproveParams", expectValid: true, params: { channel: "telegram", accountId: "default", requestId: "req-1", notify: true, bootstrapCommandOwner: true } },
      { validator: "validateChannelsPairingDismissParams", expectValid: true, params: { channel: "telegram", accountId: "default", requestId: "req-1" } },
      { validator: "validateWebLoginStartParams", expectValid: true, params: { channel: "whatsapp", force: false, accountId: "default" } },
      { validator: "validateWebLoginWaitParams", expectValid: true, params: { channel: "whatsapp", sessionKey: "sess-1", accountId: "default", currentQrDataUrl: "data:image/png;base64,AAAA", timeoutMs: 120000 } },

      // Wave 7 (Domain 5): Gateway Control, Devices, Nodes, Updates, Logs, Systems/Backup/Workers, Worktrees, Projects, Portals, Terminal, Desktop, Diagnostics
      { validator: "validateDevicePairListParams", expectValid: true, params: {} },
      { validator: "validateDevicePairRenameParams", expectValid: true, params: { deviceId: "dev-1", label: "Studio Mac" } },
      { validator: "validateDeviceTokenRotateParams", expectValid: true, params: { deviceId: "dev-1", role: "operator" } },
      { validator: "validateDeviceTokenRevokeParams", expectValid: true, params: { deviceId: "dev-1", role: "node" } },
      { validator: "validateDevicePairSetupCodeParams", expectValid: true, params: { includeQr: true, bootstrapProfile: "limited" } },
      { validator: "validateDevicePairSetupCodeParams", expectValid: true, params: { includeQr: true, bootstrapProfile: "node", joinUrl: true } },
      { validator: "validateDevicePairSetupCodeParams", expectValid: true, params: { includeQr: true, preferRemoteUrl: false } },
      { validator: "validateDevicePairSetupStatusParams", expectValid: true, params: { setupId: "setup-12345678" } },
      { validator: "validateNodeListParams", expectValid: true, params: {} },
      { validator: "validateNodeDescribeParams", expectValid: true, params: { nodeId: "node-1" } },
      { validator: "validateNodeRenameParams", expectValid: true, params: { nodeId: "node-1", displayName: "Office Mac" } },
      { validator: "validateUpdateStatusParams", expectValid: true, params: { refreshCheckout: true } },
      { validator: "validateUpdateRunParams", expectValid: true, params: {} },
      { validator: "validateUpdateHoldParams", expectValid: true, params: {} },
      { validator: "validateUpdateRunsListParams", expectValid: true, params: { limit: 15 } },
      { validator: "validateUpdateReportParams", expectValid: true, params: { action: "preview", attemptId: "att-1" } },
      { validator: "validateUpdateReportParams", expectValid: true, params: { action: "submit", attemptId: "att-1", previewDigest: "c".repeat(64) } },
      { validator: "validateLogsTailParams", expectValid: true, params: { cursor: 0, limit: 500, maxBytes: 250000 } },
      { validator: "validateBackupStatusParams", expectValid: true, params: {} },
      { validator: "validateStorageLocationsListParams", expectValid: true, params: {} },
      { validator: "validateStorageLocationsProbeParams", expectValid: true, params: { name: "offsite" } },
      { validator: "validateEnvironmentsListParams", expectValid: true, params: { includeDesktopSetup: true, includePreparedDetails: true } },
      { validator: "validateEnvironmentsCreateParams", expectValid: true, params: { profileId: "linux-default", idempotencyKey: "k-env-1" } },
      { validator: "validateEnvironmentsPrepareParams", expectValid: true, params: { profileId: "linux-default", projectPath: "/Users/me/app" } },
      { validator: "validateEnvironmentsDestroyParams", expectValid: true, params: { environmentId: "worker-1" } },
      { validator: "validateWorktreesListParams", expectValid: true, params: {} },
      { validator: "validateWorktreesBranchesParams", expectValid: true, params: { repoRoot: "/Users/me/app" } },
      { validator: "validateWorktreesCreateParams", expectValid: true, params: { repoRoot: "/Users/me/app", name: "feat-1", baseRef: "main" } },
      { validator: "validateWorktreesRemoveParams", expectValid: true, params: { id: "wt-1", force: false } },
      { validator: "validateWorktreesRestoreParams", expectValid: true, params: { id: "wt-1" } },
      { validator: "validateWorktreesGcParams", expectValid: true, params: {} },
      { validator: "validateProjectsListParams", expectValid: true, params: { includeObserved: true } },
      { validator: "validateProjectsAddParams", expectValid: true, params: { gitUrl: "https://github.com/example/repo.git", name: "repo" } },
      { validator: "validateProjectsRegisterParams", expectValid: true, params: { path: "/Users/me/app", name: "app" } },
      { validator: "validateProjectsSearchRemoteParams", expectValid: true, params: { query: "hermes" } },
      { validator: "validateProjectsRemoveParams", expectValid: true, params: { id: "proj-1", deleteCheckout: false } },
      { validator: "validatePortalListParams", expectValid: true, params: {} },
      { validator: "validatePortalOpenParams", expectValid: true, params: { port: 3000, title: "Preview", path: "/app" } },
      { validator: "validatePortalCloseParams", expectValid: true, params: { id: "portal-1" } },
      { validator: "validateTerminalOpenParams", expectValid: true, params: { cols: 80, rows: 24 } },
      { validator: "validateTerminalAttachParams", expectValid: true, params: { sessionId: "term-1" } },
      { validator: "validateTerminalInputParams", expectValid: true, params: { sessionId: "term-1", data: "ls\n" } },
      { validator: "validateTerminalResizeParams", expectValid: true, params: { sessionId: "term-1", cols: 120, rows: 40 } },
      { validator: "validateTerminalCloseParams", expectValid: true, params: { sessionId: "term-1" } },
      { validator: "validateDesktopObserveParams", expectValid: true, params: { source: { kind: "host" }, control: true, credentials: { password: "pw" } } },
      { validator: "validateDesktopObserveParams", expectValid: false, params: { source: { kind: "host" }, control: true, credentials: { kind: "vnc-password", password: "pw" } } },
      { validator: "validateDesktopLaunchParams", expectValid: true, params: { source: { kind: "environment", environmentId: "worker-1" }, app: "browser" } },
      { validator: "validateDesktopReleaseParams", expectValid: true, params: { wsPath: "/desktop/rfb/1" } },
      { validator: "validateWakeParams", expectValid: true, params: { mode: "now", text: "wake up" } },
      { validator: "validateCommandsListParams", expectValid: true, params: { includeArgs: true } },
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
