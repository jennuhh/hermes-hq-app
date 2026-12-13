// [shopping-payments] Settings › Shopping & Payments: one home for Stripe Link, Shop Pay, and fallback vault cards.
// Keeps both shopping wallets side by side instead of hiding Link under Passwords and Shop Pay under Connectors › +.

import Observation
import SwiftUI
import UIKit

/// Pure state resolver for the Shop Pay MCP connector (`McpCatalog.shopPayName`).
nonisolated enum ShopPayWallet {
    enum State: Equatable, Sendable {
        case loading
        case unavailable
        case notInstalled
        case disabled(serverName: String)
        case needsSignIn(serverName: String, url: String?, optional: Bool)
        case connected(serverName: String, url: String?)
        case error(serverName: String, url: String?, detail: String)

        var badgeTitle: String {
            switch self {
            case .loading: "Checking…"
            case .unavailable: "Unavailable"
            case .notInstalled: "Not Set Up"
            case .disabled: "Off"
            case .needsSignIn(_, _, let optional): optional ? "Sign In" : "Needs Sign-In"
            case .connected: "Connected"
            case .error: "Issue"
            }
        }

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }

        var summaryLine: String {
            switch self {
            case .loading:
                "Checking Shop Pay connector on your gateway…"
            case .unavailable:
                "Connect to a Hermes gateway to set up Shop Pay."
            case .notInstalled:
                "Search Shopify stores, track Shop orders, and check out with Shop Pay."
            case .disabled:
                "Shop Pay is installed but turned off for your default bot."
            case .needsSignIn(_, _, let optional):
                optional
                    ? "Catalog search is on. Sign in to your Shop account for saved addresses, Shop Pay cards, and order tracking."
                    : "Sign in to your Shop account so your bots can check out with Shop Pay."
            case .connected:
                "Signed in to your Shop account for saved addresses, Shop Pay checkout, and order tracking."
            case .error(_, _, let detail):
                detail
            }
        }
    }

    static func resolve(servers: [McpServer], statusMap: [String: (status: String, tools: Int)] = [:]) -> State {
        guard let server = servers.first(where: { McpCatalog.isShopPayServer($0.name, url: $0.url) }) else {
            return .notInstalled
        }
        guard server.enabled else {
            return .disabled(serverName: server.name)
        }
        let status = statusMap[server.name]?.status ?? server.status
        if server.oauthTokensPresent == true {
            if status == "failed" {
                return .error(serverName: server.name, url: server.url,
                              detail: "Shop Pay had trouble connecting. Sign in again or inspect it in Connectors.")
            }
            return .connected(serverName: server.name, url: server.url)
        }
        if status == "failed" {
            return .needsSignIn(serverName: server.name, url: server.url, optional: false)
        }
        return .needsSignIn(serverName: server.name, url: server.url, optional: true)
    }
}

/// Summary of payment cards and shipping addresses stored in the browser vault.
nonisolated enum ShoppingVaultSummary {
    static func summary(for items: [VaultItem]) -> String {
        let cards = items.filter { $0.kind == "payment" }.count
        let addresses = items.filter { $0.kind == "address" }.count
        var parts: [String] = []
        if cards > 0 { parts.append(cards == 1 ? "1 card" : "\(cards) cards") }
        if addresses > 0 { parts.append(addresses == 1 ? "1 address" : "\(addresses) addresses") }
        return parts.isEmpty ? "None saved" : parts.joined(separator: ", ")
    }
}

@MainActor @Observable final class ShoppingPaymentsModel {
    static let defaultProfile = "default"

    var linkWallet: LinkWalletWire.Status = LinkWalletModel.known
    var linkLoaded = false
    var shopPay: ShopPayWallet.State = .loading
    var shopPayBusy = false
    var shopPayError: String?

    @ObservationIgnored let services: any AppServices
    @ObservationIgnored let vault: VaultModel
    @ObservationIgnored private var signIn: McpSignIn?

    init(services: any AppServices, vault: VaultModel) {
        self.services = services
        self.vault = vault
    }

    var capabilitiesStore: CapabilitiesStore? {
        (services as? SettingsServices)?.capabilities as? CapabilitiesStore
    }

    var readOnly: Bool {
        capabilitiesStore?.readOnlyGateway ?? vault.readOnly
    }

    func cancelSignIn() {
        signIn?.cancel()
        signIn = nil
    }

    func load() async {
        async let linkTask: Void = loadLink()
        async let shopTask: Void = loadShopPay()
        async let vaultTask: Void = vault.load()
        _ = await (linkTask, shopTask, vaultTask)
    }

    func loadLink() async {
        linkWallet = LinkWalletModel.known
        linkWallet = await LinkWalletModel.status()
        linkLoaded = true
    }

    func loadShopPay() async {
        guard let store = capabilitiesStore else {
            shopPay = .unavailable
            return
        }
        do {
            async let serversTask = store.mcpServers(Self.defaultProfile)
            async let statusTask = try? store.mcpStatus(Self.defaultProfile)
            let servers = try await serversTask
            let statusMap = await statusTask ?? [:]
            shopPay = ShopPayWallet.resolve(servers: servers, statusMap: statusMap)
            shopPayError = nil
        } catch {
            if case .loading = shopPay {
                shopPay = .error(serverName: McpCatalog.shopPayName, url: nil,
                                 detail: "Couldn’t read Shop Pay status. Pull to retry.")
            }
            shopPayError = CapabilitiesStore.detail(error)
        }
    }

