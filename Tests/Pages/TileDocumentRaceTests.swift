import Testing
import UIKit
@testable import HermesHQNative

@MainActor
struct TileDocumentRaceTests {
    private let context = MediaContext(accountId: "a|b", profile: "c", storedSessionId: "one")

    @Test func replacedReadCannotConsumeNewRequestOrCrossAccount() throws {
        var pin = ArtifactPin(kind: .file, value: "/dashboard.html", label: "dashboard.html",
                              profile: "c", sessionId: "one", sessionTitle: "One")
        let original = LiveTiles.Source(pin, context)
        var changed = context
        changed.accountId = "second"
        #expect(original != LiveTiles.Source(pin, changed))
        pin.sessionId = "two"
        #expect(original != LiveTiles.Source(pin, context))
        var reads = LiveTiles.Reads()
        let first = reads.start(original)
        let old = try #require(first)
        let duplicate = reads.start(original)
        #expect(duplicate == nil)
        reads.cancelAll()
        let replacement = reads.start(original)
        let token = try #require(replacement)
        let stale = reads.finish(original, token: old)
        let current = reads.finish(original, token: token)
        #expect(!stale)
        #expect(current)
    }

    @Test func replacementRejectsPreviousDocumentBeforeAndAfterCommit() {
        var gate = LiveTiles.Document()
        let old = gate.token
        #expect(!gate.accepts(old))
        gate.committed = true
        #expect(gate.accepts(old))
        gate = LiveTiles.Document()
        #expect(!gate.accepts(old))
        #expect(!gate.accepts(gate.token))
        gate.committed = true
        #expect(!gate.accepts(old))
        #expect(gate.accepts(gate.token))
    }

    @Test func bothBridgesUseTheIssuingDocumentAddress() {
        let old = LiveTiles.Document(), new = LiveTiles.Document()
        let prelude = HTMLPageSheet.prelude(HTMLPageSheet.pageTraits(dark: false), talks: true)
        for (channel, script) in [("hermes", prelude), ("hermesTile", LiveTiles.tileScript)] {
            let scoped = old.scope(script, channel: channel)
            #expect(scoped.contains("messageHandlers.\(old.address(channel)).postMessage"))
            #expect(!scoped.contains("messageHandlers.\(new.address(channel)).postMessage"))
            #expect(!scoped.contains("messageHandlers.\(channel).postMessage"))
        }
    }

    @Test func staleReadCannotPublishHeadOrDeletion() {
        let snapshots = PageSnapshots.shared
        let path = "/\(UUID()).html"
        let stale = snapshots.ticket(path, context)
        snapshots.freshen(context)
        #expect(!snapshots.publish(.missing, ticket: stale))
        #expect(!snapshots.isGone(path: path, context: context))
        #expect(!snapshots.publish(.network(URL(fileURLWithPath: path)), ticket: stale))
        #expect(snapshots.head(path: path, context: context) == nil)
    }

    @Test func fallbackIsScopedAndCannotReturnAfterDeletion() {
        let snapshots = PageSnapshots.shared
        let path = "/\(UUID()).html"
        let page = snapshots.ticket(path, context)
        let image = UIImage()
        snapshots.remember(image, page: page, theme: "light", shape: .phone)
        snapshots.freshen(context)
        let next = snapshots.ticket(path, context)
        #expect(snapshots.fallback(next, theme: "light", shape: .phone) === image)
        #expect(snapshots.fallback(next, theme: "dark", shape: .phone) == nil)
        #expect(snapshots.fallback(next, theme: "light", shape: .box(aspect: 1)) == nil)
        let other = MediaContext(accountId: "a", profile: "b|c", storedSessionId: "one")
        #expect(snapshots.fallback(snapshots.ticket(path, other), theme: "light", shape: .phone) == nil)
        #expect(snapshots.publish(.missing, ticket: next))
        #expect(snapshots.fallback(next, theme: "light", shape: .phone) == nil)
        let restored = snapshots.ticket(path, context)
        #expect(snapshots.publish(.network(URL(fileURLWithPath: path)), ticket: restored))
        #expect(snapshots.fallback(restored, theme: "light", shape: .phone) == nil)
    }

    @Test func reusedWorkerRejectsLateReady() {
        let old = UUID(), current = UUID()
        #expect(!PageSnapshots.acceptsReady(old.uuidString, draw: current))
        #expect(!PageSnapshots.acceptsReady(true, draw: current))
        #expect(PageSnapshots.readyScript(draw: current).contains(current.uuidString))
        #expect(PageSnapshots.acceptsReady(current.uuidString, draw: current))
    }
}
