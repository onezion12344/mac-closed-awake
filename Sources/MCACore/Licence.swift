import CryptoKit
import Foundation

public struct LicenceVerification: Equatable {
    public let valid: Bool
    public let email: String?
    public let tier: String?
    public let plan: String?
    public let issuedAt: Int64?
    public let updatesUntil: Int64?
    /// True once the paid updates window has passed. The license itself stays
    /// valid: the purchased build keeps working, you only stop getting new ones.
    public let updatesExpired: Bool
    public let reason: String?

    public init(
        valid: Bool,
        email: String? = nil,
        tier: String? = nil,
        plan: String? = nil,
        issuedAt: Int64? = nil,
        updatesUntil: Int64? = nil,
        updatesExpired: Bool = false,
        reason: String? = nil
    ) {
        self.valid = valid
        self.email = email
        self.tier = tier
        self.plan = plan
        self.issuedAt = issuedAt
        self.updatesUntil = updatesUntil
        self.updatesExpired = updatesExpired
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
    /// `publicKey` is injectable for tests; production always uses the embedded
    /// key. `now` is injectable so the updates window can be tested without
    /// waiting twelve months.
    public static func verify(
        _ code: String?,
        now: Date = Date(),
        publicKey: Curve25519.Signing.PublicKey? = nil
    ) -> LicenceVerification {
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
        guard let key = publicKey ?? signingKey() else {
            return invalid("Verification key unavailable")
        }
        let signedBytes = Data(payloadText.utf8)
        guard key.isValidSignature(signature, for: signedBytes) else {
            return invalid("Invalid signature")
        }

        guard let payloadData = decodeBase64URL(payloadText),
              let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let email = object["email"] as? String, !email.isEmpty,
              let plan = (object["plan"] as? String) ?? (object["tier"] as? String),
              !plan.isEmpty else {
            return invalid("Missing email or plan in payload")
        }

        let tier = (object["tier"] as? String) ?? plan
        let issuedAt = int64(object["issued_at"]) ?? int64(object["ts"])
        let updatesUntil = int64(object["updates_until"])

        var updatesExpired = false
        if plan.lowercased() != "lifetime", let updatesUntil, updatesUntil > 0 {
            // Seven days of clock-skew grace; the license still works after
            // this, only new builds stop being included.
            let graceMillis: Int64 = 7 * 24 * 60 * 60 * 1000
            let nowMillis = Int64((now.timeIntervalSince1970 * 1000).rounded())
            updatesExpired = nowMillis > updatesUntil + graceMillis
        }

        return LicenceVerification(
            valid: true,
            email: email,
            tier: tier,
            plan: plan,
            issuedAt: issuedAt,
            updatesUntil: updatesUntil,
            updatesExpired: updatesExpired
        )
    }

    private static func invalid(_ reason: String) -> LicenceVerification {
        LicenceVerification(valid: false, reason: reason)
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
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
