// The sign-in screen (spec 01 §4): the Hermes address first; a quiet probe 600 ms after typing stops shows the ways
// in it offers — "Sign in with Nous" (the prominent glass button) and/or a username and password.

import Observation
import SwiftUI
import UIKit

enum SignInScreen {
    /// The sign-in screen as a view controller. `onSignedIn` runs once a sign-in succeeds (the host swaps the root).
    /// `notice`: why the form is back (an ended session), shown under the fields until the next attempt.
    static func make(driver: any SignInDriving, initialAddress: String = "", initialUsername: String = "",
                     notice: String? = nil, onSignedIn: @escaping () -> Void) -> UIViewController {
        let model = SignInModel(driver: driver, address: initialAddress, onSignedIn: onSignedIn)
        model.username = initialUsername
        if let notice { model.showNotice(notice) }
        let controller = SignInHostController(rootView: SignInView(model: model))
        controller.view.backgroundColor = HQPalette.page
        return controller
    }

    /// [onboarding] The form's model for `OnboardingFlow`, which hosts the form as one step of its stack.
    static func model(driver: any SignInDriving, initialAddress: String = "", initialUsername: String = "",
                      notice: String? = nil, onOutcome: @escaping (SignInOutcome) -> Void) -> SignInModel {
        let model = SignInModel(driver: driver, address: initialAddress, onOutcome: onOutcome)
        model.username = initialUsername
        if let notice { model.showNotice(notice) }
        return model
    }
}

@Observable
final class SignInModel {
    enum Busy: Equatable { case nous, password, openclaw, ssh }
    enum Field: Hashable { case address, username, password, openClawSetupCode, openClawSecret, name, accessId, accessSecret }
    enum OpenClawAuthMode: String, CaseIterable, Hashable { case token, password }
    enum OpenClawEntry: Equatable { case choices, setupCode, manual }
    struct OpenClawPairingPrompt: Equatable {
        var requestId: String?
        var command: String { SignInCopy.OpenClaw.approveCommand(requestId: requestId) }
    }

    /// [openclaw] Gateway engine selected by the picker or auto-detected by `probe`.
    var engine: GatewayEngine = .hermes {
        didSet {
            if engine != oldValue {
                error = nil
                addressInvalid = false
                passwordInvalid = false
                pendingPairing = nil
                lastPairingAutoRetryAt = nil
                openClawSetupCodeError = nil
                if engine == .openclaw {
                    password = ""
                    if !behindAccess { note = nil }
                    openClawEntry = address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? (DeviceWord.isMac ? .setupCode : .choices) : .manual
                } else {
                    openClawSecret = ""
                    openClawBootstrapToken = nil
                    openClawSetupCodeInput = ""
                    pendingOpenClawKey = nil
                }
            }
        }
    }
    var openClawAuthMode: OpenClawAuthMode = .token {
        didSet {
            guard oldValue != openClawAuthMode else { return }
            openClawSecret = ""
            openClawBootstrapToken = nil
            if passwordInvalid { error = nil; passwordInvalid = false }
        }
    }
    var openClawSecret = "" {
        didSet {
            guard oldValue != openClawSecret else { return }
            openClawBootstrapToken = nil
            if passwordInvalid { error = nil; passwordInvalid = false }
        }
    }
    var openClawSetupCodeInput = "" { didSet { if openClawSetupCodeInput != oldValue { openClawSetupCodeError = nil } } }
    var openClawSetupCodeError: String?
    private(set) var openClawEntry: OpenClawEntry = .choices
    func selectOpenClawEntry(_ entry: OpenClawEntry) {
        guard busy == nil else { return }
        dismissPairingPrompt()
        addressInvalid = false
        passwordInvalid = false
        openClawSetupCodeError = nil
        openClawEntry = entry
    }
    private(set) var openClawBootstrapToken: String? {
        didSet { if openClawBootstrapToken == nil { openClawLimitedAccess = false } }
    }
    private var openClawLimitedAccess = false
    private(set) var openClawDetected = false
    private(set) var pendingPairing: OpenClawPairingPrompt? {
        didSet {
            if pendingPairing == nil { pairingChecks = 0; lastPairingAutoRetryAt = nil }
        }
    }
    @ObservationIgnored private var pairingChecks = 0
    @ObservationIgnored private var pairingNotBefore = Date.distantPast
    /// Reused across pairing retries for the same address so the device id approved on the gateway matches.
    @ObservationIgnored private var pendingOpenClawKey: Data?
    @ObservationIgnored private var lastPairingAutoRetryAt: Date?

    var address: String { didSet { if address != oldValue { addressChanged() } } }
    var username = ""
    var password = "" { didSet { if password != oldValue { passwordInvalid = false } } }
    // [cf-access] The address's Cloudflare Access service token (public issue #37): its two fields show once asked
    // for ("Behind Cloudflare Access?"), when the address answers with Access's own sign-in, or when a gateway saved
    // at this address already has one.
    var accessOpen = false
    var accessId = "" { didSet { if accessId != oldValue { accessChanged() } } }
    var accessSecret = "" { didSet { if accessSecret != oldValue { accessChanged() } } }
    /// The address answered with Cloudflare Access's sign-in (no token yet, or one it did not take).
    private(set) var behindAccess = false
    var access: CloudflareAccess? { CloudflareAccess(clientId: accessId, clientSecret: accessSecret) }
    @ObservationIgnored private var fillingAccess = false
    /// Normalized address key for which `accessId`/`accessSecret`/`behindAccess` were entered or loaded.
    @ObservationIgnored private var lastNormalizedAddress = ""
    /// nil until the address has been asked about (only the field shows).
    private(set) var ways: SignInWays?
    /// [autofill] The normalized origin URL of the asked gateway address, given to `LoginWebFields` on iOS/iPadOS so
    /// password managers (Bitwarden, 1Password, Passwords) match saved logins for this gateway automatically.
    private(set) var autofillOrigin: URL?
    /// [own-login] The browser button's words when this Hermes signs in with its own login provider (self-hosted
    /// OIDC), not Nous; nil for Nous.
    private(set) var ownLoginTitle: String?
    var browserTitle: String { ownLoginTitle ?? "Sign in with Nous" }
    private(set) var checking = false { didSet { if checking && !oldValue { HQAnnounce.say("Checking the address", priority: .low, coalesce: true) } } }   // [a11y]
    /// The probe could not reach the address: the form stays (the probe can be wrong) and this says so under the field.
    private(set) var note: String?
    /// [first-run] The latest probe found Hermes answering at the address (`SignInOptions.reachable`): the first run's
    /// "Found your Hermes." says "Reachable" beside the address only then. Nothing else reads it.
    private(set) var reachable = false
    /// Why the form is here (an ended session, a sign-in needed before a switch): information, not a failure, so it is
    /// drawn calmly and marks no field (UX study #127). Cleared by the next attempt.
    private(set) var notice: String? {
        didSet { if notice != oldValue, !viewMovesVoiceOverFocus { HQAnnounce.say(notice, priority: .high, coalesce: true) } }
    }
    /// [a11y] Spoken once when it appears or changes (the web's role="alert" line, main.ts:187). When the form is on
    /// screen it moves VoiceOver to the field at fault instead, whose hint carries the same words: announcing as well
    /// would say it twice, and the focus move would cut the announcement off.
    private(set) var error: String? {
        didSet { if error != oldValue, !viewMovesVoiceOverFocus { HQAnnounce.say(error, priority: .high, coalesce: true) } }
    }
    /// Set by `SignInView` while it is on screen.
    @ObservationIgnored var viewMovesVoiceOverFocus = false
    private(set) var addressInvalid = false
    /// The gateway turned the password down (`invalidField`, `connection-startup.ts:90-97`); cleared on typing.
    private(set) var passwordInvalid = false
    private(set) var busy: Busy? { didSet { if (busy != nil) != (oldValue != nil) { onBusyChanged?(busy != nil) } } }
    /// [openclaw] Discovered cleartext (`ws://`) gateway awaiting explicit user confirmation before connecting.
    var pendingCleartextGateway: DiscoveredOpenClawGateway?
    /// [onboarding] The optional Name (docs/spec/3x-onboarding.md §5.13): at most 60 characters, counted as people
    /// count them (an emoji is never cut in half). It names the gateway on this phone; it is never sent anywhere.
    var name = "" { didSet { if name.count > OnboardingCopy.nameLimit { name = String(name.prefix(OnboardingCopy.nameLimit)) } } }
    /// [onboarding] The form's heading where the onboarding flow hosts it: the web's "Sign in to Hermes." or
    /// "Add another Hermes." (`W:src/connection-onboarding.ts:97`, `W:src/main.ts:206`). nil: the app's name.
    @ObservationIgnored var heading: String?
    /// [onboarding] "Need help connecting?" (§5.12): shown only where there is a guide to open.
    @ObservationIgnored var onHelp: (() -> Void)?
    /// [onboarding] A sign-in (and the version check after it) started or ended: the flow holds navigation meanwhile.
    @ObservationIgnored var onBusyChanged: ((Bool) -> Void)?
    /// [onboarding] The cap on the version check after a sign-in (§5.14).
    @ObservationIgnored var compatibilityCap: Duration = CompatibilityCap.standard
    @ObservationIgnored var successHaptic: () -> Void = { Haptics.play(.success) }

    /// [ssh] Where the SSH screen's sign-in reports a failure.
    @ObservationIgnored private var sshFailed: ((String, String) -> Void)?
    @ObservationIgnored private let driver: any SignInDriving
    @ObservationIgnored private let onOutcome: (SignInOutcome) -> Void
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var asked = ""
    /// The latest probe and sign-in attempt (tests await them instead of sleeping).
    @ObservationIgnored private(set) var probeTask: Task<Void, Never>?
    @ObservationIgnored private(set) var attemptTask: Task<Void, Never>?
    /// How long typing must pause before the address is asked about (`watchSignInWays`, 600 ms).
    @ObservationIgnored var delay: Duration = .milliseconds(600)