    func enableShopPay() async {
        guard let store = capabilitiesStore, !shopPayBusy, !readOnly else { return }
        shopPayBusy = true
        shopPayError = nil
        defer { shopPayBusy = false }
        do {
            try await store.installCatalog(McpCatalog.shopPayName, env: [:], profile: Self.defaultProfile, builtIn: true)
            Haptics.play(.success)
            await loadShopPay()
        } catch {
            Haptics.play(.error)
            shopPayError = CapabilitiesStore.detail(error)
        }
    }

    func setShopPayEnabled(serverName: String, enabled: Bool) async {
        guard let store = capabilitiesStore, !shopPayBusy, !readOnly else { return }
        shopPayBusy = true
        shopPayError = nil
        defer { shopPayBusy = false }
        do {
            try await store.setMcp(serverName, enabled: enabled, profile: Self.defaultProfile)
            if !enabled { ServerIssues.shared.clear(profile: Self.defaultProfile, name: serverName) }
            Haptics.play(.selection)
            await loadShopPay()
        } catch {
            Haptics.play(.error)
            shopPayError = CapabilitiesStore.detail(error)
        }
    }

    func signInShopPay(serverName: String, url: String?, window: UIWindow?) async {
        guard let store = capabilitiesStore, !shopPayBusy, !readOnly else { return }
        shopPayBusy = true
        shopPayError = nil
        let flow = McpSignIn(store: store)
        signIn = flow
        let outcome = await flow.run(server: serverName, profile: Self.defaultProfile, serverURL: url, window: window)
        signIn = nil
        shopPayBusy = false
        switch outcome {
        case .signedIn:
            Haptics.play(.success)
            ServerIssues.shared.clear(profile: Self.defaultProfile, name: serverName)
            await store.reloadMcp()
            await loadShopPay()
        case .cancelled:
            break
        case .failed(let reason):
            Haptics.play(.error)
            shopPayError = reason
        }
    }
}

final class ShoppingPaymentsPageController: UIHostingController<HQScaledRoot<ShoppingPaymentsPageView>> {
    let router: SettingsRouter
    private let model: ShoppingPaymentsModel

    init(router: SettingsRouter) {
        self.router = router
        let vault = VaultModel(api: router.gatewaySettings?.settingsAPI, readOnly: router.gatewaySettings?.isReadOnlyGateway ?? false)
        let model = ShoppingPaymentsModel(services: router.services, vault: vault)
        self.model = model
        super.init(rootView: HQScaledRoot(ShoppingPaymentsPageView(router: router, model: model)))
        title = "Shopping & Payments"
        navigationItem.largeTitleDisplayMode = .never
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if router.navigation == nil { router.navigation = navigationController }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.cancelSignIn()
    }
}

struct ShoppingPaymentsPageView: View {
    let router: SettingsRouter
    let model: ShoppingPaymentsModel

    var body: some View {
        List { Group {
            stripeLinkSection
            shopPaySection
            browserVaultSection
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .task { await model.load() }
        .refreshable { await model.load() }
    }

    // MARK: 1. Stripe Link

    private var stripeLinkSection: some View {
        let status = model.linkWallet
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    SettingsRowLabel(title: "Stripe Link", systemImage: "creditcard.and.123")
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(linkBadgeTitle)
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(status.supported && status.authenticated ? Color.hqGreen : Color.hqLabel2)
                        .lineLimit(1)
                }
                Text(linkDescription)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                if status.supported {
                    if status.authenticated {
                        HStack(spacing: 16) {
                            Button("Manage Cards in Link…") {
                                Task {
                                    let url = await LinkWalletModel.addCardURL()
                                    await UIApplication.shared.open(url)
                                }
                            }
                            .accessibilityIdentifier("shopping.link.manage")
                            Button("Disconnect…", role: .destructive) { confirmDisconnectLink() }
                                .accessibilityIdentifier("shopping.link.disconnect")
                        }
                        .buttonStyle(.borderless)
                    } else if !model.readOnly {
                        Button("Connect Stripe Link…") { openLinkSetup() }
                            .buttonStyle(.borderless)
                            .disabled(!status.cliInstalled && !status.canInstall)
                            .accessibilityIdentifier("shopping.link.connect")
                    }
                } else if model.linkLoaded {
                    Button("Retry") { Task { await model.loadLink() } }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("shopping.link.retry")
                }
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("shopping.link")
        } header: { HQSectionLabel {
            Text("Stripe Link")
        } } footer: { HQSectionFooter {
            Text("Works on any checkout page. When a bot buys something, it sends a one-tap Link approval before anything is charged. Card numbers never enter chat.")
        } }
    }

    private var linkBadgeTitle: String {
        if !model.linkLoaded && !model.linkWallet.supported { return "Checking…" }
        if !model.linkWallet.supported { return "Update Needed" }
        return model.linkWallet.authenticated ? "Connected" : "Not Connected"
    }

