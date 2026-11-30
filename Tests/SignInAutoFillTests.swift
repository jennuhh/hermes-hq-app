// [autofill] Gateway-URL AutoFill via LoginWebFields on SignInView and webcredentials:gethermeshq.com Associated Domains.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("Sign-in AutoFill & Associated Domains")
struct SignInAutoFillTests {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private final class StubDriver: SignInDriving {
        var probes: [String] = []
        var passwordAttempts: [(address: String, username: String, password: String)] = []
        var passwordError: Error?
        var options = SignInOptions(reachable: true, offersNous: false, offersPassword: true)

        func probe(_ address: String) async -> SignInOptions {
            probes.append(address)
            return options
        }

        func signInWithPassword(address: String, username: String, password: String) async throws {
            passwordAttempts.append((address, username, password))
            if let passwordError { throw passwordError }
        }

        func signInWithNous(address: String) async throws {}
    }

    @Test func siteAddressRequiresHttpsAndPreservesCustomPorts() {
        #expect(LoginWebFields.address("http://shop.example") == nil)
        #expect(LoginWebFields.address("shop") == nil)
        #expect(LoginWebFields.address("https://user:pass@shop.example/") == nil)
        #expect(LoginWebFields.address("https://www.shop.example/sign-in?next=1")?.absoluteString == "https://www.shop.example/")
        #expect(LoginWebFields.address("https://Shop.Example:443/login")?.absoluteString == "https://shop.example/")
        #expect(LoginWebFields.address("https://shop.example:8443/login?next=1")?.absoluteString == "https://shop.example:8443/")
    }

    @Test func gatewayAddressNormalizesPublicTailscaleLocalAndRejectsInsecurePublicHttp() {
        #expect(LoginWebFields.gatewayAddress("hermes.example.com")?.absoluteString == "https://hermes.example.com/")
        #expect(LoginWebFields.gatewayAddress("https://Hermes.Example.com:8443/dash")?.absoluteString == "https://hermes.example.com:8443/")
        #expect(LoginWebFields.gatewayAddress("https://hermes.example.com:443")?.absoluteString == "https://hermes.example.com/")
        #expect(LoginWebFields.gatewayAddress("https://my-mac.tail1234.ts.net")?.absoluteString == "https://my-mac.tail1234.ts.net/")
        #expect(LoginWebFields.gatewayAddress("my-mac.tail1234.ts.net")?.absoluteString == "http://my-mac.tail1234.ts.net/")
        #expect(LoginWebFields.gatewayAddress("http://192.168.1.50:9119")?.absoluteString == "http://192.168.1.50:9119/")
        #expect(LoginWebFields.gatewayAddress("localhost:9119")?.absoluteString == "http://localhost:9119/")
        #expect(LoginWebFields.gatewayAddress("hermes.local:80")?.absoluteString == "http://hermes.local/")
        #expect(LoginWebFields.gatewayAddress("http://hermes.example.com") == nil)
        #expect(LoginWebFields.gatewayAddress("https://user:pass@hermes.example.com") == nil)
        #expect(LoginWebFields.gatewayAddress("") == nil)
    }

    @Test func gatewayPageHtmlAttributesEscapingAndHeight() {
        let siteHTML = LoginWebFields.page(font: 17)
        #expect(siteHTML.contains("type=\"email\""))
        #expect(siteHTML.contains("placeholder=\"you@example.com\""))
        #expect(siteHTML.contains("autocomplete=\"username\""))
        #expect(siteHTML.contains("autocomplete=\"current-password\""))
        #expect(!siteHTML.contains("://"))

        let gatewayHTML = LoginWebFields.page(font: 17, style: .gateway, rowHeight: 50, initialUsername: "admin</script><\"&'>")
        #expect(gatewayHTML.contains("type=\"text\""))
        #expect(gatewayHTML.contains("placeholder=\"Username\""))
        #expect(gatewayHTML.contains("aria-label=\"Username\""))
        #expect(gatewayHTML.contains("height: 50px;"))
        #expect(gatewayHTML.contains("autocomplete=\"username\""))
        #expect(gatewayHTML.contains("autocomplete=\"current-password\""))
        #expect(gatewayHTML.contains(":-webkit-autofill"))
        #expect(!gatewayHTML.contains("://"))
        #expect(!gatewayHTML.contains("admin</script>"))
        #expect(gatewayHTML.contains("\\u003c\\/script\\u003e"))

        #expect(LoginWebFields.totalHeight(rowHeight: 48) == 97)
        #expect(LoginWebFields.totalHeight(rowHeight: 50) == 101)
        #expect(LoginWebFields.totalHeight(rowHeight: 20) == 81)   // enforces 40 pt minimum row height
    }

