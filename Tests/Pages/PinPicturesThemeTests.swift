import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor
struct PinPicturesThemeTests {
    private func setup() -> (PinPictures, GatewayAccount, ArtifactPin) {
        let client = PagesFakeClient()
        let account = GatewayAccount(id: "tile-theme-\(UUID().uuidString)", baseURL: URL(string: "https://example.com")!,
                                     kind: .password, username: "demo", label: "Demo")
        let previews = ArtifactPreviews(client: client, account: account)
        let pictures = PinPictures(account: account, previews: previews)
        let pin = ArtifactPin(kind: .file, value: "/demo/\(UUID().uuidString).html", label: "tile.html",
                              profile: "otto", sessionId: "demo-tiles", sessionTitle: "Demo tiles")
        return (pictures, account, pin)
    }

    private func seed(_ pin: ArtifactPin, account: GatewayAccount, dark: Bool, shape: PageSnapshots.Shape) -> UIImage {
        let traits = HTMLPageSheet.pageTraits(dark: dark)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in
            (dark ? UIColor.black : UIColor.white).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let key = pin.id + "|" + HTMLPageSheet.themeKey(traits) + "|" + shape.key
        ArtifactThumbs.shared.keepPage(image, account, key, generation: 0, askedAt: Date())
        return image
    }

    @Test(arguments: [false, true])
    func oppositeModePictureIsNeverAPlaceholder(dark: Bool) {
        let (pictures, account, pin) = setup()
        defer {
            PagesCache.flush()
            try? FileManager.default.removeItem(at: ArtifactThumbs.folder(account))
        }
        let shape = PageSnapshots.Shape.frame(width: 180, height: 180)
        _ = seed(pin, account: account, dark: !dark, shape: shape)
        let shown = pictures.picture(pin, traits: HTMLPageSheet.pageTraits(dark: dark), pixels: 360, shape: shape)
        #expect(shown == nil, "wait for this mode, not a cached picture of the opposite appearance")
    }

    @Test(arguments: [false, true])
    func resizingKeepsTheSameThemePicture(dark: Bool) {
        let (pictures, account, pin) = setup()
        defer {
            PagesCache.flush()
            try? FileManager.default.removeItem(at: ArtifactThumbs.folder(account))
        }
        let small = PageSnapshots.Shape.frame(width: 180, height: 180)
        let wide = PageSnapshots.Shape.frame(width: 360, height: 180)
        let image = seed(pin, account: account, dark: dark, shape: small)
        let traits = HTMLPageSheet.pageTraits(dark: dark)
        #expect(pictures.picture(pin, traits: traits, pixels: 360, shape: small) === image)
        #expect(pictures.picture(pin, traits: traits, pixels: 720, shape: wide) === image)
    }

    @Test(arguments: [false, true])
    func aLateOppositeModePictureCannotReplaceTheResizeFallback(dark: Bool) {
        let (pictures, account, pin) = setup()
        defer {
            PagesCache.flush()
            try? FileManager.default.removeItem(at: ArtifactThumbs.folder(account))
        }
        let small = PageSnapshots.Shape.frame(width: 180, height: 180)
        let wide = PageSnapshots.Shape.frame(width: 360, height: 180)
        let tall = PageSnapshots.Shape.frame(width: 180, height: 360)
        _ = seed(pin, account: account, dark: dark, shape: small)
        _ = pictures.picture(pin, traits: HTMLPageSheet.pageTraits(dark: dark), pixels: 360, shape: small)
        // An opposite-mode draw may finish after the current mode's draw.
        let opposite = seed(pin, account: account, dark: !dark, shape: wide)
        _ = pictures.picture(pin, traits: HTMLPageSheet.pageTraits(dark: !dark), pixels: 720, shape: wide)
        let shown = pictures.picture(pin, traits: HTMLPageSheet.pageTraits(dark: dark), pixels: 720, shape: tall)
        #expect(shown !== opposite, "a late picture of the opposite theme must never fill a resized tile")
        #expect(pictures.shown(pin, traits: HTMLPageSheet.pageTraits(dark: dark)) == nil)
        #expect(pictures.shown(pin, traits: HTMLPageSheet.pageTraits(dark: !dark)) === opposite)
    }
}
