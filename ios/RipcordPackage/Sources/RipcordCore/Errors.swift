/// Every way the protocol layer can refuse input. Cases carry no secrets.
public enum RipcordError: Error, Equatable, Sendable {
    /// Input that is not in the required form. The text names the field:
    /// `msg`, `base64url`, `signature`, `frame`, `uri`, `hub`, `p`, `s`, `spk`,
    /// `sig_d`, `id` or `token`.
    case malformed(String)
    /// A public or private key that is not a valid P-256 key (SPEC section 3.2).
    case invalidKey
    /// A protocol version this build does not speak.
    case unsupportedVersion
    /// A card that fails a check of SPEC section 6.2; the text names the check.
    case invalidCard(String)
    /// An envelope whose fields disagree with what the push or hub named.
    case envelopeMismatch(String)
    /// A card past its `expires_at`.
    case expired
    /// An HPKE envelope that does not open.
    case decryptFailed
    /// A signature that does not verify.
    case badSignature
    /// A MAC that does not verify.
    case badMAC
    /// A decision for a `biometric` card signed with the wrong key.
    case wrongKeyForAuth
    /// An action other than `approve` or `deny`.
    case unknownAction
    /// An answer that arrived after the card expired.
    case decidedAfterExpiry
}
