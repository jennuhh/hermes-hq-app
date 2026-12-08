// Shared SwiftUI primitives for OpenClaw-native screens, keeping native HQ look & feel (`HQEmptyStateView`,
// `HQSectionLabel`, `Theme`, `ASWebAuthenticationSession`) across iOS and Mac Catalyst.

import AuthenticationServices
import SwiftUI
import UIKit

/// Clean HQ-native gate displayed when the paired device lacks a required OpenClaw scope or the gateway omits a method/plugin.
struct OpenClawScopeGateView: View {
    var symbol: String
    var title: String
    var message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        MoreEmptyState(symbol: symbol, title: title, text: message) {
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .hqEmptyActionButtonStyle()
                    .buttonBorderShape(.capsule)
            }
        }
    }
}

/// Subscribes a SwiftUI view to redacted native OpenClaw WebSocket events matching `names`, auto-cancelling on disappear.
struct OpenClawEventSubscriberModifier: ViewModifier {
    let client: any GatewayClient
    let names: Set<String>
    let onEvent: @MainActor (OpenClawServerEvent) async -> Void

    func body(content: Content) -> some View {
        content.task(id: names.sorted().joined(separator: ",")) {
            if let native = client as? any OpenClawNativeRPC {
                for await event in native.openClawEvents(matching: names) {
                    if Task.isCancelled { break }
                    await onEvent(event)
                }
            } else {
                let prefixed = Set(names.map { "openclaw.event.\($0)" })
                for await gw in client.events(matching: prefixed) {
                    if Task.isCancelled { break }
                    let rawName = gw.type.hasPrefix("openclaw.event.")
                        ? String(gw.type.dropFirst("openclaw.event.".count))
                        : gw.type
                    await onEvent(OpenClawServerEvent(name: rawName, payload: gw.payload, seq: gw.seq, receivedAt: Date()))
                }
            }
        }
    }
}

extension View {
    func onOpenClawEvents(
        client: any GatewayClient,
        matching names: Set<String>,
        perform: @escaping @MainActor (OpenClawServerEvent) async -> Void
    ) -> some View {
        modifier(OpenClawEventSubscriberModifier(client: client, names: names, onEvent: perform))
    }
}

/// Keeps HQ in the foreground while opening an external OpenClaw OAuth/Control-UI URL (`ASWebAuthenticationSession`
/// following the `NousAccountSignIn` pattern: callback scheme never fires, session stays up until wizard finishes or user closes).
@MainActor
final class OpenClawAuthBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL, prefersEphemeral: Bool = false, onDismiss: (() -> Void)? = nil) {
        cancel()
        let capturedId = Locked<ObjectIdentifier?>(nil)
        let auth = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: "openclaw-hq-noop"
        ) { [weak self] _, _ in
            let expected = capturedId.value
            Task { @MainActor in
                if let self, let current = self.session, ObjectIdentifier(current) == expected {
                    self.session = nil
                }
                onDismiss?()
            }
        }
        capturedId.set(ObjectIdentifier(auth))
        auth.presentationContextProvider = self
        auth.prefersEphemeralWebBrowserSession = prefersEphemeral
        session = auth
        _ = auth.start()
    }

    func cancel() {
        session?.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let key = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return key
        }
        if let first = scenes.first?.windows.first {
            return first
        }
        if let scene = scenes.first {
            return UIWindow(windowScene: scene)
        }
        return ASPresentationAnchor()
    }
}