    convenience init(driver: any SignInDriving, address: String = "", onSignedIn: @escaping () -> Void) {
        self.init(driver: driver, address: address, onOutcome: { _ in onSignedIn() })
    }

    /// [onboarding] `onOutcome`: into the app, or to "Update Hermes on Your Gateway" first (§5.14).
    init(driver: any SignInDriving, address: String = "", onOutcome: @escaping (SignInOutcome) -> Void) {
        self.driver = driver
        self.address = address
        self.lastNormalizedAddress = Self.normalizedAddressKey(address)
        self.onOutcome = onOutcome
        if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if SignInAddress.isWebSocket(address) { engine = .openclaw; openClawEntry = .manual }
            ask()
        }
        #if DEBUG
        Self.debugLast = self
        #endif
    }

    #if DEBUG
    /// [Mac AAA 2026-11-16] The form made last, for the Mac tours (`SettingsWindowTour`, `SheetsTour`): they press Sign
    /// In through the same action the button runs (an accessibility press on the SwiftUI button did not land).
    static weak var debugLast: SignInModel?
    var debugError: String? { error }
    #endif

    private static func normalizedAddressKey(_ raw: String) -> String {
        // Host names are case-insensitive, paths can identify different gateways.
        let normalized = GatewayAddress.normalizeOpenClawTyped(raw)
        return (try? GatewayAddress.validated(normalized))?.absoluteString ?? normalized
    }

    private func clearAccess() {
        fillingAccess = true
        accessId = ""
        accessSecret = ""
        accessOpen = false
        behindAccess = false
        fillingAccess = false
        driver.useAccess(nil)
    }

    /// [onboarding] An address handed to the form (a connect link, the guide's kept address): filled in and asked about.
    func fill(address new: String) {
        guard busy == nil else { return }
        // A typed password and Cloudflare Access token belong to the address they were entered for: another address
        // never inherits them.
        if Self.normalizedAddressKey(new) != Self.normalizedAddressKey(address) {
            password = ""
            passwordInvalid = false
            resetOpenClawAddress()
            clearAccess()
        }
        address = new
        ask()
    }

    /// [onboarding] The form left the screen for the guide: what was typed stays, except secrets.
    func leftForGuide() {
        password = ""
        openClawSecret = ""
        openClawBootstrapToken = nil
        openClawSetupCodeInput = ""
        pendingPairing = nil
        lastPairingAutoRetryAt = nil
    }

    /// [onboarding] Return in the Name field signs in the way the form offers (`enterkeyhint="go"`, `W:src/main.ts:254-258`).
    func submitFromName() {
        if engine == .openclaw { signInWithOpenClaw(); return }
        guard let ways else { return }
        if ways == .nous { signInWithNous() } else { signInWithPassword() }
    }

    private var label: String? { SignInService.accountLabel(name) }

    /// A message the form opens with (an ended session): shown as a notice, cleared by the next attempt.
    func showNotice(_ text: String) {
        notice = text
    }

    /// Whether `ways` answers the address in the field now (not an older one, nor one still being asked about).
    var waysAreCurrent: Bool {
        ways != nil && !checking && asked == address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // TextField does not distinguish Edit > Paste / Command-V from typing. Flush a bulk
    // insertion or replacement, never a deletion, or an incomplete service token.
    nonisolated static func bulkEdit(_ before: String, _ after: String) -> Bool {
        let prefix = zip(before, after).prefix { $0 == $1 }.count
        let oldTail = before.dropFirst(prefix), newTail = after.dropFirst(prefix)
        let suffix = zip(oldTail.reversed(), newTail.reversed()).prefix { $0 == $1 }.count
        return newTail.count - suffix > 1
    }

    func editAddress(_ value: String) {
        guard Self.bulkEdit(address, value) else { address = value; return }
        fill(address: SignInAddress.pasted(value))
    }

    func editAccess(_ value: String, secret: Bool) {
        let flush = Self.bulkEdit(secret ? accessSecret : accessId, value)
        if secret { accessSecret = value } else { accessId = value }
        if flush, access != nil { ask() }
    }

    private func invalidateDiscovery(continuingCheck: Bool = false) {
        debounce?.cancel()
        probeTask?.cancel()
        asked = ""
        if !continuingCheck { checking = false }
        reachable = false
    }

    /// [cf-access] The token changed: the next probe and sign-in carry it, and the address is asked about again
    /// (after the same pause as typing an address), since what it offers shows only with the right token.
    private func accessChanged() {
        guard !fillingAccess else { return }
        invalidateDiscovery()
        driver.useAccess(access)
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, busy == nil else { return }
        debounce = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.ask()
        }
    }

    private func addressChanged() {
        if engine == .openclaw, addressInvalid { error = nil }
        addressInvalid = false
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep an existing spinner through a replacement probe's debounce, without
        // allowing the cancelled answer to publish or announcing each keystroke.
        invalidateDiscovery(continuingCheck: checking && busy == nil && SignInAddress.looksLikeAddress(text))
        if text.isEmpty {
            lastNormalizedAddress = ""
            clearAccess()
            asked = ""; ways = nil; autofillOrigin = nil; ownLoginTitle = nil; note = nil; checking = false; behindAccess = false; reachable = false
            resetOpenClawAddress()
            return
        }
        // [mac] A pasted setup link (hermes://connect?url=…, what the setup's QR code holds) becomes the address in it.
        if let url = URL(string: text), case .connect(let inner)? = NotificationRules.link(url, scheme: AppIdentity.current.urlScheme) {
            address = inner
            return
        }
        // [openclaw] Pasting a `/pair qr` setup code or `openclaw://gateway?...` link directly into the address field.
        if let setup = OpenClawSetupCode.structuredResult(text) {
            checking = false
            switch setup {
            case .success(let link):
                applyOpenClawSetupLink(link, connectImmediately: true)
            case .failure(let failure):
                address = ""
                engine = .openclaw
                selectOpenClawEntry(.setupCode)
                openClawSetupCodeError = failure.userMessage
            }
            return
        }
        if SignInAddress.isWebSocket(text) {
            engine = .openclaw
            openClawEntry = .manual
        }
        let normalized = Self.normalizedAddressKey(text)
        if normalized != lastNormalizedAddress {
            pairingNotBefore = .distantPast
            lastNormalizedAddress = normalized
            resetOpenClawAddress()
            clearAccess()
        }
        debounce = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.ask()
        }
    }

    private func resetOpenClawAddress() {
        openClawDetected = false
        openClawSecret = ""
        openClawBootstrapToken = nil
        pendingPairing = nil
        pendingOpenClawKey = nil
        lastPairingAutoRetryAt = nil
    }

    private func prepareAccess(for normalized: String) {
        if accessId.isEmpty, accessSecret.isEmpty, let saved = driver.savedAccess(for: normalized) {
            fillingAccess = true
            accessId = saved.clientId; accessSecret = saved.clientSecret; accessOpen = true
            fillingAccess = false
        }
        driver.useAccess(access)
    }

    /// Asks about the address now (after the pause, on Return, or when the field is left). An answer is applied only
    /// while the field still holds the text it was asked about.
    func ask() {
        debounce?.cancel()
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy == nil, !text.isEmpty, text != asked else { return }
        asked = text
        autofillOrigin = LoginWebFields.gatewayAddress(text)
        guard SignInAddress.looksLikeAddress(text) else {
            ways = .both; ownLoginTitle = nil; note = nil; checking = false; behindAccess = false; reachable = false
            return
        }
        checking = true
        reachable = false
        let normalized = engine == .openclaw ? GatewayAddress.normalizeOpenClawTyped(text) : SignInAddress.normalize(text)
        // [cf-access] A gateway saved at this address already has a token: the form starts from it.
        prepareAccess(for: normalized)
        probeTask?.cancel()
        probeTask = Task { [weak self, driver] in
            guard !Task.isCancelled else { return }
            let options = await driver.probe(normalized)
            // A newer ask is in flight: it owns `checking`.
            guard !Task.isCancelled, let self, self.asked == text else { return }
            // The field moved on while this was asked: drop the answer and forget the ask, so the pending pause asks
            // about the field's text afresh (even when it is back to this one) instead of leaving the spinner on.
            guard self.address.trimmingCharacters(in: .whitespacesAndNewlines) == text else {
                self.asked = ""
                return
            }
            self.checking = false
            self.ways = SignInWays(options)
            self.reachable = options.reachable
            self.openClawDetected = options.isOpenClaw
            if options.isOpenClaw {
                if self.engine != .openclaw { self.engine = .openclaw }
                self.ownLoginTitle = nil
                self.behindAccess = false
                self.note = nil
            } else {
                if options.reachable, self.engine == .openclaw, self.busy == nil, self.pendingPairing == nil {
                    self.engine = .hermes
                }
                self.ownLoginTitle = options.reachable && !options.offersNous ? options.ownLoginTitle : nil
                // [cf-access] Cloudflare Access answered instead of Hermes: the token's fields open and the note says why.
                self.behindAccess = options.behindAccess
                if options.behindAccess { self.accessOpen = true }
                self.note = self.engine == .openclaw && !options.behindAccess ? nil : SignInCopy.probeNote(options, hasAccess: self.access != nil)
            }
            AppLog.trace("signin", "address probe settled: reachable=\(options.reachable) answered=\(options.answered) openclaw=\(options.isOpenClaw)")
        }
    }

    var displayHeading: String {
        guard engine == .openclaw else { return heading ?? "HQ" }
        return heading == OnboardingCopy.addHeading ? "Add an OpenClaw gateway." : "Connect to OpenClaw."
    }

    /// Until the address has been asked about, the hosted form says the web's first lead (`connection-onboarding.ts:98`).
    var subtitle: String {
        if engine == .openclaw { return SignInCopy.OpenClaw.subtitle }
        return ways == nil && heading != nil ? OnboardingCopy.formLead : SignInCopy.subtitle(ways, ownLogin: ownLoginTitle != nil)
    }
    var footnote: String {
        if engine == .openclaw { return SignInCopy.OpenClaw.footnote }
        return SignInCopy.footnote(ways, ownLogin: ownLoginTitle != nil)
    }

    func signInWithNous() {
        guard busy == nil else { return }
        error = nil; notice = nil; addressInvalid = false
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            addressInvalid = true
            error = "Enter the address, then \(DeviceWord.tap) \(browserTitle)."
            return
        }
        busy = .nous
        run(method: "nous") { [driver, label] in try await driver.signInWithNous(address: SignInAddress.normalize(text), label: label) }
    }

    /// [nous-different-account] Sign in with Nous in a private sheet: Safari's saved Nous login can't pick the account.
    func signInWithOtherNousAccount() {
        guard busy == nil else { return }
        NousSheetLogin.chooseAccount()
        signInWithNous()
    }

    /// [autofill] The origin URL for `LoginWebFields` when gateway-URL AutoFill is active; nil falls back to native fields.
    func webFieldsOrigin(enabled: Bool = SignInView.gatewayWebFieldsEnabled) -> URL? {
        enabled ? autofillOrigin : nil
    }

    /// [autofill] Applies username and password from `LoginWebFields`, and signs in at once when a password manager
    /// filled the login in one tap + Face ID.
    func applyWebFill(username: String, password: String, filled: Bool) {
        self.username = username
        self.password = password
        guard filled, busy == nil,
              !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !password.isEmpty else { return }
        signInWithPassword()
    }

    func signInWithPassword() {
        guard busy == nil else { return }
        error = nil; notice = nil; addressInvalid = false; passwordInvalid = false
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !user.isEmpty, !password.isEmpty else {
            addressInvalid = text.isEmpty
            error = SignInCopy.messages["missing-fields"]
            return
        }
        busy = .password
        let secret = password
        run(method: "password") { [driver, label] in
            try await driver.signInWithPassword(address: SignInAddress.normalize(text), username: user, password: secret, label: label)
        }
    }

    /// [openclaw] Applies a parsed `/pair qr` / `openclaw qr` / `openclaw://gateway` link and optionally connects right away.
    func applyOpenClawSetupLink(_ link: OpenClawSetupLink, connectImmediately: Bool = true) {
        guard busy == nil else { return }
        engine = .openclaw
        error = nil
        notice = nil
        openClawSetupCodeError = nil
        openClawSetupCodeInput = ""
        openClawEntry = .manual
        pendingPairing = nil
        lastPairingAutoRetryAt = nil

        // Set address first so `addressChanged()` resets prior host state before loading the new setup credentials.
        address = link.addressString
        if let token = link.token, !token.isEmpty {
            openClawAuthMode = .token
            openClawSecret = token
        } else if let pwd = link.password, !pwd.isEmpty {
            openClawAuthMode = .password
            openClawSecret = pwd
        } else {
            openClawAuthMode = .token
            openClawSecret = ""
        }
        openClawBootstrapToken = openClawSecret.isEmpty ? link.bootstrapToken : nil
        openClawLimitedAccess = openClawBootstrapToken != nil && link.limitedAccess
        if connectImmediately {
            signInWithOpenClaw()
        }
    }

    /// [openclaw] Parses `openClawSetupCodeInput` and connects if valid.
    @discardableResult func applyOpenClawSetupCodeInput(connectImmediately: Bool = true) -> Bool {
        guard busy == nil else { return false }
        switch OpenClawSetupCode.parse(openClawSetupCodeInput) {
        case .success(let link):
            applyOpenClawSetupLink(link, connectImmediately: connectImmediately)
            return true
        case .failure(let err):
            openClawSetupCodeError = err.userMessage
            Haptics.play(.error)
            return false
        }
    }

    /// [openclaw] One-tap connect to a discovered local/Bonjour OpenClaw gateway.
    /// Cleartext (`ws://`) discovered gateways require explicit confirmation before connecting.
    func connectDiscoveredOpenClaw(_ gateway: DiscoveredOpenClawGateway, confirmedCleartext: Bool = false) {
        guard busy == nil else { return }
        if gateway.isCleartext && !confirmedCleartext {
            pendingCleartextGateway = gateway
            return
        }
        pendingCleartextGateway = nil
        engine = .openclaw
        error = nil
        notice = nil
        openClawSetupCodeError = nil
        pendingPairing = nil
        lastPairingAutoRetryAt = nil
        address = gateway.address
        openClawSecret = ""
        openClawBootstrapToken = nil
        openClawEntry = .manual
        signInWithOpenClaw()
    }

    func confirmCleartextDiscoveredOpenClaw() {
        guard let gateway = pendingCleartextGateway else { return }
        connectDiscoveredOpenClaw(gateway, confirmedCleartext: true)
    }

    func cancelCleartextDiscoveredOpenClaw() {
        pendingCleartextGateway = nil
    }

    /// [openclaw] Connects to an OpenClaw gateway using its address and token/bootstrapToken/password, reusing the
    /// Ed25519 keypair across device-pairing retries for the same address.
    func signInWithOpenClaw(silent: Bool = false) {
        guard busy == nil else { return }
        if !silent, Date() < pairingNotBefore {
            error = SignInCopy.messages["rate-limited"]
            return
        }
        if !silent {
            error = nil; notice = nil; addressInvalid = false; passwordInvalid = false
        }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = GatewayAddress.normalizeOpenClawTyped(text)
        do {
            let base = try GatewayAddress.validated(normalized)
            if let port = base.port, !OpenClawSetupCode.isValidPort(port) { throw GatewayFailure.invalidURL }
        } catch {
            openClawEntry = .manual
            addressInvalid = true
            self.error = SignInCopy.OpenClaw.message(for: GatewayFailure.from(error).code)
            return
        }
        let key = pendingOpenClawKey ?? OpenClawDeviceIdentity.generatePrivateKey()
        pendingOpenClawKey = key
        let secret = openClawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let token: String? = openClawAuthMode == .token && !secret.isEmpty ? secret : nil
        let pwd: String? = openClawAuthMode == .password && !secret.isEmpty ? secret : nil
        let bootstrap = (token == nil && pwd == nil) ? openClawBootstrapToken : nil
        invalidateDiscovery()
        // QR and paste can connect before the debounced probe has loaded saved Access headers.
        prepareAccess(for: normalized)
        busy = .openclaw
        run(method: "openclaw", silentPairingRetry: silent) { [driver, label, openClawLimitedAccess] in
            try await driver.signInWithOpenClaw(address: normalized, token: token, bootstrapToken: bootstrap,
                                                password: pwd, label: label, existingKey: key, limitedAccess: openClawLimitedAccess)
        }
    }

    // MARK: [ssh]

    /// [ssh] What the SSH screen needs from the driver before a sign-in (its key line, a computer's identity).
    var sshPublicKey: String? { driver.sshPublicKey() }
    func sshHostKey(_ target: SSHTarget) async throws -> (key: String, known: Bool) { try await driver.sshHostKey(target) }

    /// [ssh] The SSH screen's sign-in (App/Onboarding/SSHSetupView.swift), run as the form's own are: one attempt,
    /// the flow held busy, the version check after it, then the same way on. A failure goes back to that screen
    /// (`failed`: the stable code and the words), never onto the form.
    func signInOverSSH(_ target: SSHTarget, hostKey: String, password: String?, label: String?, failed: @escaping (String, String) -> Void) {
        guard busy == nil else { return }
        error = nil; notice = nil
        sshFailed = failed
        busy = .ssh
        run(method: "ssh") { [driver] in
            try await driver.signInOverSSH(target, hostKey: hostKey, password: password, label: label)
        }
    }

    // The burst belongs to the request, not the scene. Returning to foreground cannot reset it.
    nonisolated static func pairingInterval(checks: Int) -> TimeInterval {
        switch checks { case 0: 1; case 1: 3; case 2: 6; default: 8 }
    }

    var nextPairingDelay: TimeInterval {
        max(Self.pairingInterval(checks: pairingChecks), pairingNotBefore.timeIntervalSinceNow)
    }

    func retryPendingOpenClawPairingIfNeeded(now: Date = Date()) {
        guard engine == .openclaw, pendingPairing != nil, !behindAccess, busy == nil, now >= pairingNotBefore else { return }
        if let last = lastPairingAutoRetryAt, now.timeIntervalSince(last) < Self.pairingInterval(checks: pairingChecks) { return }
        lastPairingAutoRetryAt = now
        pairingChecks += 1
        signInWithOpenClaw(silent: true)
    }

    func dismissPairingPrompt() {
        pendingPairing = nil
        lastPairingAutoRetryAt = nil
        error = nil
    }

    /// One attempt per tap; never retried in a loop (the gateway rate-limits sign-ins per address).
    private func run(method: String, silentPairingRetry: Bool = false, _ attempt: @escaping () async throws -> Void) {
        let start = ContinuousClock.now
        AppLog.trace("signin", "sign-in started: method=\(method)")
        attemptTask = Task { [weak self] in
            do {
                try await attempt()
                guard let self else { return }
                // [onboarding] The form stays busy while the gateway's version is read (one capped read; DECISION D10).
                let driver = self.driver
                let answer = await CompatibilityCap.run(self.compatibilityCap) { await driver.compatibility() }
                self.password = ""
                self.openClawSecret = ""
                self.openClawSetupCodeInput = ""
                self.openClawBootstrapToken = nil
                self.pendingPairing = nil
                self.pendingOpenClawKey = nil
                self.lastPairingAutoRetryAt = nil
                if let outdated = answer.outdated {
                    AppLog.note("signin", "sign-in (\(method)) ok in \(AppLog.ms(since: start)) ms, gateway needs an update")
                    self.onOutcome(.update(outdated))      // no success tap: the web taps only when the app starts
                } else {
                    AppLog.trace("signin", "sign-in (\(method)) ok in \(AppLog.ms(since: start)) ms")
                    self.successHaptic()
                    self.onOutcome(.enter)
                }
            } catch {
                guard let self else { return }
                let code = SignInCopy.code(for: error)
                self.busy = nil
                if code == "nous-cancelled" {
                    AppLog.trace("signin", "sign-in (\(method)) cancelled by the user")
                    return
                }
                if method == "openclaw" {
                    let hint = (error as? SignInError)?.retryAfter ?? (error as? RetryLater)?.after
                    if let seconds = hint ?? (code == "rate-limited" ? 60 : nil), seconds > 0 {
                        self.pairingNotBefore = max(self.pairingNotBefore, Date().addingTimeInterval(seconds))
                    }
                }
                if code == "pairing-required" {
                    let reqId = (error as? SignInError)?.pairingRequestId ?? self.pendingPairing?.requestId
                    self.pendingPairing = OpenClawPairingPrompt(requestId: OpenClawErrorPayload.safePairingRequestId(reqId))
                    self.error = nil
                    if !silentPairingRetry {
                        AppLog.note("signin", "openclaw sign-in waiting for device pairing approval")
                    }
                    return
                }
                if method == "openclaw" {
                    self.handleOpenClawFailure(code: (error as? SignInError)?.code ?? code, silent: silentPairingRetry)
                    return
                }
                AppLog.note("signin", "sign-in (\(method)) failed after \(AppLog.ms(since: start)) ms: \(code)")
                Haptics.play(.error)
                if method == "ssh" {
                    // [ssh] Its own screen says it; the form behind it stays as it was.
                    let detail = (error as? SignInError)?.detail ?? ""
                    self.sshFailed?((error as? SignInError)?.code ?? code, detail.isEmpty ? SignInCopy.message(for: error) : detail)
                    self.sshFailed = nil
                    return
                }
                self.error = SignInCopy.message(for: error, ownLogin: self.ownLoginTitle != nil)
                self.addressInvalid = SignInCopy.marksAddress(code)
                self.passwordInvalid = SignInCopy.marksPassword(code)
            }
        }
    }

    /// Preserve approval instructions across a short outage. Stop polling on a rejection or rate limit
    /// so the next attempt can use a fresh code or corrected credentials.
    private func handleOpenClawFailure(code: String, silent: Bool) {
        if !silent { Haptics.play(.error) }
        let transient = ["unreachable", "timeout", "network", "unavailable", "tailscale-off"].contains(code)
        if pendingPairing == nil || !transient {
            pendingPairing = nil
            lastPairingAutoRetryAt = nil
            let expired = code == "bootstrap-token-invalid"
            if expired || code == "auth-rejected" { openClawBootstrapToken = nil }
            openClawEntry = expired ? .setupCode : .manual
            addressInvalid = SignInCopy.marksAddress(code)
            passwordInvalid = SignInCopy.marksPassword(code)
        }
        error = SignInCopy.OpenClaw.message(for: code)
    }
}

