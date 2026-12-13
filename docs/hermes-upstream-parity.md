# Hermes Agent Upstream Parity Ledger

Baseline: `v1.0.2`
Upstream: `https://github.com/NousResearch/hermes-agent`
Last Audited: `2026-12-11`

This document tracks Hermes HQ (iOS, macOS / Mac Catalyst, and Windows) parity against `NousResearch/hermes-agent`. It is maintained together with `scripts/hermes-upstream-audit.py` and the daily T3 release-watcher task.

## Running the Upstream Audit

```bash
# Check if a newer stable SemVer release of hermes-agent is out (exits 2 if update available, 0 if up to date)
python3 scripts/hermes-upstream-audit.py --fetch --check-latest

# Audit a specific version window against Swift and Windows sources
python3 scripts/hermes-upstream-audit.py --from v1.0.0 --to v1.0.2
```

## Implemented Parity (`v0.23.0` – `v1.0.2`)

| Feature | Upstream Release | Protocol / Route / Event | Swift (iOS & Mac) | Windows (`Hermes.Core` + `HermesHQ.Windows`) |
| --- | --- | --- | --- | --- |
| Permanent upstream audit + OpenRPC schema & canonical diff | HQ Tooling (`v0.23.6`) | `scripts/hermes-upstream-audit.py` (`x-canonical-methods`, `components.schemas`, baseline guard) | `scripts/hermes-upstream-audit.py`, `scripts/test_hermes_upstream_audit.py` | Cross-checks `windows/src/` |
| Profile creation timeout 300 s | `v0.23.5` | `profiles.create` | `HermesKit/Store/BotStore+Editing.swift` | `windows/src/Hermes.Core/BotPages/NewBot.cs` |
| Google / Solstice provider consolidation | `v0.23.5` | `SOLSTICE_*` under Gemini | `HermesKit/Settings/EnvKeys.swift` | N/A (config-driven) |
| Client identity & `client.activity` | `v0.23.4` | `client.capabilities {client}`, `client.activity` | `HermesKit/Net/ClientActivity.swift`, `GatewayConnection.swift`, `LiveGatewayClient.swift`, `LiveChatSession+Prompts.swift` | `windows/src/Hermes.Core/Rpc/ClientActivity.cs`, `RpcConnection.cs`, `windows/src/HermesHQ.Windows/Pages/ChatPage.Lifetime.cs` |
| Hermes Cloud `/api/status` Webapp move | `v0.23.5` | `GET /api/status` (`webapp_state`, `webapp_url`) | `App/Gateways/CloudDesktopWeb.swift`, `CloudGatewayFlow.swift`, `CloudGatewayPanel.swift`, `CloudAgentControls.swift`, `CloudAgentScreens.swift` | `windows/src/Hermes.Core/Gateways/GatewayCompatibility.cs` |
| Sandbox folder & website approvals + `approval.received` + Deny reason | `v0.23.4` | `approval` (`kind: access\|network`), `approval.received`, Deny `reason` | `HermesKit/Contracts+questions.swift`, `ServerRequests.swift`, `LiveChatSession+Prompts.swift`, `App/Questions/PromptRows.swift`, `ChatPromptCell.swift`, `ChatPromptsController.swift`, `NotificationHub.swift` | `windows/src/Hermes.Core/Questions/QuestionModels.cs`, `QuestionCenter.cs` |
| Plugin cards, safety-refused rows, tool output risk | `v0.23.5` | `plugin.card`, `display_kind: plugin_card\|content_refused`, `tool.output_risk` | `HermesKit/Contracts.swift`, `Hydration.swift`, `LiveChatSession.swift`, `LiveChatSession+Events.swift`, `LiveChatSession+Sync.swift`, `App/Chat/ChatRow.swift` | `windows/src/Hermes.Core/Model/Chat.cs`, `HistoryFold.cs`, `Transcript.cs` |
| Messaging live-apply, catalog installs, signature, WhatsApp `web_version` 400 detail & `platforms.changed` | `v0.23.5`–`v0.23.6` | `GET /api/messaging/platforms` (`available[]`), `POST /api/messaging/catalog/{name}/install`, `GET /api/messaging/platforms/signature`, `POST /api/messaging/whatsapp/onboarding/start`, `PUT` `live`, `platforms.changed` | `HermesKit/Pages/More/MessagingAPI.swift`, `App/Pages/More/Messaging/MessagingModel.swift`, `MessagingPages.swift` | `windows/src/Hermes.Core/BotPages/Messaging.cs` |
| Skills Hub updates, skill lock & `skills.changed` | `v0.23.2`–`v0.23.4` | `GET /api/skills/hub/updates`, `POST /api/skills/hub/update`, `PUT /api/skills/lock`, `skills.changed` | `HermesKit/Contracts+settings.swift`, `CapabilitiesStore.swift`, `App/Capabilities/CapabilitiesModel.swift`, `CapabilitiesViewController.swift`, `SkillPageController.swift` | `windows/src/Hermes.Core/Capabilities/CapabilityModels.cs`, `CapabilitiesApi.cs` |
| Waiting on teammates | `v0.23.3` | `bot_delivery.list` | `HermesKit/Activity/TeammateWaits.swift`, `ActivityPill.swift`, `App/Chat/Activity/TeammateWaitsBody.swift`, `ChatActivityController.swift`, `ActivityShelfView.swift` | `windows/src/Hermes.Core/Activity/TeammateWaits.cs`, `windows/src/HermesHQ.Windows/Features/Transcript/ActivityShelf.cs` |
| Hosted group chat controls & per-bot approval modes | `v0.23.2`–`v0.23.5` | `groups.approve`, `groups.continue`, `groups.context`, `groups.changed`, profile-scoped `config.get`/`config.set` `approvals.mode` | `HermesKit/Groups/GroupModels.swift`, `HostedRooms.swift`, `GroupStore.swift`, `Contracts+groups.swift`, `GroupRoomSession.swift`, `App/Groups/GroupRoomChrome.swift`, `GroupInfoSheet.swift` | `windows/src/Hermes.Core/Groups/HostedRoomsApi.cs`, `windows/src/HermesHQ.Windows/Features/Groups/GroupManageFeature.cs`, `windows/src/HermesHQ.Windows/Pages/GroupRoomPage.cs` |
| Advanced Delegation routing, presets, plugin lifecycle, Daybreak gating & runtime route display | `v0.23.5` + `advanced-delegation` | `GET /api/delegation/routing`, `PUT /api/delegation/backend`, `PUT /api/delegation/backends/{model_map,profile_routes}`, `GET`/`POST /api/plugins/advanced-delegation/presets`, `capabilities.daybreak`, `delegate_task` `route` & `error` payloads | `HermesKit/Settings/DelegationRouting.swift`, `GatewaySettingsAPI.swift`, `ConfigCopy.swift`, `SettingsSearch.swift`, `HermesKit/Chat/ModelCatalog.swift`, `App/Settings/Config/ModelPages.swift`, `SubagentsPage.swift`, `HermesKit/Activity/{ToolCards,ActivityModels,SubagentRules}.swift`, `App/Chat/{Activity/ActivityRows,Activity/SubagentBodies,HelperStatusRows}.swift` | Pending (`windows/src/` has no Advanced Delegation settings or runtime route UI yet) |
| Cron Inbox (`deliver=inbox`, optimistic mark-read/unread, view-only running unlock) | `v0.23.6` | `inbox.list`, `inbox.read`, `deliver="inbox"`, `source="cron_inbox"` | `HermesKit/Pages/{CronInbox,JobDelivery,JobWords}.swift`, `HermesKit/Chat/LiveChatSession.swift`, `App/AppModel.swift`, `App/Chat/{ComposerView,ChatViewController}.swift`, `App/Pages/Jobs/{CronInboxViewController,JobsViewController}.swift` | `windows/src/Hermes.Core/Jobs/{CronInbox,JobDelivery,JobWords}.cs`, `windows/src/HermesHQ.Windows/Features/Jobs/{CronInboxView,JobsPage}.cs`, `windows/src/HermesHQ.Windows/Pages/ChatPage.{Lifetime,xaml}.cs` |
| Prompt cache warm/cold countdown & minute-aligned refresh | `v0.23.6` | `cache_warm_until`, `prompt_cache_warm_until` (`session.usage`, `session.info`, `session.resume`, `message.complete`) | `HermesKit/Contracts+sessions.swift`, `HermesKit/Chat/{UsageLimits,SessionInfoRows,LiveChatSession,LiveChatSession+Events,LiveChatSession+Menus}.swift`, `App/Chat/Menus/UsageLimitsSheet.swift` | `windows/src/Hermes.Core/Composer/UsageLimits.cs`, `windows/src/Hermes.Core/Chat/ChatSession.cs`, `windows/src/HermesHQ.Windows/Features/Composer/UsageDialog.cs` |
| Window-plan model picker cost multipliers & warm Nous cache preservation | `v0.23.6` | `ModelOptionProvider.{usage_basis,usage_basis_name,usage_free_models,usage_multipliers,free_tier_pending}`, `PlanUsage.{kind,credits_pay,featured_model_ids,subscription_model_ids}` | `HermesKit/Chat/{UsageLimits,ModelCatalog,ModelPanelModel}.swift`, `App/Chat/Menus/{ModelSheetViewController,MacMenusPanels}.swift` | `windows/src/Hermes.Core/Composer/{UsageLimits,ModelCatalog}.cs`, `windows/src/HermesHQ.Windows/Features/Composer/ModelsDialog.cs` |
| Slash-command consolidation & mid-turn plugin clarifies (`owner` isolation) | `v0.23.6` | `commands.catalog.{retired,plugin_busy_commands,commands.*.slash_exec}`, `slash.exec.ask_owner`, `clarify.owner` | `HermesKit/Chat/{SlashCatalog,SlashRunner,ServerRequests}.swift`, `HermesKit/Contracts+questions.swift` | `windows/src/Hermes.Core/Composer/{SlashCatalog,ChatComposer.Slash}.cs`, `windows/src/Hermes.Core/Questions/{QuestionModels,QuestionCenter}.cs` |
| OAuth PKCE sign-in, split sign-out/disconnect & provider-driven Accounts cards | `v0.23.6` | `GET /api/providers/oauth` (`flow: pkce`, `status.inherited`, `disconnect_hint`, `completion: saved_model`, `account_card` extras), `POST /api/providers/oauth/{id}/submit`, `DELETE /api/providers/oauth/{id}?mode=&sub=` | `HermesKit/Settings/GatewaySettingsAPI.swift`, `App/Settings/Config/{ProviderManagerPages,ProviderAccountsSection}.swift` | `windows/src/Hermes.Core/Settings/OAuthProviders.cs`, `windows/src/HermesHQ.Windows/Features/Settings/ProviderAccountsPane.cs` |
| Scoped `notification.clear` claim ownership & `detail` payload | `v0.23.6` | `notification.show` (`detail`), `notification.clear` (`scope: session\|account\|null`) | `HermesKit/Chat/NotificationClaims.swift`, `App/AppModel.swift`, `App/Notifications/{AppModel+Notifications,NotificationHub}.swift` | `windows/src/Hermes.Core/Notifications/NotificationClaims.cs`, `windows/src/HermesHQ.Windows/Features/Notifications/NotificationsFeature.cs` |
| Pending admissions hidden-item filtering & metadata | `v0.23.6` | `CanonicalPendingAdmission.{display_kind,automation,client}` | `HermesKit/Chat/{PendingAdmissions,LiveChatSession}.swift` | `windows/src/Hermes.Core/Composer/{PendingAdmissions,ComposerQueue}.cs` |
| Offline value-prompt retention vs cancel dismissal, sudo copy, EnvKeys cleanup & `default_platforms` | `v0.23.6` | `sudo` / `secret` / `vault.*` offline behavior & copy, `PluginToolsetRow.default_platforms`, pruned `BRV_API_KEY` / `retaindb` | `HermesKit/Chat/ServerRequests.swift`, `App/Questions/PromptSheets.swift`, `HermesKit/Settings/EnvKeys.swift`, `HermesKit/Contracts+capabilities.swift` | `windows/src/Hermes.Core/Questions/{QuestionCenter,PromptLogic}.cs`, `windows/src/Hermes.Core/Settings/EnvKeys.cs`, `windows/src/Hermes.Core/Capabilities/CapabilityModels.cs` |
| Removed MCP catalog graceful fallback (`410 Gone` / empty `entries`) | `v1.0.0` | `GET /api/mcp/catalog`, `POST /api/mcp/catalog/install` (`410`), `mcp.catalog` | `HermesKit/Store/McpCatalog.swift` | `windows/src/Hermes.Core/Capabilities/{McpCatalog,CapabilitiesApi}.cs` |
| Busy follow-ups and queue reconciliation | `v1.0.0` | `prompt.submit`, `pending[].input_id`, `session.redirect`, `session.steer`, `prompt.steer_queued`, `prompt.cancel` | `HermesKit/Chat/LiveChatSession+ServerQueue.swift`, `HermesKit/Contracts+composer.swift` | `windows/src/Hermes.Core/Chat/ChatSession+Queue.cs`, `windows/src/Hermes.Core/Composer/ComposerQueue+Server.cs` |
| Stop-hold queue & explicit queue resume | `v1.0.0` | `session.interrupt` (`hold_queue`), `prompt.resume_queue`, `CanonicalSnapshot.queue_held` | `HermesKit/Net/AuthorityWire.swift`, `HermesKit/Chat/LiveChatSession.swift`, `HermesKit/Contracts+composer.swift` | `windows/src/Hermes.Core/Net/AuthorityWire.cs`, `windows/src/Hermes.Core/Chat/ChatSession.cs`, `windows/src/Hermes.Core/Composer/{ComposerQueue,ChatComposer}.cs` |
| Single-RTT WebSocket reconnect (`client.hello` + `-32601` fallback) & `skin_etag` | `v1.0.0` | `client.hello`, `gateway.ready.{resumed_handshake,skin_etag}`, `SessionResumedResult.{per_session_replay,open_requests}` | `HermesKit/Net/{ClientHello,GatewayConnection}.swift` | `windows/src/Hermes.Core/Rpc/{ClientHello,RpcConnection}.cs` |
| Structured `ErrorSurface`, `ErrorPayload.code` & `SubscriptionStateResult.paid_plan` | `v1.0.0` | `ErrorPayload.{code,error_surface}`, `ErrorSurface.{layer,code,retryable,resets_at,billing_url,org_id}`, `SubscriptionStateResult.paid_plan` (App Store gated) | `HermesKit/Chat/{ErrorSurface,Hydration}.swift`, `App/Settings/Config/VaultBillingPages.swift` | `windows/src/Hermes.Core/Chat/ErrorSurface.cs`, `windows/src/Hermes.Core/Notifications/LocalAlerts.cs` |
| Atomic MCP tool filters, `mcp.servers.test` `refresh`, tool annotations/schema size & path-safe OAuth | `v1.0.0` | `PUT /api/mcp/servers/{name}/tools`, `mcp.servers.test {refresh}`, `McpProbeTool.{schema_chars,annotations}`, `McpServerSummary.description`, `POST /api/mcp/servers/{name:path}/auth`, `GET`/`DELETE /api/mcp/oauth/flows/{flow_id}?profile=` | `HermesKit/Contracts+{capabilities,settings}.swift`, `HermesKit/Store/{CapabilitiesStore,CapabilitiesStore+More}.swift` | `windows/src/Hermes.Core/Capabilities/{CapabilityModels,CapabilitiesApi}.cs` |
| Structured backend update control (active work, cancel, force/escalate) | `v1.0.0` | `GET /api/hermes/update/active-work`, `POST /api/hermes/update` (`force`, `escalate`, `action_id`), `POST /api/hermes/update/cancel`, `GET /api/actions/hermes-update/status` (`waiting_for_idle`, `can_cancel`, `cancelling`, `cancelled`, `wait_remaining_s`, `active_work`) | `HermesKit/Pages/More/{GatewayActions,HermesUpdateFlow}.swift`, `App/Pages/More/CommandCenter/HermesUpdate.swift` | `windows/src/Hermes.Core/Insights/{GatewayActions,HermesUpdateFlow,HermesUpdate}.cs` |
| Delta `sessions.changed` / `projects.changed`, cursor-paged `projects.tree` / `projects.project_sessions`, `project_id` & `project_membership` | `v1.0.0` | `sessions.changed` (`changes`, `broadcast_id`), `projects.changed` (`profile_seqs`, `broadcast_id`), `projects.tree` (`per_project_limit`, `pinned_ids`, gated on `project_sessions_paging`), `projects.project_sessions`, `session.create` (`project_id`), `PATCH /api/sessions/{id}` (`project_membership`) | `HermesKit/Store/{SessionProjectSync,SessionStore,SessionStore+Actions}.swift`, `HermesKit/Model/RosterSessions.swift`, `HermesKit/Net/LiveGatewayClient.swift` | `windows/src/Hermes.Core/Sessions/{SessionProjectSync,SessionModel,SidebarRows,SessionStore}.cs`, `windows/src/Hermes.Core/Bots/Gateway.cs` |
| Model `context_window` / `reasoning_efforts` & custom endpoint `context_length: null` clear | `v1.0.0` | `ModelCapabilities.{context_window,reasoning_efforts,ultrafast}`, `POST /api/providers/custom-endpoints` (`context_length: null`) | `HermesKit/Chat/{ModelCatalog,ModelMenuModel}.swift`, `HermesKit/Settings/{CustomProviders,GatewaySettingsAPI}.swift` | `windows/src/Hermes.Core/Composer/{ModelCatalog,ChatComposer.Models}.cs`, `windows/src/Hermes.Core/Settings/ConfigIssues.cs` |
| Plugin update & compatibility check (`plugins.manage action="check"`) | `v1.0.0` | `plugins.manage {action: "check"}` → `check_results: [PluginCheckRow]` | `HermesKit/Contracts+capabilities.swift`, `HermesKit/Store/CapabilitiesStore+More.swift` | `windows/src/Hermes.Core/Capabilities/{CapabilityModels,CapabilitiesApi}.cs` |
| Hosted group roster editing & in-place local vault editing | `v1.0.0` | `groups.members.update`, `vault.update` | `HermesKit/Groups/HostedRooms.swift`, `HermesKit/Settings/GatewaySettingsAPI.swift` | `windows/src/Hermes.Core/Groups/HostedRoomsApi.cs`, `windows/src/Hermes.Core/Settings/VaultApi.cs` |
| Startup `config.yaml` validation issues | `v1.0.0` | `GET /api/config/issues?profile=` | `HermesKit/Settings/{ConfigIssues,GatewaySettingsAPI}.swift` | `windows/src/Hermes.Core/Settings/ConfigIssues.cs` |
| Live subagent tasks, branched-chat fork marker, untruncated message fetch & `before_cursor` | `v1.0.0` | `SubagentRosterEntry.tasks`, `SessionHistoryResult.fork_after_row_id`, `GET /api/sessions/{id}/messages/{message_id}`, `before_cursor` / `next_cursor` | `HermesKit/Activity/WorkingLedgerWatch.swift`, `HermesKit/Chat/HistoryAPI.swift` | `windows/src/Hermes.Core/Activity/WorkingLedgerWatch.cs`, `windows/src/Hermes.Core/HermesClient.cs` |
| Session worktrees, File Browser rename/stat & downloadable profile export archives | `v1.0.0` | `session.worktrees`, `POST /api/fs/rename`, `GET /api/fs/stat`, `GET /api/status` (`fs_rename`, `fs_rename_pending`), `POST /api/profiles/{name}/export/download` | `HermesKit/Chat/{SessionWorktrees,ChatWorkspace}.swift` | `windows/src/Hermes.Core/Workspace/{SessionWorktrees,ChatWorkspace}.cs` |
| GitHub PR & Linear link previews, bulk `session.prune`, Cron blueprint `prefill` & `409` pause handling | `v1.0.0` | `GET /api/git/github-pr`, `GET /api/linear/issue`, `session.prune` (`ids`, `empty`, `skipped_ids`), `GET /api/cron/blueprints` (`prefill`), `POST /api/cron/jobs/{id}/pause` (`409`) | `HermesKit/Chat/LinkPreviewsAndPrune.swift`, `HermesKit/Pages/{JobBlueprints,JobRuns,JobsStore}.swift` | `windows/src/Hermes.Core/Workspace/LinkPreviewsAndPrune.cs`, `windows/src/Hermes.Core/Jobs/{JobBlueprints,JobsApi}.cs` |
| Gateway-backed Hermes Cloud machines & agent token bridge | `v1.0.0` | `GET /api/cloud/machines`, `POST /api/cloud/machines/refresh`, `GET /api/cloud/agents`, `POST /api/cloud/agents/{id}/{start,connect,token}` | `HermesKit/Gateways/GatewayCloudAPI.swift` | `windows/src/Hermes.Core/Cloud/GatewayCloudApi.cs` |
| Windows opt-in `device.*` local shell execution bridge | `v1.0.0` | `ClientCapabilitiesParams.device` (`UserDeviceDescriptor` / `UserDeviceOff`), `device.{authorize,exec,cancel,release}` | Out of scope on iOS & sandboxed Mac Catalyst (never advertises `device`) | `windows/src/Hermes.Core/Device/DeviceBridge.cs`, `windows/src/Hermes.Core/Rpc/RpcConnection.cs`, `windows/src/Hermes.Core/Questions/QuestionCenter.cs`, `windows/src/Hermes.Core/HermesClient.cs` |
| Backend update channel selection & generation fencing | `v1.0.2` | `POST /api/hermes/update/channel` (`stable`\|`canary`\|`main`), `GET /api/hermes/update/check` (`channel_selectable`, `branch`) | `HermesKit/Pages/More/{CommandCenterWire,HermesUpdateFlow}.swift`, `App/Pages/More/CommandCenter/HermesUpdate.swift` | `windows/src/Hermes.Core/Insights/{CommandCenterWire,HermesUpdateFlow,HermesUpdate}.cs` |
| Plugin install capability inspection & consent disclosure | `v1.0.2` | `plugins.manage` (`action: inspect\|inspect_catalog`, `inspected_sha`, `capability_consent`), `PluginCapabilityConsent`, `PluginCapabilityDisclosure`, `PluginsManageResult.capabilities` | `HermesKit/Contracts+capabilities.swift`, `HermesKit/Store/CapabilitiesStore+More.swift`, `App/Capabilities/PluginsSections.swift` | `windows/src/Hermes.Core/Capabilities/{CapabilityModels,CapabilitiesApi}.cs` |
| Session `approval_mode` & `terminal_backend` live info | `v1.0.2` | `CanonicalSessionInfo.approval_mode`, `CanonicalSnapshotInfo.{approval_mode,terminal_backend}` | `HermesKit/Chat/LiveChatSession+Menus.swift` | `windows/src/Hermes.Core/Composer/ChatComposer.cs` |
| MCP `ConnectionOperationTarget` diff, disable & remove cards | `v1.0.2` | `ConnectionTargetAction.{disable,remove}`, `ConnectionTargetLaunch.previous_target`, `ConnectionOperationTarget.{tool_count,tools_listing,server_instructions,update,disabled,removed}` | `HermesKit/Connectors/ManagedConnectorsWire.swift` | `windows/src/Hermes.Core/Capabilities/ManagedApps.cs` |
| Multiplexed per-profile skins | `v1.0.2` | `GatewayReadyPayload.{skin_profile,profile_skins}`, `SkinPayload.profile` | `HermesKit/Net/{ClientHello,GatewayConnection,LiveGatewayClient}.swift` | `windows/src/Hermes.Core/Rpc/{ClientHello,RpcConnection}.cs` |
| Connection-level presence gating | `v1.0.2` | `ClientCapabilitiesResult.client_activity_connection` (gates empty-session active `client.activity` heartbeats) | `HermesKit/Net/{ClientActivity,ClientHello,GatewayConnection,LiveGatewayClient}.swift` | `windows/src/Hermes.Core/Rpc/{ClientActivity,ClientHello,RpcConnection}.cs` |
| Windows per-agent & per-connection `device.*` scoping | `v1.0.2` | `ClientCapabilitiesResult.{device_bridge_profiles,device_bridge_connections}`, `UserDeviceDescriptor.{off_profiles,connection_id}`, `Device{Authorize,Exec,Cancel,Release}RequestParams.profile` | Out of scope on iOS & sandboxed Mac Catalyst (never advertises `device`) | `windows/src/Hermes.Core/Device/DeviceBridge.cs`, `windows/src/Hermes.Core/Rpc/{ClientHello,RpcConnection}.cs` |
| Unfinished profile delete notices | `v1.0.2` | `GET /api/profiles` (`unfinished_deletes: [{name, path, message}]`) | `HermesKit/Pages/More/ProfilesAPI.swift` | `windows/src/Hermes.Core/BotPages/Profiles.cs` |