    @Test func loginWebFieldsViewTracksOriginAndStyleIdentifier() {
        let first = URL(string: "https://one.example.com/")!
        let second = URL(string: "https://two.example.com:8443/")!
        let view = LoginWebFields(address: first, style: .gateway, rowHeight: 50, initialUsername: "admin")
        #expect(view.currentAddress == first)
        #expect(view.subviews.first?.accessibilityIdentifier == "sign-in.login-web")

        view.reloadIfNeeded(address: first, username: "admin", rowHeight: 50)
        #expect(view.currentAddress == first)

        view.reloadIfNeeded(address: second, username: "admin", rowHeight: 50)
        #expect(view.currentAddress == second)

        let siteView = LoginWebFields(address: first)
        #expect(siteView.subviews.first?.accessibilityIdentifier == "prompt.login-web")
    }

    @Test func signInModelUpdatesAutofillOriginAndClearsWhenEmptied() async {
        let driver = StubDriver()
        let model = SignInModel(driver: driver, address: "https://hermes.example.com:8443", onSignedIn: {})
        await model.probeTask?.value
        #expect(model.autofillOrigin?.absoluteString == "https://hermes.example.com:8443/")
        #expect(model.webFieldsOrigin(enabled: true)?.absoluteString == "https://hermes.example.com:8443/")
        #expect(model.webFieldsOrigin(enabled: false) == nil)

        model.address = "localhost:9119"
        model.ask()
        #expect(model.autofillOrigin?.absoluteString == "http://localhost:9119/")

        model.address = "http://public.example.com"
        model.ask()
        await model.probeTask?.value
        #expect(model.autofillOrigin == nil)
        #expect(model.webFieldsOrigin(enabled: true) == nil)

        model.address = ""
        #expect(model.autofillOrigin == nil)
    }

    @Test func signInModelApplyWebFillSyncsTypingAndAutoSubmitsOnPasswordManagerFill() async {
        let driver = StubDriver()
        var signedIn = false
        let model = SignInModel(driver: driver, address: "https://hermes.example.com", onSignedIn: { signedIn = true })
        await model.probeTask?.value

        // Typing into the web boxes updates the model without submitting.
        model.applyWebFill(username: "alice", password: "sec", filled: false)
        #expect(model.username == "alice" && model.password == "sec")
        #expect(driver.passwordAttempts.isEmpty && !signedIn)

        // Password manager fill submits once with the normalized gateway address.
        model.applyWebFill(username: "alice", password: "correct-horse-battery", filled: true)
        await model.attemptTask?.value
        #expect(signedIn)
        #expect(driver.passwordAttempts.count == 1)
        #expect(driver.passwordAttempts[0].address == "https://hermes.example.com")
        #expect(driver.passwordAttempts[0].username == "alice")
        #expect(driver.passwordAttempts[0].password == "correct-horse-battery")
    }

    @Test func signInModelApplyWebFillClearsPasswordInvalidAndIgnoresIncompleteFill() async {
        let driver = StubDriver()
        driver.passwordError = SignInError("auth-rejected")
        let model = SignInModel(driver: driver, address: "https://hermes.example.com", onSignedIn: {})
        await model.probeTask?.value

        model.applyWebFill(username: "alice", password: "wrong", filled: true)
        await model.attemptTask?.value
        #expect(model.passwordInvalid)

        model.applyWebFill(username: "alice", password: "", filled: true)
        #expect(!model.passwordInvalid)
        #expect(driver.passwordAttempts.count == 1)   // incomplete fill never submits
    }

    @Test func entitlementsAdvertiseWebcredentialsForGetHermesHQ() throws {
        let names = [
            "HermesHQ-original.entitlements",
            "HermesHQ-native.entitlements",
            "HermesHQ-original-mac.entitlements",
            "HermesHQ-native-mac.entitlements",
        ]
        for name in names {
            let url = Self.repo.appendingPathComponent("App/Identity/\(name)")
            let data = try Data(contentsOf: url)
            let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                                     "\(name) must parse as a property list")
            let domains = try #require(plist["com.apple.developer.associated-domains"] as? [String],
                                       "\(name) must include com.apple.developer.associated-domains")
            #expect(domains.contains("webcredentials:gethermeshq.com"), "\(name) must include webcredentials:gethermeshq.com")
        }
    }
}
