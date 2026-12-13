// More → GBrain. The destination and tab stay put while the selected bot's plugin changes.
// The installed page still runs inside the normal, profile-bound dashboard sandbox.

import SwiftUI
import UIKit

@MainActor @Observable
final class GBrainHomeModel {
    enum Phase: Equatable {
        case loading, install, disabled, restart, ready(PluginDashboardPage), failed(String)
    }

    let capabilities: CapabilitiesModel
    let installer: PluginInstallState
    private(set) var phase: Phase = .loading
    private(set) var enabling = false
    private let gateway: String?
    private let gatewayReadOnly: Bool

    init(services: any AppServices, profile: String, readOnly: Bool) {
        gateway = services.account?.id
        gatewayReadOnly = readOnly
        capabilities = CapabilitiesModel(services: services, profile: profile, tab: .plugins)
        installer = PluginInstallState(model: capabilities)
        installer.repo = PluginCatalogEntry.gbrain.installIdentifier
    }

    var profile: String { capabilities.profile }
    var botName: String { capabilities.botName }
    var readOnly: Bool { gatewayReadOnly || capabilities.readOnly }
    var busy: Bool { enabling || installer.installing || installer.inspecting }
    var current: Bool { gateway != nil && capabilities.services.account?.id == gateway }

    // A dashboard manifest alone can't distinguish a disabled plugin from an enabled one.
    // Read this bot only, and rescan only if GBrain is enabled but its page is missing.
    func read() async {
        guard current, let store = capabilities.store else {
            phase = .failed(MoreWire.olderHermes)
            return
        }
        guard capabilities.isConnected else {
            phase = .failed("Reconnect to your gateway to open GBrain.")
            return
        }
        do {
            let plugins = try await store.plugins(profile, concurrent: true)
            guard current, !Task.isCancelled else { return }
            capabilities.plugins = plugins
            guard let plugin = capabilities.installedPlugin(for: .gbrain) else {
                installer.already = nil
                if installer.lockedUntil == nil { installer.uncertain = false }
                phase = .install
                return
            }
            guard plugin.enabled else { phase = .disabled; return }
            var rescanned = Set<String>()
            let pages = try await DashboardPagesAPI.pages(store.client, profile: profile,
                                                        installed: readOnly ? [] : [PluginCatalogEntry.gbrainPluginName],
                                                        rescanned: &rescanned)
            guard current, !Task.isCancelled else { return }
            capabilities.dashboardPages = pages
            PluginPagesMore.note(pages, profile: profile, account: gateway)
            phase = pages.first { $0.name == PluginCatalogEntry.gbrainPluginName }.map(Phase.ready) ?? .restart
        } catch {
            guard current, !Task.isCancelled else { return }
            phase = .failed(CapabilitiesStore.isUnknownMethod(error) ? MoreWire.olderHermes :
                            PageStates.scrubbed(CapabilitiesStore.detail(error)))
        }
    }

    func turnOn() async {
        guard phase == .disabled, !busy, current, !readOnly, capabilities.isConnected,
              let store = capabilities.store, let key = capabilities.installedPlugin(for: .gbrain)?.key else { return }
        enabling = true
        defer { enabling = false }
        do {
            let result = try await store.plugin(.toggle(key: key, enable: true), profile: profile)
            if let reason = PluginInstallState.refusal(result) {
                phase = .failed(reason)
                return
            }
            Haptics.play(.success)
            await read()
        } catch {
            phase = .failed(PageStates.scrubbed(CapabilitiesStore.detail(error)))
        }
    }
}

final class GBrainHomeController: UIViewController, KeyRefreshing {
    private let context: MorePages.Context
    private let requested: String?
    private var model: GBrainHomeModel?
    private var readTask: Task<Void, Never>?
    private var content: UIViewController?

