// The iPhone's More menu uses the same saved choices, slots and change notification as Edit Tabs.
import SwiftUI
import UIKit

@MainActor enum MorePinning {
    /// Snapshot the gateway and layout so a menu left open through a change cannot overwrite a newer edit.
    struct Plan: Equatable {
        let accountID: String
        let rowID: String
        let title: String
        let workspace: String
        let original: [TabChoice]
        let tabs: [TabChoice]
        let target: TabChoice

        init?(row: MoreRow, account: GatewayAccount, workspace: String, saved: [TabChoice]) {
            guard !account.id.isEmpty, row.card == nil, !row.dimmed, !SettingsDirectory.isSetupPage(row.id) else { return nil }
            let choice: TabChoice
            switch row.id {
            case PagesTabs.botsRowID where !account.isOpenClaw: choice = .main(.bots)
            case "jobs": choice = .main(.jobs)
            case "kanban", "artifacts":
                guard !account.isOpenClaw else { return nil }
                choice = row.id == workspace ? .main(.workspace) : .page(row.id)
            default:
                guard TabChoice.pageIDs.contains(row.id) else { return nil }
                choice = .page(row.id)
            }
            let shown = TabOrder.displayed(saved, openClaw: account.isOpenClaw)
            guard !shown.contains(choice) else { return nil }
            accountID = account.id
            rowID = row.id
            title = row.title
            self.workspace = workspace
            original = saved
            tabs = shown
            target = choice
        }

        func adding(replacing old: TabChoice? = nil) -> [TabChoice]? {
            if let old { return TabOrder.replacing(old, with: target, in: tabs) }
            return tabs.count < TabOrder.barLimit ? tabs + [target] : nil
        }

        /// Undo restores the saved layout, including positions OpenClaw does not currently display.
        func canUndo(_ change: [TabChoice], on account: String?, current: [TabChoice]) -> Bool {
            account == accountID && current == change
        }
    }

    private static func plan(_ row: MoreRow, in host: MoreViewController) -> Plan? {
        guard host.traitCollection.userInterfaceIdiom == .phone,
              let main = host.tabBarController as? MainTabController, let pages = main.pages, pages.more === host,
              let account = pages.account, account.id == main.services.account?.id else { return nil }
        return Plan(row: row, account: account, workspace: pages.workspaceRowID, saved: TabOrder.tabs(for: account.id))
    }

    static func canPin(_ row: MoreRow, in host: MoreViewController) -> Bool {
        plan(row, in: host) != nil
    }

    static func menu(for row: MoreRow, in host: MoreViewController) -> UIMenu? {
        guard let request = plan(row, in: host) else { return nil }
        let action = UIAction(title: "Pin to Tab Bar", image: UIImage(systemName: "pin")) { [weak host] _ in
            guard let host else { return }
            pin(request, in: host)
        }
        action.accessibilityIdentifier = "more.pin.\(row.id)"
        return UIMenu(children: [action])
    }

    static func pin(_ row: MoreRow, in host: MoreViewController) {
        if let request = plan(row, in: host) { pin(request, in: host) }
    }

    private static func current(_ request: Plan, in host: MoreViewController) -> MainTabController? {
        guard let main = host.tabBarController as? MainTabController, main.shownTab == .more,
              host.navigationController?.topViewController === host, let pages = main.pages,
              let row = pages.moreSections().lazy.flatMap({ $0.rows() }).first(where: { $0.id == request.rowID }),
              plan(row, in: host) == request else { return nil }
        return main
    }

    private static func pin(_ request: Plan, in host: MoreViewController) {
        if let next = request.adding() {
            apply(next, request: request, in: host)
            return
        }
        guard let main = current(request, in: host) else { return }
        let options = request.tabs.compactMap { tab -> Replacement? in
            guard request.adding(replacing: tab) != nil else { return nil }
            let item = main.placedTab(tagged: tab.tag)?.tabBarItem
            // A saved tab may be temporarily unavailable. It keeps its slot unless explicitly selected.
            return Replacement(id: tab, title: item?.title ?? TabOrderPage.title(tab),
                               image: TabIcons.redrawn(item?.image, pointSize: 20) ?? item?.image, unavailable: item == nil)
        }
        let gateway = SettingsRootModel(services: main.services).gatewayName
        let picker = Picker(gateway: gateway, options: options) { [weak host] old in
            guard let host, let next = request.adding(replacing: old) else { return }
            host.dismiss(animated: true) { [weak host] in
                guard let host else { return }
                apply(next, request: request, in: host)
            }
        }
        let root = UIHostingController(rootView: HQScaledRoot(picker))
        let sheet = ChatSheet.wrap(root, title: "Pin \(request.title)")
        ChatSheet.wrapTitle(root)
        host.present(sheet, animated: true)
    }

    private static func apply(_ next: [TabChoice], request: Plan, in host: MoreViewController) {
        guard let main = current(request, in: host) else { return }
        TabOrder.setTabs(next, for: request.accountID)
        guard main.placedTab(tagged: request.target.tag) != nil, main.placedTab(tagged: HQTab.more.rawValue) != nil else {
            // Keep More and the previous tab if the gateway cannot build the requested layout.
            TabOrder.setTabs(request.original, for: request.accountID)
            HQToast.show("Couldn’t pin \(request.title)", in: host)
            return
        }
        Haptics.play(.selection)
        HQToast.show("\(request.title) pinned to tabs", symbol: "checkmark.circle", action: (title: "Undo", run: { [weak main] in
            guard request.canUndo(next, on: main?.services.account?.id, current: TabOrder.tabs(for: request.accountID)) else { return }
            TabOrder.setTabs(request.original, for: request.accountID)
        }), in: host)
    }

    private struct Replacement: Identifiable {
        let id: TabChoice
        let title: String
        let image: UIImage?
        let unavailable: Bool
    }

    private struct Picker: View {
        let gateway: String
        let options: [Replacement]
        let replace: (TabChoice) -> Void

        var body: some View {
            List {
                Section {
                    ForEach(options) { tab in
                        Button { replace(tab.id) } label: {
                            HStack(spacing: 12) {
                                if let image = tab.image {
                                    Image(uiImage: image).renderingMode(.template).resizable().scaledToFit()
                                        .frame(width: 24, height: 24).foregroundStyle(Color.hqTint).accessibilityHidden(true)
                                }
                                HQFormRow(value: "Replace", valueColor: Color.hqTint, valueFont: Font.hq(.subheadline)) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tab.title).foregroundStyle(Color.hqLabel)
                                        if tab.unavailable {
                                            Text("Not on this gateway").font(Font.hqDetail).foregroundStyle(Color.hqLabel2)
                                        }
                                    }
                                }
                            }
                            .frame(minHeight: 38)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Replace \(tab.title)")
                        .accessibilityIdentifier("more.pin.replace.\(tab.id.key)")
                    }
                } header: {
                    HQSectionLabel { Text("Choose a tab to replace for \(gateway)") }
                }
                .hqSheetRows()
            }
            .settingsList()
            .contentMargins(.top, 12, for: .scrollContent)
        }
    }
}
