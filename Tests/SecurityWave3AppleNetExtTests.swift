// Wave 3 security regressions for Apple networking, push storage, redaction,
// Keychain hygiene, diagnostic logs, privacy APIs, and Share Extension DoS caps
// (ANA-05, ANA-10, ANA-11, ANA-12, AEI-08, AEI-09, AEI-10).

import Foundation
import Security
import Testing
import UniformTypeIdentifiers
@testable import HermesHQNative

@Suite(.serialized) struct SecurityWave3AppleNetExtTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func readPlist(_ relativePath: String) throws -> [String: Any] {
        let url = repoRoot.appendingPathComponent(relativePath)
        let raw = try String(contentsOf: url, encoding: .utf8)
        let cleaned = raw.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("#if") && !trimmed.hasPrefix("#else") && !trimmed.hasPrefix("#endif")
        }
        var xml = cleaned.joined(separator: "\n")
        xml = xml.replacingOccurrences(of: "<true/>\n\t\t<false/>", with: "<false/>")
        let plist = try PropertyListSerialization.propertyList(from: Data(xml.utf8), options: [], format: nil)
        return try #require(plist as? [String: Any], "\(relativePath)")
    }

    // MARK: - ANA-05: OpenClawSetupCode Cleartext & Host/Port Validation

    @Test func openClawSetupCodeDelegatesCleartextHostPolicyToGatewayAddress() {
        let samples = [
            "localhost", "127.0.0.1", "::1", "[::1]", "10.0.0.5", "172.16.1.2", "192.168.1.42",
            "169.254.1.1", "100.64.0.9", "fe80::1", "fd7a:115c:a1e0::1",
            "mac-mini.local", "box.tail1234.ts.net", "gw.lan", "gw.internal", "gw.home.arpa",
            "fc.example.com", "fd-gw.example.com", "10.example.com", "127.example.com",
            "172.16.example.com", "192.168.example.com", "169.254.example.com",
            "singlelabel", "public.example.com", "8.8.8.8", "172.32.0.1", ""
        ]
        for host in samples {
            #expect(
                OpenClawSetupCode.allowsCleartextHost(host) == GatewayAddress.cleartextAllowed(host: host),
                "allowsCleartextHost diverged from GatewayAddress.cleartextAllowed for \(host)"
            )
        }
        for spoofed in ["fc.example.com", "fd-gw.example.com", "10.example.com", "172.16.example.com", "192.168.example.com"] {
            #expect(!OpenClawSetupCode.allowsCleartextHost(spoofed), "\(spoofed) must not allow cleartext")
        }
    }

    @Test func openClawSetupCodeRejectsBadHostsPortsAndSpoofedCleartext() throws {
        // Spoofed prefix hostnames over cleartext must fail in all entry formats.
        #expect(OpenClawSetupCode.parse("ws://fc.example.com:18789") == .failure(.insecureWebSocketURL))
        #expect(OpenClawSetupCode.parse("ws://10.example.com:18789") == .failure(.insecureWebSocketURL))
        #expect(OpenClawSetupCode.parse("ws://172.16.example.com:18789") == .failure(.insecureWebSocketURL))
        #expect(OpenClawSetupCode.parse(#"{"host":"fd.example.com","port":18789,"tls":false}"#) == .failure(.insecureWebSocketURL))
        #expect(OpenClawSetupCode.parse("openclaw://gateway?host=fc.example.com&port=18789&tls=0") == .failure(.insecureWebSocketURL))

        // Invalid hostname characters (@, /, ?, #, whitespace, control chars) rejected in deep links and JSON.
        let badHosts = [
            "user@gw.example.com",
            "gw.example.com/path",
            "gw.example.com?q=1",
            "gw.example.com#frag",
            "gw example.com",
            "gw\n.example.com",
            "gw\r.example.com",
            "gw\\example.com",
        ]
        for badHost in badHosts {
            let json = try String(data: JSONSerialization.data(withJSONObject: [
                "host": badHost, "port": 18789, "tls": true
            ]), encoding: .utf8)!
            if case .success = OpenClawSetupCode.parse(json) {
                Issue.record("JSON payload accepted invalid host: \(badHost)")
            }
            let encodedHost = badHost.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? badHost
            if case .success = OpenClawSetupCode.parse("openclaw://gateway?host=\(encodedHost)&port=18789&tls=1") {
                Issue.record("Deep link accepted invalid host: \(badHost)")
            }
            let direct = OpenClawSetupLink(host: badHost, port: 18789, tls: true)
            #expect(direct.websocketURL == nil, "OpenClawSetupLink.websocketURL must reject \(badHost)")
        }

        // Invalid ports (0, negative, >65535, non-numeric) rejected in deep links, JSON, and URLs.
        for badPort in [0, -1, 65536, 99999] {
            let json = #"{"host":"claw.example.com","port":\#(badPort),"tls":true}"#
            if case .success = OpenClawSetupCode.parse(json) {
                Issue.record("JSON payload accepted out-of-range port: \(badPort)")
            }
            if case .success = OpenClawSetupCode.parse("openclaw://gateway?host=claw.example.com&port=\(badPort)&tls=1") {
                Issue.record("Deep link accepted out-of-range port: \(badPort)")
            }
            let direct = OpenClawSetupLink(host: "claw.example.com", port: badPort, tls: true)
            #expect(direct.websocketURL == nil)
        }
        if case .success = OpenClawSetupCode.parse("openclaw://gateway?host=claw.example.com&port=abc&tls=1") {
            Issue.record("Deep link accepted non-numeric port")
        }
        if case .success = OpenClawSetupCode.parse("wss://user:pass@claw.example.com:18789") {
            Issue.record("URL parser accepted userinfo")
        }
        if case .success = OpenClawSetupCode.parse("wss://claw.example.com:0") {
            Issue.record("URL parser accepted port 0")
        }

        // Valid inputs still parse cleanly, including IPv6 loopback and TLS deep links.
        let ipv6 = try OpenClawSetupCode.parse("ws://[::1]:18789").get()
        #expect(ipv6.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) == "::1" && ipv6.port == 18789 && !ipv6.tls)
        #expect(ipv6.websocketURL?.absoluteString == "ws://[::1]:18789")

        let jsonIPv6 = try OpenClawSetupCode.parse(#"{"host":"::1","port":18789,"tls":false}"#).get()
        #expect(jsonIPv6.host == "::1" && jsonIPv6.port == 18789 && !jsonIPv6.tls)

        let deepLink = try OpenClawSetupCode.parse("openclaw://gateway?host=claw.tail1234.ts.net&port=443&tls=1&token=tok-demo").get()
        #expect(deepLink.host == "claw.tail1234.ts.net" && deepLink.port == 443 && deepLink.tls)
    }

    // MARK: - ANA-10: PushAnswers Keychain Persistence, Migration & Command Redaction

    @MainActor
    @Test func pushAnswersPersistInKeychainMigrateLegacyDefaultsAndRedactCommands() async throws {
        let suffix = UUID().uuidString.prefix(8)
        let suite = "hqn.tests.sec.w3.push.\(suffix)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let vault = PushAnswersVault(service: "ai.hermes.hqnative.tests.push.answers.\(suffix)", account: "pending")
        vault.remove()
        defer { vault.remove() }

        let owner = String(repeating: "ef", count: 32)
        // Seed legacy UserDefaults with an unredacted secret in `command` and a gateway approval token.
        var legacy = PushAnswers()
        _ = legacy.enqueue(.init(
            request: "req_legacy_1",
            sessionKey: "agent:main:desktop:dm:1",
            token: "approval-secret-token-1",
            session: "s_1",
            choice: "once",
            owner: owner,
            tappedAt: Date(),
            who: "Otto",
            command: "curl -u admin:MyLegacyPass123 https://api.example.com?token=legacytok99",
            profile: "otto"
        ))
        // Write raw JSON directly (bypassing enqueue redaction) to simulate pre-fix legacy UserDefaults data.
        let rawLegacyJSON = #"""
        {"pending":[{"request":"req_legacy_raw","sessionKey":"agent:main:desktop:dm:1","token":"raw-approval-token-42","session":"s_1","choice":"once","owner":"\#(owner)","tappedAt":\#(Date().timeIntervalSinceReferenceDate),"who":"Otto","command":"curl -u admin:SuperSecretPass99 https://api.example.com/run?token=leakedQueryToken77","profile":"otto"}],"answered":[]}
        """#
        defaults.set(Data(rawLegacyJSON.utf8), forKey: PushAnswers.legacyDefaultsKey)

        // Initializing PushRegistrar migrates the legacy entry to Keychain, redacts command, and deletes UserDefaults.
        let registrar = PushRegistrar(defaults: defaults, answersVault: vault)
        registrar.headlessCall = nil
        #expect(defaults.object(forKey: PushAnswers.legacyDefaultsKey) == nil, "Legacy UserDefaults entry must be deleted after migration")
        let migrated = try #require(vault.load())
        #expect(migrated.pending.count == 1)
        let migratedCommand = try #require(migrated.pending.first?.command)
        #expect(!migratedCommand.contains("SuperSecretPass99"))
        #expect(!migratedCommand.contains("leakedQueryToken77"))
        #expect(migratedCommand.contains("curl"))

        // Enqueue a new pending answer via PushRegistrar.answer (offline: call == nil, headlessCall == nil).
        var ledger = PushLedger()
        ledger.registered(owner, kinds: ["approval"])
        defaults.set(try JSONEncoder().encode(ledger), forKey: "hermes.push.ledger")
        let offlineRegistrar = PushRegistrar(defaults: defaults, answersVault: vault)
        offlineRegistrar.headlessCall = nil

        let remote: [String: Any] = [
            "kind": "approval",
            "session": "s_2",
            "request": "req_new_2",
            "sessionKey": "agent:main:desktop:dm:2",
            "token": "new-approval-token-99",
            "account": owner,
        ]
        let fakeKey = ["sk", "live", "0123456789abcdef0123456789"].joined(separator: "_")
        await offlineRegistrar.answer(
            remote,
            choice: "once",
            about: .init(who: "Ivy", command: "deploy --password=TopSecretPassword88 https://gw.example.com?api_key=\(fakeKey)", profile: "ivy")
        )

        #expect(defaults.object(forKey: PushAnswers.legacyDefaultsKey) == nil, "UserDefaults must never receive push answers")
        let stored = try #require(vault.load())
        let queued = try #require(stored.pending.first { $0.request == "req_new_2" })
        #expect(queued.token == "new-approval-token-99")
        let storedCommand = try #require(queued.command)
        #expect(!storedCommand.contains("TopSecretPassword88"))
        #expect(!storedCommand.contains(fakeKey))

        // Verify Keychain item attributes directly when Keychain is accessible.
        var probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: vault.service,
            kSecAttrAccount as String: vault.account,
            kSecAttrSynchronizable as String: false,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        KeychainGroups.apply(.app, to: &probe)
        var out: CFTypeRef?
        let status = SecItemCopyMatching(probe as CFDictionary, &out)
        if status == errSecSuccess, let attrs = out as? [String: Any] {
            #expect(attrs[kSecAttrAccessible as String] as? String == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
            let sync = (attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue ?? false
            #expect(!sync)
        }
    }

    // MARK: - ANA-11: GatewayTransfer Error Scrubbing & OpenClawSafetyPolicy Redaction

    @Test func openClawSafetyPolicyRedactsEmbeddedURLsCaseInsensitiveParamsAndNewSensitiveKeys() {
        // New sensitive key substrings: passphrase, credential, cookie
        for sensitive in ["sshPassphrase", "key_passphrase", "vaultCredential", "user_credentials", "sessionCookie", "set_cookie_header"] {
            #expect(OpenClawSafetyPolicy.isSensitiveKey(sensitive), "\(sensitive) should be sensitive")
        }
        // LLM telemetry token counts stay intact
        for safe in ["inputTokens", "outputTokens", "totalTokens", "maxTokens", "tokenCount"] {
            #expect(!OpenClawSafetyPolicy.isSensitiveKey(safe), "\(safe) must remain unredacted")
        }

        let input: JSONValue = .object([
            "sshPassphrase": .string("my-passphrase"),
            "vaultCredential": .string("cred-123"),
            "sessionCookie": .string("sid=secret"),
            "prose": .string("Open https://gw.example.com/view?Token=TokUpper1&BT=Boot2&Ticket=Tick3&tab=1 (or https://gw.example.com/x?Sig=Sig4&Signature=Sig5&Access_Token=At6&Key=Key7&Secret=Sec8&Auth=Auth9&Code=Code10#token=Frag11)"),
            "plain": .string("No secrets here, tab=1 & count=2"),
        ])
        let out = OpenClawSafetyPolicy.redact(input)
        #expect(out["sshPassphrase"]?.string == "[REDACTED]")
        #expect(out["vaultCredential"]?.string == "[REDACTED]")
        #expect(out["sessionCookie"]?.string == "[REDACTED]")
        #expect(out["plain"]?.string == "No secrets here, tab=1 & count=2")

        let prose = out["prose"]?.string ?? ""
        for leaked in ["TokUpper1", "Boot2", "Tick3", "Sig4", "Sig5", "At6", "Key7", "Sec8", "Auth9", "Code10", "Frag11"] {
            #expect(!prose.contains(leaked), "Leaked \(leaked) in: \(prose)")
        }
        #expect(prose.contains("tab=1"), "Non-sensitive query parameters should be preserved")
    }

    @Test func gatewayTransferScrubsHTTPErrorBodySnippets() throws {
        let sourceURL = Self.repoRoot.appendingPathComponent("HermesKit/Net/GatewayTransfer.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        #expect(source.contains("AppLog.scrub(String(detail.prefix(200)))"))
        #expect(source.contains("detail.map { AppLog.scrub(String($0.prefix(200))) }"))

        let rawBody = #"{"error":"auth failed for https://box.tail1234.ts.net:9119/api?token=secretTok123","authorization":"Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signaturepart"}"#
        let scrubbed = AppLog.scrub(String(rawBody.prefix(200)))
        #expect(!scrubbed.contains("tail1234"))
        #expect(!scrubbed.contains("secretTok123"))
        #expect(!scrubbed.contains("signaturepart"))
    }

    // MARK: - ANA-12: AddOnChanges URL Validation & Keychain Hygiene / SSHIdentity Concurrency

    @Test func addOnChangesURLValidatesPluginAndRepoWithURLComponents() {
        let validDefault = AddOnChanges.url(plugin: "hermes-hq-push")
        #expect(validDefault?.absoluteString == "https://api.github.com/repos/mrcharlesiv/hermes-hq-plugins/commits?path=hermes-hq-push&per_page=60")

        let validCustom = AddOnChanges.url(plugin: "demo_plugin.v2", repo: "example-org/example-plugins")
        #expect(validCustom?.absoluteString == "https://api.github.com/repos/example-org/example-plugins/commits?path=demo_plugin.v2&per_page=60")

        for badPlugin in ["", ".", "..", "a&sha=main", "a?b=c", "../etc", "a/b", "plugin name", "a#frag", "a%20b"] {
            #expect(AddOnChanges.url(plugin: badPlugin) == nil, "Must reject plugin: \(badPlugin)")
        }
        for badRepo in ["", "owner", "owner/repo/extra", "owner/repo?x=1", "../repo", "owner/..", "owner/repo#frag", "owner /repo"] {
            #expect(AddOnChanges.url(plugin: "hermes-hq-push", repo: badRepo) == nil, "Must reject repo: \(badRepo)")
        }
    }

    @Test func sshIdentityKeyIsNonSynchronizableAndConcurrentFirstUseReturnsSameKey() async throws {
        let suffix = UUID().uuidString.prefix(8)
        let identity = SSHIdentity(service: "ai.hermes.hqnative.tests.ssh.\(suffix)")
        identity.remove()
        defer { identity.remove() }

        let keys = await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<8 {
                group.addTask { identity.key() }
            }
            var collected: [Data] = []
            for await result in group {
                if let result { collected.append(result) }
            }
            return collected
        }
        if !keys.isEmpty {
            #expect(Set(keys).count == 1, "Concurrent SSHIdentity.key() calls must converge on one generated key")
            let first = try #require(keys.first)
            #expect(SSHKey.publicLine(privateKey: first) != nil)

            var probe: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: identity.service,
                kSecAttrAccount as String: SSHIdentity.account,
                kSecAttrSynchronizable as String: false,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            KeychainGroups.apply(.app, to: &probe)
            var out: CFTypeRef?
            if SecItemCopyMatching(probe as CFDictionary, &out) == errSecSuccess, let attrs = out as? [String: Any] {
                let sync = (attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue ?? false
                #expect(!sync)
                #expect(attrs[kSecAttrAccessible as String] as? String == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
            }
        }
    }

    // MARK: - AEI-08: DiagnosticLog Location/Protection & Info.plist File Sharing Removal

    @Test func diagnosticLogLivesInCachesAndInfoPlistRemovesFileSharingKeys() throws {
        let plist = try Self.readPlist("App/Info.plist")
        #expect(plist["UIFileSharingEnabled"] == nil, "App/Info.plist must not expose Documents/ via UIFileSharingEnabled")
        #expect(plist["LSSupportsOpeningDocumentsInPlace"] == nil, "App/Info.plist must not set LSSupportsOpeningDocumentsInPlace")

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .resolvingSymlinksInPath().standardizedFileURL.path
        let logDir = DiagnosticLog.shared.directory.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(logDir.hasPrefix(caches + "/"), "DiagnosticLog.directory must live under Library/Caches/Logs, got: \(logDir)")
        #expect(logDir.hasSuffix("/Logs"))
        #expect(!logDir.contains("/Documents/"))

        AppLog.note("test", "wave three caches log check")
        DiagnosticLog.shared.flush()
        #expect(FileManager.default.fileExists(atPath: DiagnosticLog.shared.logURL.path))

        let recordURL = DiagnosticLog.shared.writeRecord(prefix: "sec-w3-\(UUID().uuidString.prefix(6))", ext: "txt", Data("ok".utf8))
        defer { try? FileManager.default.removeItem(at: recordURL) }
        #expect(recordURL.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(logDir + "/"))
    }

    // MARK: - AEI-09: Eliminate UITextInputMode.activeInputModes

    @MainActor
    @Test func liveWordsAvoidsActiveKeyboardsAPIAndUsesPreferredLanguages() throws {
        #expect(LiveWords.keyboardLanguages == Locale.preferredLanguages)

        let liveWordsSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("HermesKit/Voice/LiveWords.swift"),
            encoding: .utf8
        )
        #expect(!liveWordsSource.contains("UITextInputMode"))
        #expect(!liveWordsSource.contains("activeInputModes"))

        let privacy = try Self.readPlist("App/Resources/PrivacyInfo.xcprivacy")
        let apiTypes = (privacy["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? [])
            .compactMap { $0["NSPrivacyAccessedAPIType"] as? String }
        #expect(!apiTypes.contains("NSPrivacyAccessedAPICategoryActiveKeyboards"))
    }

    // MARK: - AEI-10: Share Extension Text/Link Caps & Blocked Pre-Load Skip

    @Test func shareItemLoaderCapsTextLinkCountAndAggregateSharedText() async {
        // 1. Cap at maxTextItems (20) providers; providers past 20 are never read.
        let counter = LoadCounter()
        let textProviders = (1...25).map { index -> NSItemProvider in
            let provider = NSItemProvider()
            provider.registerItem(forTypeIdentifier: UTType.plainText.identifier) { completion, _, _ in
                counter.hit("t\(index)")
                completion?("note-\(index)" as NSString, nil)
            }
            return provider
        }
        let folder1 = ShareItemLoader.newFolder(in: ShareTemp.folder("sec-w3-text-cap"))
        defer { try? FileManager.default.removeItem(at: folder1) }
        let loadedCount = await ShareItemLoader.load([ShareProviders.item(textProviders)], into: folder1)
        #expect(loadedCount.items.count == ShareItemLoader.maxTextItems)
        #expect(counter.total == ShareItemLoader.maxTextItems)
        #expect(counter.count("t21") == 0 && counter.count("t25") == 0)

        // 2. Cap links at maxTextItems (20) too.
        let linkProviders = (1...25).map { index in
            NSItemProvider(object: URL(string: "https://example.com/item/\(index)")! as NSURL)
        }
        let folder2 = ShareItemLoader.newFolder(in: ShareTemp.folder("sec-w3-link-cap"))
        defer { try? FileManager.default.removeItem(at: folder2) }
        let loadedLinks = await ShareItemLoader.load([ShareProviders.item(linkProviders)], into: folder2)
        #expect(loadedLinks.items.count == ShareItemLoader.maxTextItems)

        // 3. Cap aggregate shared text across multiple providers at ShareRules.maxSharedText (256 KiB).
        let aggCounter = LoadCounter()
        let chunk = String(repeating: "a", count: 150_000)
        let bigProviders = (1...4).map { index -> NSItemProvider in
            let provider = NSItemProvider()
            provider.registerItem(forTypeIdentifier: UTType.plainText.identifier) { completion, _, _ in
                aggCounter.hit("big\(index)")
                completion?("\(index):" + chunk as NSString, nil)
            }
            return provider
        }
        let folder3 = ShareItemLoader.newFolder(in: ShareTemp.folder("sec-w3-agg-cap"))
        defer { try? FileManager.default.removeItem(at: folder3) }
        let loadedAgg = await ShareItemLoader.load([ShareProviders.item(bigProviders)], into: folder3)
        let totalChars = loadedAgg.items.compactMap(\.sharedText).reduce(0) { $0 + $1.count }
        #expect(totalChars == ShareRules.maxSharedText)
        #expect(loadedAgg.items.count == 2)
        #expect(aggCounter.count("big3") == 0 && aggCounter.count("big4") == 0, "Providers after aggregate cap must not be read")

        // 4. Caption-only items respect the same count cap.
        let captionItems = (1...25).map { ShareProviders.item([], caption: "caption-\($0)") }
        let folder4 = ShareItemLoader.newFolder(in: ShareTemp.folder("sec-w3-caption-cap"))
        defer { try? FileManager.default.removeItem(at: folder4) }
        let loadedCaptions = await ShareItemLoader.load(captionItems, into: folder4)
        #expect(loadedCaptions.items.count == ShareItemLoader.maxTextItems)
    }

    @Test func shareModelSkipsLoadingWhenAlreadyBlocked() throws {
        let modelURL = Self.repoRoot.appendingPathComponent("ShareExtension/ShareModel.swift")
        let source = try String(contentsOf: modelURL, encoding: .utf8)
        let guardRange = try #require(source.range(of: "guard !isBlocked else { return }"))
        let loadRange = try #require(source.range(of: "ShareItemLoader.load("))
        #expect(guardRange.upperBound < loadRange.lowerBound, "ShareModel.init must bail before ShareItemLoader.load when blocked")
    }
}