struct SignInView: View {
    @Bindable var model: SignInModel
    @FocusState private var focus: SignInModel.Field?
    @State private var nameText = ""
    @State private var copiedCommandText: String?
    @State private var showOpenClawQRScanner = false
    @State private var showOpenClawSecret = false
    @State private var openClawDiscovery = OpenClawDiscovery()
    @Environment(\.scenePhase) private var scenePhase
    /// Return in the address before its answer came: the answer moves on to the username (`addressSubmitted`).
    @State private var awaitingWays = false
    /// [autofill] Bumped to move focus into `LoginWebFields` after Return in the address field.
    @State private var webFocusToken = 0
    @State private var webFocusPassword = false
    @AccessibilityFocusState private var spoken: SignInModel.Field?   // [a11y]

    /// [autofill] On a real iPhone or iPad, password sign-in renders username and password inside a local
    /// `LoginWebFields` page whose base URL is the gateway's own origin, so iOS shares that exact URL with Bitwarden,
    /// 1Password and Passwords even for self-hosted hosts. Mac Catalyst keeps native fields (for Tab navigation), and
    /// the Simulator keeps native fields by default so existing UI tests can type into `sign-in-username` and
    /// `sign-in-password` (`-HQDebugSignInWebFields YES` turns them on in Simulator for visual checks).
    static var gatewayWebFieldsEnabled: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #elseif targetEnvironment(simulator)
        #if DEBUG
        UserDefaults.standard.bool(forKey: "HQDebugSignInWebFields")
        #else
        false
        #endif
        #else
        !DeviceWord.isMac
        #endif
    }
    @AccessibilityFocusState private var errorSpoken: Bool
    @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = dp(50)
    @Environment(FirstRunLayout.self) private var layout: FirstRunLayout?

    var body: some View {
        // [Mac calls 2026-11-17] In the Mac's first-run window the form sits in the middle of the window (owner's call
        // Q19); elsewhere (Add Gateway, the iPhone) as before.
        let centred = layout?.centred == true
        FirstRunScroll {
            VStack(spacing: 0) {
                header
                    .padding(.top, centred ? 0 : dp(48))
                    .padding(.bottom, dp(28))
                VStack(alignment: .leading, spacing: dp(16)) {
                    enginePicker
                    if model.engine == .hermes || model.behindAccess {
                        addressField
                    }
                    // [Mac AAA 2026-11-16] Not under the red line that says the same about the address (the Mac's
                    // failure at the field): "Can't reach this address" twice, in two colours.
                    if model.engine == .hermes || model.behindAccess, let note = model.note, !(errorAtField && model.addressInvalid) {
                        // UX study #130: said where it is seen, before a password is typed for a host that isn't there.
                        Label { Text(note) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.hqOrange) }
                            .font(Font.hq(.callout))
                            .foregroundStyle(Color.hqLabel)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("sign-in-note")
                            .transition(.opacity)
                    }
                    if model.accessOpen {
                        accessFields
                            .transition(.hqMotion(.opacity.combined(with: .move(edge: .top))))
                    }
                    // [cf-access] Until Cloudflare Access lets the address through there is nothing to sign in to yet.
                    if model.engine == .openclaw, !model.behindAccess {
                        openClawSection
                            .transition(.hqMotion(.opacity.combined(with: .move(edge: .top))))
                    } else if let ways = model.ways, !model.behindAccess {
                        options(ways)
                            .transition(.hqMotion(.opacity.combined(with: .move(edge: .top))))
                    } else if model.ways == nil {
                        continueButton
                    }
                    if let notice = model.notice, !notice.isEmpty {
                        Label { Text(notice) } icon: { Image(systemName: "info.circle") }
                            .font(Font.hq(.callout))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("sign-in-notice")
                            .transition(.opacity)
                    }
                    if model.engine == .hermes || model.behindAccess, let error = model.error, !error.isEmpty, !errorAtField {
                        errorLine(error)
                    }
                    if (model.engine == .openclaw || model.ways != nil), !model.behindAccess {
                        Text(model.footnote)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, dp(4))
                    }
                    if (model.engine == .openclaw ? model.openClawEntry == .manual && model.pendingPairing == nil : model.ways != nil), !model.accessOpen {
                        // [cf-access] Quiet, and only once there is an address: most gateways have no Access in front.
                        Button(SignInCopy.Access.open) { model.accessOpen = true; focus = .accessId }
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqTintText)
                            .frame(maxWidth: .infinity, minHeight: dp(44))
                            .disabled(model.busy != nil)
                            .accessibilityIdentifier("sign-in-access-open")
                    }
                    if model.engine == .hermes, let help = model.onHelp {
                        // [onboarding] §5.12: always there, also before the address has been asked about.
                        Button(OnboardingCopy.needHelp) { focus = nil; help() }
                            .font(Font.hq(.body))
                            .foregroundStyle(Color.hqTint)
                            .frame(maxWidth: .infinity, minHeight: dp(44))
                            .disabled(model.busy != nil)
                            .accessibilityIdentifier("sign-in-help")
                    }
                }
                .frame(maxWidth: dp(440))
                #if targetEnvironment(macCatalyst)
                // [macpass-settings r2] Tab and Shift-Tab go down and up the form's fields in order. The Mac's own Tab
                // went from Username back to the address (and selected it, so the password typed next replaced it).
                .onKeyPress(keys: [.tab], phases: .down) { press in
                    guard let next = tabTarget(back: press.modifiers.contains(.shift)) else { return .ignored }
                    focus = next
                    return .handled
                }
                // [macpass-settings2] The handler above never hears Tab from inside a field (the field's own key loop
                // takes it first, and went from Username back to the address): the controller's Tab key does it.
                .onAppear {
                    SignInTabKeys.mover = { back in
                        if let next = tabTarget(back: back, from: SignInTabKeys.currentField()) { focus = next }
                    }
                    // [macpass-settings2] Add Gateway… and the first run opened with no field focused: typing the
                    // address went nowhere until the field was clicked. A Mac form starts in its first field.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(400))
                        if focus == nil, model.engine == .hermes, model.ways == nil { focus = .address }
                    }
                }
                #endif
            }
            .padding(.horizontal, dp(24))
            .firstRunVerticalPadding(top: 0, bottom: 32, centred: centred)
            .frame(maxWidth: .infinity)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.move), fades: true), value: model.ways)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.move), fades: true), value: model.engine)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.move), fades: true), value: model.pendingPairing)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.move), fades: true), value: model.openClawEntry)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.move), fades: true), value: model.accessOpen)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.fade), fades: true), value: model.error)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.fade), fades: true), value: model.note)
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.fade), fades: true), value: model.notice)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showOpenClawQRScanner) {
            OpenClawQRScannerSheet(
                onSetupLink: { link in
                    showOpenClawQRScanner = false
                    model.applyOpenClawSetupLink(link, connectImmediately: true)
                },
                onPasteCode: {
                    showOpenClawQRScanner = false
                    model.selectOpenClawEntry(.setupCode)
                    focus = .openClawSetupCode
                },
                onDismiss: { showOpenClawQRScanner = false }
            )
        }
        .alert(
            "Connect Without Encryption?",
            isPresented: Binding(
                get: { model.pendingCleartextGateway != nil },
                set: { if !$0 { model.cancelCleartextDiscoveredOpenClaw() } }
            ),
            presenting: model.pendingCleartextGateway
        ) { _ in
            Button("Cancel", role: .cancel) {
                model.cancelCleartextDiscoveredOpenClaw()
            }
            Button("Connect Anyway") {
                model.confirmCleartextDiscoveredOpenClaw()
            }
        } message: { gateway in
            Text("\"\(gateway.name)\" (\(gateway.address)) uses an unencrypted local WebSocket connection (ws://). Anyone on this network could observe credentials or spoof this gateway. Only continue on a network you trust.")
        }
        .onAppear {
            if model.engine == .openclaw { openClawDiscovery.start() }
        }
        .onDisappear {
            openClawDiscovery.stop()
        }
        .onChange(of: model.engine) { _, engine in
            showOpenClawSecret = false
            if engine == .openclaw { openClawDiscovery.start() } else { openClawDiscovery.stop() }
        }
        .onChange(of: model.openClawEntry) { _, _ in showOpenClawSecret = false }
        .onChange(of: model.openClawAuthMode) { _, _ in showOpenClawSecret = false }
        .onChange(of: model.address) { _, _ in showOpenClawSecret = false }
        .onChange(of: model.openClawSetupCodeError) { _, message in
            if let message { HQAnnounce.say(message, priority: .high, coalesce: true) }
        }
        .onChange(of: model.pendingPairing) { old, new in
            if old == nil, new != nil {
                focus = nil
                HQAnnounce.say(SignInCopy.OpenClaw.pairingTitle, priority: .high, coalesce: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if model.engine == .openclaw, openClawDiscovery.localNetworkDenied { openClawDiscovery.start() }
                if !showOpenClawQRScanner { model.retryPendingOpenClawPairingIfNeeded() }
            } else {
                showOpenClawSecret = false
            }
        }
        .task(id: openClawPairingPollID) {
            guard openClawPairingPollID != "inactive" else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(model.nextPairingDelay))
                guard !Task.isCancelled, scenePhase == .active else { break }
                model.retryPendingOpenClawPairingIfNeeded()
            }
        }
        // [macpass-settings2] Return in the address before the address had been asked about left no field focused when
        // the answer came: the username typed next went nowhere, and Tab then selected the address.
        .onChange(of: model.ways) { _, ways in
            guard awaitingWays, ways != nil else { return }
            awaitingWays = false
            if model.engine == .openclaw { focus = .openClawSecret }
            else if ways?.showsPassword == true, model.username.isEmpty { focusPasswordEntry() }
        }
        // [a11y] After a failure VoiceOver lands on the field at fault, or on the message when no field is.
        .onChange(of: model.error) { _, error in
            guard let error, !error.isEmpty else { return }
            if model.addressInvalid { spoken = .address }
            else if model.passwordInvalid { spoken = model.engine == .openclaw ? .openClawSecret : .password }
            else { errorSpoken = true }
            // The focused element speaks the message. If the move did not take (the element is not on screen yet, or
            // no assistive technology took it), say it instead: once either way.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard model.error == error else { return }
                if spoken != nil || errorSpoken { HQAnnounce.noteFocusSpoke(error) }
                else { HQAnnounce.say(error, priority: .high, coalesce: true) }
            }
        }
        .onAppear { model.viewMovesVoiceOverFocus = true }
        .onDisappear { model.viewMovesVoiceOverFocus = false }
        .background(Color.hqPage.ignoresSafeArea())
        .onChange(of: focus) { old, new in
            if old == .address, new != .address { model.ask() }
        }
    }

    /// [Mac AAA 2026-11-16] On the Mac a failure that marks a field (a wrong password, an address that isn't Hermes)
    /// is said right under that field: under the form's foot it was below the window's edge in Add Gateway…, so a
    /// wrong password showed only as a red edge.
    private var errorAtField: Bool {
        (DeviceWord.isMac || model.engine == .openclaw) && (model.addressInvalid || model.passwordInvalid)
    }

    private func errorLine(_ error: String) -> some View {
        // Selectable: some errors name a setting to type on the computer running Hermes.
        Label { Text(error).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.circle.fill") }
            .font(Font.hq(.callout))
            .foregroundStyle(Color.hqRed)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)   // the field's width (it wrapped at two-thirds of it)
            .accessibilityElement(children: .combine)
            .accessibilityFocused($errorSpoken)
            .accessibilityIdentifier("sign-in-error")
            .transition(.opacity)
    }

    private var header: some View {
        VStack(spacing: dp(10)) {
            WornAppIcon(side: dp(72))
            Text(model.displayHeading)
                .font(Font.hq(.largeTitle, weight: .hqBold))
                .foregroundStyle(Color.hqLabel)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("sign-in-heading")
            Text(model.pendingPairing == nil ? model.subtitle : model.address)
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .frame(maxWidth: dp(360))
        }
    }

    private var enginePicker: some View {
        HQSegmentedPicker(
            "Gateway Type",
            options: [
                (GatewayEngine.hermes.displayName, GatewayEngine.hermes),
                (GatewayEngine.openclaw.displayName, GatewayEngine.openclaw),
            ],
            selection: $model.engine
        )
        .disabled(model.busy != nil)
        .accessibilityIdentifier("sign-in-engine-picker")
    }

    private var addressField: some View {
        let isOpenClaw = model.engine == .openclaw
        let label = isOpenClaw ? SignInCopy.OpenClaw.addressLabel : "Hermes Address"
        let placeholder = isOpenClaw ? SignInCopy.OpenClaw.addressPlaceholder : "my-mac.tail1234.ts.net"
        return VStack(alignment: .leading, spacing: dp(6)) {
            Text(label).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
            HStack(spacing: dp(8)) {
                TextField(placeholder, text: Binding(get: { model.address }, set: { model.editAddress($0) }))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(!isOpenClaw && model.ways == .nous && model.waysAreCurrent ? .go : .next)
                    .focused($focus, equals: .address)
                    .onSubmit(addressSubmitted)
                    .accessibilityLabel(label)
                    .hqFieldValidity(invalid: model.addressInvalid, message: model.error)
                    .accessibilityFocused($spoken, equals: .address)
                    .accessibilityIdentifier("sign-in-address")
                if model.checking {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking the address")
                } else if model.address.isEmpty {
                    // One tap for the address Hermes (or the setup) sent: the system's own Paste, so nothing asks for
                    // permission, and a whole pasted message gives up the address in it.
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { @MainActor in
                            focus = nil
                            model.fill(address: SignInAddress.pasted(text))
                        }
                    }
                    .labelStyle(.titleOnly)
                    .buttonBorderShape(.capsule)
                    .tint(Color.hqTint)
                    .accessibilityIdentifier("sign-in-paste")
                }
            }
            .fieldStyle(height: fieldHeight, invalid: model.addressInvalid)
            if errorAtField, model.addressInvalid, let error = model.error, !error.isEmpty { errorLine(error).padding(.top, dp(4)) }
        }
        .disabled(model.busy != nil)
    }

    /// [cf-access] The Cloudflare Access service token for this address, right under it (public issue #37).
    private var accessFields: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(6)) {
                Text("\(SignInCopy.Access.title) \(SignInCopy.Access.clientId)").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                TextField(SignInCopy.Access.clientId, text: Binding(get: { model.accessId }, set: { model.editAccess($0, secret: false) }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .accessId)
                    .onSubmit { if model.access != nil { model.ask() }; focus = .accessSecret }
                    .fieldStyle(height: fieldHeight, invalid: false)
                    .accessibilityIdentifier("sign-in-access-id")
            }
            VStack(alignment: .leading, spacing: dp(6)) {
                Text(SignInCopy.Access.clientSecret).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                SecureField(SignInCopy.Access.clientSecret, text: Binding(get: { model.accessSecret }, set: { model.editAccess($0, secret: true) }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .accessSecret)
                    // [Mac UI check 2026-11-13] Return goes on, as Return in the address does (it only left the field).
                    .onSubmit(addressSubmitted)
                    .fieldStyle(height: fieldHeight, invalid: false)
                    .accessibilityIdentifier("sign-in-access-secret")
            }
            Text(SignInCopy.Access.footnote)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.busy != nil)
    }

    /// UX study #73: a next step from the start. It asks about the address now (as Return does) and shows the check;
    /// the sign-in controls take its place when the answer comes.
    private var continueButton: some View {
        let empty = model.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button(action: { focus = nil; model.ask() }) {
            // The field's own spinner shows the check; the button only says so.
            Text(model.checking ? "Checking…" : "Continue").font(Font.hq(.headline))
                .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
        }
        .hqGlassProminentButtonStyle()
        .tint(Color.hqTint)
        .controlSize(.large)
        .disabled(empty || model.checking || model.busy != nil)
        .accessibilityIdentifier("sign-in-continue")
    }

    @ViewBuilder private func options(_ ways: SignInWays) -> some View {
        VStack(alignment: .leading, spacing: dp(16)) {
            if ways == .nous { nameField }
            if ways.showsNous {
                VStack(spacing: dp(4)) {
                    Button(action: { focus = nil; model.signInWithNous() }) {
                        HStack(spacing: dp(8)) {
                            if model.busy == .nous { ProgressView().tint(Color.hqOnTintFill) }
                            Text(model.busy == .nous ? "Signing In…" : model.browserTitle).font(Font.hq(.headline))
                        }
                        .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
                    }
                    .hqGlassProminentButtonStyle()
                    .tint(Color.hqTint)
                    .controlSize(.large)
                    .disabled(model.busy != nil)
                    .accessibilityIdentifier("sign-in-nous")
                    if model.ownLoginTitle == nil {   // [own-login] a Nous matter: their own sign-in page picks the account
                        NousOtherAccountLink(id: "sign-in-nous-other") { focus = nil; model.signInWithOtherNousAccount() }
                            .disabled(model.busy != nil)
                    }
                }
            }
            if ways == .both {
                HStack(spacing: dp(10)) {
                    Rectangle().fill(Color(uiColor: HQPalette.separator)).frame(height: HQShape.line(0.5))
                    Text("or with a password").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).fixedSize()
                    Rectangle().fill(Color(uiColor: HQPalette.separator)).frame(height: HQShape.line(0.5))
                }
                .padding(.vertical, dp(2))
                .accessibilityHidden(true)
            }
            if ways.showsPassword {
                passwordFields
                nameField
                Button(action: { focus = nil; model.signInWithPassword() }) {
                    HStack(spacing: dp(8)) {
                        if model.busy == .password { ProgressView() }
                        Text(model.busy == .password ? "Signing In…" : "Sign In").font(Font.hq(.headline))
                    }
                    .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
                }
                .modifier(SignInButtonStyle(prominent: ways == .password))
                .controlSize(.large)
                .disabled(model.busy != nil)
                .accessibilityIdentifier("sign-in-password-button")
            }
        }
    }

    @ViewBuilder private var passwordFields: some View {
        if let webOrigin = model.webFieldsOrigin() {
            VStack(alignment: .leading, spacing: dp(6)) {
                Text("Username & Password").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                SignInWebFieldsRepresentable(
                    origin: webOrigin,
                    username: model.username,
                    password: model.password,
                    rowHeight: fieldHeight,
                    disabled: model.busy != nil,
                    focusToken: webFocusToken,
                    focusPassword: webFocusPassword,
                    onChange: { username, password, filled in
                        if filled { focus = nil }
                        model.applyWebFill(username: username, password: password, filled: filled)
                    },
                    onGo: {
                        focus = nil
                        model.signInWithPassword()
                    }
                )
                .frame(height: LoginWebFields.totalHeight(rowHeight: fieldHeight))
                .background(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous).fill(Color(uiColor: HQPalette.searchFill)))
                .clipShape(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous)
                    .strokeBorder(Color.hqRed, lineWidth: model.passwordInvalid ? 1.5 : 0))
                .hqFieldValidity(invalid: model.passwordInvalid, message: model.error)
                .accessibilityFocused($spoken, equals: .password)
                .opacity(model.busy != nil ? 0.5 : 1)
            }
        } else {
            VStack(alignment: .leading, spacing: dp(12)) {
                VStack(alignment: .leading, spacing: dp(6)) {
                    Text("Username").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                    TextField("Username", text: $model.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focus, equals: .username)
                        .onSubmit { focus = .password }
                        .fieldStyle(height: fieldHeight, invalid: false)
                        .accessibilityIdentifier("sign-in-username")
                }
                VStack(alignment: .leading, spacing: dp(6)) {
                    Text("Password").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                    SecureField("Password", text: $model.password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .focused($focus, equals: .password)
                        .onSubmit { focus = nil; model.signInWithPassword() }
                        .fieldStyle(height: fieldHeight, invalid: model.passwordInvalid)
                        .hqFieldValidity(invalid: model.passwordInvalid, message: model.error)
                        .accessibilityFocused($spoken, equals: .password)
                        .accessibilityIdentifier("sign-in-password")
                    if errorAtField, model.passwordInvalid, !model.addressInvalid, let error = model.error, !error.isEmpty {
                        errorLine(error).padding(.top, dp(4))
                    }
                }
            }
            .disabled(model.busy != nil)
        }
    }

    /// [onboarding] The optional Name (§5.13; `W:src/main.ts:187`): under Password, or under the address for Nous only.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(OnboardingCopy.nameLabel).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
            // The field keeps its own text: a binding that shortens what was just typed leaves the extra characters on
            // show, so the cap is applied here, a turn later, and the model gets the capped text.
            TextField(OnboardingCopy.namePlaceholder, text: $nameText)
                .onChange(of: nameText) { _, typed in
                    let capped = String(typed.prefix(OnboardingCopy.nameLimit))
                    if capped != typed { nameText = capped }
                    if model.name != capped { model.name = capped }
                }
                .onChange(of: model.name, initial: true) { _, kept in if nameText != kept { nameText = kept } }
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .name)
                .onSubmit { focus = nil; model.submitFromName() }
                .fieldStyle(height: fieldHeight, invalid: false)
                .accessibilityIdentifier("sign-in-name")
        }
        .disabled(model.busy != nil)
    }

    private var openClawPairingPollID: String {
        guard scenePhase == .active, !showOpenClawQRScanner, let pairing = model.pendingPairing else { return "inactive" }
        return "active|\(pairing.requestId ?? "")"
    }

    @ViewBuilder private var openClawSection: some View {
        if let pairing = model.pendingPairing {
            openClawPairingCard(pairing)
        } else {
            VStack(alignment: .leading, spacing: dp(14)) {
                if let error = model.error, !error.isEmpty, !errorAtField { errorLine(error) }

                switch model.openClawEntry {
                case .choices:
                    Button(action: openClawScan) {
                        Label(SignInCopy.OpenClaw.scanQRButton, systemImage: "qrcode.viewfinder")
                            .font(Font.hq(.headline))
                            .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
                    }
                    .hqGlassProminentButtonStyle()
                    .tint(Color.hqTint)
                    .controlSize(.large)
                    .disabled(model.busy != nil)
                    .accessibilityIdentifier("sign-in-openclaw-scan-qr")
                case .setupCode:
                    openClawPasteCodeCard
                case .manual:
                    openClawManualCard
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: dp(10)) { openClawAlternateActions }
                    VStack(spacing: dp(10)) { openClawAlternateActions }
                }
                .disabled(model.busy != nil)

                if !openClawDiscovery.gateways.isEmpty { openClawNearbyCard }
                if openClawDiscovery.localNetworkDenied {
                    VStack(alignment: .leading, spacing: dp(6)) {
                        Label("Nearby discovery is off", systemImage: "wifi.slash")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                        Text("Allow Local Network access in \(PrivacySettingsLink.place) to find gateways on this network.")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(PrivacySettingsLink.openTitle) { PrivacySettingsLink.open(.privacy) }
                            .font(Font.hq(.subheadline, weight: .medium))
                            .foregroundStyle(Color.hqTintText)
                            .frame(minHeight: dp(44))
                            .accessibilityIdentifier("sign-in-openclaw-local-settings")
                    }
                }
                if model.openClawEntry != .manual { openClawHowToPairCard }
            }
        }
    }

    private func openClawScan() {
        focus = nil
        showOpenClawSecret = false
        showOpenClawQRScanner = true
    }

    @ViewBuilder private var openClawAlternateActions: some View {
        if model.openClawEntry != .choices {
            openClawAction(DeviceWord.isMac ? SignInCopy.OpenClaw.chooseQRImageButton : SignInCopy.OpenClaw.scanQRButton,
                           symbol: DeviceWord.isMac ? "photo.on.rectangle" : "qrcode.viewfinder",
                           id: "sign-in-openclaw-scan-qr", action: openClawScan)
        }
        if model.openClawEntry != .setupCode {
            openClawAction(SignInCopy.OpenClaw.pasteCodeButton, symbol: "doc.on.clipboard", id: "sign-in-openclaw-paste-toggle") {
                model.selectOpenClawEntry(.setupCode)
                focus = .openClawSetupCode
            }
        }
        if model.openClawEntry != .manual {
            openClawAction(SignInCopy.OpenClaw.manualSetupButton, symbol: "slider.horizontal.3", id: "sign-in-openclaw-manual-toggle") {
                model.selectOpenClawEntry(.manual)
                focus = .address
            }
        }
    }

    private func openClawAction(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(Font.hq(.subheadline, weight: .semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: dp(32))
        }
        .hqGlassButtonStyle()
        .controlSize(.large)
        .accessibilityIdentifier(id)
    }

    private var openClawHowToPairCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            Text(SignInCopy.OpenClaw.howToPairTitle)
                .font(Font.hq(.headline))
                .foregroundStyle(Color.hqLabel)
            Text(SignInCopy.OpenClaw.pairChatLead)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
            openClawCommandRow(SignInCopy.OpenClaw.pairChatCommand, id: "sign-in-openclaw-copy-pair-qr")
            Text(SignInCopy.OpenClaw.pairTerminalLead)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
            openClawCommandRow(SignInCopy.OpenClaw.pairTerminalCommand, id: "sign-in-openclaw-copy-cli-qr")
            Text(SignInCopy.OpenClaw.pairHint)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(dp(16))
        .background(
            RoundedRectangle(cornerRadius: HQShape.radius(16, .card), style: .continuous)
                .fill(Color(uiColor: HQPalette.card))
        )
        .accessibilityIdentifier("sign-in-openclaw-how-to-pair")
    }

    private var openClawPasteCodeCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack {
                Text(SignInCopy.OpenClaw.pasteCodeTitle)
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
                Spacer()
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in
                        guard model.busy == nil else { return }
                        model.openClawSetupCodeInput = text
                        Haptics.play(.selection)
                    }
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
                .tint(Color.hqTint)
                .controlSize(.small)
                .disabled(model.busy != nil)
                .accessibilityIdentifier("sign-in-openclaw-paste-clipboard")
            }

            TextField(SignInCopy.OpenClaw.pasteCodePlaceholder, text: $model.openClawSetupCodeInput, axis: .vertical)
                .lineLimit(2...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .openClawSetupCode)
                .privacySensitive()
                .disabled(model.busy != nil)
                .accessibilityLabel(SignInCopy.OpenClaw.pasteCodeTitle)
                .hqFieldValidity(invalid: model.openClawSetupCodeError != nil, message: model.openClawSetupCodeError)
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(10))
                .background(
                    RoundedRectangle(cornerRadius: HQShape.radius(10, .control), style: .continuous)
                        .fill(Color(uiColor: HQPalette.searchFill))
                )
                .accessibilityIdentifier("sign-in-openclaw-setup-code")

            if let codeError = model.openClawSetupCodeError, !codeError.isEmpty {
                errorLine(codeError)
            }

            Button {
                focus = nil
                model.applyOpenClawSetupCodeInput(connectImmediately: true)
            } label: {
                HStack(spacing: dp(8)) {
                    if model.busy == .openclaw { ProgressView().tint(Color.hqOnTintFill) }
                    Text(model.busy == .openclaw ? SignInCopy.OpenClaw.connecting : SignInCopy.OpenClaw.connectWithCodeButton)
                        .font(Font.hq(.headline))
                }
                .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
            }
            .hqGlassProminentButtonStyle()
            .tint(Color.hqTint)
            .controlSize(.large)
            .disabled(model.busy != nil || model.openClawSetupCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("sign-in-openclaw-apply-code")
        }
        .padding(dp(16))
        .background(
            RoundedRectangle(cornerRadius: HQShape.radius(16, .card), style: .continuous)
                .fill(Color(uiColor: HQPalette.card))
        )
        .accessibilityIdentifier("sign-in-openclaw-paste-card")
    }

    private var openClawNearbyCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            Text(SignInCopy.OpenClaw.nearbyTitle)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
            ForEach(openClawDiscovery.gateways) { gateway in
                HStack(spacing: dp(10)) {
                    Image(systemName: gateway.isLocalMachine ? "laptopcomputer" : "bolt.horizontal.circle")
                        .font(Font.hq(.title3))
                        .foregroundStyle(Color.hqTint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: dp(2)) {
                        Text(gateway.name)
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                        HStack(spacing: dp(6)) {
                            Text(gateway.detail)
                                .font(Font.hqMono(.caption))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                            if gateway.isCleartext {
                                Text("Unencrypted")
                                    .font(Font.hq(.caption2, weight: .semibold))
                                    .foregroundStyle(Color.hqOrange)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(SignInCopy.OpenClaw.connectButton) {
                        focus = nil
                        model.connectDiscoveredOpenClaw(gateway)
                    }
                    .font(Font.hq(.footnote, weight: .semibold))
                    .hqGlassButtonStyle()
                    .controlSize(.small)
                    .disabled(model.busy != nil)
                    .accessibilityIdentifier("sign-in-openclaw-discovered-\(gateway.id)")
                }
                .padding(.vertical, dp(4))
            }
        }
        .padding(dp(16))
        .background(
            RoundedRectangle(cornerRadius: HQShape.radius(16, .card), style: .continuous)
                .fill(Color(uiColor: HQPalette.card))
        )
        .accessibilityIdentifier("sign-in-openclaw-nearby")
    }

    private var openClawManualCard: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            addressField

            if model.openClawDetected {
                Label { Text(SignInCopy.OpenClaw.detectedNote) } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.hqGreen)
                }
                .font(Font.hq(.callout))
                .foregroundStyle(Color.hqLabel)
                .accessibilityIdentifier("sign-in-openclaw-detected")
                .transition(.opacity)
            }

            HQSegmentedPicker(
                "OpenClaw Auth",
                options: [
                    ("Token", SignInModel.OpenClawAuthMode.token),
                    ("Password", SignInModel.OpenClawAuthMode.password),
                ],
                selection: $model.openClawAuthMode
            )
            .disabled(model.busy != nil)
            .accessibilityIdentifier("sign-in-openclaw-auth-mode")

            VStack(alignment: .leading, spacing: dp(6)) {
                let isToken = model.openClawAuthMode == .token
                let label = isToken ? SignInCopy.OpenClaw.tokenLabel : SignInCopy.OpenClaw.passwordLabel
                let placeholder = model.openClawBootstrapToken != nil ? "Using setup code"
                    : (isToken ? SignInCopy.OpenClaw.tokenPlaceholder : SignInCopy.OpenClaw.passwordPlaceholder)
                Text(label).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                HStack(spacing: dp(8)) {
                    Group {
                        if showOpenClawSecret {
                            TextField(placeholder, text: $model.openClawSecret)
                        } else {
                            SecureField(placeholder, text: $model.openClawSecret)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .openClawSecret)
                    .onSubmit { focus = nil; model.signInWithOpenClaw() }
                    .fieldStyle(height: fieldHeight, invalid: model.passwordInvalid)
                    .hqFieldValidity(invalid: model.passwordInvalid, message: model.error)
                    .accessibilityLabel(label)
                    .accessibilityFocused($spoken, equals: .openClawSecret)
                    .accessibilityIdentifier("sign-in-openclaw-secret")

                    Button {
                        showOpenClawSecret.toggle()
                    } label: {
                        Image(systemName: showOpenClawSecret ? "eye.slash" : "eye")
                            .font(Font.hq(.body))
                            .foregroundStyle(Color.hqLabel2)
                            .frame(minWidth: dp(40), minHeight: dp(40))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showOpenClawSecret ? "Hide secret" : "Show secret")
                }
                if errorAtField, model.passwordInvalid, !model.addressInvalid, let error = model.error, !error.isEmpty {
                    errorLine(error).padding(.top, dp(4))
                }
            }
            .disabled(model.busy != nil)

            nameField

            Button(action: { focus = nil; model.signInWithOpenClaw() }) {
                HStack(spacing: dp(8)) {
                    if model.busy == .openclaw { ProgressView().tint(Color.hqOnTintFill) }
                    Text(model.busy == .openclaw ? SignInCopy.OpenClaw.connecting : SignInCopy.OpenClaw.connectButton)
                        .font(Font.hq(.headline))
                }
                .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
            }
            .hqGlassProminentButtonStyle()
            .tint(Color.hqTint)
            .controlSize(.large)
            .disabled(model.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy != nil)
            .accessibilityIdentifier("sign-in-openclaw-button")
        }
        .padding(dp(16))
        .background(
            RoundedRectangle(cornerRadius: HQShape.radius(16, .card), style: .continuous)
                .fill(Color(uiColor: HQPalette.card))
        )
        .accessibilityIdentifier("sign-in-openclaw-manual")
    }

    private func openClawCommandRow(_ command: String, id: String) -> some View {
        let copied = copiedCommandText == command
        return HStack(spacing: dp(8)) {
            Text(command)
                .font(Font.hqMono(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                UIPasteboard.general.string = command
                Haptics.play(.selection)
                copiedCommandText = command
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if copiedCommandText == command { copiedCommandText = nil }
                }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(Font.hq(.caption, weight: .semibold))
            }
            .hqGlassButtonStyle()
            .controlSize(.small)
            .accessibilityLabel(copied ? "Copied \(command)" : "Copy \(command)")
            .accessibilityIdentifier(id)
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(8))
        .background(
            RoundedRectangle(cornerRadius: HQShape.radius(10, .control), style: .continuous)
                .fill(Color(uiColor: HQPalette.searchFill))
        )
    }

    private func openClawPairingCard(_ pairing: SignInModel.OpenClawPairingPrompt) -> some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            Label {
                Text(SignInCopy.OpenClaw.pairingTitle)
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
            } icon: {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(Color.hqTint)
            }
            Text(SignInCopy.OpenClaw.pairingBody)
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)

            openClawCommandRow(SignInCopy.OpenClaw.pairingChatCommand(requestId: pairing.requestId), id: "sign-in-openclaw-copy-pair-approve")
            openClawCommandRow(pairing.command, id: "sign-in-openclaw-copy-approve")
            if pairing.requestId == nil {
                Text("In Terminal, find HQ in the pending devices. Run openclaw devices approve followed by its request ID.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.error { errorLine(error) }

            Text(SignInCopy.OpenClaw.pairingAutoNote)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: { focus = nil; model.signInWithOpenClaw() }) {
                HStack(spacing: dp(8)) {
                    if model.busy == .openclaw { ProgressView().tint(Color.hqOnTintFill) }
                    Text(model.busy == .openclaw ? SignInCopy.OpenClaw.connecting : SignInCopy.OpenClaw.pairingConfirm)
                        .font(Font.hq(.headline))
                }
                .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
            }
            .hqGlassProminentButtonStyle()
            .tint(Color.hqTint)
            .controlSize(.large)
            .disabled(model.busy != nil)
            .accessibilityIdentifier("sign-in-openclaw-approved")

            HStack(spacing: dp(10)) {
                Button(SignInCopy.OpenClaw.scanAgain) {
                    showOpenClawQRScanner = true
                }
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqTintText)
                .frame(maxWidth: .infinity, minHeight: dp(36))
                .disabled(model.busy != nil)
                .accessibilityIdentifier("sign-in-openclaw-scan-again")

                Button("Back") { model.dismissPairingPrompt() }
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqTintText)
                    .frame(maxWidth: .infinity, minHeight: dp(36))
                    .disabled(model.busy != nil)
                    .accessibilityIdentifier("sign-in-openclaw-edit")
            }
        }
        .padding(dp(16))
        .background(
            RoundedRectangle(cornerRadius: HQShape.radius(16, .card), style: .continuous)
                .fill(Color(uiColor: HQPalette.card))
        )
        .accessibilityIdentifier("sign-in-openclaw-pairing")
    }

    /// [macpass-settings r2] The fields on show, top to bottom: where Tab (Shift-Tab: `back`) goes from the focused one.
    /// `from`: the field being typed in, when known (`SignInTabKeys.currentField`); else the form’s focus.
    private func tabTarget(back: Bool, from: SignInModel.Field? = nil) -> SignInModel.Field? {
        var order: [SignInModel.Field] = []
        if model.engine == .hermes {
            order.append(.address)
            if model.accessOpen { order += [.accessId, .accessSecret] }
            if let ways = model.ways, !model.behindAccess {
                if ways == .nous { order.append(.name) }
                if ways.showsPassword { order += [.username, .password, .name] }
            }
        } else if model.pendingPairing == nil {
            if model.behindAccess { order.append(.address) }
            if model.accessOpen { order += [.accessId, .accessSecret] }
            if !model.behindAccess {
                switch model.openClawEntry {
                case .choices: break
                case .setupCode: order.append(.openClawSetupCode)
                case .manual: order += [.address, .openClawSecret, .name]
                }
            }
        }
        // Not knowing where Tab came from, it goes nowhere: going to the address selected it, so what was typed next
        // (a password) replaced the address, on show.
        guard let current = from ?? focus, let index = order.firstIndex(of: current) else { return nil }
        let next = back ? index - 1 : index + 1
        return order.indices.contains(next) ? order[next] : order[back ? order.count - 1 : 0]
    }

    private func focusPasswordEntry() {
        if model.webFieldsOrigin() != nil {
            focus = nil
            webFocusPassword = !model.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            webFocusToken += 1
        } else {
            focus = model.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .username : .password
        }
    }

    /// Return in the address: a Nous-only gateway signs in; otherwise move on to the username (or ask now).
    /// Ways from an older address (still being re-asked) never start a sign-in.
    private func addressSubmitted() {
        model.ask()
        if model.engine == .openclaw {
            focus = .openClawSecret
            return
        }
        switch model.ways {
        case .nous where model.waysAreCurrent: focus = nil; model.signInWithNous()
        case .nous: focus = nil
        case nil: focus = nil; awaitingWays = true
        case .password, .both: focusPasswordEntry()
        }
    }
}

