// [model-facts] Owner 2026-11-10 (design pick 3): a model's row in the Models sheet says its context and price.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite struct ModelRowFactTests {
    @Test func aPriceShortensToInSlashOut() {
        #expect(ModelPanelModel.shortPrice("$5.00 in · $25.00 out") == "$5 / $25")
        #expect(ModelPanelModel.shortPrice("$0.30 in · $1.25 out") == "$0.30 / $1.25")
        #expect(ModelPanelModel.shortPrice("$3.00 in") == "$3")
        #expect(ModelPanelModel.shortPrice("Included") == "Included")
        #expect(ModelPanelModel.shortPrice("Free") == "Free")
    }

    @Test func theLegendNamesBothFigures() {
        #expect(ModelPanelModel.rowFactLegend == "Prices are in / out per 1M tokens.")
    }

    @MainActor @Test func reusedCellIgnoresStalePreferredMaxLayoutWidth() {
        let width: CGFloat = 353
        let longModel = ModelChoice(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", provider: "openrouter", providerName: "OpenRouter")
        let fact = ("1M · $0.12 / $0.48", "1M context, $0.12 / $0.48 per 1M")

        let fresh = ModelRowCell(style: .default, reuseIdentifier: ModelRowCell.reuse)
        fresh.configure(longModel, subtitle: nil, fact: fact, rowWidth: width, selected: false, favorite: false, offline: false)
        let freshFact = fresh.contentView.subviews.compactMap { $0 as? UILabel }.first
        #expect(freshFact?.isHidden == true)

        // Simulate a reused cell whose multiline title label retained a narrow preferredMaxLayoutWidth from a prior row.
        let reused = ModelRowCell(style: .default, reuseIdentifier: ModelRowCell.reuse)
        let stack = reused.contentView.subviews.compactMap { $0 as? UIStackView }.first
        let titleLabel = stack?.arrangedSubviews.first as? UILabel
        titleLabel?.preferredMaxLayoutWidth = 80
        reused.configure(longModel, subtitle: nil, fact: fact, rowWidth: width, selected: false, favorite: true, offline: false)
        let reusedFact = reused.contentView.subviews.compactMap { $0 as? UILabel }.first
        #expect(reusedFact?.isHidden == true)
        #expect(titleLabel?.preferredMaxLayoutWidth == 0)
    }

    @MainActor @Test func togglingFavoriteKeepsFactPlacementConsistent() {
        final class DataSource: NSObject, UITableViewDataSource {
            var sections: [[(ModelChoice, String?, String)]] = []
            func numberOfSections(in tableView: UITableView) -> Int { sections.count }
            func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].count }
            func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
                let cell = tableView.dequeueReusableCell(withIdentifier: ModelRowCell.reuse, for: indexPath) as! ModelRowCell
                let (model, subtitle, factText) = sections[indexPath.section][indexPath.row]
                let rowWidth = tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right
                cell.configure(model, subtitle: subtitle, fact: (factText, factText), rowWidth: rowWidth,
                               selected: model.id == "gpt-6.2-sol", favorite: false, offline: false)
                return cell
            }
        }

        let ds = DataSource()
        let openRouter: [(ModelChoice, String?, String)] = [
            (ModelChoice(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", provider: "openrouter", providerName: "OpenRouter"), nil, "1M · $0.12 / $0.48"),
            (ModelChoice(id: "glm-5.3-flash", name: "GLM 5.3 Flash", provider: "openrouter", providerName: "OpenRouter"), nil, "1M · $0.04 / $0.18"),
            (ModelChoice(id: "ergo-1.0", name: "Ergo 1.0", provider: "openrouter", providerName: "OpenRouter"), nil, "1M · $1 / $3"),
        ]
        let codex: [(ModelChoice, String?, String)] = [
            (ModelChoice(id: "gpt-6.2-sol", name: "GPT 6.2 Sol", provider: "openai", providerName: "ChatGPT or Codex Subscription"), nil, "1M · Included"),
            (ModelChoice(id: "gpt-6.2-astra", name: "GPT 6.2 Astra", provider: "openai", providerName: "ChatGPT or Codex Subscription"), nil, "1M · Included"),
            (ModelChoice(id: "gpt-6.1-terra", name: "GPT 6.1 Terra", provider: "openai", providerName: "ChatGPT or Codex Subscription"), nil, "1M · Included"),
            (ModelChoice(id: "gpt-6-luna", name: "GPT 6 Luna", provider: "openai", providerName: "ChatGPT or Codex Subscription"), nil, "1M · Included"),
        ]
        ds.sections = [openRouter, codex]

        let table = UITableView(frame: CGRect(x: 0, y: 0, width: 393, height: 852), style: .insetGrouped)
        table.register(ModelRowCell.self, forCellReuseIdentifier: ModelRowCell.reuse)
        table.estimatedRowHeight = 44
        table.rowHeight = UITableView.automaticDimension
        table.dataSource = ds
        table.reloadData()
        table.layoutIfNeeded()

        func snapshot(_ sectionOffset: Int) -> [(String, Bool)] {
            var out: [(String, Bool)] = []
            for s in sectionOffset..<ds.sections.count {
                for r in 0..<ds.sections[s].count {
                    guard let cell = table.cellForRow(at: IndexPath(row: r, section: s)) else { continue }
                    let factLabel = cell.contentView.subviews.compactMap { $0 as? UILabel }.first
                    out.append((ds.sections[s][r].0.name, factLabel?.isHidden ?? true))
                }
            }
            return out
        }

        let before = snapshot(0)
        ds.sections.insert([(openRouter[0].0, "OpenRouter", openRouter[0].2)], at: 0)
        table.reloadData()
        table.layoutIfNeeded()
        let after = snapshot(1)

        #expect(before.count == after.count)
        for (b, a) in zip(before, after) {
            #expect(b.1 == a.1, "\(b.0): before factHidden=\(b.1) after factHidden=\(a.1)")
        }
    }

    @MainActor @Test func sheetCellsAlwaysPaintCardBackgroundEvenWhenDetached() {
        let model = ModelChoice(id: "gpt-6.2-sol", name: "GPT 6.2 Sol", provider: "openai-codex", providerName: "OpenAI")
        let row = SlashCatalog.Row(command: "/status", description: "Show status", skill: false)
        let cells: [UITableViewCell] = [
            {
                let c = ModelRowCell(style: .default, reuseIdentifier: ModelRowCell.reuse)
                c.configure(model, subtitle: nil, fact: ("1M · Included", "1M context"), rowWidth: 353,
                            selected: false, favorite: false, offline: false)
                return c
            }(),
            {
                let c = CommandRowCell(style: .default, reuseIdentifier: CommandRowCell.reuse)
                c.configure(row, favorite: false, inFavorites: false)
                return c
            }(),
        ]
        for cell in cells {
            for dark in [false, true] {
                for glass in [false, true] {
                    let traits = UITraitCollection { t in
                        t.userInterfaceStyle = dark ? .dark : .light
                        t.userInterfaceLevel = .elevated
                        t[GlassSheetTrait.self] = glass
                    }
                    let state = UICellConfigurationState(traitCollection: traits)
                    cell.configurationUpdateHandler?(cell, state)
                    let bg = cell.backgroundConfiguration
                    #expect(bg?.backgroundColor === HQPalette.sheetCard,
                            "detached \(type(of: cell)) dark=\(dark) glass=\(glass) should use HQPalette.sheetCard")
                    let resolved = bg?.resolvedBackgroundColor(for: cell.tintColor).resolvedColor(with: traits)
                    let expected = HQPalette.sheetCard.resolvedColor(with: traits)
                    #expect(resolved == expected)
                }
            }
        }
    }

    @MainActor @Test func togglingFavoritesUpdatesIncrementallyWithoutDroppingRowBackgrounds() {
        final class StubChat: ChatModelControlling {
            let client: any GatewayClient = FakeGatewayClient()
            let account = GatewayAccount(id: "http://example.com:9119|me", baseURL: URL(string: "http://example.com:9119")!,
                                         kind: .password, username: "me", label: "example")
            var profileParam: String?
            var runtimeSessionId: String? = "rt-1"
            var connection: ConnectionState = .ready
            var modelState = ChatModelState(model: "gpt-6.2-sol", provider: "openai-codex", reasoningEffort: "medium", fast: false)
            func sessionCall(_ method: String, timeout: Duration, runtime: SessionCallRuntime,
                             params: @escaping (String?) -> [String: JSONValue]) async throws -> JSONValue { .object([:]) }
            func applyModelSwitch(_ model: String, provider: String) { modelState.model = model; modelState.provider = provider }
            func applyReasoning(_ effort: String) {}
            func applyFast(_ on: Bool) {}
            func applyApprovalMode(_ mode: String) {}
            func applyYolo(_ on: Bool) {}
        }

        let suite = "hq.models.fav.bg.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = ModelPrefs(accountId: "http://example.com:9119|me", defaults: defaults)
        prefs.setFavorites([
            "openai-codex::gpt-6.2-sol",
            "openai-codex::gpt-6.1-terra",
            "openai-codex::gpt-6.1-sol",
            "cursor::composer-2.5",
            "cursor::grok-4.7",
        ])
        prefs.setFoldedProviders(["openrouter"])
        let cache = ModelCatalogCache()
        let chat = StubChat()
        let ctx = ModelMenuContext(chat: chat, prefs: prefs, cache: cache)
        let options = ModelOptions(providers: [
            ModelProviderRow(slug: "openrouter", name: "OpenRouter",
                             models: ["m1", "m2", "m3"], aliases: [], capabilities: [:]),
            ModelProviderRow(slug: "openai-codex", name: "ChatGPT or Codex Subscription",
                             models: ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-luna"],
                             aliases: [], capabilities: [:]),
            ModelProviderRow(slug: "cursor", name: "Cursor Subscription",
                             models: ["composer-2.5", "opus-5.5", "sonnet-5.5", "grok-4.7", "gemini-4-neon", "extra-1", "extra-2"],
                             aliases: [], capabilities: [:]),
        ], model: "gpt-6.2-sol", provider: "openai-codex")
        cache.store(options, for: ctx.key)
        ctx.noteCatalog(cache.cached(ctx.key), raw: options)

        let nav = ModelSheetViewController.make(context: ctx, query: nil, onPick: { _ in })
        let sheet = nav.viewControllers.first as! ModelSheetViewController
        let host = UIViewController()
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        }
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        host.present(nav, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        MenusSheet.expand(sheet)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        sheet.tableView.contentOffset.y = 140
        sheet.tableView.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        func samplePixel(in image: UIImage, at pt: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8) {
            guard let cg = image.cgImage else { return (0, 0, 0) }
            let scale = image.scale
            let px = max(0, min(cg.width - 1, Int(pt.x * scale)))
            let py = max(0, min(cg.height - 1, Int(pt.y * scale)))
            var rgba: [UInt8] = [0, 0, 0, 0]
            let cs = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                   space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(cg, in: CGRect(x: -px, y: -(cg.height - 1 - py), width: cg.width, height: cg.height))
            }
            return (rgba[0], rgba[1], rgba[2])
        }

        func verifyVisibleCardBackgrounds(_ step: String) {
            sheet.tableView.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            let img = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let marginPx = samplePixel(in: img, at: CGPoint(x: 4, y: window.bounds.height * 0.5))
            for cell in sheet.tableView.visibleCells {
                #expect(cell.backgroundConfiguration?.backgroundColor === HQPalette.sheetCard,
                        "\(step): \(cell.accessibilityIdentifier ?? "") should keep HQPalette.sheetCard")
                let rectInWin = cell.convert(cell.bounds, to: window)
                guard rectInWin.midY > 200 && rectInWin.midY < window.bounds.height - 20 else { continue }
                let cellPx = samplePixel(in: img, at: CGPoint(x: rectInWin.minX + 180, y: rectInWin.minY + 6))
                let matchesMargin = abs(Int(cellPx.r) - Int(marginPx.r)) <= 3
                    && abs(Int(cellPx.g) - Int(marginPx.g)) <= 3
                    && abs(Int(cellPx.b) - Int(marginPx.b)) <= 3
                #expect(!matchesMargin, "\(step): \(cell.accessibilityIdentifier ?? "") rendered with page color \(cellPx) instead of card")
            }
        }

        func providerCell(_ key: String) -> UITableViewCell? {
            for cell in sheet.tableView.visibleCells where cell.accessibilityIdentifier == "models.row.\(key)" {
                if let path = sheet.tableView.indexPath(for: cell), path.section > 0 { return cell }
            }
            return nil
        }

        func tapStar(_ key: String) {
            guard let cell = providerCell(key),
                  let btn = cell.contentView.subviews.compactMap({ $0 as? UIButton }).first else {
                Issue.record("Missing visible provider cell for \(key)")
                return
            }
            btn.sendActions(for: .primaryActionTriggered)
        }

        verifyVisibleCardBackgrounds("initial")
        let astraBefore = providerCell("openai-codex::gpt-6.2-astra")
        let terraTopBefore = sheet.debugRowTop("openai-codex::gpt-6.1-terra", provider: "openai-codex")

        // Unstar terra, then re-star terra, then star & unstar luna
        tapStar("openai-codex::gpt-6.1-terra")
        verifyVisibleCardBackgrounds("after unstar terra")
        #expect(providerCell("openai-codex::gpt-6.2-astra") === astraBefore,
                "unaffected provider cell should stay alive in place without reloadData recycling")
        if let beforeY = terraTopBefore, let afterY = sheet.debugRowTop("openai-codex::gpt-6.1-terra", provider: "openai-codex") {
            #expect(abs(afterY - beforeY) <= 1.5, "tapped row should hold its on-screen position (before=\(beforeY), after=\(afterY))")
        }

        tapStar("openai-codex::gpt-6.1-terra")
        verifyVisibleCardBackgrounds("after restar terra")
        #expect(providerCell("openai-codex::gpt-6.2-astra") === astraBefore)

        tapStar("openai-codex::gpt-6-luna")
        verifyVisibleCardBackgrounds("after star luna")
        #expect(providerCell("openai-codex::gpt-6.2-astra") === astraBefore)

        tapStar("openai-codex::gpt-6-luna")
        verifyVisibleCardBackgrounds("after unstar luna")
        #expect(providerCell("openai-codex::gpt-6.2-astra") === astraBefore)

        // Transition Favorites from 1 -> 0 -> 1 (delete section 0, then insert section 0)
        prefs.setFavorites(["openai-codex::gpt-6.2-sol"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        sheet.tableView.contentOffset.y = 0
        sheet.tableView.layoutIfNeeded()
        tapStar("openai-codex::gpt-6.2-sol")
        verifyVisibleCardBackgrounds("after deleting last favorite")
        tapStar("openai-codex::gpt-6.2-sol")
        verifyVisibleCardBackgrounds("after inserting first favorite")
    }
}
