// Persistent Ed25519 device identity and OpenClaw Gateway Protocol v3/v4 challenge signing.
// Matches OpenClaw's `buildDeviceAuthPayloadV3`:
//   v3|<deviceId>|<clientId>|<clientMode>|<role>|<scopes>|<signedAtMs>|<token>|<nonce>|<platform>|<deviceFamily>
// where `deviceId` is the lowercase hex SHA-256 of the raw 32-byte Ed25519 public key and `publicKey` / `signature`
// are unpadded Base64url encodings.

import CryptoKit
import Foundation

nonisolated struct OpenClawDeviceIdentity: Sendable, Hashable {
    let privateKeyData: Data
    let publicKeyData: Data
    /// Lowercase hex SHA-256 of the raw 32-byte Ed25519 public key.
    let deviceId: String
    /// Unpadded Base64url encoding of the raw 32-byte Ed25519 public key.
    let publicKeyBase64URL: String

    init(privateKeyData: Data) throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
        let pub = key.publicKey.rawRepresentation
        self.privateKeyData = key.rawRepresentation
        self.publicKeyData = pub
        self.deviceId = Self.sha256Hex(pub)
        self.publicKeyBase64URL = Self.base64URL(pub)
    }

    static func generatePrivateKey() -> Data {
        Curve25519.Signing.PrivateKey().rawRepresentation
    }

    static func defaultClientId() -> String {
        #if targetEnvironment(macCatalyst)
        "openclaw-macos"
        #else
        "openclaw-ios"
        #endif
    }

    static func defaultPlatform() -> String {
        #if targetEnvironment(macCatalyst)
        "darwin"
        #else
        "ios"
        #endif
    }

    static func defaultDeviceFamily() -> String {
        #if targetEnvironment(macCatalyst)
        "desktop"
        #else
        "mobile"
        #endif
    }

    static func normalizeMetadata(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return String(trimmed.unicodeScalars.map { scalar in
            if scalar.value >= 0x41 && scalar.value <= 0x5A, let lowered = UnicodeScalar(scalar.value + 32) {
                return Character(lowered)
            }
            return Character(scalar)
        })
    }

    func buildAuthPayloadV3(clientId: String, clientMode: String, role: String, scopes: [String],
                            signedAtMs: Int64, token: String?, nonce: String,
                            platform: String?, deviceFamily: String?) -> String {
        [
            "v3",
            deviceId,
            clientId,
            clientMode,
            role,
            scopes.joined(separator: ","),
            String(signedAtMs),
            token ?? "",
            nonce,
            Self.normalizeMetadata(platform),
            Self.normalizeMetadata(deviceFamily),
        ].joined(separator: "|")
    }

    func signConnectDevice(clientId: String, clientMode: String, role: String, scopes: [String],
                           signedAtMs: Int64, token: String?, nonce: String,
                           platform: String?, deviceFamily: String?) throws -> JSONValue {
        let payload = buildAuthPayloadV3(clientId: clientId, clientMode: clientMode, role: role, scopes: scopes,
                                         signedAtMs: signedAtMs, token: token, nonce: nonce,
                                         platform: platform, deviceFamily: deviceFamily)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateKeyData)
        let sig = try key.signature(for: Data(payload.utf8))
        return .object([
            "id": .string(deviceId),
            "publicKey": .string(publicKeyBase64URL),
            "signature": .string(Self.base64URL(sig)),
            "signedAt": .number(Double(signedAtMs)),
            "nonce": .string(nonce),
        ])
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
