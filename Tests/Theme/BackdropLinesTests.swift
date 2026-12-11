// [openclaw-chat] The OpenClaw Look's contour lines behind chats (App/Theme/BackdropLines.swift): on until turned off,
// chats only, never a picture of the person's own, drawn in the theme's ink on a clear ground; and the Mac's
// breadcrumb words (App/Chat/ChatCrumb.swift).

import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite struct BackdropLinesTests {
    private func pair() -> (app: Backdrop, chats: Backdrop, suite: UserDefaults) {
        let name = "hqn.backdrop.lines.tests.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        let app = Backdrop(place: .app, defaults: suite, folder: folder.appending(path: "app"))
        return (app, Backdrop(place: .chats, app: app, defaults: suite, folder: folder.appending(path: "chats")), suite)
    }

    @Test func theLinesAreOnForChatsUntilTurnedOff() {
        let (app, chats, suite) = pair()
        #expect(chats.lookLines && !app.lookLines, "chats only")
        #expect(!app.drawsLines, "the app's pages never draw them")
        chats.setLookLines(false)
        #expect(!chats.lookLines && !chats.drawsLines && suite.object(forKey: chats.keys.lookLines) != nil)
        #expect(!Backdrop(place: .chats, app: app, defaults: suite).lookLines, "off is kept")
        chats.setLookLines(true)
        #expect(chats.lookLines && suite.object(forKey: chats.keys.lookLines) == nil, "on is the standard: stored as nothing")
        chats.setLookLines(false)
        chats.reset()
        #expect(chats.lookLines && suite.object(forKey: chats.keys.lookLines) == nil)
    }

    @Test func theLinesAreNeverAPictureOfThePersonsOwn() {
        let (_, chats, _) = pair()
        #expect(chats.drawn == nil && chats.chosen == nil && !chats.showsPicture)
        #expect(chats.shows == chats.drawsLines, "with no picture chosen, only the lines can show")
        #expect(chats.shownDim == (chats.drawsLines ? 0 : chats.dim), "the page lays no Dim over the lines")
        chats.setPreset(.ocean)
        #expect(chats.showsPicture == !Theme.isDesktop, "a picture shows in the Native look alone, as before")
    }

    @Test func theLinesAreDrawnInTheInkOnAClearGround() throws {
        let ink = BackdropPreset.Ink(r: 1, g: 1, b: 1)
        let image = try #require(BackdropLines.render(width: 500, height: 400, ink: ink, alpha: 0.5))
        #expect(image.width == 500 && image.height == 400)
        let data = try #require(image.dataProvider?.data as Data?)
        let row = image.bytesPerRow
        func alpha(_ x: Int, _ y: Int) -> UInt8 { data[y * row + x * 4 + 3] }
        // Rows run from the top. The first ring around the top trailing point (530, 60 here; 75 px across) leaves the
        // corner beside it clear, and crosses the top edge 45 px before the point's column.
        #expect(alpha(499, 0) == 0, "no ground: the page shows through")
        #expect((483...487).contains { alpha($0, 0) > 0 }, "a ring crosses the top edge")
        #expect(data.indices.contains { $0 % 4 == 3 && data[$0] > 0 })
        #expect(BackdropLines.render(width: 0, height: 10, ink: ink, alpha: 0.5) == nil)
    }

    @Test func theBreadcrumbSaysTheBotThenTheChat() {
        var crumb = ChatCrumb(bot: "otto", chat: ChatCrumb.mainName, isMain: true)
        #expect(crumb.helpersWords == nil && crumb.spoken == ["otto", "Main"])
        let font = HQFont.system(ofSize: 13, weight: .regular)
        let traits = UITraitCollection(userInterfaceStyle: .dark)
        let main = crumb.lead(font: font, traits: traits)
        #expect(main.string.hasPrefix("otto") && main.string.contains("/"))
        #expect(main.containsAttachments(in: NSRange(location: 0, length: main.length)), "Main has its dot")
        crumb.helpers = 1
        #expect(crumb.helpersWords == "1 helper")
        crumb.helpers = 2
        crumb.working = true
        #expect(crumb.spoken == ["otto", "Main", "Working", "2 helpers"])
        var side = ChatCrumb(bot: "otto", chat: "Release notes draft", isMain: false)
        let quiet = side.lead(font: font, traits: traits)
        #expect(!quiet.containsAttachments(in: NSRange(location: 0, length: quiet.length)), "a quiet side chat has no dot")
        side.working = true
        let busy = side.lead(font: font, traits: traits)
        #expect(busy.containsAttachments(in: NSRange(location: 0, length: busy.length)), "a side chat at work has one")
    }
}
