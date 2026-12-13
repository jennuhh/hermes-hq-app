// Only the built-in OpenClaw palettes have a matching local skin.
import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct OpenClawThemeSyncTests {
    private var openClaw: ThemeSet { ThemeResolver.resolve(ThemeState(skinID: "oc-beacon", side: .openClaw)) }

    @Test func onlyOpenClawBuiltInsRoundTrip() throws {
        for skin in SkinCatalog.openClaw {
            let id = try #require(OpenClawThemeSync.gatewayThemeId(fromLocalSkinId: skin.id))
            #expect(OpenClawThemeSync.matchingLocalSkinId(forGatewayThemeId: id) == skin.id)
            #expect(OpenClawThemeSync.matchingLocalSkinId(forGatewayThemeId: "user/\(id)") == nil)
        }
        #expect(OpenClawThemeSync.gatewayThemeId(fromLocalSkinId: "nous") == nil)
        #expect(OpenClawThemeSync.gatewayThemeId(fromLocalSkinId: "oc-unknown") == nil)
    }

    @Test func saveOnlyImportPreservesSelectionAndSinglePaletteImportLetsTheGatewayChoose() async throws {
        let fake = FakeOpenClawNativeClient()
        let definition: JSONValue = .object(["light": .object([:])])
        for apply in [false, true] {
            _ = try await OpenClawThemeSync.importTheme(
                client: fake, localId: "  Example_1 ", definition: definition, apply: apply, mode: apply ? "dark" : "light"
            )
            let call = try #require(fake.recordedCalls.last)
            #expect(call.method == "themes.import")
            #expect(call.params["id"]?.string == "example_1")
            #expect(call.params["apply"]?.bool == apply)
            #expect(call.params["mode"] == nil)
        }
        _ = try await OpenClawThemeSync.importTheme(client: fake, localId: "example", definition: definition, mode: "light")
        #expect(fake.recordedCalls.last?.params["mode"]?.string == "light")
    }

    @Test func importedDescriptorIsSeparateFromTheActiveSelection() {
        let original = OpenClawThemeCatalog(response: .object([
            "current": .object(["id": .string("rose"), "mode": .string("system")]),
            "themes": .array([.object(["id": .string("rose"), "name": .string("Rosé")])])
        ]))
        let saved: JSONValue = .object([
            "current": .object(["id": .string("rose"), "mode": .string("system")]),
            "theme": .object(["id": .string("user/rose"), "name": .string("Dawn")])
        ])
        let imported = OpenClawThemeCatalog(response: saved, updating: original)
        #expect(imported.currentName == "Rosé")
        #expect(imported.localSkin?.id == "oc-rose")
        #expect(imported.themes.map(\.id) == ["rose", "user/rose"])
        #expect(OpenClawThemeCatalog(response: saved, updating: imported) == imported)
    }

    @Test func failedPullAndGatewayOnlyThemeNeverApplyAPreviousSelection() async {
        let fake = FakeOpenClawNativeClient()
        var applied: [String] = []
        let model = OpenClawThemeSyncViewModel(gateway: { fake }) { id, mode in
            applied.append("\(id)/\(mode?.rawValue ?? "")")
        }
        await ThemeTable.$testSet.withValue(openClaw) {
            fake.on("themes.list") { _, _ in
                .object(["current": .object(["id": .string("tide"), "mode": .string("dark")])])
            }
            await model.perform(.refresh)
            #expect(applied.isEmpty)
            await model.perform(.pull)
            #expect(applied == ["oc-tide/dark"])
            fake.on("themes.list") { _, _ in throw RPCError(code: -1, message: "Offline", data: nil) }
            await model.perform(.pull)
            #expect(model.errorMessage == "Offline")
            #expect(model.noticeMessage == nil)
            fake.on("themes.list") { _, _ in
                .object(["current": .object(["id": .string("user/tide"), "mode": .string("light")])])
            }
            await model.perform(.pull)
            #expect(model.errorMessage == nil)
            #expect(model.noticeMessage?.contains("only in the Control UI") == true)
            #expect(applied == ["oc-tide/dark"])
        }
    }

    @Test func explicitSaveUsesTheOpenClawIdAndHonorsTheReturnedMode() async {
        let fake = FakeOpenClawNativeClient()
        let model = OpenClawThemeSyncViewModel(gateway: { fake }) { _, _ in Issue.record("A save changed HQ") }
        fake.on("themes.list") { _, _ in
            ["current": ["id": "claw", "mode": "light", "scope": "profile"],
             "themes": [["id": "user/example", "name": "Example"]]]
        }
        fake.on("themes.set") { params, _ in
            ["current": ["id": params["id"] ?? .null, "mode": "dark", "scope": "profile"]]
        }
        await ThemeTable.$testSet.withValue(openClaw) {
            await model.perform(.refresh)
            #expect(model.canSave && model.canImport)
            await model.perform(.push)
            #expect(fake.recordedCalls.map(\.method) == ["themes.list", "themes.set"])
            #expect(fake.recordedCalls.last?.params["id"]?.string == "beacon")
            #expect(fake.recordedCalls.last?.params["mode"]?.string == AppearanceSetting.current.rawValue)
            #expect(model.catalog?.currentMode == "dark")
            #expect(model.catalog?.localSkin?.id == "oc-beacon")
            #expect(model.catalog?.themes.first?.id == "user/example")
        }
    }

    @Test func responseFromAnOldConnectionIsIgnored() async {
        let first = FakeOpenClawNativeClient()
        let second = FakeOpenClawNativeClient()
        var gateway = first
        let model = OpenClawThemeSyncViewModel(gateway: { gateway }) { _, _ in Issue.record("Applied a stale theme") }
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        first.on("themes.list") { _, _ in
            started.continuation.finish()
            for await _ in resume.stream {}
            return .object(["current": .object(["id": .string("tide")])])
        }
        await ThemeTable.$testSet.withValue(openClaw) {
            let pending = Task { await model.perform(.pull) }
            for await _ in started.stream {}
            #expect(model.busy)
            await model.perform(.pull)
            gateway = second
            resume.continuation.finish()
            await pending.value
            #expect(first.recordedCalls.count == 1)
            #expect(model.catalog == nil)
            #expect(!model.busy)
        }
    }

    @Test func hermesAndReadOnlyOrUnsupportedConnectionsNeverWrite() async {
        let fake = FakeOpenClawNativeClient()
        let model = OpenClawThemeSyncViewModel(gateway: { fake }) { _, _ in Issue.record("Unexpected apply") }
        await ThemeTable.$testSet.withValue(ThemeResolver.resolve(.default)) {
            await model.observe()
            await model.perform(.push)
            #expect(model.connectionID == nil)
            #expect(fake.recordedCalls.isEmpty)
        }
        await ThemeTable.$testSet.withValue(openClaw) {
            fake.on("themes.list") { _, _ in
                .object(["current": .object(["id": .string("claw"), "scope": .string("gateway")])])
            }
            await model.perform(.refresh)
            #expect(!model.canSave && !model.canImport)
            await model.perform(.push)
            await model.perform(.importTheme)
            #expect(fake.recordedCalls.map(\.method) == ["themes.list"])
            fake.on("themes.list") { _, _ in throw RPCError(code: -32601, message: "Unknown method: themes.list", data: nil) }
            await model.observe()
            #expect(model.unavailable)
        }
    }

    @Test func followPicksUpAChangeDuringASaveWithoutWritingItBack() async throws {
        let fake = FakeOpenClawNativeClient()
        var applied: [String] = []
        let model = OpenClawThemeSyncViewModel(gateway: { fake }, follow: true) { id, _ in applied.append(id) }
        let finishSave = AsyncStream<Void>.makeStream()
        fake.on("themes.list") { _, _ in ["current": ["id": "claw"]] }
        fake.on("themes.set") { _, _ in
            for await _ in finishSave.stream {}
            return ["current": ["id": "beacon"]]
        }
        try await ThemeTable.$testSet.withValue(openClaw) {
            let observer = Task { await model.observe() }
            defer { observer.cancel(); finishSave.continuation.finish() }
            try #require(await waitUntil { applied == ["oc-claw"] })
            let saving = Task { await model.perform(.push) }
            try #require(await waitUntil { fake.recordedCalls.last?.method == "themes.set" })
            fake.on("themes.list") { _, _ in ["current": ["id": "tide"]] }
            fake.emitOpenClawEvent(name: "users.prefs.changed", payload: ["keys": ["ui.theme"]])
            await Task.yield()
            finishSave.continuation.finish()
            await saving.value
            #expect(await waitUntil { applied == ["oc-claw", "oc-tide"] })
            #expect(fake.recordedCalls.map(\.method) == ["themes.list", "themes.set", "themes.list"])
        }
    }

    @Test func preferenceEventsIgnoreUnrelatedChanges() {
        func affectsTheme(_ key: String) -> Bool {
            OpenClawThemeSync.affectsTheme(OpenClawServerEvent(
                name: "users.prefs.changed", payload: .object(["keys": .array([.string(key)])]), seq: nil, receivedAt: Date()
            ))
        }
        #expect(affectsTheme("ui.theme"))
        #expect(affectsTheme("ui.themeMode"))
        #expect(affectsTheme("ui.themeDefinition.example"))
        #expect(!affectsTheme("ui.language"))
    }
}