### Follow-ups in an active chat

**Settings → Chat → Send While Replying** offers three choices in Hermes chats.

| Choice | What happens |
| --- | --- |
| Auto (recommended) | Hermes can delegate suitable work, answer other questions and update the relevant helper. |
| Steer | Send directly, adding follow-ups to the running reply. |
| Queue | Send follow-ups after the current reply finishes. |

New installs default to Auto. Both apps preserve saved choices and use the previous Steer
default if the person has already signed in. The install default stays local. Hold Send
(or use its Windows context menu) to override one message. ⌘Return or Ctrl+Enter queues a
message, or steers it when Queue is the default.

Auto and Steer both try `session.redirect` during a reply. If the authority explicitly rejects
it with `delivered: false` while the same execution is starting, `session.steer` can deliver it
to that execution. Uncertain delivery shows **Check**. A definite refusal can leave the message
**Waiting…** in the thread. The `hq-local-user-queued-inline-` submission ID preserves that
presentation across reconnects and distinguishes repeated text. Queue and paused work keep
their controls. Background events still reach Hermes without becoming editable messages.

For a compatible authority (advertising `queue_held`), HQ prefixes the model-facing `api_text`
of an eligible Auto prompt with the [Auto guidance](../windows/src/Hermes.Core/Chat/ConversationGuidance.txt).
Hermes replays it as `api_content`. Further Auto prompts need only the first-line tag.
The submitted `text` stays unchanged. Each device remembers up to 512 chat fingerprints.
Hermes can return `queued` even in an idle chat. HQ waits for a matching `message.start`
or a running admission in a snapshot before recording a queued prompt. Either can arrive
before the submission response. Cancelled prompts never consume the first Auto instruction.
Missing the start, clearing local preferences or changing devices can cause the guidance
to be sent again.

