import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct LinkWalletTests {
    @Test func safeLinkURLAllowsOnlyHTTPSLinkCom() {
        #expect(
            LinkWalletWire.safeLinkURL("https://app.link.com/device/setup?code=abc")?.absoluteString
            == "https://app.link.com/device/setup?code=abc"
        )
        #expect(
            LinkWalletWire.safeLinkURL("https://link.com/settings")?.absoluteString
            == "https://link.com/settings"
        )
        #expect(LinkWalletWire.safeLinkURL("http://app.link.com/device/setup") == nil)
        #expect(LinkWalletWire.safeLinkURL("https://evil.example/app.link.com") == nil)
        #expect(LinkWalletWire.safeLinkURL("javascript:alert(1)") == nil)
        #expect(LinkWalletWire.safeLinkURL("") == nil)
    }

    @Test func statusDecodesCardsAndSummaryLine() {
        let body: [String: Any] = [
            "supported": true,
            "cli_installed": true,
            "cli_version": "1.7.1",
            "plugin_enabled": true,
            "mcp_configured": true,
            "authenticated": true,
            "can_install": true,
            "manage_url": "https://app.link.com/settings/payment-methods",
            "cards": [
                ["id": "pm_1", "brand": "amex", "last4": "1001", "is_default": true],
                ["id": "pm_2", "brand": "visa", "last4": "4242", "is_default": false],
            ],
        ]
        let status = LinkWalletWire.status(body)
        #expect(status.supported)
        #expect(status.authenticated)
        #expect(status.cards.count == 2)
        #expect(status.defaultCard?.displayName == "Amex ····1001")
        #expect(status.summaryLine == "Amex ····1001 · +1 more")
    }

    @Test func jobRejectsNonLinkVerificationURL() {
        let parsed = LinkWalletWire.job([
            "job": "j1",
            "state": "authorize",
            "verification_url": "https://phishing.example/approve",
            "phrase": "bright-river-stone",
        ])
        #expect(parsed != nil)
        if case .failed(_, let code)? = parsed?.job {
            #expect(code == "bad_login_response")
        } else {
            Issue.record("Expected failed job for non-link.com URL")
        }
    }

    @Test func modelFollowsInstallAuthorizeDoneFlow() async {
        let model = LinkWalletModel()
        model.pause = .milliseconds(5)

        var polls = 0
        model.call = { path, method, _ in
            if path.hasSuffix("/connect"), method == "POST" {
                return (200, ["job": "job42", "state": "installing"])
            }
            if path.hasSuffix("/connect/job42"), method == "GET" {
                polls += 1
                if polls == 1 {
                    return (200, [
                        "job": "job42",
                        "state": "authorize",
                        "verification_url": "https://app.link.com/device/setup?code=xyz",
                        "phrase": "bright-river-stone",
                    ])
                }
                return (200, [
                    "job": "job42",
                    "state": "done",
                    "manage_url": "https://app.link.com/settings/payment-methods",
                    "cards": [
                        ["id": "pm_1", "brand": "visa", "last4": "4242", "is_default": true],
                    ],
                ])
            }
            return (404, nil)
        }

        model.start()
        for _ in 0..<40 {
            if case .done = model.phase { break }
            try? await Task.sleep(for: .milliseconds(15))
        }

        if case .done(let cards, _) = model.phase {
            #expect(cards.count == 1)
            #expect(cards[0].displayName == "Visa ····4242")
        } else {
            Issue.record("Expected .done phase, got \(model.phase)")
        }
    }

    @Test func disconnectClearsKnownStatus() async {
        LinkWalletModel.known = LinkWalletWire.Status(
            supported: true,
            cliInstalled: true,
            authenticated: true,
            cards: [LinkWalletWire.Card(id: "pm_1", brand: "visa", last4: "4242", isDefault: true)]
        )
        let ok = await LinkWalletModel.disconnect { path, method, _ in
            #expect(path == LinkWalletWire.route)
            #expect(method == "DELETE")
            return (200, ["ok": true, "authenticated": false])
        }
        #expect(ok)
        #expect(!LinkWalletModel.known.authenticated)
        #expect(LinkWalletModel.known.cards.isEmpty)
    }
}
