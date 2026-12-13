// Audit 14-5: the media store's LRU (256 MiB) and file previews (up to 512 MB). A big preview open in Quick Look is
// neither deleted under it nor the reason everything else goes; one left behind after its time goes first.

import Foundation
import Testing
@testable import HermesHQNative

struct MediaStoreTrimTests {
    private func file(_ url: URL, size: Int64, date: Date) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))   // sparse: the size without the bytes
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test func failedRefreshPreservesKeptFileAndOriginalUntilAtomicReplacement() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "media-replace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = MediaStore(accountId: "replace", base: base)
        let key = "g|a|p|image.jpg"
        let original = store.originalURL(key)
        let preview = store.fileURL(key, name: "image.jpg")
        let old = Data("kept".utf8)
        for target in [original, preview] {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try old.write(to: target)
        }
        let missing = store.partialURL(key)
        #expect(store.adoptDownloadedFile(missing, as: key, name: "image.jpg") == nil)
        #expect(store.adoptDownloaded(missing, as: key) == nil)
        #expect(store.seedFile(key, name: "image.jpg", from: missing) == nil)
        #expect(!store.seedOriginal(key, from: missing))
        #expect(try Data(contentsOf: preview) == old)
        #expect(try Data(contentsOf: original) == old)
        let fresh = Data("fresh".utf8)
        try FileManager.default.createDirectory(at: missing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fresh.write(to: missing)
        #expect(store.adoptDownloadedFile(missing, as: key, name: "image.jpg") == preview)
        #expect(try Data(contentsOf: preview) == fresh)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func partialCleanupKeepsActiveCopiesAndRecentFilesFromAnotherSession() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "media-partials-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = MediaStore(accountId: "partials", base: base)
        let second = MediaStore(accountId: "partials", base: base)
        let current = second.partialURL("still-downloading")
        let folder = current.deletingLastPathComponent()
        let abandoned = folder.appending(path: "previous-launch")
        let recent = folder.appending(path: "recent-other-session")
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        for url in [current, abandoned] { try file(url, size: 4096, date: now.addingTimeInterval(-172800)) }
        try file(recent, size: 4096, date: now.addingTimeInterval(-60))
        store.removeStalePartials(now: now)
        store.trim(to: 1, now: now)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(FileManager.default.fileExists(atPath: current.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }

    @Test func anOpenBigPreviewStaysAndSparesTheRest() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "media-trim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = MediaStore(accountId: "trim", base: base)
        let now = Date()
        let photo = store.originalURL("g|a|p|photo.jpg")
        try file(photo, size: 1 << 20, date: now.addingTimeInterval(-3600))
        let big = store.fileURL("g|a|p|big.mov", name: "big.mov")
        try file(big, size: 300 << 20, date: now)

        store.trim(to: MediaStore.byteLimit, now: now)
        #expect(FileManager.default.fileExists(atPath: big.path), "the preview open now")
        #expect(FileManager.default.fileExists(atPath: photo.path), "not pushed out by the preview")

        // An hour on, its preview never said it closed: it goes, and only it.
        store.trim(to: MediaStore.byteLimit, now: now.addingTimeInterval(3600))
        #expect(!FileManager.default.fileExists(atPath: big.path))
        #expect(FileManager.default.fileExists(atPath: photo.path))
    }
}
