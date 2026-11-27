import CryptoKit
import Foundation

public struct LicenceVerification: Equatable {
    public let valid: Bool
    public let email: String?
    public let tier: String?
    public let reason: String?

    public init(valid: Bool, email: String? = nil, tier: String? = nil, reason: String? = nil) {
        self.valid = valid
        self.email = email
        self.tier = tier
        self.reason = reason
    }
}

/// Offline verification for the activation codes issued for 1.x.
///
/// The wire format is unchanged: `MCA-<base64url(payload JSON)>.<base64url(signature)>`.
/// The signature covers the *text* of the payload segment exactly as it appears
/// in the code, not the decoded JSON — this is the detail that makes an
/// otherwise-correct verifier reject every genuine key.
public enum Licence {
    public static func verify(_ code: String?) -> LicenceVerification {
        guard let code else { return invalid("Missing activation code") }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("MCA-") else { return invalid("Invalid activation code format") }

        let body = trimmed.dropFirst(4)
        guard let dot = body.firstIndex(of: ".") else {
            return invalid("Invalid activation code format")
        }
        let payloadText = String(body[..<dot])
        let signatureText = String(body[body.index(after: dot)...])
        guard !payloadText.isEmpty, !signatureText.isEmpty else {
            return invalid("Invalid activation code format")
        }

        guard let signature = decodeBase64URL(signatureText), signature.count == 64 else {
            return invalid("Invalid signature")
        }
        guard let publicKey = signingKey() else {
            return invalid("Verification key unavailable")
        }
        let signedBytes = Data(payloadText.utf8)
        guard publicKey.isValidSignature(signature, for: signedBytes) else {
            return invalid("Invalid signature")
        }

        guard let payloadData = decodeBase64URL(payloadText),
              let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let email = object["email"] as? String, !email.isEmpty,
              let tier = object["tier"] as? String, !tier.isEmpty else {
            return invalid("Missing email or tier in payload")
        }
        return LicenceVerification(valid: true, email: email, tier: tier)
    }

    private static func invalid(_ reason: String) -> LicenceVerification {
        LicenceVerification(valid: false, reason: reason)
    }

    private static func decodeBase64URL(_ value: String) -> Data? {
        var text = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = text.count % 4
        if remainder != 0 { text += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: text, options: [.ignoreUnknownCharacters])
    }

    private static func signingKey() -> Curve25519.Signing.PublicKey? {
        guard let der = Data(base64Encoded: publicKeyDER) else { return nil }
        // SubjectPublicKeyInfo for Ed25519 is a fixed 12-byte prefix followed
        // by the 32-byte raw key.
        let prefix: [UInt8] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]
        guard der.count == prefix.count + 32, Array(der.prefix(prefix.count)) == prefix else {
            return nil
        }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: der.suffix(32))
    }

    /// Regenerated from `license.js` by `scripts/sync-licence-key.js`; no private
    /// key or signing material exists in this app.
    private static let publicKeyDER = "MCowBQYDK2VwAyEARr42v/j7dceTMOv23k5KWi8cxabqAEZqpKMZa1LyG4Y="
}
