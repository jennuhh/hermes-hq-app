// The sign-in screen's driver over the Net module's `SignInService`: the probe's answer as the form's options, and every
// failure as a `SignInError` with the stable code (spec 01 §18) and the module's plain words.

import UIKit

final class SignInServiceDriver: SignInDriving {
    let service: SignInService
    /// The account the last successful sign-in saved and made current.
    private(set) var signedIn: GatewayAccount?

    /// [cf-access] The form's Cloudflare Access token, if any.
    private var access: CloudflareAccess?

    init(service: SignInService) { self.service = service }

    func useAccess(_ access: CloudflareAccess?) { self.access = access }
    func savedAccess(for address: String) -> CloudflareAccess? { service.savedAccess(for: address) }

    func probe(_ address: String) async -> SignInOptions {
        let result = await service.probe(address, access: access)
        // `.unknown` (unreachable, not Hermes, odd answer) shows both ways in; the attempt itself says what is wrong.
        return SignInOptions(reachable: result.known, offersNous: result.nous, offersPassword: result.password,
                             ownLoginTitle: result.ownLogin?.buttonTitle, behindAccess: result.behindAccess,
                             answered: result.answeredWithoutWays, isOpenClaw: result.openClaw)
    }

    func signInWithPassword(address: String, username: String, password: String) async throws {
        try await signInWithPassword(address: address, username: username, password: password, label: nil)
    }

    func signInWithNous(address: String) async throws { try await signInWithNous(address: address, label: nil) }

    // [onboarding] The optional Name becomes the account's label on this phone (never sent to the gateway).
    func signInWithPassword(address: String, username: String, password: String, label: String?) async throws {
        do {
            signedIn = try await service.signInWithPassword(address: address, username: username, password: password, label: label,
                                                               access: access)
        } catch {
            throw Self.signInError(error)
        }
    }

    func signInWithNous(address: String, label: String?) async throws {
        do {
            signedIn = try await service.signInWithNous(address: address, anchor: Self.keyWindow, label: label, access: access)
        } catch {
            throw Self.signInError(error)
        }
    }

    func signInWithOpenClaw(address: String, token: String?, password: String?, label: String?, existingKey: Data?) async throws {
        try await signInWithOpenClaw(address: address, token: token, bootstrapToken: nil, password: password, label: label, existingKey: existingKey)
    }

    func signInWithOpenClaw(address: String, token: String?, bootstrapToken: String?, password: String?,
                            label: String?, existingKey: Data?, limitedAccess: Bool = false) async throws {
        do {
            signedIn = try await service.signInWithOpenClaw(address: address, token: token, bootstrapToken: bootstrapToken,
                                                            password: password, label: label, access: access, existingKey: existingKey,
                                                            limitedAccess: limitedAccess)
        } catch {
            throw Self.signInError(error)
        }
    }

    // [ssh]
    func sshPublicKey() -> String? { service.sshPublicKey }

    func sshHostKey(_ target: SSHTarget) async throws -> (key: String, known: Bool) {
        do { return try await service.sshHostKey(target) } catch { throw Self.signInError(error) }
    }

    func signInOverSSH(_ target: SSHTarget, hostKey: String, password: String?, label: String?) async throws {
        do {
            signedIn = try await service.signInOverSSH(target, hostKey: hostKey, password: password, label: label)
        } catch {
            throw Self.signInError(error)
        }
    }

    /// [onboarding] One read of the just-signed-in gateway's status (docs/spec/3x-onboarding.md §5.14).
    func compatibility() async -> GatewayCompatibility {
        guard let signedIn else { return .unknown }
        return await service.compatibility(for: signedIn)
    }

    /// [onboarding] The gateway's name for the Update screen's card: the Name just typed, else its computer's name.
    var signedInName: String {
        guard let signedIn else { return GatewayNaming.unnamed }
        return UpdateHermesScreen.name(url: signedIn.baseURL, label: service.store.stored(signedIn)?.label)
    }

    static func signInError(_ error: any Error) -> SignInError {
        let failure = GatewayFailure.from(error)
        let pairingId: String? = if case .pairingRequired(let id) = failure { id } else { nil }
        let retry = (error as? RetryLater)?.after ?? OpenClawErrors.retryAfterMs(for: error).map { Double($0) / 1000 }
        return SignInError(failure.code, detail: failure.message, pairingRequestId: pairingId, retryAfter: retry)
    }

    /// The system sign-in sheet is presented over the key window.
    private static var keyWindow: UIWindow? {
        UIApplication.shared.hqKeyWindow   // [mac] the Settings window when it's in front (Mac polish #36)
    }
}