/// [autofill] Hosts `LoginWebFields` inside SwiftUI's `SignInView`, reloading the local origin URL only when the
/// gateway address changes and syncing password clears and keyboard focus transitions.
private struct SignInWebFieldsRepresentable: UIViewRepresentable {
    let origin: URL
    let username: String
    let password: String
    let rowHeight: CGFloat
    let disabled: Bool
    let focusToken: Int
    let focusPassword: Bool
    let onChange: (_ username: String, _ password: String, _ filled: Bool) -> Void
    let onGo: () -> Void

    final class Coordinator {
        var lastKnownPassword = ""
        var lastFocusToken = 0
        var onChange: (_ username: String, _ password: String, _ filled: Bool) -> Void
        var onGo: () -> Void

        init(onChange: @escaping (_ username: String, _ password: String, _ filled: Bool) -> Void, onGo: @escaping () -> Void) {
            self.onChange = onChange
            self.onGo = onGo
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange, onGo: onGo)
    }

    func makeUIView(context: Context) -> LoginWebFields {
        let view = LoginWebFields(address: origin, style: .gateway, rowHeight: rowHeight, initialUsername: username)
        let coordinator = context.coordinator
        coordinator.lastKnownPassword = password
        coordinator.lastFocusToken = focusToken
        view.onChange = { u, p, filled in
            coordinator.lastKnownPassword = p
            coordinator.onChange(u, p, filled)
        }
        view.onGo = { coordinator.onGo() }
        view.isUserInteractionEnabled = !disabled
        return view
    }

