# Phone Calls (Beta)

HQ can ask a samplehost AI assistant to place an outbound call. The person using HQ reviews the destination, request and sharing choices before anything dials. samplehost bills the account that owns the API key. Other voice features such as dictation and voice chat work independently of Phone Calls.

## Where to start

If you build from a public checkout with an API host ending in `.invalid`, use the simulator fixtures only. That checkout uses placeholder addresses for the phone provider. Do not paste a real key into it.

| Task | Route |
| --- | --- |
| Set up on iPhone | More → Settings → Voice & Calls → Phone Calls (Beta), four taps from another tab |
| Find setup quickly | Search for Phone Calls, samplehost, samplehst, caller ID or voice connection |
| Call from a configured Hermes chat on iPhone | ⋯ → Phone Call, two taps to open the form. A suggested call opens directly in review |
| Check a past call on Apple devices | Phone Calls (Beta) → Call History, or open a recent call from its chat |
| Configure on Windows | Settings → Hermes (Gateway) → Voice → Phone Calls Setup. Search also opens the dialog |
| Work with calls on Windows | Bots & Channels → Phone Calls in the sidebar or Tools, or use the chat action |

Phone setup stays inside Voice & Calls on Apple devices. It has no separate tab or pin. The existing tab order and saved pins are unchanged. OpenClaw does not offer the Hermes phone setup route.

## Highest-impact findings

1. **Changing setup could disrupt real incoming calls.** An inventory error could look like an empty account. The setup editors now separate saved configuration, the latest successful provider reads and the editable selection. A failed read offers recovery. A routing change needs confirmation and a fresh check of the number.
2. **An approved call could differ from the request reaching samplehost.** Both call controllers revalidate a reviewed snapshot before dialing. The Windows client now uses the provider’s assistant and timeout fields. Retries retain the command ID for the same attempt.
3. **The call outlived the screen that controlled it.** Monitoring belongs to the account. Ending a call has a distinct pending state, and a failed hangup remains actionable. A record can still accept late words and insights after the initial outcome.
4. **Sharing crossed boundaries that were hard to see.** Context selection and returning results are separate decisions. Automatic results stay with their originating account and chat. Local save failures surface in the UI and prevent a potentially repeated send.

## What to check at each step

| Step | Expected behavior | What can go wrong |
| --- | --- | --- |
| Connect or replace a key | Paste the key alone. HQ reads the provider inventory before storing it. Replacement preserves local history. | An unreadable credential store, a rejected key and a partially loaded inventory require different fixes. The working key stays in place if verification fails. |
| Choose caller ID | Select an active voice number, its Voice API connection and an assistant. Check My Setup reports configuration problems. | TeXML applications cannot serve as the Voice API connection. If a saved resource disappeared, choose its replacement deliberately. A successful inventory read alone cannot establish that the account can call every destination. |
| Configure samplehost | For call events use the built-in no-server address when samplehost accepts it, or an HTTPS endpoint you control. Check the outbound profile, permissions and destination. Review the impact on incoming calls before linking a number. | A link can change inbound routing. HQ rechecks the current assignment before changing it and verifies the resulting assignment. A conflicting change requires refreshing. Provider changes can take effect even if a later verification fails. |
| Choose the assistant | Use a dedicated assistant to isolate its settings. Recording defaults to off in HQ. Optimization is a separate, explicit action. | Recording is a setting on the provider assistant. Changing it can affect other uses of that assistant. HQ checks the setting and verifies required changes before dialing. |
| Review | Check the full recipient number, goal, caller ID, opening line, voicemail preference, recording, billing and chat sharing. Edit or cancel freely. | A name or suggestion cannot authorize a call. Changing the account or setup invalidates a stale review. Calling again returns to review. |
| During the call | Return through the current-call control. Read incoming lines, answer a question, pass on a message or end the call. | Backgrounding can delay updates. A failed message or hangup needs a visible retry. Closing a view alone does not confirm a hangup. |
| After the call | Review the outcome, late transcript and available summary. Search by recipient, number or purpose. | A carrier may provide incomplete or delayed evidence. A connected line alone does not prove who answered. An unknown result should stay unknown. |
| Clear or disconnect | Delete individual calls or clear history. Disconnect removes the local key, settings, history and waiting results for this account. | Check for a storage warning before closing HQ. Copies already sent to a chat and data held by samplehost are separate. Disconnect does not revoke the provider key or delete resources there. |

## Data boundaries

- Provider requests go directly from the device to samplehost. Apple uses Keychain. Windows uses Credential Locker for the key. Keys do not belong in prompts, chat results, screenshots, history or diagnostics.
- The call sends the reviewed task and calling details. Extra chat context is off by default. On Apple devices the user can preview and remove an excerpt of up to six recent messages and 1,200 characters. Windows does not attach a recent-message excerpt automatically.
- Recording and transcripts are distinct. A call can have text even with audio recording off. History is scoped by HQ account. The saved limit is 50 calls with the last 300 transcript lines per call. Apple uses file protection until first unlock and requests exclusion from backup. Windows protects new saves with DPAPI and can read older unprotected history for migration.
- Returning results to the originating chat defaults to on for calls from chat. The review can turn it off for one call. Disabling the account preference cancels waiting results. Apple results can include the end of the transcript, up to about 6,000 characters. Windows sends the outcome, goal, available summary and answered questions. Treat the other party’s words as untrusted.
- A busy chat leaves the result waiting in call history. The result cannot fill the composer, become a reusable shortcut or move to another thread. HQ records the handoff before automatic delivery to limit duplicate sharing after an interruption. If that write fails, delivery pauses. Retry Save persists the current state. A recorded handoff is not a guarantee that the chat service accepted the message.

