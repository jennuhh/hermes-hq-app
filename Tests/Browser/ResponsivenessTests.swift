import Foundation
import Testing
import WebKit
@testable import HermesHQNative

@MainActor
struct ResponsivenessTests {
    @Test func discoveryWakesOnCreationAndReconnectNotRepeatedLists() {
        let changed = BrowserViewerController.discoveryChanged
        #expect(changed(true, true, ["bot"], []))
        #expect(changed(true, false, [], []))
        #expect(!changed(true, true, ["bot"], ["bot"]))
        #expect(!changed(false, true, [], ["bot"]))
    }

    @Test func queuedFeedbackIsImmediateAndDoesNotInterceptTaps() {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let badge = LiveTiles.showQueued(on: web)
        #expect(badge.superview === web)
        #expect(!badge.isUserInteractionEnabled)
        #expect(badge.text?.contains("Queued") == true)
    }

    @Test func advancingSnapshotGenerationCancelsOnlyThatSession() {
        let path = "/tile-\(UUID().uuidString).html"
        let first = MediaContext(accountId: MediaContext.demoAccount, profile: "otto", storedSessionId: "first-\(path)")
        let second = MediaContext(accountId: first.accountId, profile: first.profile, storedSessionId: "other-\(path)")
        let snapshots = PageSnapshots.shared
        let traits = HTMLPageSheet.pageTraits(dark: false)
        var cancelled: [String] = []
        for context in [first, second] {
            snapshots.pictureResult(path: path, name: "tile.html", context: context, traits: traits) { result in
                if case .cancelled = result { cancelled.append(context.storedSessionId ?? "") }
            }
        }
        snapshots.freshen(first)
        #expect(cancelled == [first.storedSessionId!])
        snapshots.freshen(second)
        #expect(cancelled == [first.storedSessionId!, second.storedSessionId!])
    }

    @Test func sameDocumentRequiresTheExpectedHistoryItem() {
        let first = URL(string: "https://example.org/#first")!
        let second = URL(string: "https://example.org/#second")!
        let matches = PreviewTabController.matchesHistoryChange
        #expect(matches(second, second, false, true))
        #expect(!matches(first, second, false, true))
        #expect(!matches(second, second, true, true))
        #expect(!matches(second, second, false, false))
        #expect(!matches(nil, nil, false, true))
    }

    @Test func callbackBeforePollSleepIsNotLost() async {
        let wake = McpSignIn.PollWake()
        wake.signal()
        let start = ContinuousClock.now
        await wake.wait(for: .seconds(2))
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func slowHealthDoesNotGateDevicesOrReadHiddenPanels() async {
        let client = FakeOpenClawNativeClient()
        client.onAny { method, _, _ in
            if method == "health" { try await Task.sleep(for: .seconds(5)) }
            if method == "system-presence" { return .array([.object([:])]) }
            return .object([:])
        }
        let model = OpenClawGatewayControlModel(client: client, account: client.account)
        let load = Task { await model.loadAll() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !client.recordedCalls.contains(where: { $0.method == "health" }) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.loading)
        #expect(client.recordedCalls.contains { $0.method == "health" })
        #expect(!client.recordedCalls.contains { $0.method == "system-presence" })

        // Leave the slow status read in flight, even though normal navigation cancels it.
        // Selecting Devices must be enough to get live connections within the same deadline.
        model.tab = .devices
        let devices = Task { await model.loadAll() }
        while (model.presenceCount == 0 || model.loading) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.presenceCount == 1)
        #expect(!model.loading)
        #expect(client.recordedCalls.filter { $0.method == "system-presence" }.count == 1)
        load.cancel()
        await load.value
        await devices.value
        #expect(!client.recordedCalls.contains { $0.method.hasPrefix("update.") || $0.method == "logs.tail" })
    }
}