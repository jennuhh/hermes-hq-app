// [ssh] "Connect over SSH." (docs/spec/3x-onboarding.md §20; native only; owner 2026-12-09: "an ssh only option",
// beside the Tailscale paths). For a Hermes on a computer the person already reaches with SSH: they type where it is
// and who they are there, and the app opens the SSH connection itself and reaches Hermes through it
// (HermesKit/Net/SSH/). Nothing is set up on that computer and nothing here is copied to a terminal.
//
// Two taps at most: Connect asks that computer for its identity and, the first time, shows it to confirm; then the
// sign-in runs through the form's own model (`SignInModel.signInOverSSH`), so the flow is held busy, the version check
// follows and the way on is the form's. The password, when typed, is used for that one sign-in to add this device's
// key, and is never saved.

import SwiftUI

@Observable final class SSHSetupModel {
    var host = "" { didSet { if host != oldValue { edited() } } }
    var user = "" { didSet { if user != oldValue { edited() } } }
    var password = "" { didSet { if password != oldValue { edited() } } }
    var port = "" { didSet { if port != oldValue { edited() } } }
    var remotePort = "" { didSet { if remotePort != oldValue { edited() } } }
    /// The optional Name, as the form's: at most 60 characters, kept on this device only.
    var name = "" { didSet { if name.count > OnboardingCopy.nameLimit { name = String(name.prefix(OnboardingCopy.nameLimit)) } } }

    private(set) var error = ""
    /// The field at fault, when the words say so.
    private(set) var invalid: SSHTarget.Problem?
    /// The sign-in was turned down for want of a key or a right password: the password field is where to go.
    private(set) var wantsPassword = false
    /// Asking the computer for its identity (before the sign-in itself).
    private(set) var checking = false
    /// The identity to confirm, the first time this device meets that computer.
    var confirm: Confirm?
    private(set) var keyStatus = ""
    /// This device's key as the `authorized_keys` line; nil when it can't be read right now.
    let publicKey: String?

    struct Confirm: Identifiable, Equatable {
        let target: SSHTarget
        let hostKey: String
        var id: String { target.host + hostKey }
    }

    @ObservationIgnored private let form: SignInModel
    @ObservationIgnored private let actions: GuideActions
    /// The latest look at a computer's identity (tests await it).
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var round = 0

    init(form: SignInModel, actions: GuideActions) {
        self.form = form
        self.actions = actions
        publicKey = form.sshPublicKey
    }

    var signingIn: Bool { form.busy == .ssh }
    var busy: Bool { checking || form.busy != nil }
    var canConnect: Bool {
        !busy && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func edited() {
        guard !error.isEmpty || invalid != nil else { return }
        error = ""; invalid = nil; wantsPassword = false
    }

    /// Connect: the fields are checked, the computer is asked who it is, and a computer this device has not met is
    /// shown for a yes first. One it already trusts goes straight on.
    func connect() {
        guard !busy else { return }
        error = ""; invalid = nil; wantsPassword = false
        let target: SSHTarget
        do throws(SSHTarget.Problem) {
            target = try SSHTarget.parse(host: host, user: user, port: port, remotePort: remotePort)
        } catch {
            invalid = error
            say(OnboardingCopy.SSH.problem(error))
            return
        }
        checking = true
        round += 1
        let mine = round
        let form = self.form
        task = Task { [weak self] in
            do {
                let shown = try await form.sshHostKey(target)
                guard let self, self.round == mine else { return }
                self.checking = false
                if shown.known { self.signIn(target, hostKey: shown.key) } else { self.confirm = Confirm(target: target, hostKey: shown.key) }
            } catch {
                guard let self, self.round == mine else { return }
                self.checking = false
                Haptics.play(.error)
                self.say(SignInCopy.message(for: error))
            }
        }
    }

    func trust(_ confirm: Confirm) {
        self.confirm = nil
        signIn(confirm.target, hostKey: confirm.hostKey)
    }

    private func signIn(_ target: SSHTarget, hostKey: String) {
        form.signInOverSSH(target, hostKey: hostKey, password: password.isEmpty ? nil : password,
                           label: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name) { [weak self] code, words in
            guard let self else { return }
            self.wantsPassword = code == "ssh-key-refused" || code == "ssh-password-refused"
            if code == "ssh-password-refused" { self.password = "" }
            self.say(words)
        }
    }

    /// The screen went away (Back, or the sign-in ended it): an answer still on its way changes nothing.
    func left() {
        round += 1
        checking = false
        confirm = nil
        if !signingIn { password = "" }
    }

    func copyKey() {
        guard let publicKey else { return }
        keyStatus = ""
        let copy = OnboardingCopy.SSH.self
        keyStatus = actions.copy(publicKey) ? copy.keyCopied : copy.keyNotCopied
        actions.announce(keyStatus)
    }

    private func say(_ words: String) {
        error = words
        if !words.isEmpty { actions.announce(words) }
    }
}

struct SSHSetupView: View {
    @Bindable var model: SSHSetupModel
    @FocusState private var focus: Field?
    @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = dp(50)

    enum Field: Hashable { case host, user, password, port, remotePort, name }

