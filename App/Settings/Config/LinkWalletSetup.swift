// [link-wallet] Native Stripe Link wallet setup sheet for Passwords & Cards (`LinkWalletWire.swift`).
// Installs/configures `@stripe/link-cli` on Hermes's computer, displays the device confirmation phrase,
// opens Link in the system browser/app for approval, and polls until connected. Tokens and raw card numbers
// never enter the app.

import Observation
import SwiftUI
import UIKit

@MainActor @Observable final class LinkWalletModel {
    enum Phase: Equatable {
        case starting
        case installing
        case configuring
        case authorize(url: URL, phrase: String)
        case done(cards: [LinkWalletWire.Card], manageURL: URL)
        case failed(String, code: String)
    }

    private(set) var phase: Phase = .starting

    @ObservationIgnored var call: PushRegistrar.Call? = PushRegistrar.shared.call
    @ObservationIgnored var pause: Duration = .milliseconds(1500)
    @ObservationIgnored private var job: String?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private let boundAccountId: String? = LinkWalletModel.activeAccountId
    @ObservationIgnored private let boundEpoch: Int = LinkWalletModel.accountEpoch

    private static var activeAccountId: String?
    private static var knownByAccount: [String: LinkWalletWire.Status] = [:]
    private static var anonymousKnown = LinkWalletWire.Status()
    private static var accountEpoch = 0

    static var known: LinkWalletWire.Status {
        get {
            if let activeAccountId { return knownByAccount[activeAccountId] ?? LinkWalletWire.Status() }
            return anonymousKnown
        }
        set {
            if let activeAccountId { knownByAccount[activeAccountId] = newValue }
            else { anonymousKnown = newValue }
        }
    }

    static func setActiveAccount(_ accountId: String?) {
        guard activeAccountId != accountId else { return }
        activeAccountId = accountId
        anonymousKnown = LinkWalletWire.Status()
        accountEpoch += 1
    }

    /// Clears cached Link wallet state on sign-out, account switch, or gateway removal.
    static func reset(accountId: String? = nil) {
        if let accountId {
            knownByAccount[accountId] = nil
            if activeAccountId == accountId { accountEpoch += 1 }
        } else {
            activeAccountId = nil
            anonymousKnown = LinkWalletWire.Status()
            accountEpoch += 1
        }
    }

    static func status(call: PushRegistrar.Call? = PushRegistrar.shared.call) async -> LinkWalletWire.Status {
        guard let call else { return LinkWalletWire.Status() }
        let expectedAccount = activeAccountId
        let expectedEpoch = accountEpoch
        let answer = await call(LinkWalletWire.route, "GET", nil)
        guard activeAccountId == expectedAccount, accountEpoch == expectedEpoch else {
            return LinkWalletWire.Status()
        }
        guard answer.status == 200 else {
            if answer.status == 404 { known = LinkWalletWire.Status() }
            return answer.status == 404 ? LinkWalletWire.Status() : known
        }
        known = LinkWalletWire.status(answer.body)
        return known
    }

    static func addCardURL(call: PushRegistrar.Call? = PushRegistrar.shared.call) async -> URL {
        guard let call else { return known.manageURL ?? LinkWalletWire.defaultManageURL }
        let expectedAccount = activeAccountId
        let expectedEpoch = accountEpoch
        let answer = await call(LinkWalletWire.route + "/add-card", "POST", [:])
        guard activeAccountId == expectedAccount, accountEpoch == expectedEpoch else {
            return LinkWalletWire.defaultManageURL
        }
        if answer.status == 200, let url = LinkWalletWire.safeLinkURL(answer.body?["url"] as? String) {
            return url
        }
        return known.manageURL ?? LinkWalletWire.defaultManageURL
    }

    static func disconnect(call: PushRegistrar.Call? = PushRegistrar.shared.call) async -> Bool {
        guard let call else { return false }
        let expectedAccount = activeAccountId
        let expectedEpoch = accountEpoch
        let answer = await call(LinkWalletWire.route, "DELETE", nil)
        if answer.status == 200, activeAccountId == expectedAccount, accountEpoch == expectedEpoch {
            known.authenticated = false
            known.cards = []
        }
        return answer.status == 200
    }

    func start() {
        run?.cancel()
        phase = .starting
        job = nil
        run = Task { [weak self] in
            guard let self, let call = self.call else {
                self?.phase = .failed("Hermes’s add-on didn’t answer.", code: "failed")
                return
            }
            let started = await call(LinkWalletWire.route + "/connect", "POST", ["client_name": "Hermes Agent"])
            guard !Task.isCancelled else { return }
            guard started.status == 200, let first = LinkWalletWire.job(started.body) else {
                AppLog.note("vault", "Link connect didn't start (\(started.status))")
                let why = started.status == 0
                    ? "Hermes didn’t answer. Check your connection and try again."
                    : LinkWalletWire.failure(started.body)
                self.phase = .failed(why, code: started.body?["code"] as? String ?? "failed")
                return
            }
            self.job = first.id
            self.apply(first.job)
            if !Self.settled(first.job) {
                await self.follow()
            }
        }
    }

    func resume() {
        guard run == nil else { return }
        switch phase {
        case .starting:
            start()
        case .installing, .configuring, .authorize:
            run = Task { [weak self] in await self?.follow() }
        case .done, .failed:
            break
        }
    }

    func stop() {
        run?.cancel()
        run = nil
    }

    private static func settled(_ job: LinkWalletWire.Job) -> Bool {
        switch job {
        case .done, .failed: return true
        case .installing, .configuring, .authorize: return false
        }
    }

