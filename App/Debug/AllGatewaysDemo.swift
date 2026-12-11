// [all-gateways] DEBUG demo harness (`-HQDemoAllGateways`): runs the REAL `AppModel`, `MultiGatewayPool`,
// `BotsViewController`, `MacSidebar`, `MacWorkspaceBar`, `GatewayTitleSwitcher`, `MacOpenQuickly`, and
// `NotificationHub` against 3 in-memory stand-in gateways (Mac Studio, sleeping Cloud, OpenClaw Lab) without
// touching Keychain or real accounts. Optional `-HQDemoAllGatewaysSnap <dir>` saves live window PNGs and exits.

#if DEBUG
import Foundation
import Synchronization
import UIKit

@MainActor enum AllGatewaysDemo {
    /// Holds the active demo `AppModel` for the lifetime of the launch.
    private static var activeModel: AppModel?

    static func install(in window: UIWindow) -> MainTabController {
        let vault = AccountVault(
            service: "hqn.demo.allgateways.\(UUID().uuidString)",
            signedOutKey: "hqn.demo.allgateways.signedOut.\(UUID().uuidString)"
        )
        let store = AccountStore(vault: vault)

        let studioStored = StoredAccount(
            url: "https://studio.example.com",
            username: "demo",
            cookies: [SavedCookie(name: "session", value: "demo-studio", domain: "studio.example.com", secure: true)],
            label: "Mac Studio",
            engine: .hermes
        )
        let homeStored = StoredAccount(
            url: "https://home.example.com",
            username: "demo",
            cookies: [SavedCookie(name: "session", value: "demo-home", domain: "home.example.com", secure: true)],
            label: "Home Server",
            engine: .hermes
        )
        let cloudStored = StoredAccount(
            url: "https://demo.agents.nousresearch.com",
            username: "demo",
            cookies: [SavedCookie(name: "session", value: "demo-cloud", domain: "demo.agents.nousresearch.com", secure: true)],
            label: "Cloud",
            engine: .hermes
        )
        var openClawStored = StoredAccount(
            url: "https://lab.example.com",
            username: "demo",
            cookies: nil,
            label: "OpenClaw Lab",
            engine: .openclaw
        )
        openClawStored.openclaw = OpenClawCredentials(
            token: "demo-openclaw",
            devicePrivateKey: Data(repeating: 1, count: 32),
            clientId: "openclaw-demo"
        )

        try? store.save(studioStored)
        try? store.save(homeStored)
        try? store.save(cloudStored)
        try? store.save(openClawStored)

        let studioAccount = studioStored.gatewayAccount!
        let homeAccount = homeStored.gatewayAccount!
        let cloudAccount = cloudStored.gatewayAccount!
        _ = try? store.select(studioAccount)

        // Reset clean demo ordering & fold state and turn All Gateways Together ON (Hermes gateways only).
        GatewayGroupPrefs.order = [studioAccount.id, cloudAccount.id, homeAccount.id]
        for id in [studioAccount.id, cloudAccount.id, homeAccount.id] {
            GatewayGroupPrefs.setCollapsed(id, false)
        }
        AllGatewaysMode.isOn = true

        // Mark the Cloud gateway as sleeping so we demonstrate the no-auto-wake guardrail with cached bots.
        CloudSleepTracker.shared.reset()
        CloudSleepTracker.shared.markSleeping(cloudAccount.baseURL)

        let now = Date().timeIntervalSince1970
        let fixtures: [String: DemoGatewayFixture] = [
            studioAccount.id: DemoGatewayFixture(
                account: studioAccount,
                profiles: [
                    makeProfile(
                        name: "default", displayName: "Hermes", role: "General assistant",
                        pinned: true, sessionId: "studio-default-s1",
                        preview: "Ready when you are — all 3 gateways are visible together.",
                        lastActive: now - 45, messageCount: 4
                    ),
                    makeProfile(
                        name: "otto", displayName: "Otto", role: "Code & ops",
                        pinned: true, sessionId: "studio-otto-s1",
                        preview: "Unit tests passed (50/50) on Mac Catalyst & iOS.",
                        lastActive: now - 180, messageCount: 6
                    ),
                    makeProfile(
                        name: "herald", displayName: "Herald", role: "Docs & release notes",
                        pinned: false, sessionId: "studio-herald-s1",
                        preview: "Drafted the release checklist for this build.",
                        lastActive: now - 900, messageCount: 2
                    ),
                ],
                activeProfiles: ["otto"],
                transcripts: [
                    "studio-default-s1": [
                        ("user", "Show me how All Gateways Together works."),
                        ("assistant", "Mac Studio is focused as Primary. Cloud stays sleeping until you tap Wake or open one of its bots, and OpenClaw Lab stays live in MultiGatewayPool."),
                    ],
                    "studio-otto-s1": [
                        ("user", "Run the multi-gateway unit test suite."),
                        ("assistant", "All 50 tests across Milestones 1–4 passed with zero warnings on both iOS Simulator and Mac Catalyst."),
                    ],
                    "studio-herald-s1": [
                        ("user", "Summarize the All Gateways toggle."),
                        ("assistant", "It lives in Settings → Gateways and the Gateway Switcher menu. Turning it off tears down secondary sockets and restores single-gateway mode completely."),
                    ],
                ]
            ),
            cloudAccount.id: DemoGatewayFixture(
                account: cloudAccount,
                profiles: [
                    makeProfile(
                        name: "default", displayName: "Hermes", role: "Cloud assistant",
                        pinned: true, sessionId: "cloud-default-s1",
                        preview: "Cached roster — tap Wake or open to connect live.",
                        lastActive: now - 3600, messageCount: 2
                    ),
                    makeProfile(
                        name: "wren", displayName: "Wren", role: "Research",
                        pinned: false, sessionId: "cloud-wren-s1",
                        preview: "Saved research digest from yesterday afternoon.",
                        lastActive: now - 7200, messageCount: 2
                    ),
                ],
                activeProfiles: [],
                transcripts: [
                    "cloud-default-s1": [
                        ("user", "Are you awake now?"),
                        ("assistant", "Yes! Cloud stayed asleep while idle and woke on demand when you opened this chat."),
                    ],
                    "cloud-wren-s1": [
                        ("user", "Pull up yesterday's research notes."),
                        ("assistant", "Here is the saved digest from Cloud — promoted seamlessly with zero list flicker."),
                    ],
                ]
            ),
            homeAccount.id: DemoGatewayFixture(
                account: homeAccount,
                profiles: [
                    makeProfile(
                        name: "juno", displayName: "Juno", role: "Automation",
                        pinned: false, sessionId: "home-juno-s1",
                        preview: "Overnight check finished — 3 items ready for review.",
                        lastActive: now - 120, messageCount: 3
                    ),
                    makeProfile(
                        name: "ivy", displayName: "Ivy", role: "Triage",
                        pinned: false, sessionId: "home-ivy-s1",
                        preview: "Queue is clear and sensors are green.",
                        lastActive: now - 2400, messageCount: 2
                    ),
                ],
                activeProfiles: [],
                transcripts: [
                    "home-juno-s1": [
                        ("user", "Status report from Home Server?"),
                        ("assistant", "Promoted via MultiGatewayPool without closing Mac Studio's socket, and Tools refreshed to Home Server automatically."),
                    ],
                    "home-ivy-s1": [
                        ("user", "Anything waiting in triage?"),
                        ("assistant", "All clear — nothing urgent right now."),
                    ],
                ]
            ),
        ]

        // Pre-seed disk cache for the sleeping Cloud gateway so its cached bots paint immediately without dialing.
        try? FileManager.default.createDirectory(at: AppModel.listsCacheDirectory, withIntermediateDirectories: true)
        if let cloudFixture = fixtures[cloudAccount.id] {
            let cacheFile = RosterCacheFile(at: now, profiles: cloudFixture.profiles)
            RosterDisk.write(cacheFile, to: RosterDisk.url(AppModel.listsCacheDirectory, RosterDisk.rosterKind, cloudAccount))
        }

        let signIn = SignInService(store: store)
        signIn.debugClientFactory = { (account: GatewayAccount) -> (any GatewayClient)? in
            guard let fixture = fixtures[account.id] else { return nil }
            return DemoMultiGatewayClient(fixture: fixture)
        }

        let model = AppModel(signIn: signIn)
        activeModel = model
        model.activate(studioAccount)

        let tabs = MainTabController(services: model) { [weak model] chat in
            model?.makeChatScreen(chat) ?? ChatViewController(session: chat)
        }
        window.rootViewController = AppRoot.make(tabs, window: window)
        if let mode = UserDefaults.standard.string(forKey: "HQDebugAppearance") {
            window.overrideUserInterfaceStyle = Theme.shared.style(for: mode == "dark" ? .dark : .light)
        }
        window.makeKeyAndVisible()

        // Open Mac Studio's default Hermes chat on the right pane so the Mac demo opens populated.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            #if targetEnvironment(macCatalyst)
            if let defaultBot = model.bots.first(where: { $0.id == "default" }) {
                tabs.sessionsViewController.openChat(model: model.chat(for: defaultBot))
            }
            #endif
        }