    func updateUIView(_ view: LoginWebFields, context: Context) {
        let coordinator = context.coordinator
        coordinator.onChange = onChange
        coordinator.onGo = onGo
        view.reloadIfNeeded(address: origin, username: username, rowHeight: rowHeight)
        if password.isEmpty && !coordinator.lastKnownPassword.isEmpty {
            coordinator.lastKnownPassword = ""
            view.clearPassword()
        }
        view.isUserInteractionEnabled = !disabled
        if disabled {
            view.endEditing(true)
        } else if focusToken != coordinator.lastFocusToken {
            coordinator.lastFocusToken = focusToken
            view.focusField(password: focusPassword)
        }
    }
}

private struct SignInButtonStyle: ViewModifier {
    var prominent: Bool
    func body(content: Content) -> some View {
        if prominent {
            content.hqGlassProminentButtonStyle().tint(Color.hqTint)
        } else if DeviceWord.isMac {
            // [macpass-settings2] The Mac's plain push button, the same height as Sign in with Nous above it (iOS's
            // glass capsule stood 48 pt tall under the 32 pt prominent button).
            content.hqBorderedButtonStyle()
        } else {
            content.hqGlassButtonStyle()
        }
    }
}

private extension View {
    /// A calm, native field: the search-fill rounded rectangle, a red edge only on a wrong address.
    func fieldStyle(height: CGFloat, invalid: Bool) -> some View {
        self
            .font(Font.hq(.body))
            .padding(.horizontal, dp(14))
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous).fill(Color(uiColor: HQPalette.searchFill)))
            .overlay(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous)
                .strokeBorder(Color.hqRed, lineWidth: invalid ? 1.5 : 0))
    }
}