    var body: some View {
        let copy = OnboardingCopy.SSH.self
        GuidePage(id: "onboarding.ssh", heading: copy.heading, error: model.error) {
            GuideParagraph(copy.lead)
            VStack(alignment: .leading, spacing: dp(14)) {
                labelled(copy.hostLabel) {
                    TextField(copy.hostPlaceholder, text: $model.host)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .submitLabel(.next)
                        .focused($focus, equals: .host)
                        .onSubmit { focus = .user }
                        .sshField(height: fieldHeight, invalid: model.invalid == .host)
                        .accessibilityIdentifier("onboarding.ssh.host")
                }
                labelled(copy.userLabel) {
                    TextField(copy.userPlaceholder, text: $model.user)
                        .textContentType(.username)
                        .submitLabel(.next)
                        .focused($focus, equals: .user)
                        .onSubmit { focus = .password }
                        .sshField(height: fieldHeight, invalid: model.invalid == .user)
                        .accessibilityIdentifier("onboarding.ssh.user")
                }
                labelled(copy.passwordLabel) {
                    SecureField(copy.passwordPlaceholder, text: $model.password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .focused($focus, equals: .password)
                        .onSubmit(connect)
                        .sshField(height: fieldHeight, invalid: false)
                        .accessibilityIdentifier("onboarding.ssh.password")
                    note(copy.passwordNote)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(model.busy)
            GuideDisclosure(title: copy.keyTitle, id: "onboarding.ssh.key") { key }
            GuideDisclosure(title: copy.more, id: "onboarding.ssh.more") { more }
            GuideParagraph(copy.footnote, font: .subheadline)
        } footer: {
            connectButton
        }
        .alert(copy.trustTitle, isPresented: Binding(get: { model.confirm != nil }, set: { if !$0 { model.confirm = nil } }),
               presenting: model.confirm) { confirm in
            Button(copy.trust) { model.trust(confirm) }
            Button(copy.cancel, role: .cancel) { model.confirm = nil }
        } message: { confirm in
            Text(copy.trustMessage(host: confirm.target.host, kind: SSHKey.kind(publicKey: confirm.hostKey),
                                   fingerprint: SSHKey.fingerprint(publicKey: confirm.hostKey) ?? confirm.hostKey))
        }
        .onChange(of: model.wantsPassword) { _, wants in if wants { focus = .password } }
        .onChange(of: model.invalid) { _, problem in
            switch problem {
            case .host: focus = .host
            case .user: focus = .user
            case .port: focus = .port
            case .remotePort: focus = .remotePort
            case nil: break
            }
        }
        .onDisappear { model.left() }
    }

    private func connect() {
        focus = nil
        model.connect()
    }

    private var connectButton: some View {
        let copy = OnboardingCopy.SSH.self
        return Button(action: connect) {
            HStack(spacing: dp(8)) {
                if model.checking || model.signingIn { ProgressView().tint(Color.hqOnTintFill) }
                Text(model.checking ? copy.checking : model.signingIn ? copy.connecting : copy.connect).font(Font.hq(.headline))
            }
            .frame(maxWidth: .infinity, minHeight: fieldHeight - dp(16))
        }
        .hqGlassProminentButtonStyle()
        .tint(Color.hqTint)
        .controlSize(.large)
        .disabled(!model.canConnect)
        .accessibilityIdentifier("onboarding.ssh.connect")
    }

    /// This device's key, to add by hand where passwords are off.
    @ViewBuilder private var key: some View {
        let copy = OnboardingCopy.SSH.self
        if let line = model.publicKey {
            GuideCard {
                GuideParagraph(copy.keyLead, font: .subheadline)
                GuideBlock(text: line, id: "onboarding.ssh.key.line")
                GuideTintedButton(title: copy.copyKey, id: "onboarding.ssh.key.copy", fill: true) { model.copyKey() }
                GuideStatusLine(text: model.keyStatus, id: "onboarding.ssh.key.status")
            }
            .animation(HQMotion.swiftUI(.smooth(duration: HQMotion.fade), fades: true), value: model.keyStatus)
        } else {
            GuideNote(text: copy.keyUnavailable)
        }
    }

    private var more: some View {
        let copy = OnboardingCopy.SSH.self
        return VStack(alignment: .leading, spacing: dp(14)) {
            labelled(copy.portLabel) {
                TextField(copy.portPlaceholder, text: $model.port)
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .port)
                    .sshField(height: fieldHeight, invalid: model.invalid == .port)
                    .accessibilityIdentifier("onboarding.ssh.port")
            }
            labelled(copy.remotePortLabel) {
                TextField(copy.remotePortPlaceholder, text: $model.remotePort)
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .remotePort)
                    .sshField(height: fieldHeight, invalid: model.invalid == .remotePort)
                    .accessibilityIdentifier("onboarding.ssh.remote-port")
                note(copy.remotePortNote)
            }
            labelled(OnboardingCopy.nameLabel) {
                TextField(OnboardingCopy.namePlaceholder, text: $model.name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($focus, equals: .name)
                    .sshField(height: fieldHeight, invalid: false)
                    .accessibilityIdentifier("onboarding.ssh.name")
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(model.busy)
    }

    private func labelled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(title).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel2)
                .accessibilityHidden(true)
            content().accessibilityLabel(title)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Font.hq(.footnote))
            .foregroundStyle(Color.hqLabel2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }
}

private extension View {
    /// The sign-in form's field (SignInView's `fieldStyle`): the search-fill rounded rectangle, a red edge when wrong.
    func sshField(height: CGFloat, invalid: Bool) -> some View {
        self
            .font(Font.hq(.body))
            .padding(.horizontal, dp(14))
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous).fill(Color(uiColor: HQPalette.searchFill)))
            .overlay(RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous)
                .strokeBorder(Color.hqRed, lineWidth: invalid ? 1.5 : 0))
    }
}