    private var linkDescription: String {
        if !model.linkLoaded && !model.linkWallet.supported {
            return "Checking Stripe Link on your gateway…"
        }
        if !model.linkWallet.supported {
            return "Update the Hermes HQ Push plugin on your Hermes computer to connect Stripe Link here."
        }
        return model.linkWallet.summaryLine
    }

    // MARK: 2. Shop Pay

    private var shopPaySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    SettingsRowLabel(title: "Shop Pay", systemImage: "bag")
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    if model.shopPayBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(model.shopPay.badgeTitle)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(model.shopPay.isConnected ? Color.hqGreen : Color.hqLabel2)
                            .lineLimit(1)
                    }
                }
                Text(model.shopPay.summaryLine)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                if let error = model.shopPayError {
                    Text(error)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
                shopPayActions
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("shopping.shop-pay")
        } header: { HQSectionLabel {
            Text("Shop Pay")
        } } footer: { HQSectionFooter {
            Text("Direct Shopify integration for product search, order tracking, and Shop Pay checkout using your Shop account.")
        } }
    }

    @ViewBuilder private var shopPayActions: some View {
        switch model.shopPay {
        case .loading, .unavailable:
            EmptyView()
        case .notInstalled:
            if !model.readOnly {
                Button("Enable Shop Pay") {
                    Task { await model.enableShopPay() }
                }
                .buttonStyle(.borderless)
                .disabled(model.shopPayBusy)
                .accessibilityIdentifier("shopping.shop-pay.enable")
            }
        case .disabled(let name):
            if !model.readOnly {
                Button("Turn On Shop Pay") {
                    Task { await model.setShopPayEnabled(serverName: name, enabled: true) }
                }
                .buttonStyle(.borderless)
                .disabled(model.shopPayBusy)
                .accessibilityIdentifier("shopping.shop-pay.turn-on")
            }
        case .needsSignIn(let name, let url, _):
            HStack(spacing: 16) {
                if !model.readOnly {
                    Button("Sign In to Shop…") {
                        Task { await model.signInShopPay(serverName: name, url: url, window: router.presenter?.view.window) }
                    }
                    .disabled(model.shopPayBusy)
                    .accessibilityIdentifier("shopping.shop-pay.sign-in")
                    Button("Turn Off", role: .destructive) {
                        Task { await model.setShopPayEnabled(serverName: name, enabled: false) }
                    }
                    .disabled(model.shopPayBusy)
                    .accessibilityIdentifier("shopping.shop-pay.turn-off")
                }
            }
            .buttonStyle(.borderless)
        case .connected(let name, _):
            HStack(spacing: 16) {
                Button("Open in Connectors…") {
                    SettingsNavigator.openRoot("connectors", router: router)
                }
                .accessibilityIdentifier("shopping.shop-pay.connectors")
                if !model.readOnly {
                    Button("Turn Off", role: .destructive) {
                        Task { await model.setShopPayEnabled(serverName: name, enabled: false) }
                    }
                    .disabled(model.shopPayBusy)
                    .accessibilityIdentifier("shopping.shop-pay.turn-off")
                }
            }
            .buttonStyle(.borderless)
        case .error(let name, let url, _):
            HStack(spacing: 16) {
                if !model.readOnly {
                    Button("Sign In Again…") {
                        Task { await model.signInShopPay(serverName: name, url: url, window: router.presenter?.view.window) }
                    }
                    .disabled(model.shopPayBusy)
                    .accessibilityIdentifier("shopping.shop-pay.sign-in")
                }
                Button("Open in Connectors…") {
                    SettingsNavigator.openRoot("connectors", router: router)
                }
                .accessibilityIdentifier("shopping.shop-pay.connectors")
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: 3. Fallback Browser Vault

    private var browserVaultSection: some View {
        let value = model.vault.loaded ? ShoppingVaultSummary.summary(for: model.vault.items) : nil
        return Section {
            NavRow(title: "Saved Cards & Addresses", systemImage: "creditcard", value: value) {
                SettingsNavigator.openRoot("vault", router: router)
            }
            .accessibilityIdentifier("shopping.vault")
        } header: { HQSectionLabel {
            Text("Browser Vault")
        } } footer: { HQSectionFooter {
            Text("Fallback cards and shipping addresses saved on your gateway for sites without Stripe Link or Shop Pay.")
        } }
    }

    private func openLinkSetup() {
        router.push("Stripe Link", LinkWalletSetupView(done: { [weak router] _ in
            router?.navigation?.popViewController(animated: true)
            Task { await model.loadLink() }
        }))
    }

    private func confirmDisconnectLink() {
        TextPrompt.confirm(title: "Disconnect Stripe Link?",
                           message: "Your bots won’t be able to request Link checkouts until you connect again.",
                           action: "Disconnect", from: router.presenter) {
            Task {
                if await LinkWalletModel.disconnect() {
                    Haptics.play(.success)
                } else {
                    Haptics.play(.error)
                }
                await model.loadLink()
            }
        }
    }
}
