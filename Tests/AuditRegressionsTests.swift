import Foundation
import Testing
@testable import HermesHQNative

@Suite("Exhaustive audit regression tests")
@MainActor struct AuditRegressionsTests {

    @Test func remoteImagePixelLimitRejectsOverflowingDimensionsWithoutTrapping() {
        #expect(RemoteImagePolicy.withinPixelLimit(1000, 1000))
        #expect(RemoteImagePolicy.withinPixelLimit(10_000, 10_000))
        #expect(!RemoteImagePolicy.withinPixelLimit(10_001, 10_000))
        #expect(!RemoteImagePolicy.withinPixelLimit(0, 100))
        #expect(!RemoteImagePolicy.withinPixelLimit(-10, 10))
        // Hostile 32-bit-like or Int.max dimensions that would trap on plain `w * h`.
        #expect(!RemoteImagePolicy.withinPixelLimit(Int.max, 2))
        #expect(!RemoteImagePolicy.withinPixelLimit(4_294_967_295, 4_294_967_295))
    }

    @Test func transcriptCodingPreservesLatestTimestampAcrossRoundTrip() throws {
        let first = Date(timeIntervalSince1970: 1_760_000_000)
        let latest = Date(timeIntervalSince1970: 1_760_001_234)
        var msg = ChatMessage(id: "stored-row-42-assistant", role: .assistant, parts: [.text("hello")], timestamp: first, rowId: 42)
        msg.latestTimestamp = latest
        let entry = TranscriptEntry(messages: [msg], meta: [:], savedAt: latest, partial: false, stale: false)
        let decoded = try TranscriptEntry.decode(entry.encoded())
        #expect(decoded.messages.count == 1)
        #expect(decoded.messages[0].timestamp == first)
        #expect(decoded.messages[0].latestTimestamp == latest)
    }

    @Test func activityStoreDeduplicatesProcessClaimsByStoredIdAcrossRuntimeRebind() {
        let store = ActivityStore(client: FakeGatewayClient())
        let claim = ProcessClaim(id: "proc-1", running: true)
        store.setProcessClaims(runtimeId: "old-runtime", profile: "default", storedId: "s-002", [claim])
        #expect(store.processClaims(runtimeId: "old-runtime") == [claim])

        store.setProcessClaims(runtimeId: "new-runtime", profile: "research", storedId: "s-002", [claim])
        #expect(store.processClaims(runtimeId: "old-runtime").isEmpty)
        #expect(store.processClaims(runtimeId: "new-runtime") == [claim])
    }

    @Test func onePasswordMoveFollowTimesOutOnRepeatedOfflineResponses() async {
        let model = OnePasswordMoveModel(origin: "https://example.com")
        model.pause = .milliseconds(1)
        var calls = 0
        model.call = { _, method, _ in
            calls += 1
            if method == "POST" {
                return (200, ["job": "j1", "state": "waiting"])
            }
            // Repeated offline / 503 responses must still advance `looks` and time out instead of looping forever.
            return (503, nil)
        }
        model.find(password: "test-pass")
        for _ in 0..<500 {
            if case .failed(_, let code) = model.phase, code == "timeout" { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        if case .failed(_, let code) = model.phase {
            #expect(code == "timeout")
        } else {
            Issue.record("expected timeout failure, got \(model.phase)")
        }
        #expect(calls >= 240)
    }
}