        let snapDir = argument("-HQDemoAllGatewaysSnap")
        let postBase = argument("-HQDemoAllGatewaysPost")
        if snapDir != nil || postBase != nil {
            runSnapshotTour(window: window, tabs: tabs, model: model, secondHermesAccount: homeAccount,
                            outputDir: snapDir, postBase: postBase)
        }

        return tabs
    }

    private static func argument(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func makeProfile(name: String, displayName: String, role: String, pinned: Bool,
                                    sessionId: String, preview: String, lastActive: Double, messageCount: Int) -> JSONValue {
        .object([
            "name": .string(name),
            "is_default": .bool(name == "default"),
            "display_name": .string(displayName),
            "description": .string(role),
            "model": .string("claude-sonnet-4-5"),
            "canonical_session": .object([
                "id": .string(sessionId),
                "title": .string(RosterRules.botChatTitle),
                "preview": .string(preview),
                "last_active": .number(lastActive),
                "message_count": .number(Double(messageCount)),
            ]),
            "ui_meta": .object([
                "hermes-bots": .object([
                    "title": .string(displayName),
                    "description": .string(role),
                    "pinned": .bool(pinned),
                ]),
            ]),
        ])
    }

    private static func shoot(_ window: UIWindow, name: String, dir: URL?, postBase: String?) async {
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(window.screen.scale, 2)
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        guard let png = image.pngData() else { return }
        if let dir {
            try? png.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        if let postBase, let url = URL(string: "\(postBase)/\(name)") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("image/png", forHTTPHeaderField: "Content-Type")
            _ = try? await URLSession.shared.upload(for: req, from: png)
        }
    }

    private static func runSnapshotTour(window: UIWindow, tabs: MainTabController, model: AppModel,
                                        secondHermesAccount: GatewayAccount, outputDir: String?, postBase: String?) {
        let dir = outputDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

        Task { @MainActor in
            #if targetEnvironment(macCatalyst)
            // 1. All Gateways Together (Mac sidebar + top workspace bar + Hermes chat)
            try? await Task.sleep(for: .milliseconds(1600))
            if let defaultBot = model.bots.first(where: { $0.id == "default" }) {
                tabs.sessionsViewController.openChat(model: model.chat(for: defaultBot))
            }
            try? await Task.sleep(for: .milliseconds(800))
            await shoot(window, name: "mac-01-all-gateways.png", dir: dir, postBase: postBase)

            // 2. Cross-gateway open: click Juno on Home Server -> zero-teardown promote + cross-gateway workspace tabs + Tools refresh
            model.focusGatewayForUnifiedOpen(accountId: secondHermesAccount.id, from: tabs) {
                if let juno = model.bots.first(where: { $0.id == "juno" }) {
                    tabs.sessionsViewController.openChat(model: model.chat(for: juno))
                }
            }
            try? await Task.sleep(for: .milliseconds(1400))
            await shoot(window, name: "mac-02-cross-gateway.png", dir: dir, postBase: postBase)

            // 3. Cross-gateway ⌘K Open Quickly showing bots from all gateways
            if let more = tabs.pages?.more {
                more.loadViewIfNeeded()
                if let search = more.quickSearch, let host = window.rootViewController {
                    MacOpenQuickly.present(from: host, search: search, ownTab: { kind, item in
                        MacOpenQuickly.openOnOwnTab(tabs, kind, item)
                    }, showMore: {})
                    try? await Task.sleep(for: .milliseconds(300))
                    MacOpenQuickly.debugSetQuery("hermes")
                }
            }
            try? await Task.sleep(for: .milliseconds(600))
            await shoot(window, name: "mac-03-open-quickly.png", dir: dir, postBase: postBase)
            window.rootViewController?.dismiss(animated: false)
            try? await Task.sleep(for: .milliseconds(300))

            // 4. Toggle All Gateways OFF -> clean single-gateway mode
            AllGatewaysMode.isOn = false
            try? await Task.sleep(for: .milliseconds(800))
            await shoot(window, name: "mac-04-single-gateway-off.png", dir: dir, postBase: postBase)
            exit(0)
            #else
            // 1. iOS unified Bots list (All Gateways Together)
            try? await Task.sleep(for: .milliseconds(1600))
            await shoot(window, name: "ios-01-all-gateways.png", dir: dir, postBase: postBase)

            // 2. Settings → Gateways showing the optional toggle
            SettingsScreens.presentGateways(from: tabs, services: model)
            try? await Task.sleep(for: .milliseconds(1600))
            await shoot(window, name: "ios-02-gateways-settings.png", dir: dir, postBase: postBase)
            tabs.dismiss(animated: false)
            try? await Task.sleep(for: .milliseconds(500))

            // 3. Toggle All Gateways OFF -> clean single-gateway Bots list
            AllGatewaysMode.isOn = false
            try? await Task.sleep(for: .milliseconds(800))
            await shoot(window, name: "ios-03-single-gateway-off.png", dir: dir, postBase: postBase)
            #endif
        }
    }
}