/// [nous-different-account] Use Another Nous Account, under a Sign in with Nous button: the sheet opens private, so the
/// Nous login Safari remembers can't pick the account (`NousSheetLogin`).
struct NousOtherAccountLink: View {
    let id: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(SignInCopy.otherNousAccount)
                .font(Font.hq(.subheadline))
                .frame(maxWidth: .infinity, minHeight: dp(44))   // [ui-sizing] iOS's 44 pt touch (was 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // [Mac AAA 2026-11-16] Dimmed with the button above it while a sign-in runs (it stayed full blue, looking live).
        .foregroundStyle(isEnabled ? Color.hqTintText : Color.hqLabel3)
        .accessibilityHint("Signs in to Nous without the login your browser remembers.")
        .accessibilityIdentifier(id)
    }
}

#if targetEnvironment(macCatalyst)
/// [macpass-settings2] Tab and Shift-Tab in the sign-in form on the Mac. The fields' own key loop went from Username back
/// to the address and selected it, so the password typed next replaced the address, on show. The controller hosting
/// the form takes Tab first (`wantsPriorityOverSystemBehavior`) and the form moves its focus down or up its fields.
@MainActor enum SignInTabKeys {
    /// Set by the form on show: moves the focus from the field being typed in.
    static var mover: ((_ back: Bool) -> Void)?

