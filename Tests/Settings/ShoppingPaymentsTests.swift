import Testing
import UIKit
@testable import HermesHQNative

/// [shopping-payments] Settings › Shopping & Payments: Shop Pay state resolution, vault summary, and discoverability.
@MainActor @Suite struct ShoppingPaymentsTests {
    private func mcp(_ name: String, enabled: Bool = true, status: String? = "connected",
                     oauthTokensPresent: Bool? = nil, url: String? = "https://mcp.shop.com/") -> McpServer {
        McpServer(name: name, transport: "http", enabled: enabled, source: "config",
                  plugin: nil, status: status, tools: nil, auth: "oauth",
                  oauthTokensPresent: oauthTokensPresent, url: url)
    }

    private func vaultItem(_ id: String, _ kind: String, _ label: String) -> VaultItem {
        VaultItem(.object(["id": .string(id), "kind": .string(kind), "label": .string(label)]))!
    }

    @Test func shopPayStateResolution() {
        #expect(ShopPayWallet.resolve(servers: []) == .notInstalled)
        #expect(ShopPayWallet.resolve(servers: [mcp("github", url: "https://mcp.github.com/")]) == .notInstalled)

        #expect(ShopPayWallet.resolve(servers: [mcp("shop", enabled: false)]) == .disabled(serverName: "shop"))

        #expect(ShopPayWallet.resolve(servers: [mcp("shop", enabled: true, status: "connected", oauthTokensPresent: false)])
                == .needsSignIn(serverName: "shop", url: "https://mcp.shop.com/", optional: true))

        #expect(ShopPayWallet.resolve(servers: [mcp("shop", enabled: true, status: "failed", oauthTokensPresent: nil)])
                == .needsSignIn(serverName: "shop", url: "https://mcp.shop.com/", optional: false))

        #expect(ShopPayWallet.resolve(servers: [mcp("shop", enabled: true, status: "connected", oauthTokensPresent: true)])
                == .connected(serverName: "shop", url: "https://mcp.shop.com/"))

        let failedAuth = ShopPayWallet.resolve(servers: [mcp("shop", enabled: true, status: "connected", oauthTokensPresent: true)],
                                               statusMap: ["shop": (status: "failed", tools: 0)])
        if case .error(let name, _, _) = failedAuth {
            #expect(name == "shop")
        } else {
            Issue.record("expected .error when statusMap reports failed")
        }

        // Matches by mcp.shop.com URL even under a custom alias.
        #expect(ShopPayWallet.resolve(servers: [mcp("my-shop", enabled: true, status: "connected", oauthTokensPresent: true)])
                == .connected(serverName: "my-shop", url: "https://mcp.shop.com/"))
    }

    @Test func browserVaultSummaryCountsCardsAndAddressesOnly() {
        #expect(ShoppingVaultSummary.summary(for: []) == "None saved")
        #expect(ShoppingVaultSummary.summary(for: [vaultItem("1", "login", "Site")]) == "None saved")
        #expect(ShoppingVaultSummary.summary(for: [vaultItem("1", "payment", "Card")]) == "1 card")
        #expect(ShoppingVaultSummary.summary(for: [
            vaultItem("1", "payment", "Personal"),
            vaultItem("2", "payment", "Work"),
            vaultItem("3", "address", "Home"),
            vaultItem("4", "login", "Store"),
        ]) == "2 cards, 1 address")
        #expect(ShoppingVaultSummary.summary(for: [
            vaultItem("1", "address", "Home"),
            vaultItem("2", "address", "Office"),
        ]) == "2 addresses")
    }

    @Test func shoppingAndPaymentsIsDiscoverableInSearchAndMacSettings() {
        for query in ["shopping", "payments", "stripe", "link", "stripe link", "shop pay", "shopify", "wallet", "checkout"] {
            let hits = SettingsSearch.results(query, in: SettingsSearch.rootPages)
            #expect(hits.contains { $0.id == "page:shopping" }, "query '\(query)' did not find page:shopping")
        }
        #expect(SettingsNavigator.category(of: "shopping") == .accounts)
        #expect(MacSettingsSection(storageKey: "shopping") == .shopping)
        #expect(MacSettingsSection.shopping.legacyCategory == .accounts)
        #expect(MacSettingsSection.section(forRootID: "shopping") == .shopping)
        #expect(UIImage(systemName: MacSettingsSection.shopping.symbol()) != nil)
        #expect(MoreSearch.pageKeywords["shopping"]?.contains("stripe link") == true)
        #expect(MoreSearch.pageKeywords["shopping"]?.contains("shop pay") == true)
    }
}