    init(context: MorePages.Context, profile: String? = nil) {
        self.context = context
        requested = profile
        super.init(nibName: nil, bundle: nil)
        title = "GBrain"
        navigationItem.largeTitleDisplayMode = .never
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    isolated deinit { readTask?.cancel() }

    private var bots: [Bot] { context.botChoices.filter { !$0.hidden } }

    /// Shortcuts keep the bot chosen in Marketplace or Plugins without changing the user's saved choice.
    static func shortcut(for source: CapabilitiesModel) -> GBrainHomeController? {
        guard let context = MorePages.context, !context.account.isOpenClaw,
              context.account.id == source.services.account?.id,
              context.botChoices.contains(where: { $0.id == source.profile && !$0.hidden }) else { return nil }
        return GBrainHomeController(context: context, profile: source.profile)
    }

    static func initialProfile(visible: [String], installed: [String], saved: String? = nil) -> String? {
        if let saved, visible.contains(saved) { return saved }
        return visible.first(where: installed.contains) ?? visible.first
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if context.bots.isEmpty, let app = context.services as? AppModel, !app.botsLoaded {
            show(MorePageController(title: "GBrain", MoreSkeleton(rows: 3, label: "Loading bots…")))
            readTask?.cancel()
            readTask = Task { [weak self] in
                await app.waitForDiscoveryRoster()
                guard !Task.isCancelled else { return }
                self?.openVisibleBot()
            }
        } else {
            openVisibleBot()
        }
    }

    private func openVisibleBot() {
        let visible = bots.map(\.id)
        if let model, visible.contains(model.profile) {
            // A pinned page can outlive an install, removal or update. Keep the reader and scroll
            // position if it is still the very same dashboard.
            refresh()
        } else {
            let installed = PluginPagesMore.listed().first { $0.page.name == PluginCatalogEntry.gbrainPluginName }
            let saved = requested ?? UserDefaults.standard.string(forKey: MoreBotChoice.key(PluginCatalogEntry.gbrainRowID, context.account))
            select(Self.initialProfile(visible: visible, installed: installed?.profiles ?? [], saved: saved))
        }
    }

    func reconnected() {
        guard viewIfLoaded?.window != nil, !(content is PluginWebPageController) else { return }
        openVisibleBot()
    }

    private func select(_ profile: String?) {
        readTask?.cancel()
        guard let profile, context.services.account?.id == context.account.id else {
            model = nil
            resetBar()
            show(MorePageController(title: "GBrain", MoreEmptyState(symbol: "brain", title: "No Bots Available",
                text: "Connect to a gateway with a visible bot to use GBrain.") { [weak self] in
                Button("Try Again") { self?.select(self?.bots.first?.id) }.hqEmptyActionButtonStyle()
            }))
            return
        }
        let next = GBrainHomeModel(services: context.services, profile: profile, readOnly: context.readOnly)
        model = next
        next.installer.presenter = self
        next.installer.pop = { [weak self, weak next] in
            // The installer releases its busy flag on return from this callback.
            Task { @MainActor [weak self, weak next] in
                guard let self, self.model === next else { return }
                self.refresh()
            }
        }
        showStart(next)
        refresh()
    }

    private func showStart(_ next: GBrainHomeModel) {
        show(MorePageController(title: "GBrain", identifier: "gbrain.home",
                                GBrainStartView(model: next, retry: { [weak self] in self?.refresh() },
                                                enable: { [weak self] in self?.refresh(turnOn: true) },
                                                guide: { [weak self] in
                                                    guard let self, let url = URL(string: "https://github.com/garrytan/gbrain#self-hosted") else { return }
                                                    LinkOpener.open(url, from: self)
                                                })))
    }

    private func refresh(turnOn: Bool = false) {
        guard let model, !model.busy else { return }
        readTask?.cancel()
        updateBar()
        readTask = Task { [weak self] in
            if turnOn { await model.turnOn() } else { await model.read() }
            guard let self, !Task.isCancelled, self.model === model, model.current else { return }
            if case .ready(let page) = model.phase {
                if (self.content as? PluginWebPageController)?.page != page {
                    self.show(PluginWebPageController(page: page, profile: model.profile, botName: model.botName,
                                                     client: self.context.client, services: self.context.services as? AppModel,
                                                     readOnly: model.readOnly))
                }
            } else if self.content is PluginWebPageController {
                if case .failed(let reason) = model.phase {
                    (self.content as? PluginWebPageController)?.noteTrouble(reason)
                    return
                }
                self.showStart(model)
            }
            self.updateBar()
        }
    }

    private func show(_ child: UIViewController) {
        content?.willMove(toParent: nil)
        content?.view.removeFromSuperview()
        content?.removeFromParent()
        content = child
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    private func resetBar() {
        navigationItem.rightBarButtonItems = nil
        navigationItem.subtitle = nil
        #if targetEnvironment(macCatalyst)
        navigationItem.leftBarButtonItem = MacToolBar.lead(title: "GBrain", popUp: nil)
        navigationItem.leftItemsSupplementBackButton = true
        navigationItem.titleView = UIView()
        #endif
    }

    private func updateBar() {
        guard let model else { return }
        resetBar()
        navigationItem.rightBarButtonItems = (content as? PluginWebPageController)?.navigationItem.rightBarButtonItems
        if bots.count > 1 {
            let choices = bots.map { bot in
                UIAction(title: bot.name, state: bot.id == model.profile ? .on : .off) { [weak self] _ in
                    guard let self, self.model?.busy == false, self.model?.profile != bot.id,
                          self.bots.contains(where: { $0.id == bot.id }) else { return }
                    Haptics.play(.selection)
                    MoreBotChoice.save(bot.id, page: PluginCatalogEntry.gbrainRowID, context: self.context)
                    self.select(bot.id)
                }
            }
            PluginWebPageController.addBotMenu(UIMenu(title: "Show For", children: choices), to: navigationItem,
                                                title: "GBrain", bot: model.botName, identifier: "gbrain.bot")
        }
    }

    var keyRefresh: (() -> Void)? {
        (content as? PluginWebPageController)?.keyRefresh ?? { [weak self] in self?.refresh() }
    }
}

private struct GBrainStartView: View {
    var model: GBrainHomeModel
    var retry: () -> Void
    var enable: () -> Void
    var guide: () -> Void

    var body: some View {
        switch model.phase {
        case .loading, .ready:
            MoreSkeleton(rows: 3, label: "Checking GBrain…", retry: retry)
        case .failed(let reason):
            MoreErrorState(title: "Couldn’t Open GBrain", reason: reason, page: "GBrain", unavailableSymbol: "brain", retry: retry)
        case .restart:
            MoreEmptyState(symbol: "arrow.clockwise", title: "Waiting for the GBrain Page",
                           text: "GBrain is on for \(model.botName). Check for hidden plugins in the Hermes dashboard. A new install may need a gateway restart.") {
                Button("Try Again", action: retry).hqEmptyActionButtonStyle()
            }
        case .install, .disabled:
            setup
        }
    }

    private var setup: some View {
        let installing = model.phase == .install
        let installer = model.installer
        let canEnable = model.capabilities.installedPlugin(for: .gbrain)?.key != nil
        return List { Group {
            Section {
                Text(installing ? PluginCatalogEntry.gbrain.about : "The GBrain plugin is turned off for \(model.botName).")
                    .fixedSize(horizontal: false, vertical: true)
                if installing {
                    Text("You’ll also need to install and initialize GBrain on that computer.")
                        .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    Button(action: guide) {
                        Label("GBrain Setup Guide", systemImage: "arrow.up.right.square")
                    }.accessibilityIdentifier("gbrain.guide")
                }
            } header: { HQSectionLabel { Text(installing ? "Connect Your Knowledge Base" : "Plugin Off") } }
            Section {
                Text(PluginCatalogEntry.gbrainDisclosure).fixedSize(horizontal: false, vertical: true)
            } header: { HQSectionLabel { Text("Bot Access") } }
            Section {
                if model.readOnly {
                    Text("This gateway is read-only. Ask a gateway administrator to \(installing ? "install" : "enable") the plugin for \(model.botName).")
                } else if !model.capabilities.isConnected {
                    Text(MorePages.offlineFooter)
                } else if installer.uncertain || installer.already != nil || (!installing && !canEnable) {
                    Text(installer.uncertain ? "The install hasn’t finished reporting its status." : "Check the plugin status in Capabilities for \(model.botName).")
                    Button("Check Again", action: retry)
                } else {
                    Button {
                        guard model.current, !model.busy, !model.readOnly, model.capabilities.isConnected else { return }
                        if installing { installer.ask() } else { enable() }
                    } label: {
                        HStack {
                            if model.busy { ProgressView().tint(Color.hqOnTintFill) }
                            Text(installing ? "Install Plugin for \(model.botName)" : "Turn On for \(model.botName)")
                                .font(Font.hq(.body, weight: .semibold)).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: dp(44))
                    }
                    .hqGlassProminentButtonStyle()
                    .disabled(model.busy || (installing && !installer.canInstall))
                    .accessibilityIdentifier(installing ? "gbrain.install" : "gbrain.enable")
                    .listRowBackground(Color.clear)
                }
            }
        }.hqMacSettingsRowInsets() }
        .settingsList()
        .refreshable { retry() }
    }
}
