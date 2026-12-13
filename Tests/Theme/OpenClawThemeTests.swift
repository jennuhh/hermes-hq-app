// [openclaw-themes] OpenClaw's side has OpenClaw's own themes and look names (owner 2026-12-07): each side keeps its
// own pick, an id of the other side never lands in a side's key, and the look switch is named for the side.

import Foundation
import Testing
@testable import HermesHQNative

private func defaults() -> UserDefaults {
    let name = "hqn.theme.openclaw.tests.\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: name)!
    suite.removePersistentDomain(forName: name)
    return suite
}

@Suite struct OpenClawThemeTests {
    @Test func openClawListHasItsElevenThemes() {
        let ids = SkinCatalog.openClaw.map(\.id)
        #expect(ids == ["oc-claw", "oc-knot", "oc-dash", "oc-absolutely", "oc-tide", "oc-beacon", "oc-phosphor", "oc-crt",
                        "oc-manuscript", "oc-rose", "oc-miami"])
        #expect(SkinCatalog.list(for: .openClaw).map(\.id) == ids)
        #expect(SkinCatalog.list(for: .hermes) == SkinCatalog.all)
        #expect(Set(ids).isDisjoint(with: SkinCatalog.all.map(\.id)), "no id on both sides")
        #expect(SkinCatalog.skin(SkinCatalog.openClawDefaultID)?.label == "Claw")
        for skin in SkinCatalog.openClaw {
            let dark = skin.dark
            #expect(dark != nil, "\(skin.id) has a dark palette")
            #expect(!skin.label.isEmpty && !skin.description.isEmpty)
            for seeds in [skin.light, dark].compactMap({ $0 }) {
                #expect(seeds.foreground.contrast(with: seeds.background) >= 7, "\(skin.id) text reads")
                #expect(seeds.mutedForeground.contrast(with: seeds.background) >= 4.5, "\(skin.id) secondary text reads")
            }
            #expect(!skin.light.rendersDark && dark?.rendersDark == true, "\(skin.id) light is light, dark is dark")
            #expect(SkinCatalog.side(of: skin.id) == .openClaw)
        }
        #expect(SkinCatalog.side(of: "nous") == .hermes && SkinCatalog.side(of: "retired") == nil)
    }

    @Test func eachSideKeepsItsOwnPick() {
        let suite = defaults()
        let store = ThemeStore(defaults: suite)
        store.pick(skin: "midnight")
        #expect(store.load().skinID == "midnight" && store.load().side == .hermes)

        store.setSide(.openClaw)
        #expect(store.load().skinID == "oc-claw", "OpenClaw starts on Claw")
        #expect(store.load().side == .openClaw)
        store.pick(skin: "oc-phosphor")
        #expect(store.load().skinID == "oc-phosphor")
        #expect(suite.string(forKey: ThemeStore.Key.openClawSkin) == "oc-phosphor")
        #expect(suite.string(forKey: ThemeStore.Key.skin) == "midnight", "the Hermes pick doesn't move")

        store.setSide(.hermes)
        #expect(store.load().skinID == "midnight")
        #expect(suite.object(forKey: ThemeStore.Key.side) == nil, "Hermes is stored as nothing")
        store.setSide(.openClaw)
        #expect(store.load().skinID == "oc-phosphor")
        // Reset forgets both picks but not the side, which follows the account.
        store.reset()
        #expect(store.load().side == .openClaw && store.load().skinID == "oc-claw")
    }

    @Test func aWrongSideIdNeverLeaksOrDraws() {
        let suite = defaults()
        let store = ThemeStore(defaults: suite)
        // Picking the other side's skin is refused on either side.
        store.pick(skin: "oc-miami")
        #expect(suite.object(forKey: ThemeStore.Key.skin) == nil && store.load().skinID == "nous")
        store.setSide(.openClaw)
        store.pick(skin: "ember")
        #expect(suite.object(forKey: ThemeStore.Key.openClawSkin) == nil && store.load().skinID == "oc-claw")
        // A wrong-side id written by hand (or by an old device) draws as that side's default.
        suite.set("ember", forKey: ThemeStore.Key.openClawSkin)
        #expect(store.load().skinID == "oc-claw")
        store.setSide(.hermes)
        suite.set("oc-miami", forKey: ThemeStore.Key.skin)
        #expect(store.load().skinID == "nous")
        // An OpenClaw skin id is never the standard Nous look — Claw paints its own OpenClaw palette in both Native
        // and OpenClaw Look (owner 2026-12-07).
        var state = ThemeState(skinID: "oc-claw")
        state.side = .openClaw
        #expect(state.skin.id == "oc-claw" && state.skinID != SkinCatalog.defaultID)
        #expect(ThemeState(skinID: "retired", side: .openClaw).skin.id == "oc-claw")
        #expect(!Theme.isStandard(state) && !ThemeResolver.resolve(state).isStandardLook)
        #expect(!ThemeResolver.resolve(state).groupedPageIsSystem)
        #expect(ThemeResolver.resolve(state).tokens(dark: false).tint != ThemeResolver.resolve(ThemeState()).tokens(dark: false).tint)
        state.desktopLook = true
        #expect(!Theme.isStandard(state) && !ThemeResolver.resolve(state).isStandardLook)
        #expect(ThemeResolver.resolve(state).tokens(dark: true).page != ThemeResolver.resolve(ThemeState()).tokens(dark: true).page)
        let tide = ThemeState(skinID: "oc-tide", side: .openClaw)
        #expect(!Theme.isStandard(tide) && !ThemeResolver.resolve(tide).groupedPageIsSystem)
        // A preview of an OpenClaw card resolves its own palette whatever the state's side.
        #expect(SkinCatalog.resolved("oc-tide").id == "oc-tide")
    }

    @Test func lookPreviewsMatchTheSwitchWithoutChangingEitherSelection() {
        let store = ThemeStore(defaults: defaults())
        for side in ThemeSide.allCases {
            store.setSide(side)
            for skin in side.skins {
                store.pick(skin: skin.id)
                let native = store.load()
                let look = ThemeStore.previewLook(true, from: native, skinBeforeLook: nil)
                #expect(store.load() == native)
                store.setDesktopLook(true)
                #expect(look == store.load(), "\(skin.id) look")
                let previous = store.defaults.string(forKey: ThemeStore.Key.skinBeforeLook)
                #expect(ThemeStore.previewLook(false, from: look, skinBeforeLook: previous) == native)
                #expect(store.load() == look)
                store.setDesktopLook(false)
                #expect(store.load() == native, "\(skin.id) native")
            }
        }
    }

    @Test func onlyAnExplicitHermesChoiceReplacesTheTemporaryNousSelection() {
        let store = ThemeStore(defaults: defaults())
        store.pick(skin: "ios")
        store.setSide(.openClaw)
        store.setDesktopLook(true)
        store.pick(skin: "oc-miami")
        store.pick(skin: "oc-unknown")
        #expect(store.load().skinID == "oc-miami")
        store.setSide(.hermes)
        func nativePreview() -> String {
            let previous = store.defaults.string(forKey: ThemeStore.Key.skinBeforeLook)
            return ThemeStore.previewLook(false, from: store.load(), skinBeforeLook: previous).skinID
        }
        #expect(nativePreview() == "ios")
        store.pick(skin: "nous")
        #expect(nativePreview() == "nous")
        store.pick(skin: "midnight")
        store.pick(skin: "nous")
        #expect(nativePreview() == "nous")
        store.setDesktopLook(false)
        #expect(store.load().skinID == "nous")
        store.setSide(.openClaw)
        #expect(store.load().skinID == "oc-miami")
    }

    @Test func theLookIsNamedForTheSide() {
        #expect(ThemeSide.hermes.lookName == "Hermes Look" && ThemeSide.hermes.lookShortName == "Hermes")
        #expect(ThemeSide.openClaw.lookName == "OpenClaw Look" && ThemeSide.openClaw.lookShortName == "OpenClaw")
        #expect(ThemeSide(openClaw: true) == .openClaw && ThemeSide(openClaw: false) == .hermes)

        let hermes = SettingsSearch.appRows(for: .hermes)
        let openClaw = SettingsSearch.appRows(for: .openClaw)
        if ThemeFeature.desktopLook {
            #expect(hermes.first { $0.id == "app:desktop-look" }?.label == "Hermes Look")
            #expect(openClaw.first { $0.id == "app:desktop-look" }?.label == "OpenClaw Look")
            #expect(SettingsSearch.results("openclaw look", in: openClaw).map(\.id).contains("app:high-contrast"))
        }
        let themeWords = openClaw.first { $0.id == "app:theme" }?.keywords ?? []
        #expect(themeWords.contains("phosphor") && !themeWords.contains("midnight") && !themeWords.contains("desktop themes"))
        #expect(hermes.first { $0.id == "app:theme" }?.keywords == SettingsSearch.themeKeywords)
        #expect(openClaw.allSatisfy { !$0.keywords.contains("hermes look") })
    }

    /// [portal] A search on an OpenClaw gateway is run on that side's rows whatever side was saved last, so the Hermes
    /// side's theme names never find Theme there: "nous portal" matched it once Hermes Portal joined Nous in the list.
    @Test func aSearchIndexBuiltForOpenClawCarriesNoHermesThemeNames() throws {
        let index = SettingsSearch.index(side: .openClaw).filter(SettingsSearch.isAvailableOnOpenClaw)
        let theme = try #require(index.first { $0.id == "app:theme" })
        #expect(theme.keywords == SettingsSearch.openClawThemeKeywords)
        #expect(!theme.keywords.contains("nous") && !theme.keywords.contains("hermes portal"))
        for query in ["nous portal", "hermes portal", "nous"] {
            #expect(SettingsSearch.results(query, in: [theme]).isEmpty, "\(query)")
        }
        #expect(SettingsSearch.results("nous portal", in: index).isEmpty)
        #expect(SettingsSearch.results("theme", in: index).contains { $0.id == "app:theme" })
        #expect(SettingsSearch.results("gateway theme sync", in: index).contains { $0.id == "app:theme" })
        let lookIndex = SettingsSearch.openClawIndex(connected: false, openClawLook: true)
        #expect(SettingsSearch.results("contour lines", in: lookIndex).map(\.id) == ["app:chat-background"])
        // The Hermes side still finds its themes by name.
        let hermes = SettingsSearch.index(side: .hermes)
        #expect(SettingsSearch.results("hermes portal", in: hermes).contains { $0.id == "app:theme" })
        #expect(!SettingsSearch.results("gateway theme sync", in: hermes).contains { $0.id == "app:theme" })
    }
}
