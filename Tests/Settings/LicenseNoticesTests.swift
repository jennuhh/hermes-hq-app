// 3x-morepages §7 (U6): the bundled notices are complete: every Swift package Xcode resolved is there at its version,
// Hermes is first, nothing is empty.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

struct LicenseNoticesTests {
    /// The repository's own files (the tests run on the Mac that built them).
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func bundled() async throws -> [LicenseNotice] {
        try #require(await LicenseNotices.load(bundle: Bundle(for: AppDelegate.self)))
    }

    @Test func theBundledListDecodesWithHermesFirstAndNothingEmpty() async throws {
        let notices = try await bundled()
        #expect(notices.first?.name == "Hermes Agent (Nous Research)")
        #expect(notices.dropFirst().map(\.name) == notices.dropFirst().map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        for notice in notices {
            #expect(!notice.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(notice.name)")
            #expect(!notice.license.isEmpty, "\(notice.name) names its license")
        }
        #expect(notices.contains { $0.name == "Lucide" && $0.license == "ISC" })
        #expect(notices.first?.text.contains("Nous Research") == true)
    }

    @Test func everyResolvedPackageIsListedAtItsVersion() async throws {
        let notices = try await bundled()
        let resolved = Self.root.appending(path: "HermesHQNative.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        guard let data = try? Data(contentsOf: resolved) else { return }   // not on this machine (a device run): nothing to compare
        let pins = try #require((try JSONValue.parse(data))["pins"]?.array)
        #expect(!pins.isEmpty)
        for pin in pins {
            let identity = try #require(pin["identity"]?.string)
            let version = pin["state"]?["version"]?.string ?? ""
            let notice = notices.first { $0.name == identity }
            #expect(notice != nil, "\(identity) is in Package.resolved but not in licenses.json (run scripts/licenses.py)")
            #expect(notice?.version == version, "\(identity): licenses.json has \(notice?.version ?? "nothing"), Package.resolved \(version)")
        }
    }

    /// [portal] Mona Sans ships under the SIL Open Font License 1.1, which asks that its copyright line and the licence
    /// go with every copy: the one font the app registers has its notice, with the line from the font's own name table.
    @Test func theRegisteredFontHasItsOpenFontLicenceNotice() async throws {
        let fonts = Bundle(for: AppDelegate.self).object(forInfoDictionaryKey: "UIAppFonts") as? [String]
        #expect(fonts == ["MonaSans.ttf", "Oswald.ttf", "JetBrainsMono-Regular.woff2", "JetBrainsMono-Bold.woff2", "JetBrainsMono-Italic.woff2"])
        let notices = try await bundled()
        let notice = try #require(notices.first { $0.name == "Mona Sans (Hermes Look's font)" })
        #expect(notice.license == "OFL-1.1" && notice.version == "2.000")
        #expect(notice.text.hasPrefix("Copyright 2022 The Mona Sans Project Authors (https://github.com/github/mona-sans), with Reserved Font Name \"Mona\""))
        #expect(notice.text.contains("SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007"))
        #expect(notice.text.contains("PERMISSION & CONDITIONS") && notice.text.contains("OTHER DEALINGS IN THE FONT SOFTWARE."))
        // The file is the one the notice is for: it registered, under the name the notice gives.
        #expect(UIFont.familyNames.contains(Skin.portalSansFamily))
    }

    /// [portal] Oswald and JetBrains Mono, the desktop app's display and mono faces, ship under the same licence: each
    /// has its notice with the copyright line from its own name table, and each file registered.
    @Test func theDisplayAndMonoFontsHaveTheirOpenFontLicenceNotices() async throws {
        let notices = try await bundled()
        let faces = [("Oswald (Hermes Look's title font)", "4.103", "Copyright 2016 The Oswald Project Authors (https://github.com/googlefonts/OswaldFont)", HQFont.portalDisplayFamily),
                     ("JetBrains Mono (Hermes Look's code font)", "2.305", "Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono)", HQFont.portalMonoFamily)]
        for (name, version, line, family) in faces {
            let notice = try #require(notices.first { $0.name == name })
            #expect(notice.license == "OFL-1.1" && notice.version == version && notice.text.hasPrefix(line), "\(name)")
            #expect(notice.text.contains("SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007") && notice.text.contains("OTHER DEALINGS IN THE FONT SOFTWARE."), "\(name)")
            #expect(UIFont.familyNames.contains(family), "\(family) registered")
        }
    }

    @Test func theWordsUnderAName() {
        #expect(LicenseNotice(name: "a", version: "1.2", license: "MIT", text: "x").meta == "1.2 · MIT")
        #expect(LicenseNotice(name: "a", version: "", license: "MIT", text: "x").meta == "MIT")
        #expect(LicenseNotice(name: "a", version: "1.2", license: "", text: "x").meta == "1.2")
        #expect(LicenseNotice(name: "a", version: "", license: "", text: "x").meta == "")
    }

    @Test func aBadFileIsRefusedAndBadEntriesAreSkipped() {
        #expect(LicenseNotices.decode(Data("not json".utf8)) == nil)
        #expect(LicenseNotices.decode(Data("{}".utf8)) == nil)
        #expect(LicenseNotices.decode(Data("[]".utf8)) == nil)
        let mixed = #"[{"name":"zeta","text":"z"},{"name":"","text":"x"},{"name":"empty","text":"  "},7,null,{"name":"zeta","text":"again"},"#
            + #"{"name":"Hermes Agent (Nous Research)","license":"MIT","text":"h"},{"name":"Alpha","version":3,"text":"a"}]"#
        let notices = LicenseNotices.decode(Data(mixed.utf8))
        #expect(notices?.map(\.name) == ["Hermes Agent (Nous Research)", "Alpha", "zeta"])
        #expect(notices?[1].version == "")
    }

    @Test func theWordsAreTheWebs() {
        #expect(LicenseNotices.intro == "This app is built on Hermes Agent by Nous Research and the open-source software below. Tap one to read its license.")
        #expect(LicenseNotices.failure == "The licenses couldn’t load.")
    }
}
