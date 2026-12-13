import CoreText
import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@MainActor struct HackPreparationTests {
    @Test func coldFailureIsSharedButRetryable() async throws {
        let attempts = Mutex(0)
        let preparation = TerminalSettings.HackPreparation {
            attempts.withLock { $0 += 1 }
            return false
        }
        let first = try #require(preparation.start())
        let second = try #require(preparation.start())
        await first.value
        await second.value
        #expect(attempts.withLock { $0 } == 1)
        #expect(!preparation.ready)
        let retry = try #require(preparation.start())
        await retry.value
        #expect(attempts.withLock { $0 } == 2)
        #expect(!preparation.ready)
    }

    @Test func bothFacesRequiredBeforeWarmPath() async throws {
        await TerminalSettings.prepareHack()
        let preparation = TerminalSettings.HackPreparation()
        let first = try #require(preparation.start())
        await first.value
        #expect(preparation.ready)
        #expect(preparation.start() == nil)
        #expect(TerminalSettings.font(size: 13, face: .hack).fontName == "HackNFM-Regular")
        #expect(TerminalSettings.font(size: 13, face: .hack, bold: true).fontName == "HackNFM-Bold")
    }

    @Test(arguments: ["Regular", "Bold"])
    func coldCacheRepairsCorruptionAndEvictsRejectedFace(weight: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var file: URL?
        func install() -> Bool {
            TerminalSettings.installHackFace(weight: weight, cacheDirectory: dir) { url in
                file = url
                guard let provider = CGDataProvider(url: url as CFURL), let face = CGFont(provider),
                      let name = face.postScriptName else { return false }
                return name as String == "HackNFM-\(weight)"
            }
        }
        try #require(install())
        let url = try #require(file)
        try #require(url.path.hasPrefix(dir.path))
        let original = try Data(contentsOf: url)
        var damaged = original
        damaged[damaged.count - 1] ^= 1 // still full-sized and potentially accepted by Core Text
        try damaged.write(to: url, options: .atomic)
        try #require(install())
        let repaired = try Data(contentsOf: url)
        #expect(repaired == original)
        var calls = 0
        let accepted = TerminalSettings.installHackFace(weight: weight, cacheDirectory: dir) { _ in
            calls += 1
            return false
        }
        #expect(!accepted)
        #expect(calls == 2) // valid cache, then one fresh unpack
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(install())
    }
}