Steer and Queue send no Auto tag. A live correction is part of the current turn and uses
the original words. Switching modes leaves existing work running. Attachments, commands and
messages that already have thread context keep their own inputs. The permissions, tools and
model of the selected agent determine whether it delegates. No profile install or gateway
patch is required.

Run `python3 scripts/check-conversation-delivery.py` with a local Hermes checkout and its virtual
environment. The temporary profile and scripted loopback model exercise real dispatch,
correction, reconnect, replay, startup steer, mode switching and message order. Test model
judgment separately with the intended provider.

## Intentionally Out of Scope (Desktop / Electron / Local-Only)

- Electron local daemon/bootstrap lifecycle (`desktop.*`, `free_tier.challenge` hidden Chromium auth window, local Python/uv installer, Electron Portal Shell visual redesign, Vite dev-server tickets, Webapp launch-link `sessionStorage` handoff, `drive_preview` browser-only preview redaction).
- Hosted warm-pool slot provisioning (`POST /api/pool/claim` — launch-secret authenticated server provisioning route, not a user-facing client API).
- Local-machine-only peer invite orchestration (`groups.peer.invite` / `groups.peer.register` / `groups.peer.revoke` — read-only display of peer members is already supported).
- Webapp embedded-frame preview routes (`preview.read` / `preview.act` — declined via `4404` when `declines_not_shown` is supported).
- Desktop-only telemetry and first-run onboarding (`shared_metrics.desktop_connections`, `SharedMetricsDesktopActionDay.via="state"`, `onboarding.state`, `onboarding.set_run`).
- Internal CLI/subagent lineage flag (`CanonicalSubmitParams.hermes_launched`).
- `device.*` local shell execution bridge on iOS and sandboxed Mac Catalyst (implemented on Windows only; iOS and Mac Catalyst never advertise `device`).
