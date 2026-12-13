import Testing
import UIKit
import UniformTypeIdentifiers
@testable import HermesHQNative

struct RecentMediaTests {
    @MainActor @Test func titlesDescribeSingleMediaAndMultipleItems() {
        var selection = PhotoSelection(remaining: 8)
        #expect(selection.buttonTitle(videoCount: 0) == "Attach 0 items")
        selection.reconcile(["demo-video"])
        #expect(selection.buttonTitle(videoCount: 1) == "Attach 1 video")
        #expect(selection.buttonTitle(videoCount: 0) == "Attach 1 photo")
        selection.reconcile(["demo-video", "demo-photo"])
        for videos in 0...2 {
            #expect(selection.buttonTitle(videoCount: videos) == "Attach 2 items")
        }
        selection.reconcile(["demo-photo"])
        #expect(selection.buttonTitle(videoCount: 0) == "Attach 1 photo")
    }

    @MainActor @Test func videoProviderUsesLibraryMovieImport() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appending(path: "demo.mov")
        try ShareTestMedia.movie(at: movie)
        let counter = LoadCounter()
        let provider = ShareProviders.file(movie, type: .quickTimeMovie, counter: counter)
        // Both pickers use this exact classifier, including providers also offering a preview image.
        provider.registerDataRepresentation(forTypeIdentifier: UTType.jpeg.identifier, visibility: .all) { completion in
            completion(Data(), nil)
            return nil
        }
        let source = AttachmentPickerCoordinator.librarySource(provider)
        guard case .library(let picked, let isMovie) = source else {
            Issue.record("Expected the shared library source")
            return
        }
        #expect(picked === provider)
        #expect(isMovie)
        let staging = AttachmentStaging(accountId: "demo", base: folder)
        let attachment = try await LibraryImport.load(picked, movie: isMovie, id: UUID().uuidString,
                                                      staging: staging, progress: { _ in })
        #expect(counter.total == 1)
        #expect(attachment.kind == .file)
        #expect(attachment.byteSize > 0 && attachment.byteSize <= AttachmentStaging.maxItemBytes)
        #expect(UTType(attachment.typeIdentifier)?.conforms(to: .movie) == true)
        #expect(attachment.pixelWidth == nil && attachment.pixelHeight == nil)
        #expect(AttachmentImporter.thumbnail(attachment, staging: staging, scale: 2) == nil)
        let result = try #require(staging.url(for: attachment))
        #expect(try await ShareTestMedia.locations(inMovieAt: result).isEmpty)
        let facts = try await ShareTestMedia.facts(ofMovieAt: result)
        #expect(facts.playable && facts.videoTracks == 1)
        #expect(abs(facts.seconds - 1) < 0.1)
    }

    @MainActor @Test func oversizedVideoProviderIsRefusedBeforeCopying() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appending(path: "large-demo.mov")
        FileManager.default.createFile(atPath: movie.path, contents: nil)
        let file = try FileHandle(forWritingTo: movie)
        try file.truncate(atOffset: UInt64(AttachmentStaging.maxItemBytes + 1))
        try file.close()
        let provider = ShareProviders.file(movie, type: .quickTimeMovie)
        let staging = AttachmentStaging(accountId: "demo", base: folder)
        let id = UUID().uuidString
        do {
            _ = try await LibraryImport.load(provider, movie: true, id: id, staging: staging, progress: { _ in })
            Issue.record("An oversized video must not attach")
        } catch let error as AttachmentPrepareError {
            guard case .tooLarge = error else { Issue.record("Expected the normal size limit"); return }
        }
        #expect(!FileManager.default.fileExists(atPath: staging.root.appending(path: id).path))
    }

    @MainActor @Test func imageProviderRemainsAnImage() {
        let provider = NSItemProvider(object: UIImage())
        guard case .library(let picked, let isMovie) = AttachmentPickerCoordinator.librarySource(provider) else {
            Issue.record("Expected a library source")
            return
        }
        #expect(picked === provider)
        #expect(!isMovie)
    }
}
