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
}