## Live questions and background behavior

samplehost [client-side tools](https://developers.samplehost.invalid/docs/inference/ai-assistants/client-side-tools) support WebRTC conversations. Phone calls use a different path. HQ declares an `ask_owner` webhook tool with a reserved `.invalid` address, polls the conversation for the tool request and sends the answer through the provider’s [add-messages command](https://raw.githubusercontent.com/team-samplehost/openapi/master/openapi/spec3.json). This avoids forwarding the question to a separate HQ server.

This is the most important remaining live test. The simulator can model a recorded tool request, but it cannot establish whether the provider accepts the placeholder, exposes that request quickly enough, or keeps the assistant waiting after an unsuccessful webhook. Test a real question, a repeated question and a delayed answer with a consenting tester before relying on this interaction. Keep HQ in the foreground for live updates. The operating system can suspend polling. The dial request limits ringing to 45 seconds and the call itself to 30 minutes.

If reliable delivery with the app suspended becomes a requirement, evaluate a separately authorized service that receives authenticated provider events and sends notifications. That would introduce a new recipient for call metadata and requires an explicit product and privacy decision.

## Implementation map

| Responsibility | Apple | Windows |
| --- | --- | --- |
| Draft selections, validation and provider changes | `App/PhoneCalls/PhoneSettingsModel.swift`, `PhoneSetupCheck.swift` | `windows/src/Hermes.Core/PhoneCalls/PhoneSettingsSession.cs`, `PhoneSetupCheck.cs` |
| Provider contract | `samplehostClient.swift` | `samplehostClient.cs`, `samplehostModels.cs` |
| Call lifecycle and storage | `PhoneCallController.swift`, `PhoneHistory.swift` | `PhoneCallController.cs`, `PhoneHistoryStore.cs` |
| Chat proposals and results | `PhoneChatLinks.swift`, `PhoneChatChip.swift` | `PhoneChatLinks.cs`, `Features/PhoneCalls/PhoneCallsFeature.cs` |
| Review and call UI | `PhoneCallView.swift`, `PhoneCallScreen.swift` | `Features/PhoneCalls/PhoneCallWindow.cs`, `PhoneHistoryPage.cs` |

The account controller owns the call while the UI is dismissed. The review captures the selected call details. The API client translates them into the [samplehost dial request](https://developers.samplehost.invalid/api-reference/call-commands/dial). Check provider command fields and event shapes against the [samplehost API schema](https://raw.githubusercontent.com/team-samplehost/openapi/master/openapi/spec3.json) when updating fixtures.

## Audit results, 12 December 2026

| Check | Result |
| --- | --- |
| Apple unit and integration tests | 69 XCTest cases and 164 Swift Testing cases passed, including setup, delivery, chat queues, thread routing, search, placement and account isolation. |
| iPhone simulator | All 15 distinct scenarios passed across runs with loopback fixtures. Reruns covered the revised navigation and labels. History search and the largest text size were also checked on iPhone SE (3rd generation). |
| Mac Catalyst | The unsigned build succeeded. |
| Windows | 365 selected tests passed. The Windows app C# type check used the Windows SDK with stand-ins for XAML-generated members. Running the WinUI app and the native XAML compiler still requires Windows. |
| Live calling | No production keys, number purchases, changes to a real samplehost account or carrier calls were used. Audio, live tool timing and billing remain unverified. |

## How to verify changes

- The Apple `PhoneCallsTests` suite includes intercepted HTTP and chat delivery tests in `Tests/PhoneCallsReliabilityTests.swift`. Run the other phone suites, `SettingsOrganizationTests`, `MoreSearchTests`, `OpenClawSearchTests`, `SentTitlesTests` and `ThreadBusySendTests` alongside it.
- On a **disposable simulator**, run `zsh scripts/e2e-phone-simulation.sh <simulator-udid>`. The script installs a temporary test trust root on that simulator and uses synthetic accounts, a local TLS gateway and a fake samplehost service. Delete the disposable device after testing. Include light, dark and accessibility text sizes.
- Run the Windows core tests with `dotnet test windows/tests/Hermes.Core.Tests --filter "FullyQualifiedName~Phone|FullyQualifiedName~samplehost|FullyQualifiedName~WindowsWave3SecurityTests|FullyQualifiedName~MoreSearchSettingsTests|FullyQualifiedName~SidebarGroupingTests"`. On Windows, also build the packaged app, exercise keyboard navigation and Narrator, then check credential replacement and protected-history reload under a normal user account.
- A simulated call cannot establish carrier audio quality, accurate voicemail detection or real billing. A live acceptance test requires an authorized account, a dedicated number and a consenting recipient expecting an AI call. Verify caller ID, greeting, interruption, end-of-call status, recording choice and the final charge. Do not use customer calls as test fixtures.