    static let commands: [UIKeyCommand] = [false, true].map { back in
        let command = UIKeyCommand(input: "\t", modifierFlags: back ? .shift : [],
                                   action: back ? #selector(OnboardingStepController.hqSignInTabBack)
                                                : #selector(OnboardingStepController.hqSignInTab))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    static func move(back: Bool) { mover?(back) }

    /// The field being typed in, from the first responder's placeholder (the fields' words are all different).
    static func currentField() -> SignInModel.Field? {
        FirstResponderFinder.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.hqSignInFindFirstResponder), to: nil, from: nil, for: nil)
        guard let field = FirstResponderFinder.found as? UITextField, let placeholder = field.placeholder else { return nil }
        switch placeholder {
        case SignInCopy.Access.clientId: return .accessId
        case SignInCopy.Access.clientSecret: return .accessSecret
        case "Username": return .username
        case "Password": return .password
        case SignInCopy.OpenClaw.tokenPlaceholder, SignInCopy.OpenClaw.passwordPlaceholder: return .openClawSecret
        case OnboardingCopy.namePlaceholder: return .name
        case "my-mac.tail1234.ts.net", SignInCopy.OpenClaw.addressPlaceholder: return .address
        default: return nil
        }
    }
}

@MainActor private enum FirstResponderFinder { static weak var found: UIResponder? }

extension UIResponder {
    @objc fileprivate func hqSignInFindFirstResponder() { FirstResponderFinder.found = self }
}

/// The standalone sign-in screen's host, with the form's Tab keys.
final class SignInHostController<Content: View>: UIHostingController<Content> {
    override var keyCommands: [UIKeyCommand]? { SignInTabKeys.commands }
    @objc func hqSignInTab() { SignInTabKeys.move(back: false) }
    @objc func hqSignInTabBack() { SignInTabKeys.move(back: true) }
}
#else
final class SignInHostController<Content: View>: UIHostingController<Content> {}
#endif