private struct DemoGatewayFixture: Sendable {
    let account: GatewayAccount
    let profiles: [JSONValue]
    let activeProfiles: Set<String>
    let transcripts: [String: [(role: String, text: String)]]
}

private nonisolated final class DemoMultiGatewayClient: GatewayClient, Sendable {
    private struct State: Sendable {
        var connection: ConnectionState = .ready
        var shutDown = false
        var events: [UUID: AsyncStream<GatewayEvent>.Continuation] = [:]
        var states: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]
    }

    let account: GatewayAccount
    private let fixture: DemoGatewayFixture
    private let state = Mutex(State())

    init(fixture: DemoGatewayFixture) {
        self.account = fixture.account
        self.fixture = fixture
    }

    var connectionState: ConnectionState { state.withLock { $0.connection } }
    var isShutDown: Bool { state.withLock { $0.shutDown } }
    var latestReady: JSONValue? { ["heartbeat": true, "change_events": true] }

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        if path.contains("/api/sessions/") && path.hasSuffix("/history") {
            let comps = path.split(separator: "/")
            if let idx = comps.firstIndex(of: "sessions"), idx + 1 < comps.count {
                let sid = String(comps[idx + 1])
                let rows = historyRows(for: sid)
                let obj: [String: Any] = ["messages": rows, "count": rows.count, "has_more": false]
                if let data = try? JSONSerialization.data(withJSONObject: obj) { return data }
            }
        }
        return Data("{}".utf8)
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        switch method {
        case "profiles.list":
            return .object(["profiles": .array(fixture.profiles)])
        case "session.active_list":
            let rows: [JSONValue] = fixture.activeProfiles.map { profile in
                .object([
                    "session_id": .string("rt-\(account.id)-\(profile)"),
                    "profile": .string(profile),
                    "running": .bool(true),
                    "waiting": .bool(false),
                ])
            }
            return .object(["sessions": .array(rows)])
        case "session.list":
            return .object(["sessions": .array([])])
        case "session.resume":
            let sid = params["session_id"]?.string ?? ""
            let profile = params["profile"]?.string ?? "default"
            return .object([
                "session_id": .string("rt-\(sid.isEmpty ? profile : sid)"),
                "stored_session_id": .string(sid),
                "profile": .string(profile),
                "running": .bool(fixture.activeProfiles.contains(profile)),
                "messages": .array(historyJSONValues(for: sid)),
                "info": .object([
                    "model": .string("claude-sonnet-4-5"),
                    "profile": .string(profile),
                ]),
            ])
        case "session.history":
            let sid = params["session_id"]?.string ?? ""
            let msgs = historyJSONValues(for: sid)
            return .object(["count": .number(Double(msgs.count)), "messages": .array(msgs)])
        default:
            return .object([:])
        }
    }

    private func historyRows(for sessionId: String) -> [[String: Any]] {
        let pairs = fixture.transcripts[sessionId] ?? [("assistant", "Connected to \(account.label).")]
        let base = Date().timeIntervalSince1970 - Double(pairs.count * 60)
        return pairs.enumerated().map { idx, item in
            [
                "id": idx + 1,
                "role": item.role,
                "content": item.text,
                "timestamp": base + Double(idx * 45),
            ]
        }
    }

    private func historyJSONValues(for sessionId: String) -> [JSONValue] {
        let pairs = fixture.transcripts[sessionId] ?? [("assistant", "Connected to \(account.label).")]
        let base = Date().timeIntervalSince1970 - Double(pairs.count * 60)
        return pairs.enumerated().map { idx, item in
            .object([
                "id": .number(Double(idx + 1)),
                "role": .string(item.role),
                "content": .string(item.text),
                "timestamp": .number(base + Double(idx * 45)),
            ])
        }
    }

    func events() -> AsyncStream<GatewayEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            state.withLock { $0.events[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.events.removeValue(forKey: id) }
            }
        }
    }

    func connectionStates() -> AsyncStream<ConnectionState> {
        let id = UUID()
        let current = connectionState
        return AsyncStream { continuation in
            state.withLock { $0.states[id] = continuation }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.states.removeValue(forKey: id) }
            }
        }
    }

    func appDidBecomeActive() {}
    func appDidEnterBackground() {}
    func setPowerSaving(_ saving: Bool) {}
    func reconnectNow() {}
    func shutdown() {
        let (events, states) = state.withLock { s -> ([AsyncStream<GatewayEvent>.Continuation], [AsyncStream<ConnectionState>.Continuation]) in
            s.shutDown = true
            let e = Array(s.events.values); s.events.removeAll()
            let st = Array(s.states.values); s.states.removeAll()
            return (e, st)
        }
        for c in events { c.finish() }
        for c in states { c.finish() }
    }
}
#endif
