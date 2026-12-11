// [all-gateways] Milestone 1 foundation tests: scoped identity keys, gateway ordering/disambiguation,
// optional toggle preferences, and multi-account isolation in BotFaces and BotMoods.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct AllGatewaysFoundationTests {
    private let folder = BotsTest.tempDirectory()

    private static let accountA = GatewayAccount(
        id: "https://mac.example.com|user-a",
        baseURL: URL(string: "https://mac.example.com")!,
        kind: .password,
        username: "user-a",
        label: "Mac Studio"
    )

    private static let accountB = GatewayAccount(
        id: "https://cloud.example.com|user-b",
        baseURL: URL(string: "https://cloud.example.com")!,
        kind: .nous,
        username: "user-b",
        label: "Cloud"
    )

    private func loadedPhotoStore(_ avatars: [String: String], account: GatewayAccount) async -> BotPhotoStore {
        let gateway = PhotoGateway(account: account, avatars: avatars)
        let store = BotPhotoStore(client: gateway.client, account: account, cacheDirectory: folder, timing: .fast)
        store.start()
        let names = avatars.keys.sorted()
        store.rowsArrived(names.map { PhotoGateway.profile($0) }, order: names, issuedAt: Date())
        await BotsTest.waitUntil(.seconds(5)) { store.isIdle }
        BotPhotoDisk.shared.flush()
        return store
    }

    private func centerPixel(_ image: UIImage) -> PhotoTest.RGBA? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = c.data else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let x = w / 2, y = h / 2
        let p = data.assumingMemoryBound(to: UInt8.self) + (y * w + x) * 4
        return PhotoTest.RGBA(r: Int(p[0]), g: Int(p[1]), b: Int(p[2]), a: Int(p[3]))
    }

    // MARK: - Scoped keys

    @Test func scopedKeysRoundTripAndStayDisjoint() {
        let bot = ScopedBotKey(accountId: "gw-a", profile: "default")
        #expect(ScopedBotKey(wireKey: bot.wireKey) == bot)
        #expect(ScopedBotKey(wireKey: "plain") == nil)
        #expect(ScopedBotKey(wireKey: "\u{1F}default") == nil)
        #expect(ScopedBotKey(wireKey: "gw-a\u{1F}") == nil)

        let room = ScopedRoomKey(accountId: "gw-a", roomId: "team-1")
        #expect(ScopedRoomKey(wireKey: room.wireKey) == room)
        #expect(ScopedRoomKey(wireKey: bot.wireKey) == nil)

        let session = ScopedSessionKey(accountId: "gw-a", sessionId: "sess-42")
        #expect(ScopedSessionKey(wireKey: session.wireKey) == session)
        #expect(ScopedSessionKey(wireKey: room.wireKey) == nil)
    }

    // MARK: - Disambiguation and ordering

    @Test func disambiguationLabelQualifiesOnlyWithMultipleGateways() {
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: "Mac Studio", multipleGateways: true) == "Otto · Mac Studio")
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: "Mac Studio", multipleGateways: false) == "Otto")
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: "  ", multipleGateways: true) == "Otto")
        #expect(GatewayDisambiguation.label(name: "Otto", gateway: nil, multipleGateways: true) == "Otto")
    }

    @Test func gatewayOrderPreservesSavedOrderAndHiddenSlots() {
        #expect(GatewayDisambiguation.mergedOrder(saved: ["b", "a"], current: ["a", "b", "c"]) == ["b", "a", "c"])
        #expect(GatewayDisambiguation.mergedOrder(saved: ["b", "gone", "a"], current: ["a", "b"]) == ["b", "a"])

        // Move visible gateway "c" up above "a" while keeping non-visible "hidden" in place.
        let movedUp = GatewayDisambiguation.reordered(saved: ["a", "hidden", "c"], visible: ["a", "c"], moving: "c", by: -1)
        #expect(movedUp == ["c", "hidden", "a"])

        // Drag "a" onto "c" across 3 visible gateways.
        let dragged = GatewayDisambiguation.reordered(saved: ["a", "b", "c"], visible: ["a", "b", "c"], moving: "a", to: "c")
        #expect(dragged == ["b", "c", "a"])
    }

    // MARK: - Preferences

    @Test func allGatewaysModeDefaultsOffAndRequiresMultipleGateways() {
        UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key)
        defer { UserDefaults.standard.removeObject(forKey: AllGatewaysMode.key) }

        #expect(!AllGatewaysMode.isOn)
        #expect(!AllGatewaysMode.effective(accountCount: 2))

        var notified = 0
        let token = NotificationCenter.default.addObserver(forName: AllGatewaysMode.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { notified += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        AllGatewaysMode.isOn = true
        #expect(AllGatewaysMode.isOn)
        #expect(!AllGatewaysMode.effective(accountCount: 1))
        #expect(AllGatewaysMode.effective(accountCount: 2))
        #expect(notified == 1)

        // Setting the same value does not double-notify.
        AllGatewaysMode.isOn = true
        #expect(notified == 1)
    }

    @Test func gatewayGroupPrefsPersistOrderCollapseAndPrune() {
        UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.orderKey)
        UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.collapsedKey)
        defer {
            UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.orderKey)
            UserDefaults.standard.removeObject(forKey: GatewayGroupPrefs.collapsedKey)
        }

        GatewayGroupPrefs.order = ["b", "a"]
        #expect(GatewayGroupPrefs.ordered(["a", "b", "c"], id: { $0 }) == ["b", "a", "c"])

        GatewayGroupPrefs.toggleCollapsed("a")
        #expect(GatewayGroupPrefs.isCollapsed("a"))
        GatewayGroupPrefs.toggleCollapsed("a")
        #expect(!GatewayGroupPrefs.isCollapsed("a"))

        GatewayGroupPrefs.setCollapsed("b", true)
        GatewayGroupPrefs.prune(keeping: ["a"])
        #expect(GatewayGroupPrefs.order == ["a"])
        #expect(!GatewayGroupPrefs.isCollapsed("b"))
    }

    // MARK: - Multi-account BotFaces

    @Test func botFacesIsolatesSameProfileNameAcrossGateways() async {
        let storeA = await loadedPhotoStore(["default": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["default": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)

        #expect(faces.primaryAccountId == Self.accountA.id)
        #expect(faces.hasStore(for: Self.accountA.id))
        #expect(faces.hasStore(for: Self.accountB.id))

        let primaryDefault = faces.photo(for: "default")
        let explicitA = faces.photo(for: "default", accountId: Self.accountA.id)
        let explicitB = faces.photo(for: "default", accountId: Self.accountB.id)

        #expect(primaryDefault != nil)
        #expect(explicitA === primaryDefault)
        #expect(explicitB != nil)
        #expect(explicitA !== explicitB)

        // Photo A is red, Photo B is blue: confirm zero cross-account leakage.
        let rgbA = primaryDefault.flatMap { centerPixel($0) }
        let rgbB = explicitB.flatMap { centerPixel($0) }
        #expect((rgbA?.r ?? 0) > 200 && (rgbA?.b ?? 255) < 50)
        #expect((rgbB?.b ?? 0) > 200 && (rgbB?.r ?? 255) < 50)

        // Promoting secondary B to primary keeps its decoded image immediately.
        faces.use(storeB)
        #expect(faces.primaryAccountId == Self.accountB.id)
        #expect(faces.photo(for: "default") === explicitB)
        #expect(faces.photo(for: "default", accountId: Self.accountA.id) == nil)

        // Clearing primary drops everything cleanly.
        faces.use(nil)
        #expect(faces.photo(for: "default") == nil)
        #expect(!faces.hasStore(for: Self.accountB.id))
    }

    @Test func botFacesUnregisterSecondaryLeavesPrimaryUntouched() async {
        let storeA = await loadedPhotoStore(["otto": PhotoTest.photoA], account: Self.accountA)
        let storeB = await loadedPhotoStore(["otto": PhotoTest.photoB], account: Self.accountB)
        defer { storeA.stop(); storeB.stop() }

        let faces = BotFaces()
        faces.use(storeA)
        faces.registerSecondary(storeB)
        #expect(faces.photo(for: "otto", accountId: Self.accountB.id) != nil)

        faces.unregisterSecondary(accountId: Self.accountB.id)
        #expect(faces.photo(for: "otto", accountId: Self.accountB.id) == nil)
        #expect(faces.photo(for: "otto", accountId: Self.accountA.id) != nil)
    }

    // MARK: - Multi-account BotMoods

    @Test func botMoodsIsolatesPrimaryAndSecondaryAccounts() {
        let moods = BotMoods()
        moods.usesTimers = false
        moods.primaryAccountId = Self.accountA.id

        // Primary account accepts both nil and explicit primaryAccountId interchangeably.
        moods.started("default")
        #expect(moods.mood(for: "default") == .thinking)
        #expect(moods.mood(for: "default", accountId: Self.accountA.id) == .thinking)

        // Secondary account keeps its own independent mood for the same "default" profile.
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == nil)
        moods.setAsking("default", true, accountId: Self.accountB.id)
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == .asking)
        #expect(moods.mood(for: "default", accountId: Self.accountA.id) == .thinking)

        // Resetting secondary B clears only B, leaving primary A intact.
        moods.reset(accountId: Self.accountB.id)
        #expect(moods.mood(for: "default", accountId: Self.accountB.id) == nil)
        #expect(moods.mood(for: "default") == .thinking)
    }

    // MARK: - Hermes-only AllGatewaysMode scoping

    @Test func allGatewaysModeExcludesOpenClawAndSuspendsWhenOpenClawIsFocused() {
        let hermesA = GatewayAccount(id: "https://a.example.com|me", baseURL: URL(string: "https://a.example.com")!, kind: .password, username: "me", label: "Studio", engine: .hermes)
        let hermesB = GatewayAccount(id: "https://b.example.com|me", baseURL: URL(string: "https://b.example.com")!, kind: .password, username: "me", label: "Cloud", engine: .hermes)
        let openClaw = GatewayAccount(id: "https://oc.example.com|me", baseURL: URL(string: "https://oc.example.com")!, kind: .openclaw, username: nil, label: "OpenClaw Lab", engine: .openclaw)

        // 1 Hermes + 1 OpenClaw -> cannot enable (only 1 Hermes gateway).
        #expect(!AllGatewaysMode.canEnable(accounts: [hermesA, openClaw]))
        #expect(!AllGatewaysMode.effective(isOn: true, accounts: [hermesA, openClaw], activeAccount: hermesA))

        // 2 Hermes + 1 OpenClaw -> eligible accounts exclude OpenClaw; active only while focused on Hermes.
        let fleet = [hermesA, hermesB, openClaw]
        #expect(AllGatewaysMode.eligibleAccounts(fleet).map(\.id) == [hermesA.id, hermesB.id])
        #expect(AllGatewaysMode.canEnable(accounts: fleet))
        #expect(AllGatewaysMode.effective(isOn: true, accounts: fleet, activeAccount: hermesA))
        #expect(!AllGatewaysMode.effective(isOn: true, accounts: fleet, activeAccount: openClaw))
        #expect(!AllGatewaysMode.effective(isOn: false, accounts: fleet, activeAccount: hermesA))
    }
}