    private func follow(looks limit: Int = 240) async {
        guard let job, let call else { return }
        var looks = 0
        while looks < limit, !Task.isCancelled {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let answer = await call(LinkWalletWire.route + "/connect/" + job, "GET", nil)
            guard !Task.isCancelled else { return }
            if answer.status == 404 {
                phase = .failed("Hermes restarted before setup finished. Try again.", code: "gone")
                return
            }
            guard answer.status == 200, let now = LinkWalletWire.job(answer.body) else { continue }
            looks += 1
            apply(now.job)
            if Self.settled(now.job) { return }
        }
        if !Task.isCancelled {
            phase = .failed("Link didn’t confirm in time. Try again for a fresh phrase.", code: "timeout")
        }
    }

    private func apply(_ job: LinkWalletWire.Job) {
        switch job {
        case .installing:
            phase = .installing
        case .configuring:
            phase = .configuring
        case .authorize(let url, let phrase):
            phase = .authorize(url: url, phrase: phrase)
        case .done(let cards, let manageURL):
            if Self.activeAccountId == boundAccountId, Self.accountEpoch == boundEpoch {
                Self.known.authenticated = true
                Self.known.cliInstalled = true
                Self.known.cards = cards
                if let manageURL { Self.known.manageURL = manageURL }
            }
            AppLog.note("vault", "Stripe Link connected (\(cards.count) card(s))")
            phase = .done(cards: cards, manageURL: manageURL ?? LinkWalletWire.defaultManageURL)
        case .failed(let why, let code):
            AppLog.note("vault", "Stripe Link connect failed: \(code)")
            phase = .failed(why, code: code)
        }
    }
}

struct LinkWalletSetupView: View {
    @State var model = LinkWalletModel()
    let done: ([LinkWalletWire.Card]) -> Void
    @State private var copied = false

    var body: some View {
        List { Group {
            switch model.phase {
            case .starting:
                LoadingSection(text: "Starting Stripe Link setup…")
            case .installing:
                LoadingSection(text: "Installing Stripe Link CLI on \(HostWord.phrase)…")
            case .configuring:
                LoadingSection(text: "Configuring Link for your bots…")
            case .authorize(let url, let phrase):
                authorizeSection(url: url, phrase: phrase)
            case .done(let cards, let manageURL):
                doneSection(cards: cards, manageURL: manageURL)
            case .failed(let why, _):
                failedSection(why)
            }
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .onAppear { model.resume() }
        .onDisappear { model.stop() }
        .onChange(of: model.phase) { _, phase in
            if case .done = phase {
                Haptics.play(.success)
            } else if case .failed = phase {
                Haptics.play(.error)
            }
        }
        .accessibilityIdentifier("link-wallet.setup")
    }

    @ViewBuilder private func authorizeSection(url: URL, phrase: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: dp(10)) {
                Text("Confirmation Phrase")
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                HStack(spacing: dp(12)) {
                    Text(phrase)
                        .font(Font.hqMono(.title3, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("link-wallet.phrase")
                    Spacer(minLength: 8)
                    Button {
                        UIPasteboard.general.string = phrase
                        Haptics.play(.selection)
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(Font.hq(.subheadline, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("link-wallet.copy-phrase")
                }
            }
            .padding(.vertical, dp(4))

            Button {
                UIApplication.shared.open(url)
            } label: {
                HStack {
                    Image(systemName: "arrow.up.right.square")
                    Text("Open Link to Approve")
                        .font(Font.hq(.body, weight: .semibold))
                }
            }
            .accessibilityIdentifier("link-wallet.open-approve")
        } header: { HQSectionLabel {
            Text("Approve in Stripe Link")
        } } footer: { HQSectionFooter {
            Text("Opens Link in your browser so passkeys and SMS codes work reliably. Confirm the phrase above matches, then return here.")
        } }

        Section {
            HStack(spacing: dp(12)) {
                ProgressView()
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text("Waiting for approval in Link…").font(Font.hq(.body, weight: .medium))
                    Text("Your card numbers stay in Link and never enter chat.")
                        .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
            .padding(.vertical, dp(4))
            .accessibilityIdentifier("link-wallet.waiting")
        }
    }

    @ViewBuilder private func doneSection(cards: [LinkWalletWire.Card], manageURL: URL) -> some View {
        Section {
            HStack(spacing: dp(12)) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.hqGreen)
                    .font(Font.hq(.title2))
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text("Stripe Link Connected").font(Font.hq(.body, weight: .semibold))
                    if let first = cards.first(where: \.isDefault) ?? cards.first {
                        Text("Default: \(first.displayName)")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        Text("Add a payment card in Link so your bots can request one-tap checkout approvals.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                }
            }
            .padding(.vertical, dp(4))
            .accessibilityIdentifier("link-wallet.connected")

            if cards.isEmpty {
                Button("Add a Card in Link…") {
                    UIApplication.shared.open(manageURL)
                }
                .accessibilityIdentifier("link-wallet.add-card")
            }
        } header: { HQSectionLabel {
            Text("Ready for Shopping")
        } } footer: { HQSectionFooter {
            Text("When you ask a bot to buy a physical item or place an order, it sends a one-tap Link approval before anything is charged.")
        } }

        Section {
            Button("Done") { done(cards) }
                .font(Font.hq(.body, weight: .semibold))
                .accessibilityIdentifier("link-wallet.done")
        }
    }

    @ViewBuilder private func failedSection(_ why: String) -> some View {
        Section {
            Text(why)
                .foregroundStyle(Color.hqLabel)
                .accessibilityIdentifier("link-wallet.failure")
            Button("Try Again") { model.start() }
                .font(Font.hq(.body, weight: .semibold))
                .accessibilityIdentifier("link-wallet.retry")
        } header: { HQSectionLabel {
            Text("Couldn’t Connect Link")
        } }
    }
}
