// Unit tests for OpenClaw gateway support: Ed25519 device identity & v3 challenge signing,
// Protocol v4 framing & error classification, payload translation into HQ models, backward-compatible
// Keychain account decoding, address normalization, and optional live fixture round-trip.

import CoreImage
import CryptoKit
import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("OpenClaw Gateway")
struct OpenClawTests {

    // MARK: - Device identity & v3 challenge signing

    @Test("Ed25519 device id, base64url encoding, and v3 challenge signature verify cleanly")
    func deviceIdentitySigning() throws {
        let privData = OpenClawDeviceIdentity.generatePrivateKey()
        #expect(privData.count == 32)

        let id1 = try OpenClawDeviceIdentity(privateKeyData: privData)
        let id2 = try OpenClawDeviceIdentity(privateKeyData: privData)
        #expect(id1.deviceId == id2.deviceId)
        #expect(id1.deviceId.count == 64)
        #expect(!id1.publicKeyBase64URL.contains("="))
        #expect(!id1.publicKeyBase64URL.contains("+"))
        #expect(!id1.publicKeyBase64URL.contains("/"))

        let payload = id1.buildAuthPayloadV3(
            clientId: "openclaw-ios",
            clientMode: "ui",
            role: "operator",
            scopes: ["operator.read", "operator.write"],
            signedAtMs: 1_774_221_083_526,
            token: "tok-123",
            nonce: "nonce-abc",
            platform: "iOS",
            deviceFamily: "Mobile"
        )
        #expect(payload == "v3|\(id1.deviceId)|openclaw-ios|ui|operator|operator.read,operator.write|1774221083526|tok-123|nonce-abc|ios|mobile")

        let deviceObj = try id1.signConnectDevice(
            clientId: "openclaw-ios",
            clientMode: "ui",
            role: "operator",
            scopes: ["operator.read", "operator.write"],
            signedAtMs: 1_774_221_083_526,
            token: "tok-123",
            nonce: "nonce-abc",
            platform: "iOS",
            deviceFamily: "Mobile"
        )
        #expect(deviceObj["id"]?.string == id1.deviceId)
        #expect(deviceObj["publicKey"]?.string == id1.publicKeyBase64URL)
        #expect(deviceObj["nonce"]?.string == "nonce-abc")
        #expect(deviceObj["signedAt"]?.double == 1_774_221_083_526)

        // Verify signature directly using CryptoKit public key.
        let sigB64URL = try #require(deviceObj["signature"]?.string)
        var padded = sigB64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded.append("=") }
        let sigData = try #require(Data(base64Encoded: padded))
        let pubKey = try Curve25519.Signing.PublicKey(rawRepresentation: id1.publicKeyData)
        #expect(pubKey.isValidSignature(sigData, for: Data(payload.utf8)))
    }

    // MARK: - Protocol v4 framing & error classification

    @Test("OpenClaw frames encode/decode and classify pairing and auth errors")
    func framesAndErrors() throws {
        let reqText = try OpenClawFrame.encodeRequest(id: "r1", method: "agents.list", params: .object([:]))
        let reqJSON = try JSONValue.parse(Data(reqText.utf8))
        #expect(reqJSON["type"]?.string == "req")
        #expect(reqJSON["id"]?.string == "r1")
        #expect(reqJSON["method"]?.string == "agents.list")

        let ev = OpenClawFrame.decode(#"{"type":"event","event":"connect.challenge","payload":{"nonce":"n1","ts":1700000000000}}"#)
        guard case .event(let name, let payload, _) = ev else {
            Issue.record("expected event frame")
            return
        }
        #expect(name == "connect.challenge")
        #expect(payload["nonce"]?.string == "n1")

        let pairRes = OpenClawFrame.decode(#"{"type":"res","id":"c1","ok":false,"error":{"code":"NOT_PAIRED","message":"device pairing required","details":{"code":"PAIRING_REQUIRED","requestId":"req-99"}}}"#)
        guard case .response(let id, let ok, _, let err) = pairRes else {
            Issue.record("expected response frame")
            return
        }
        #expect(id == "c1")
        #expect(!ok)
        #expect(err?.isPairingRequired == true)
        #expect(err?.pairingRequestId == "req-99")
        #expect(err?.toGatewayFailure() == .pairingRequired("req-99"))

        let authErr = OpenClawErrorPayload(code: "UNAUTHORIZED", message: "bad token", details: .object(["code": .string("AUTH_TOKEN_MISMATCH")]))
        #expect(authErr.isAuthRejection)
        #expect(authErr.toGatewayFailure() == .authRejected)

        let rateErr = OpenClawErrorPayload(code: "UNAUTHORIZED", message: "slow down", details: .object(["code": .string("AUTH_RATE_LIMITED")]))
        #expect(rateErr.isRateLimited)
        #expect(rateErr.toGatewayFailure() == .rateLimited)
    }

    @Test("connectParams builds valid OpenClaw Protocol v4 payload")
    func connectParamsShape() throws {
        let creds = OpenClawCredentials(
            token: "secret-tok",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )
        let params = try OpenClawFrame.connectParams(
            credentials: creds,
            nonce: "nonce-xyz",
            challengeTs: 1_774_000_000_000,
            appVersion: "1.0.7"
        )
        #expect(params["minProtocol"]?.int == 4)
        #expect(params["maxProtocol"]?.int == 4)
        #expect(params["role"]?.string == "operator")
        #expect(params["client"]?["id"]?.string == "openclaw-ios")
        #expect(params["client"]?["mode"]?.string == "ui")
        #expect(params["auth"]?["token"]?.string == "secret-tok")
        #expect(params["device"]?["nonce"]?.string == "nonce-xyz")
        #expect(params["caps"]?.array?.compactMap(\.string).contains("tool-events") == true)
    }

    // MARK: - Account & address compatibility

    @Test("Legacy Keychain JSON without engine decodes as Hermes; OpenClaw accounts round-trip")
    func accountBackwardCompatibility() throws {
        let legacyJSON = #"{"url":"https://example.com","username":"demo","cookies":[{"name":"sid","value":"v","domain":"example.com","path":"/","secure":true}]}"#
        let legacy = try JSONDecoder().decode(StoredAccount.self, from: Data(legacyJSON.utf8))
        #expect(legacy.resolvedEngine == .hermes)
        #expect(!legacy.isOpenClaw)
        #expect(legacy.hasSession)
        #expect(legacy.gatewayAccount?.engine == .hermes)
        #expect(legacy.gatewayAccount?.kind == .password)

        let creds = OpenClawCredentials(
            token: "demo-tok",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-macos"
        )
        let oc = StoredAccount(
            url: "http://127.0.0.1:18789",
            username: StoredAccount.openClawUsername,
            label: "Local Claw",
            engine: .openclaw,
            openclaw: creds
        )
        let data = try JSONEncoder().encode(oc)
        let decoded = try JSONDecoder().decode(StoredAccount.self, from: data)
        #expect(decoded.isOpenClaw)
        #expect(decoded.hasSession)
        #expect(decoded.gatewayAccount?.kind == .openclaw)
        #expect(decoded.gatewayAccount?.engine == .openclaw)
        #expect(decoded.gatewayAccount?.isOpenClaw == true)
    }

    @Test("GatewayAddress normalizes ws/wss URLs and builds OpenClaw socket URLs")
    func addressNormalization() throws {
        let wsNorm = GatewayAddress.normalizeOpenClawTyped("ws://127.0.0.1:18789/")
        let base = try GatewayAddress.validated(wsNorm)
        #expect(base.absoluteString == "http://127.0.0.1:18789")
        let sock = try GatewayAddress.openClawSocketURL(base: base)
        #expect(sock.absoluteString == "ws://127.0.0.1:18789/")

        let wssNorm = GatewayAddress.normalizeOpenClawTyped("wss://claw.example.com:18789")
        let secureBase = try GatewayAddress.validated(wssNorm)
        let secureSock = try GatewayAddress.openClawSocketURL(base: secureBase)
        #expect(secureSock.absoluteString == "wss://claw.example.com:18789/")
    }

    // MARK: - Translation into HQ wire models

    @Test("agents.list + sessions.list translates into valid RosterSnapshot")
    func translateProfilesList() throws {
        let agents: JSONValue = [
            "defaultId": "otto",
            "mainKey": "main",
            "agents": [
                [
                    "id": "otto",
                    "name": "Otto",
                    "identity": ["name": "Otto", "theme": "Daily driver"],
                    "model": ["primary": "anthropic/claude-sonnet-4"],
                ],
                [
                    "id": "wren",
                    "name": "Wren",
                    "kind": "agent",
                ],
                [
                    "id": "sys",
                    "kind": "system",
                ],
            ],
        ]
        let sessions: JSONValue = [
            "sessions": [
                [
                    "key": "agent:otto:main",
                    "agentId": "otto",
                    "lastMessagePreview": "Ready to roll",
                    "updatedAt": 1_774_000_000_000,
                    "messageCount": 4,
                ],
            ],
        ]

        let raw = OpenClawTranslation.profilesList(agentsPayload: agents, sessionsPayload: sessions)
        let snapshot = try RosterSnapshot.decode(raw)
        #expect(snapshot.profiles.count == 2) // system agent excluded
        let otto = try #require(snapshot.profiles.first { $0.name == "otto" })
        #expect(otto.isDefault)
        #expect(otto.displayName == "Otto")
        #expect(otto.description == "Daily driver")
        #expect(otto.model == "anthropic/claude-sonnet-4")
        #expect(otto.canonicalSession?.openId == "agent:otto:main")
        #expect(otto.canonicalSession?.preview == "Ready to roll")
        #expect(otto.canonicalSession?.lastActive == 1_774_000_000)
    }

    @Test("sessions.list translates into valid SidebarPayload with channel sessions surfaced in recents and cron in cron")
    func translateSidebar() throws {
        let sessions: JSONValue = [
            "sessions": [
                ["key": "agent:otto:main", "agentId": "otto", "updatedAt": 1_774_000_100_000],
                ["key": "agent:otto:hq-1", "agentId": "otto", "label": "Fix Build", "updatedAt": 1_774_000_200_000],
                ["key": "agent:wren:cron:daily", "agentId": "wren", "kind": "cron", "label": "Daily", "updatedAt": 1_774_000_300_000],
                ["key": "agent:otto:tg-1", "agentId": "otto", "channel": "telegram", "label": "Telegram DM", "updatedAt": 1_774_000_400_000],
            ],
        ]
        let raw = OpenClawTranslation.sidebarPayload(sessionsPayload: sessions, defaultAgentId: "otto")
        let sidebar = try SidebarPayload.decode(raw)
        #expect(sidebar.recents.rows?.count == 3)
        #expect(sidebar.cron.rows?.count == 1)
        #expect(sidebar.messaging.rows?.isEmpty == true)
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:main" })?.hidden == false)
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:main" })?.openClawMain == true)
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:main" })?.pinned == false)
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:hq-1" })?.title == "Fix Build")
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:tg-1" })?.source == "telegram")
    }

    @Test("Option A OpenClaw sidebar translation & SessionListPipeline: untitled Main Chat, real Pinned, Zones, Coding collapsed by default, Snoozed")
    func openClawOptionAPipeline() throws {
        let now = Date(timeIntervalSince1970: 1_774_001_000)
        let futureSnoozeMs = (now.timeIntervalSince1970 + 3600) * 1000
        let sessions: JSONValue = [
            "sessions": [
                ["key": "agent:otto:main", "agentId": "otto", "lastMessagePreview": "Gateway ready.", "updatedAt": 1_774_000_900_000],
                ["key": "agent:otto:hq-pin", "agentId": "otto", "label": "Q2 Launch", "pinned": true, "updatedAt": 1_774_000_800_000],
                ["key": "agent:otto:hq-work", "agentId": "otto", "label": "Release checklist", "category": "work", "updatedAt": 1_774_000_700_000],
                ["key": "agent:otto:tg-1", "agentId": "otto", "channel": "telegram", "label": "Telegram · Alex", "updatedAt": 1_774_000_600_000],
                ["key": "agent:otto:discord:group:design", "agentId": "otto", "channel": "discord", "kind": "group", "label": "Design Room", "updatedAt": 1_774_000_500_000],
                ["key": "agent:otto:acp:fix-ws", "agentId": "otto", "label": "Fix WS jitter", "worktree": ["repo": "api-server", "branch": "fix/ws-backoff"], "nodeHost": "mac-mini", "updatedAt": 1_774_000_400_000],
                ["key": "agent:otto:hq-snooze", "agentId": "otto", "label": "Later task", "snoozedUntil": .number(futureSnoozeMs), "updatedAt": 1_774_000_300_000],
                ["key": "agent:otto:subagent:child1", "agentId": "otto", "spawnedBy": "agent:otto:tg-1", "isRunning": true, "updatedAt": 1_774_000_950_000],
            ],
        ]
        let customGroups: JSONValue = [
            "groups": [
                ["id": "work", "name": "Work", "order": 0],
            ],
        ]
        let raw = OpenClawTranslation.sidebarPayload(
            sessionsPayload: sessions,
            defaultAgentId: "otto",
            groupsPayload: customGroups,
            synthesizedMainAgentIds: ["otto", "ivy"]
        )
        let sidebar = try SidebarPayload.decode(raw)
        #expect(sidebar.openClawGroups.count == 1)
        #expect(sidebar.openClawGroups.first?.name == "Work")

        let rows = try #require(sidebar.recents.rows)
        // Synthesized canonical main chat for ivy should be included too.
        #expect(rows.contains(where: { $0.id == "agent:ivy:main" && $0.openClawMain == true }))
        // Subagent running state bubbled to parent tg-1 and subagent classified as background run.
        let tg = try #require(rows.first(where: { $0.id == "agent:otto:tg-1" }))
        #expect(tg.openClawSubagentsWorking == true)
        #expect(rows.first(where: { $0.id == "agent:otto:subagent:child1" })?.source == "subagent")
        // Coding metadata decoded cleanly.
        let coding = try #require(rows.first(where: { $0.id == "agent:otto:acp:fix-ws" }))
        #expect(coding.openClawZone == "coding")
        #expect(coding.openClawRepo == "api-server")
        #expect(coding.gitBranch == "fix/ws-backoff")
        #expect(coding.openClawNodeHost == "mac-mini")

        // Convert non-subagent rows into SessionSummary and feed SessionListPipeline.
        let summaries: [SessionSummary] = rows.filter { $0.source != "subagent" }.map { r in
            var s = SessionSummary(
                id: r.id, profile: r.profile, title: r.title ?? "", preview: r.preview,
                lastActive: r.lastActive.map { Date(timeIntervalSince1970: $0) },
                source: r.source, unread: r.unread == true, isRunning: r.isActive == true || r.openClawSubagentsWorking == true
            )
            s.pinned = r.pinned == true
            s.branch = r.gitBranch
            s.isMainChat = r.openClawMain == true
            s.openClawZone = r.openClawZone
            s.openClawGroupId = r.openClawGroupId
            s.openClawSnoozedUntil = r.openClawSnoozedUntil.map { Date(timeIntervalSince1970: $0) }
            s.openClawRepo = r.openClawRepo
            s.openClawNodeHost = r.openClawNodeHost
            return s
        }

        // Default (.zones, "Kind"): untitled Main Chat -> Pinned -> Work (one of "Your groups", a closed row) -> Messages
        // -> Groups -> Coding (closed) -> Snoozed (always there, closed, at the foot).
        // (The Telegram chat is the only plain side chat, and it is a chat with a person: Messages, not Side chats.)
        let groups = SessionListPipeline.groups(SessionListInput(
            live: summaries,
            openClaw: true,
            openClawGroups: sidebar.openClawGroups,
            now: now
        ))
        #expect(groups.map(\.id) == ["oc-main", "pinned", "oc-group-work", "oc-zone-messages", "oc-zone-groups", "oc-zone-coding", "oc-snoozed"])
        #expect(groups[2].collapsed == true)
        #expect(groups[2].total == 1)
        #expect(groups[6].title == "Snoozed")
        #expect(groups[6].collapsed == true)
        #expect(groups[6].total == 1)
        #expect(groups[0].title == "")
        #expect(!SessionListPipeline.folds(groups[0]))
        #expect(groups[1].title == "Pinned")
        #expect(groups[1].sessions.map(\.id) == ["agent:otto:hq-pin"])
        #expect(groups[2].title == "Work")
        #expect(groups[3].title == "Messages")
        #expect(groups[4].title == "Groups")
        #expect(groups[5].title == "Coding")
        #expect(groups[5].collapsed == true)
        #expect(groups[5].total == 1)

        // Opening Coding and Snoozed expands them cleanly; Snoozed stays last.
        let expanded = SessionListPipeline.groups(SessionListInput(
            live: summaries,
            openGroups: [SessionListPipeline.openClawCodingId, SessionListPipeline.openClawSnoozedId],
            openClaw: true,
            openClawGroups: sidebar.openClawGroups,
            now: now
        ))
        #expect(expanded.first(where: { $0.id == "oc-zone-coding" })?.collapsed == false)
        #expect(expanded.first(where: { $0.id == "oc-zone-coding" })?.sessions.count == 1)
        #expect(expanded.last?.id == "oc-snoozed")
        #expect(expanded.last?.sessions.map(\.id) == ["agent:otto:hq-snooze"])

        // Adaptive simplification: when only Main Chat + normal side sessions exist, Option A simplifies to just [oc-main, Sessions].
        let simple = summaries.filter { $0.id == "agent:otto:main" || $0.id == "agent:otto:hq-work" }.map { s -> SessionSummary in
            var copy = s
            copy.openClawGroupId = nil
            return copy
        }
        let simpleGroups = SessionListPipeline.groups(SessionListInput(live: simple, openClaw: true, now: now))
        #expect(simpleGroups.map(\.id) == ["oc-main", "oc-zone-other"])
        #expect(simpleGroups[0].title == "")
        #expect(simpleGroups[1].title == "Side chats")

        // Filter menu on OpenClaw exposes Kind/Sessions/Recent/Repo/Agent + Archived/Background Runs. Snoozed is
        // always a folded line in the list, so Show has no Snoozed row.
        let filterState = SessionFilterState(botCount: 2, openClaw: true, anyOpenClawRepo: true)
        let menuNodes = SessionFilterMenuModel.nodes(filterState)
        let allIDs = menuNodes.flatMap { [$0.id] + $0.children.flatMap { [$0.id] + $0.children.map(\.id) } }
        #expect(allIDs.contains("sessions.filter.ocgroup.zones"))
        #expect(allIDs.contains("sessions.filter.ocgroup.flat"))
        #expect(allIDs.contains("sessions.filter.ocgroup.recent"))
        #expect(allIDs.contains("sessions.filter.ocgroup.repo"))
        #expect(allIDs.contains("sessions.filter.ocgroup.agent"))
        #expect(!allIDs.contains("sessions.filter.snoozed"))
        #expect(allIDs.contains("sessions.filter.archived"))
        #expect(!allIDs.contains("sessions.filter.manage"))
        #expect(OpenClawChatsGrouping.zones.title == "Kind")
        // Manage Sessions… is the menu's last row once the sessions table is there to open.
        var managed = filterState
        managed.manageSessions = true
        let last = try #require(SessionFilterMenuModel.nodes(managed).last)
        #expect(([last.id] + last.children.map(\.id)).contains("sessions.filter.manage"))
        #expect(SessionFilterMenuModel.manageSessionsTitle == "Manage Sessions…")
    }

    /// A chat for the list tests: `minutes` before `now`.
    private func chat(_ id: String, _ title: String, minutes: Double, now: Date, zone: String? = nil, group: String? = nil,
                      pinned: Bool = false, main: Bool = false, snoozed: Bool = false, archived: Bool = false) -> SessionSummary {
        var s = SessionSummary(id: id, profile: "otto", title: title, preview: nil,
                               lastActive: now.addingTimeInterval(-minutes * 60), source: "desktop", unread: false, isRunning: false)
        s.openClawZone = zone
        s.openClawGroupId = group
        s.pinned = pinned
        s.isMainChat = main
        s.archived = archived
        if snoozed { s.openClawSnoozedUntil = now.addingTimeInterval(3600) }
        return s
    }

    @Test("Chats list order: Main, Pinned, Your groups, Side chats, Messages, Groups, Coding, Snoozed, then the automations line")
    func openClawChatsOrder() throws {
        let now = Date(timeIntervalSince1970: 1_774_001_000)
        let live = [
            chat("agent:otto:acp:lint", "Lint pass", minutes: 1, now: now, zone: "coding"),
            chat("agent:otto:later", "Later", minutes: 2, now: now, snoozed: true),
            chat("agent:otto:room", "Design room", minutes: 3, now: now, zone: "groups"),
            chat("agent:otto:dm", "Ivy", minutes: 4, now: now, zone: "messages"),
            chat("agent:otto:side", "Draft the notes", minutes: 5, now: now),
            chat("agent:otto:addon-1", "Add-on check", minutes: 6, now: now, group: "addon"),
            chat("agent:otto:addon-2", "Add-on notes", minutes: 7, now: now, group: "addon", pinned: true),
            chat("agent:otto:site", "Site copy", minutes: 8, now: now, group: "site"),
            chat("agent:otto:main", "", minutes: 9, now: now, main: true),
        ]
        let runs = [
            chat("agent:otto:cron:a", "Morning brief", minutes: 30, now: now),
            chat("agent:otto:cron:b", "Backup", minutes: 10, now: now),
            chat("agent:otto:cron:c", "Digest", minutes: 20, now: now),
        ]
        let own = [
            OpenClawCustomGroup(id: "addon", name: "Add-on", order: 0, defaultDirectory: "/Users/me/addon", defaultCheckoutMode: nil),
            OpenClawCustomGroup(id: "site", name: "Site", order: 1, defaultDirectory: nil, defaultCheckoutMode: nil),
        ]
        let groups = SessionListPipeline.groups(SessionListInput(live: live, openClaw: true, openClawGroups: own, automations: runs, now: now))
        #expect(groups.map(\.id) == ["oc-main", "pinned", "oc-group-addon", "oc-group-site", "oc-zone-other", "oc-zone-messages",
                                     "oc-zone-groups", "oc-zone-coding", "oc-snoozed", "oc-automations"])
        #expect(groups.map(\.title) == ["", "Pinned", "Add-on", "Site", "Side chats", "Messages", "Groups", "Coding", "Snoozed",
                                        "3 automation sessions"])
        // A group is a closed one-line row counting its chats, its pinned one too (which is in Pinned as well).
        let addon = groups[2]
        #expect(addon.collapsed && addon.sessions.isEmpty && addon.total == 2)
        #expect(groups[1].sessions.map(\.id) == ["agent:otto:addon-2"])
        #expect(SessionListPipeline.isCard(addon.id) && !SessionListPipeline.isProject(addon.id))
        // Side chats, Messages and Groups are open; Coding, Snoozed and the automations line start closed.
        #expect(groups[4...6].allSatisfy { !$0.collapsed })
        #expect(groups[7...9].allSatisfy { $0.collapsed && $0.sessions.isEmpty && SessionListPipeline.folds($0) })
        #expect(groups[8].total == 1)

        // The automations line: one quiet fold, newest run first once it is open.
        let line = groups[9]
        #expect(line.total == 3)
        #expect(line.newest == now.addingTimeInterval(-600))
        let open = SessionListPipeline.groups(SessionListInput(
            live: live, openGroups: [SessionListPipeline.openClawAutomationsId, "oc-group-addon", SessionListPipeline.openClawSnoozedId],
            openClaw: true, openClawGroups: own, automations: runs, now: now))
        #expect(open.last?.sessions.map(\.id) == ["agent:otto:cron:b", "agent:otto:cron:c", "agent:otto:cron:a"])
        #expect(open[2].sessions.map(\.id) == ["agent:otto:addon-1", "agent:otto:addon-2"])
        #expect(open[8].sessions.map(\.id) == ["agent:otto:later"])
        #expect(SessionListPipeline.automationWords(1) == "1 automation session")
        // Job runs alone still list (a gateway with nothing else); a Hermes gateway never gets the line.
        #expect(SessionListPipeline.groups(SessionListInput(openClaw: true, automations: runs, now: now)).map(\.id) == ["oc-automations"])
        #expect(!SessionListPipeline.groups(SessionListInput(live: live, automations: runs, now: now)).contains { $0.id == "oc-automations" })

        // "Your groups" closed: the groups draw as one closed header counting them.
        let shut = SessionListPipeline.groups(SessionListInput(
            live: live, collapsedGroups: [SessionListPipeline.openClawYourGroupsId], openClaw: true, openClawGroups: own, now: now))
        #expect(shut.map(\.id) == ["oc-main", "pinned", "oc-your-groups", "oc-zone-other", "oc-zone-messages", "oc-zone-groups",
                                   "oc-zone-coding", "oc-snoozed"])
        #expect(shut[2].title == "Your groups" && shut[2].total == 2 && shut[2].collapsed)

        // Needs You lifts above Main / Pinned / zones with zero duplication below.
        var asks = chat("agent:otto:asks", "Approve deploy", minutes: 4, now: now)
        asks.status = .needsInput
        let withNeeds = SessionListPipeline.groups(SessionListInput(live: live + [asks], openClaw: true, openClawGroups: own, now: now))
        #expect(withNeeds.first?.id == SessionListPipeline.triageNeedsId)
        #expect(withNeeds.first?.sessions.map(\.id) == ["agent:otto:asks"])
        #expect(withNeeds.dropFirst().flatMap(\.sessions).allSatisfy { $0.id != "agent:otto:asks" })
    }

    @Test("Archived side lists the archived chats alone; a snoozed chat is in no status run")
    func openClawArchivedPool() throws {
        let now = Date(timeIntervalSince1970: 1_774_001_000)
        let live = [
            chat("agent:otto:main", "", minutes: 9, now: now, main: true),
            chat("agent:otto:side", "Draft the notes", minutes: 5, now: now),
            chat("agent:otto:later", "Later", minutes: 2, now: now, snoozed: true),
        ]
        let archived = [
            chat("agent:otto:old-1", "Old plan", minutes: 90, now: now, archived: true),
            chat("agent:otto:old-2", "Older plan", minutes: 60, now: now, group: "addon", archived: true),
        ]
        let own = [OpenClawCustomGroup(id: "addon", name: "Add-on", order: 0, defaultDirectory: nil, defaultCheckoutMode: nil)]
        let runs = [chat("agent:otto:cron:a", "Morning brief", minutes: 30, now: now)]
        let side = SessionListPipeline.groups(SessionListInput(
            live: live, archived: archived, statusChip: .done, openClaw: true, openClawGroups: own, automations: runs, now: now))
        #expect(side.map(\.id) == [SessionListPipeline.chipId])
        #expect(side.first?.sessions.map(\.id) == ["agent:otto:old-2", "agent:otto:old-1"])
        // Nothing archived: the archived side is empty (no live chat leaks in).
        #expect(SessionListPipeline.groups(SessionListInput(live: live, statusChip: .done, openClaw: true, now: now)).isEmpty)
        // The active side has none of them, and keeps the snoozed chat in its folded line.
        let active = SessionListPipeline.groups(SessionListInput(live: live, archived: archived, openClaw: true, openClawGroups: own, now: now))
        #expect(active.map(\.id) == ["oc-main", "oc-zone-other", "oc-snoozed"])
        #expect(!active.flatMap(\.sessions).contains { $0.archived })
        // A snoozed unread chat is in no pill's list, so the New pill does not count it either.
        var waiting = chat("agent:otto:wait", "Wait", minutes: 1, now: now, snoozed: true)
        waiting.unread = true
        #expect(SessionListPipeline.chipCounts(SessionListInput(live: [waiting], openClaw: true, now: now))[.new] == nil)
        waiting.openClawSnoozedUntil = nil
        #expect(SessionListPipeline.chipCounts(SessionListInput(live: [waiting], openClaw: true, now: now))[.new] == 1)
    }

    @Test("Main chat counts its helpers, side chats know where they came from, people chats go to Messages by name")
    func openClawMainAndSideChats() throws {
        let sessions: JSONValue = [
            "sessions": [
                ["key": "agent:otto:main", "agentId": "otto", "updatedAt": 1_774_000_900_000],
                ["key": "agent:otto:subagent:a", "agentId": "otto", "spawnedBy": "agent:otto:main", "isRunning": true, "updatedAt": 1_774_000_950_000],
                ["key": "agent:otto:subagent:b", "agentId": "otto", "parentSessionKey": "agent:otto:main", "running": true, "updatedAt": 1_774_000_960_000],
                ["key": "agent:otto:subagent:c", "agentId": "otto", "spawnedBy": "agent:otto:main", "isRunning": false, "updatedAt": 1_774_000_970_000],
                ["key": "agent:otto:hq-side", "agentId": "otto", "label": "Trip ideas", "parentSessionKey": "agent:otto:main", "updatedAt": 1_774_000_800_000],
                ["key": "agent:otto:hq-fork", "agentId": "otto", "label": "Trip ideas (fork)", "forkedFrom": "agent:otto:hq-side", "updatedAt": 1_774_000_700_000],
                ["key": "agent:otto:telegram:direct:5550100", "agentId": "otto", "channel": "telegram",
                 "derivedTitle": "hey are you there", "displayName": "Alex Rivera (@alexr) id:5550100", "updatedAt": 1_774_000_600_000],
                ["key": "agent:otto:hq-busy", "agentId": "otto", "label": "Busy", "hasActiveRun": true, "kind": "direct", "updatedAt": 1_774_000_400_000],
                ["key": "agent:otto:hq-web", "agentId": "otto", "channel": "webchat", "label": "Notes", "updatedAt": 1_774_000_500_000],
            ],
        ]
        let sidebar = try SidebarPayload.decode(OpenClawTranslation.sidebarPayload(sessionsPayload: sessions, defaultAgentId: "otto"))
        let rows = try #require(sidebar.recents.rows)
        let main = try #require(rows.first { $0.id == "agent:otto:main" })
        #expect(main.openClawSubagentsWorking == true)
        #expect(main.openClawHelpersWorking == 2)
        #expect(rows.first { $0.id == "agent:otto:hq-side" }?.parentSessionId == "agent:otto:main")
        #expect(rows.first { $0.id == "agent:otto:hq-fork" }?.parentSessionId == "agent:otto:hq-side")
        let person = try #require(rows.first { $0.id == "agent:otto:telegram:direct:5550100" })
        #expect(person.title == "Alex Rivera")
        #expect(person.openClawZone == "messages")
        #expect(person.source == "telegram")
        #expect(rows.first { $0.id == "agent:otto:hq-web" }?.openClawZone == "other")
        // OpenClaw 2026.10 says `hasActiveRun`; `kind: "direct"` alone is an ordinary side chat, not Messages.
        let busy = try #require(rows.first { $0.id == "agent:otto:hq-busy" })
        #expect(busy.isActive == true)
        #expect(busy.openClawZone == "other")
        #expect(OpenClawTranslation.tidyPersonName("Sam (@sam) id:42") == "Sam")
        #expect(OpenClawTranslation.tidyPersonName("id:42") == "id:42")
    }

    @Test("A snooze that ended brings its chat back unread once; opening it clears the dot for good")
    func openClawSnoozeWake() throws {
        let now = 1_774_001_000.0
        var past = SidebarSessionRow(id: "agent:otto:later", profile: "otto", title: "Later")
        past.openClawSnoozedUntil = now - 60
        past.messageCount = 4
        var future = SidebarSessionRow(id: "agent:otto:tomorrow", profile: "otto", title: "Tomorrow")
        future.openClawSnoozedUntil = now + 3600
        var state = SessionUnreadState()
        state.observe([past, future])
        #expect(!state.isUnread(past))
        let woke1 = state.wakeSnoozed([past, future], now: now)
        #expect(woke1)
        #expect(state.isUnread(past))
        #expect(!state.isUnread(future))
        // Once per snooze: a second read changes nothing, and opening the chat keeps it read.
        let woke2 = state.wakeSnoozed([past, future], now: now + 5)
        #expect(!woke2)
        state.opened(past, clearServerLocally: false)
        #expect(!state.isUnread(past))
        let woke3 = state.wakeSnoozed([past, future], now: now + 10)
        #expect(!woke3)
        #expect(!state.isUnread(past))
        // Snoozed again later: that new snooze wakes it once more.
        past.openClawSnoozedUntil = now + 20
        state.wakeSnoozed([past, future], now: now + 15)
        #expect(!state.isUnread(past))
        let woke4 = state.wakeSnoozed([past, future], now: now + 30)
        #expect(woke4)
        #expect(state.isUnread(past))
    }

    @Test("Stale build-1578 cache with pinned Main chat never renders under Pinned; sessions.list uses archived:true and never includeArchived")
    @MainActor
    func staleCacheAndSessionsListParams() throws {
        // 1. OpenClaw SessionsListParamsSchema has additionalProperties: false; archived filter is `archived`, never `includeArchived`.
        let normalParams = OpenClawGatewayClient.sessionsListParams(tier: 0, archivedOnly: false)
        #expect(normalParams["includeArchived"] == nil)
        #expect(normalParams["archived"] == nil)
        #expect(normalParams["includeLastMessage"]?.bool == true)
        #expect(normalParams["includeDerivedTitles"]?.bool == true)
        let archivedParams = OpenClawGatewayClient.sessionsListParams(tier: 0, archivedOnly: true)
        #expect(archivedParams["includeArchived"] == nil)
        #expect(archivedParams["archived"]?.bool == true)
        // Tier 2 keeps previews without rowMode; tier 3 falls back to compact params guaranteed on all OpenClaw gateways.
        let noRowModeParams = OpenClawGatewayClient.sessionsListParams(tier: 2, archivedOnly: false)
        #expect(noRowModeParams["rowMode"] == nil)
        #expect(noRowModeParams["includeLastMessage"]?.bool == true)
        let fallbackParams = OpenClawGatewayClient.sessionsListParams(tier: 3, archivedOnly: false)
        #expect(fallbackParams["rowMode"]?.string == "compact")
        #expect(fallbackParams["includeGlobal"] == nil)

        // 2. Custom defaults.mainKey, shorthand "main" dedup, lastAssistantMessage preview, and pinned:true on Main chat.
        let customPayload: JSONValue = [
            "defaults": ["mainKey": "primary"],
            "sessions": [
                [
                    "key": "agent:otto:primary",
                    "agentId": "otto",
                    "pinned": true,
                    "lastAssistantMessage": ["text": "Ready when you are."],
                    "updatedAt": 1_774_000_900_000,
                ],
            ],
        ]
        let translated = try SidebarPayload.decode(OpenClawTranslation.sidebarPayload(
            sessionsPayload: customPayload,
            defaultAgentId: "otto",
            synthesizedMainAgentIds: ["otto"]
        ))
        #expect(translated.recents.rows?.count == 1)
        let mainRow = try #require(translated.recents.rows?.first)
        #expect(mainRow.openClawMain == true)
        #expect(mainRow.pinned == false)
        #expect(mainRow.preview == "Ready when you are.")

        // Shorthand "main" key must not produce a duplicate synthesized agent:main:main row.
        let shorthandPayload: JSONValue = [
            "sessions": [
                ["key": "main", "agentId": "main", "pinned": true, "updatedAt": 1_774_000_900_000],
            ],
        ]
        let shorthandTranslated = try SidebarPayload.decode(OpenClawTranslation.sidebarPayload(
            sessionsPayload: shorthandPayload,
            defaultAgentId: "main",
            synthesizedMainAgentIds: ["main"]
        ))
        #expect(shorthandTranslated.recents.rows?.count == 1)
        #expect(shorthandTranslated.recents.rows?.first?.openClawMain == true)
        #expect(shorthandTranslated.recents.rows?.first?.pinned == false)

        // 3. Stale build-1578 disk cache (pinned: true, openClawMain: nil, title: "Main chat") + stale device.pins loads into oc-main, NEVER Pinned.
        let account = GatewayAccount(
            id: "oc-stale-cache-\(UUID().uuidString.prefix(6))",
            baseURL: URL(string: "https://example.com")!,
            kind: .openclaw,
            username: nil,
            label: "Stale Cache OpenClaw"
        )
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oc-stale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let staleMain = SidebarSessionRow(id: "agent:otto:main", profile: "otto", title: "Main chat", preview: "Hi", source: "desktop", lastActive: 1_774_000_900, pinned: true, unread: false, hidden: false)
        let staleSide = SidebarSessionRow(id: "agent:otto:hq-1", profile: "otto", title: "Side thread", preview: "Hey", source: "desktop", lastActive: 1_774_000_800, pinned: false, unread: false, hidden: false)
        let cacheURL = RosterDisk.url(dir, RosterDisk.sessionsKind, account)
        try JSONEncoder().encode(SessionsCacheFile(at: 1_774_000_900_000, recents: [staleMain, staleSide], cron: [], messaging: [])).write(to: cacheURL)
        var staleState = SessionsDeviceState()
        staleState.pins["otto\u{0}agent:otto:main"] = true
        let stateURL = RosterDisk.url(dir, RosterDisk.sessionStateKind, account)
        try JSONEncoder().encode(staleState).write(to: stateURL)

        let fakeClient = PagesFakeClient { _ in .object([:]) }
        let store = SessionStore(client: fakeClient, account: account, cacheDirectory: dir, autoStart: false)
        let groups = store.listGroups(order: ["otto"], botNames: ["otto": "Otto"])
        #expect(groups.map(\.id) == ["oc-main", "oc-zone-other"])
        #expect(!groups.contains(where: { $0.id == "pinned" }))
        #expect(groups[0].title == "")
        #expect(groups[0].sessions.first?.isMainChat == true)
        #expect(groups[0].sessions.first?.pinned == false)
    }

    @Test("chat.history translates text, thinking, toolCall, and toolResult blocks cleanly for HistoryAPI")
    func translateHistory() throws {
        let payload: JSONValue = [
            "messages": [
                ["role": "user", "content": "Run tests", "timestamp": 1_774_000_001_000],
                [
                    "role": "assistant",
                    "content": [
                        ["type": "thinking", "thinking": "Checking test suite"],
                        ["type": "toolCall", "id": "tc-1", "name": "exec", "arguments": ["command": "swift test"]],
                        ["type": "text", "text": "All tests passed."],
                    ],
                    "timestamp": 1_774_000_002_000,
                ],
                ["role": "toolResult", "toolCallId": "tc-1", "toolName": "exec", "content": "OK", "timestamp": 1_774_000_003_000],
            ],
            "hasMore": false,
        ]
        let pageJSON = OpenClawTranslation.historyPage(
            sessionKey: "agent:otto:main",
            profile: "otto",
            payload: payload,
            requestedLimit: 50,
            requestedOffset: 0
        )
        let data = try pageJSON.encoded()
        let page = try HistoryAPI.decodePage(data, request: HistoryRequest(storedSessionId: "agent:otto:main", profile: "otto", limit: 50))
        #expect(page.rows.count == 3)
        #expect(page.rows[0]["role"]?.string == "user")
        #expect(page.rows[1]["role"]?.string == "assistant")
        #expect(page.rows[1]["reasoning"]?.string == "Checking test suite")
        #expect(page.rows[1]["tool_calls"]?.array?.count == 1)
        #expect(page.rows[2]["role"]?.string == "tool")
        #expect(page.rows[2]["tool_call_id"]?.string == "tc-1")
        #expect(page.possiblyTruncated == false)
    }

    @Test("Exec approval request & decision mapping")
    func translateExecApproval() throws {
        let eventPayload: JSONValue = [
            "id": "appr-7",
            "sessionKey": "agent:otto:main",
            "request": [
                "command": "rm -rf build",
                "cwd": "/Users/me/app",
                "description": "Remove build folder",
            ],
            "expiresAtMs": 1_774_000_999_000,
        ]
        let mapped = try #require(OpenClawTranslation.pendingApprovalRow(from: eventPayload))
        #expect(mapped.sessionKey == "agent:otto:main")
        #expect(mapped.requestId == "appr-7")
        #expect(mapped.row["command"]?.string == "rm -rf build")
        #expect(mapped.row["path"]?.string == "/Users/me/app")
        #expect(mapped.row["expires_at"]?.double == 1_774_000_999)

        #expect(OpenClawTranslation.openClawApprovalDecision(from: "once") == "allow-once")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "session") == "allow-once")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "always") == "allow-always")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "deny") == "deny")
    }

    // MARK: - Live fixture end-to-end test (runs when HQN_OPENCLAW_PORT is set)

    @Test("Live OpenClaw fixture round-trip: handshake, roster, sidebar, history, streaming turn, and approval")
    func liveFixtureRoundTrip() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_PORT"],
              let port = Int(portStr) else {
            return // skipped unless fixture is running
        }
        let token = ProcessInfo.processInfo.environment["HQN_OPENCLAW_TOKEN"] ?? "demo-token-123"
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))

        // 1. Probe detects OpenClaw
        let isOC = await OpenClawProbe.isOpenClaw(base: base)
        #expect(isOC)

        // 2. Verify handshake
        let creds = OpenClawCredentials(
            token: token,
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )
        let hello = try await OpenClawConnection.verifyHandshake(base: base, credentials: creds)
        #expect(!hello.serverVersion.isEmpty)
        #expect(hello.deviceToken != nil)

        // 3. Connect client and exercise core HQ calls
        let stored = StoredAccount(
            url: base.absoluteString,
            username: StoredAccount.openClawUsername,
            label: "Fixture Claw",
            engine: .openclaw,
            openclaw: creds
        )
        let client = OpenClawGatewayClient(stored: stored, vault: AccountVault(service: "test.openclaw.\(UUID().uuidString)", signedOutKey: "test.openclaw.signedOut.\(UUID().uuidString)"))
        defer { client.shutdown() }

        let profilesJSON = try await client.call("profiles.list", .object([:]), timeout: .seconds(10))
        let roster = try RosterSnapshot.decode(profilesJSON)
        #expect(roster.profiles.contains { $0.name == "otto" })

        let sidebarData = try await client.rest("GET", "/api/profiles/sessions/sidebar", query: [], body: nil)
        let sidebar = try SidebarPayload.decode(try JSONValue.parse(sidebarData))
        #expect((sidebar.recents.rows?.count ?? 0) >= 1)

        let historyData = try await client.rest("GET", "/api/sessions/agent%3Aotto%3Amain/messages", query: [URLQueryItem(name: "limit", value: "20")], body: nil)
        let page = try HistoryAPI.decodePage(historyData, request: HistoryRequest(storedSessionId: "agent:otto:main", limit: 20))
        #expect(page.rows.count == 3)

        // 4. Stream a turn with tool call + approval
        let stream = client.events()
        let collector = Task<[String], Never> {
            var seen: [String] = []
            for await ev in stream {
                if ev.sessionId == "agent:otto:main" {
                    seen.append(ev.type)
                    if ev.type == "approval.request" {
                        _ = try? await client.call("approval.respond", .object(["request_id": .string("appr-1"), "choice": .string("once")]), timeout: .seconds(5))
                    }
                    if ev.type == "message.complete" { break }
                }
            }
            return seen
        }

        let submitParams: JSONValue = [
            "session_id": "agent:otto:main",
            "profile": "otto",
            "text": "APPROVE_ME hello",
        ]
        _ = try await client.call("prompt.submit", submitParams, timeout: .seconds(10))

        let seenTypes = await collector.value
        #expect(seenTypes.contains("approval.request"))
        #expect(seenTypes.contains("tool.start"))
        #expect(seenTypes.contains("tool.complete"))
        #expect(seenTypes.contains("message.delta"))
        #expect(seenTypes.contains("message.complete"))
    }

    @Test("Read-only live OpenClaw gateway smoke test (runs when HQN_OPENCLAW_LIVE_PORT is set)")
    func liveReadOnlySmokeTest() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_LIVE_PORT"],
              let port = Int(portStr),
              let token = ProcessInfo.processInfo.environment["HQN_OPENCLAW_LIVE_TOKEN"], !token.isEmpty else {
            return
        }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        #expect(await OpenClawProbe.isOpenClaw(base: base))

        let creds = OpenClawCredentials(
            token: token,
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: OpenClawDeviceIdentity.defaultClientId()
        )
        let hello = try await OpenClawConnection.verifyHandshake(base: base, credentials: creds)
        #expect(!hello.serverVersion.isEmpty)

        var savedCreds = creds
        if let dt = hello.deviceToken, !dt.isEmpty { savedCreds.deviceToken = dt }
        let stored = StoredAccount(
            url: base.absoluteString,
            username: StoredAccount.openClawUsername,
            label: "Smoke Claw",
            engine: .openclaw,
            openclaw: savedCreds
        )
        let client = OpenClawGatewayClient(
            stored: stored,
            vault: AccountVault(service: "test.openclaw.smoke.\(UUID().uuidString)",
                                signedOutKey: "test.openclaw.smoke.so.\(UUID().uuidString)")
        )
        defer { client.shutdown() }

        let profilesJSON = try await client.call("profiles.list", .object([:]), timeout: .seconds(15))
        let roster = try RosterSnapshot.decode(profilesJSON)
        #expect(!roster.profiles.isEmpty)

        let sidebarData = try await client.rest("GET", "/api/profiles/sessions/sidebar", query: [], body: nil)
        let sidebar = try SidebarPayload.decode(try JSONValue.parse(sidebarData))
        #expect(sidebar.recents.rows != nil)
    }

    @Test("Live OpenClaw challenge + v4 schema compatibility check (no secrets, runs when HQN_OPENCLAW_CHALLENGE_PORT is set)")
    func liveChallengeCompatibility() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_CHALLENGE_PORT"],
              let port = Int(portStr) else {
            return
        }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        #expect(await OpenClawProbe.isOpenClaw(base: base))

        // Send a deliberately invalid token: a real OpenClaw 2026.10.2 gateway must send connect.challenge,
        // accept our Protocol v4 connect schema + Ed25519 device block, and reject specifically on auth.
        let creds = OpenClawCredentials(
            token: "intentionally-invalid-probe-token",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: OpenClawDeviceIdentity.defaultClientId()
        )
        do {
            _ = try await OpenClawConnection.verifyHandshake(base: base, credentials: creds)
            Issue.record("expected auth rejection for deliberately invalid token")
        } catch let failure as GatewayFailure {
            #expect(failure == .authRejected || failure == .rateLimited)
        }
    }

    @Test("OpenClawSetupCode parses base64url /pair qr payloads, copied messages, deep links, and rejects insecure public ws://")
    func setupCodeParsing() throws {
        // 1. Base64url JSON setup code from `openclaw qr` / `/pair qr`
        let json = #"{"url":"wss://claw.tail1234.ts.net","bootstrapToken":"boot-xyz-99"}"#
        let b64url = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let parsed = try OpenClawSetupCode.parse(b64url).get()
        #expect(parsed.host == "claw.tail1234.ts.net")
        #expect(parsed.port == 443)
        #expect(parsed.tls == true)
        #expect(parsed.bootstrapToken == "boot-xyz-99")
        #expect(parsed.addressString == "wss://claw.tail1234.ts.net")

        // 2. Copied chat message containing an embedded setup code
        let chatMsg = "Pair your device with OpenClaw.\nSetup code: `\(b64url)`\nExpires in 10m."
        let fromMsg = try OpenClawSetupCode.parse(chatMsg).get()
        #expect(fromMsg == parsed)
        #expect(OpenClawSetupCode.parseStructured(chatMsg) == parsed)

        // 3. openclaw://gateway?... deep link
        let dl = try OpenClawSetupCode.parse("openclaw://gateway?host=claw.example.com&port=18789&tls=1&token=tok-1").get()
        #expect(dl.host == "claw.example.com")
        #expect(dl.port == 18789)
        #expect(dl.tls == true)
        #expect(dl.token == "tok-1")

        // 4. Local loopback & private LAN ws:// allowed; public ws:// rejected
        let local = try OpenClawSetupCode.parse("ws://127.0.0.1:18789").get()
        #expect(local.host == "127.0.0.1" && local.port == 18789 && local.tls == false)
        let lan = try OpenClawSetupCode.parse("ws://192.168.1.42:18789").get()
        #expect(lan.host == "192.168.1.42" && lan.tls == false)
        #expect(OpenClawSetupCode.parse("ws://public.example.com:18789") == .failure(.insecureWebSocketURL))

        // 5. QR image decoding via CoreImage round-trip
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(b64url.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let scaled = try #require(filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
        let ctx = CIContext()
        let cgImage = try #require(ctx.createCGImage(scaled, from: scaled.extent))
        let png = try #require(UIImage(cgImage: cgImage).pngData())
        let fromQR = try OpenClawSetupCode.decodeImage(png).get()
        #expect(fromQR == parsed)
    }

    @Test("OpenClawFrame sends bootstrapToken in auth and signs it in v3 device payload; extracts deviceTokens")
    func bootstrapTokenWireFormat() throws {
        let key = OpenClawDeviceIdentity.generatePrivateKey()
        let identity = try OpenClawDeviceIdentity(privateKeyData: key)
        let creds = OpenClawCredentials(
            bootstrapToken: "boot-single-use",
            devicePrivateKey: key,
            clientId: "openclaw-ios"
        )
        let params = try OpenClawFrame.connectParams(
            credentials: creds,
            nonce: "nonce-boot",
            challengeTs: 1_760_000_000_123,
            appVersion: "1.0.7",
            platform: "ios",
            deviceFamily: "iPhone"
        )
        #expect(params["auth"]?["bootstrapToken"]?.string == "boot-single-use")
        #expect(params["auth"]?["token"] == nil)

        // Verify signature covers bootstrapToken as signatureToken
        let expectedPayload = identity.buildAuthPayloadV3(
            clientId: "openclaw-ios",
            clientMode: "ui",
            role: "operator",
            scopes: OpenClawFrame.defaultScopes,
            signedAtMs: 1_760_000_000_123,
            token: "boot-single-use",
            nonce: "nonce-boot",
            platform: "ios",
            deviceFamily: "iPhone"
        )
        let sigB64 = try #require(params["device"]?["signature"]?.string)
        var padded = sigB64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded.append("=") }
        let sigData = try #require(Data(base64Encoded: padded))
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: identity.publicKeyData)
        #expect(pub.isValidSignature(sigData, for: Data(expectedPayload.utf8)))

        // Extract operator token from deviceTokens handoff array
        let hello = JSONValue.object([
            "auth": .object([
                "deviceTokens": .array([
                    .object(["role": .string("node"), "deviceToken": .string("dt-node")]),
                    .object(["role": .string("operator"), "deviceToken": .string("dt-operator-123")]),
                ])
            ])
        ])
        #expect(OpenClawFrame.extractDeviceToken(from: hello) == "dt-operator-123")

        // Classify expired bootstrap token failure
        let err = OpenClawErrorPayload(
            code: "UNAUTHORIZED",
            message: "bootstrap token expired",
            details: .object(["code": .string("AUTH_BOOTSTRAP_TOKEN_INVALID")])
        )
        #expect(err.toGatewayFailure() == .bootstrapTokenInvalid)
    }

    @Test("Live OpenClaw fixture bootstrapToken handshake exchanges for permanent operator deviceToken")
    func liveFixtureBootstrapTokenHandoff() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_FIXTURE_PORT"],
              let port = Int(portStr) else {
            return
        }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let key = OpenClawDeviceIdentity.generatePrivateKey()

        // Valid bootstrap token succeeds and returns operator deviceToken from deviceTokens[]
        let bootCreds = OpenClawCredentials(
            bootstrapToken: "demo-bootstrap-456",
            devicePrivateKey: key,
            clientId: "openclaw-ios"
        )
        let hello = try await OpenClawConnection.verifyHandshake(base: base, credentials: bootCreds)
        let issuedToken = try #require(hello.deviceToken)
        #expect(issuedToken.hasPrefix("dt-"))

        // Reconnect using only the issued deviceToken (no bootstrapToken)
        let deviceCreds = OpenClawCredentials(
            deviceToken: issuedToken,
            devicePrivateKey: key,
            clientId: "openclaw-ios"
        )
        let hello2 = try await OpenClawConnection.verifyHandshake(base: base, credentials: deviceCreds)
        #expect(!hello2.serverVersion.isEmpty)

        // Invalid bootstrap token maps to .bootstrapTokenInvalid
        let badCreds = OpenClawCredentials(
            bootstrapToken: "expired-bootstrap-token",
            devicePrivateKey: key,
            clientId: "openclaw-ios"
        )
        do {
            _ = try await OpenClawConnection.verifyHandshake(base: base, credentials: badCreds)
            Issue.record("expected bootstrapTokenInvalid")
        } catch let failure as GatewayFailure {
            #expect(failure == .bootstrapTokenInvalid)
        }
    }
}
