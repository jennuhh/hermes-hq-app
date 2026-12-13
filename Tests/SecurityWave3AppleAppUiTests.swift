// Security regressions for Wave 3 Apple WebView, Viewer, Diagnostics, Clipboard, and Debug-Flag Low findings:
// - AWP-08: Single-file loadPageFile access, PageLinkGuard symlink canonicalization, TodoSheet empty-id fallback
// - AWP-09: OpenClawWebSurface sanitized external link policy
// - AWP-10: MediaLoader.purgeBigPreview canonical containment & AttachmentStaging internal safeName
// - AAD-07: Bare gateway host[:port] redaction in DiagnosticsReport.text
// - AAD-09: EnvKeysModel.save failure does not capture secret values in lastAction
// - AAD-10 / SCO-10: MemoPaths.isLocal / MemoPlaybackCache.local canonical containment

import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Security wave 3 apple app UI", .serialized)
struct SecurityWave3AppleAppUiTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - AWP-08: PageLinkGuard canonicalization & TodoSheet empty-id fallback

    @Test func pageLinkGuardCanonicalizesSymlinksAndRejectsOtherFiles() throws {
        let dir = try makeTempDir("awp08-link-guard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appending(path: "page.html")
        let sibling = dir.appending(path: "secret.txt")
        try Data("<h1>ok</h1>".utf8).write(to: target)
        try Data("secret".utf8).write(to: sibling)

        let sameLink = dir.appending(path: "alias.html")
        let evilLink = dir.appending(path: "evil.html")
        try FileManager.default.createSymbolicLink(at: sameLink, withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: evilLink, withDestinationURL: sibling)

        let anchorURL = URL(string: target.absoluteString + "#section-2")!
        let traversalURL = dir.appending(path: "sub").appending(path: "..").appending(path: "secret.txt")
        let httpsURL = URL(string: "https://example.com/page.html")!

        #expect(PageLinkGuard.allowsFileURL(target, matching: target))
        #expect(PageLinkGuard.allowsFileURL(anchorURL, matching: target))
        #expect(PageLinkGuard.allowsFileURL(sameLink, matching: target))
        #expect(!PageLinkGuard.allowsFileURL(sibling, matching: target))
        #expect(!PageLinkGuard.allowsFileURL(evilLink, matching: target))
        #expect(!PageLinkGuard.allowsFileURL(traversalURL, matching: target))
        #expect(!PageLinkGuard.allowsFileURL(httpsURL, matching: target))
    }

    @Test func todoPageFileFallsBackToUUIDWhenSanitizedIdIsEmpty() throws {
        let taskPagesRoot = FileManager.default.temporaryDirectory
            .appending(path: "TaskPages", directoryHint: .isDirectory)
            .resolvingSymlinksInPath().standardizedFileURL

        let fileA = try TodoSheetModel.pageFile(id: "---", title: "Demo", data: Data("<p>a</p>".utf8))
        let fileB = try TodoSheetModel.pageFile(id: "../..", title: "Demo", data: Data("<p>b</p>".utf8))
        let fileC = try TodoSheetModel.pageFile(id: "", title: "Demo", data: Data("<p>c</p>".utf8))
        let fileNormal = try TodoSheetModel.pageFile(id: "task-42!", title: "Demo", data: Data("<p>d</p>".utf8))
        defer {
            for f in [fileA, fileB, fileC, fileNormal] {
                try? FileManager.default.removeItem(at: f.deletingLastPathComponent())
            }
        }

        for f in [fileA, fileB, fileC] {
            let parent = f.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            #expect(parent.path != taskPagesRoot.path, "empty sanitized id must never collapse into shared TaskPages/")
            #expect(parent.deletingLastPathComponent().path == taskPagesRoot.path)
            #expect(UUID(uuidString: parent.lastPathComponent) != nil)
        }
        #expect(fileA.deletingLastPathComponent().lastPathComponent != fileB.deletingLastPathComponent().lastPathComponent)
        #expect(fileNormal.deletingLastPathComponent().lastPathComponent == "task42")
    }

    // MARK: - AWP-09: OpenClawWebSurface sanitized external display URLs

    @Test func openClawSanitizedDisplayURLStripsSensitiveTokens() throws {
        let raw = try #require(URL(string: "https://portal.example.com/view?openclaw_portal=abc&bt=def&token=ghi&access_token=jkl&ticket=mno&tab=home"))
        let sanitized = OpenClawWebSurfacePolicy.sanitizedDisplayURL(raw)
        let str = sanitized.absoluteString
        #expect(!str.contains("openclaw_portal"))
        #expect(!str.contains("bt="))
        #expect(!str.contains("token="))
        #expect(!str.contains("access_token"))
        #expect(!str.contains("ticket="))
        #expect(str.contains("tab=home"))
    }

    // MARK: - AWP-10: MediaLoader.purgeBigPreview canonical containment & AttachmentStaging internal safeName

    @Test func purgeBigPreviewRequiresCanonicalDirect64HexChildUnderCachesHQNMediaFiles() throws {
        let caches = try makeTempDir("awp10-caches")
        let outside = try makeTempDir("awp10-outside")
        defer {
            try? FileManager.default.removeItem(at: caches)
            try? FileManager.default.removeItem(at: outside)
        }

        let validHash = String(repeating: "a1", count: 32)
        let accountKey = AttachmentStaging.accountKey("https://demo.example.com")
        let filesRoot = caches
            .appending(path: "HQNMedia", directoryHint: .isDirectory)
            .appending(path: accountKey, directoryHint: .isDirectory)
            .appending(path: "files", directoryHint: .isDirectory)

        // 1. Valid direct 64-hex child exceeding limit -> purged.
        let validDir = filesRoot.appending(path: validHash, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: validDir, withIntermediateDirectories: true)
        let validFile = validDir.appending(path: "video.mp4")
        try Data(repeating: 0x41, count: 256).write(to: validFile)
        #expect(MediaLoader.purgeableBigPreviewParent(for: validFile, cachesRoot: caches) != nil)
        MediaLoader.shared.purgeBigPreview(validFile, limit: 100, cachesRoot: caches)
        #expect(!FileManager.default.fileExists(atPath: validDir.path))

        // 2. Valid path below limit -> kept.
        try FileManager.default.createDirectory(at: validDir, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 32).write(to: validFile)
        MediaLoader.shared.purgeBigPreview(validFile, limit: 100, cachesRoot: caches)
        #expect(FileManager.default.fileExists(atPath: validFile.path))

        // 3. Outside caches whose path happens to contain `/HQNMedia/` -> rejected and untouched.
        let decoyDir = outside
            .appending(path: "HQNMedia", directoryHint: .isDirectory)
            .appending(path: accountKey, directoryHint: .isDirectory)
            .appending(path: "files", directoryHint: .isDirectory)
            .appending(path: validHash, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: decoyDir, withIntermediateDirectories: true)
        let decoyFile = decoyDir.appending(path: "keep.bin")
        try Data(repeating: 0x43, count: 256).write(to: decoyFile)
        #expect(MediaLoader.purgeableBigPreviewParent(for: decoyFile, cachesRoot: caches) == nil)
        MediaLoader.shared.purgeBigPreview(decoyFile, limit: 100, cachesRoot: caches)
        #expect(FileManager.default.fileExists(atPath: decoyFile.path))

        // 4. Non-64-hex parent folder under files/ -> rejected.
        let badHashDir = filesRoot.appending(path: "short-hash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: badHashDir, withIntermediateDirectories: true)
        let badHashFile = badHashDir.appending(path: "big.bin")
        try Data(repeating: 0x44, count: 256).write(to: badHashFile)
        #expect(MediaLoader.purgeableBigPreviewParent(for: badHashFile, cachesRoot: caches) == nil)
        MediaLoader.shared.purgeBigPreview(badHashFile, limit: 100, cachesRoot: caches)
        #expect(FileManager.default.fileExists(atPath: badHashFile.path))

        // 5. Nested subdirectory under <64-hex> -> rejected.
        let nestedDir = validDir.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appending(path: "big.bin")
        try Data(repeating: 0x45, count: 256).write(to: nestedFile)
        #expect(MediaLoader.purgeableBigPreviewParent(for: nestedFile, cachesRoot: caches) == nil)

        // 6. Traversal `..` out of files/<64-hex> into originals/ -> rejected.
        let originalsDir = caches
            .appending(path: "HQNMedia", directoryHint: .isDirectory)
            .appending(path: accountKey, directoryHint: .isDirectory)
            .appending(path: "originals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: originalsDir, withIntermediateDirectories: true)
        let origFile = originalsDir.appending(path: "keep.jpg")
        try Data(repeating: 0x46, count: 256).write(to: origFile)
        let traversal = validDir.appending(path: "..").appending(path: "..").appending(path: "originals").appending(path: "keep.jpg")
        #expect(MediaLoader.purgeableBigPreviewParent(for: traversal, cachesRoot: caches) == nil)
        MediaLoader.shared.purgeBigPreview(traversal, limit: 100, cachesRoot: caches)
        #expect(FileManager.default.fileExists(atPath: origFile.path))

        // 7. Symlink inside valid <64-hex> pointing outside -> rejected and target untouched.
        let outsideTarget = outside.appending(path: "outside-big.bin")
        try Data(repeating: 0x47, count: 256).write(to: outsideTarget)
        let symlinkFile = validDir.appending(path: "link.bin")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: outsideTarget)
        #expect(MediaLoader.purgeableBigPreviewParent(for: symlinkFile, cachesRoot: caches) == nil)
        MediaLoader.shared.purgeBigPreview(symlinkFile, limit: 100, cachesRoot: caches)
        #expect(FileManager.default.fileExists(atPath: outsideTarget.path))
    }

    @Test func attachmentStagingEnforcesSafeNameInternallyForCopyInAndWrite() throws {
        let base = try makeTempDir("awp10-staging")
        defer { try? FileManager.default.removeItem(at: base) }
        let staging = AttachmentStaging(accountId: "https://demo.example.com", base: base)

        let source = base.appending(path: "src.txt")
        try Data("hello".utf8).write(to: source)

        let id1 = UUID().uuidString
        let copied = try staging.copyIn(source, id: id1, name: "../../escape.txt")
        #expect(copied.lastPathComponent == "escape.txt")
        #expect(copied.deletingLastPathComponent().lastPathComponent == id1)
        #expect(FileManager.default.fileExists(atPath: copied.path))

        let id2 = UUID().uuidString
        let copiedDotDot = try staging.copyIn(source, id: id2, name: "..")
        #expect(copiedDotDot.lastPathComponent == "attachment")
        #expect(copiedDotDot.deletingLastPathComponent().lastPathComponent == id2)

        let id3 = UUID().uuidString
        let written = try staging.write(Data("payload".utf8), id: id3, name: "../sub/a:b\"c.pdf")
        #expect(written.lastPathComponent == "abc.pdf")
        #expect(written.deletingLastPathComponent().lastPathComponent == id3)
        #expect(FileManager.default.fileExists(atPath: written.path))

        let id4 = UUID().uuidString
        let writtenDot = try staging.write(Data("payload".utf8), id: id4, name: ".")
        #expect(writtenDot.lastPathComponent == "attachment")
        #expect(writtenDot.deletingLastPathComponent().lastPathComponent == id4)
    }

    // MARK: - AAD-07: Bare gateway host[:port] redaction in DiagnosticsReport.text

    @Test func diagnosticsReportTextRedactsBareGatewayHostAndPort() throws {
        let tailHost = "demo-box.tail1234.ts.net"
        let text = DiagnosticsReport.text(
            sections: [
                .init(title: "Gateway", rows: [
                    .init("Address", "\(tailHost):8443"),
                    .init("Open connections", "1", "live"),
                ]),
            ],
            errors: []
        )
        let expectedTag = AppLog.tag(tailHost)
        #expect(text.contains("Gateway\n  Address: \(expectedTag)\n"))
        #expect(!text.contains(tailHost))
        #expect(!text.contains("8443"))

        // IPv4 + port, IPv6 + port, case normalization, idempotency, Unknown.
        #expect(DiagnosticsReport.redactedAddress("192.168.1.50:9119") == AppLog.tag("192.168.1.50"))
        #expect(DiagnosticsReport.redactedAddress("[fd7a:115c::1]:8080") == AppLog.tag("[fd7a:115c::1]"))
        #expect(!DiagnosticsReport.redactedAddress("[fd7a:115c::1]:8080").contains("fd7a"))
        #expect(!DiagnosticsReport.redactedAddress("[fd7a:115c::1]:8080").contains("8080"))
        #expect(DiagnosticsReport.redactedAddress("My-Host.Example.COM") == AppLog.tag("my-host.example.com"))
        #expect(DiagnosticsReport.redactedAddress(expectedTag) == expectedTag)
        #expect(DiagnosticsReport.redactedAddress("Unknown") == "Unknown")

        // DiagnosticsSnapshot keeps local address clear while exported .text redacts it.
        let account = GatewayAccount(
            id: "https://\(tailHost):8443|me",
            baseURL: URL(string: "https://\(tailHost):8443")!,
            kind: .password,
            username: "me",
            label: tailHost
        )
        let localAddress = DiagnosticsSnapshot.address(account)
        #expect(localAddress == "\(tailHost):8443")
        let snapshot = DiagnosticsSnapshot(sections: [.init(title: "Gateway", rows: [.init("Address", localAddress)])])
        #expect(snapshot.text.contains("  Address: \(expectedTag)"))
        #expect(!snapshot.text.contains(tailHost))
        #expect(!snapshot.text.contains("8443"))
    }

    // MARK: - AAD-09: EnvKeysModel.save failure does not capture secret values in lastAction

    @Test func envKeysModelSaveFailureDoesNotRetainSecretInLastAction() async {
        struct FakeSaveError: Error {}
        let model = EnvKeysModel(api: nil, readOnly: false)
        model.store = EnvKeyStore(
            load: { [] },
            save: { _, _ in throw FakeSaveError() },
            remove: { _ in },
            removeFooter: { _ in "" }
        )

        let ok = await model.save("DEMO_API_SECRET", "sk-example-0000000000000000")
        #expect(!ok)
        #expect(model.failure != nil)
        #expect(model.lastAction == nil, "failed secret save must not capture plaintext value in lastAction")
    }

    // MARK: - AAD-10: MemoPaths.isLocal & MemoPlaybackCache.local canonical containment

    @Test func memoPathsAndPlaybackCacheRejectTraversalAndSymlinkEscapes() throws {
        let prevSupport = MemoPaths.supportBase
        let prevCaches = MemoPaths.cachesBase
        let sandbox = try makeTempDir("aad10-memo")
        let outsideBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "/tmp")
        let outside = outsideBase.appending(path: "aad10-outside-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        MemoPaths.supportBase = sandbox.appending(path: "support", directoryHint: .isDirectory)
        MemoPaths.cachesBase = sandbox.appending(path: "caches", directoryHint: .isDirectory)
        defer {
            MemoPaths.supportBase = prevSupport
            MemoPaths.cachesBase = prevCaches
            try? FileManager.default.removeItem(at: sandbox)
            try? FileManager.default.removeItem(at: outside)
        }

        let key = MemoPaths.accountKey("https://demo.example.com")
        let validFile = MemoPaths.newRecording(key, ext: "m4a")
        try FileManager.default.createDirectory(at: validFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: validFile)

        let outsideFile = outside.appending(path: "secret.m4a")
        try Data("outside".utf8).write(to: outsideFile)

        let escapeLink = MemoPaths.memos(key).appending(path: "escape.m4a")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideFile)

        let traversalFromMemos = MemoPaths.memosRoot.path + "/../../" + outside.lastPathComponent + "/secret.m4a"
        let traversalFromTmp = NSTemporaryDirectory() + "../../etc/hosts"

        let cache = MemoPlaybackCache(accountKey: key)

        // Valid local recording passes both isLocal and playback cache lookup.
        #expect(MemoPaths.isLocal(validFile.path))
        #expect(cache.local(for: validFile.path) != nil)

        // Dot-dot traversal and symlink escapes must be rejected.
        #expect(!MemoPaths.isLocal(traversalFromMemos))
        #expect(!MemoPaths.isLocal(escapeLink.path))
        #expect(!MemoPaths.isLocal("relative/voice-memo.m4a"))
        #expect(cache.local(for: traversalFromMemos) == nil)
        #expect(cache.local(for: escapeLink.path) == nil)
        #expect(cache.local(for: traversalFromTmp) == nil)

        // Symlink inside temporaryDirectory pointing outside must also be rejected.
        let tmpLink = FileManager.default.temporaryDirectory.appending(path: "aad10-tmp-link-\(UUID().uuidString).m4a")
        try FileManager.default.createSymbolicLink(at: tmpLink, withDestinationURL: outsideFile)
        defer { try? FileManager.default.removeItem(at: tmpLink) }
        #expect(cache.local(for: tmpLink.path) == nil)
    }
}
