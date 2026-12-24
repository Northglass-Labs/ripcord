import Foundation

/// The message a sender signs for a card (SPEC section 6.1 step 2).
public func cardSigningMessage(inboxID: String, senderID: String, cardBytes: Data) -> Data {
    msg([.string(DomainTag.card), .string(inboxID), .string(senderID), .bytes(sha256(cardBytes))])
}

/// The HPKE `info` for a card envelope (SPEC section 6.1 step 4).
public func cardInfo(inboxID: String, senderID: String) -> Data {
    msg([.string(DomainTag.card), .string(inboxID), .string(senderID)])
}

/// The HPKE `aad` for a card envelope (SPEC section 6.1 step 4).
public func cardAAD(requestID: String, expiresAt: UInt64) -> Data {
    msg([.string(requestID), .u64(expiresAt)])
}

/// The receiver procedure of SPEC section 6.2, in order: open, unframe, verify the signature over
/// the received bytes, parse, match the metadata, check the clock. Stops at the first failure.
public func openCard(
    decryptor: CardDecryptor, sender: SigningPublicKey, context: CardContext,
    enc: Data, ct: Data, now: UInt64
) throws -> OpenedCard {
    let plaintext = try decryptor.open(
        enc: enc, ct: ct,
        info: cardInfo(inboxID: context.inboxID, senderID: context.senderID),
        aad: cardAAD(requestID: context.requestID, expiresAt: context.expiresAt))
    guard let fields = try? splitMsg(plaintext), fields.count == 2, fields[1].count == 64 else {
        throw RipcordError.malformed("frame")
    }
    let bytes = fields[0]
    let signature: Signature
    do { signature = try Signature(raw: fields[1]) } catch { throw RipcordError.badSignature }
    guard sender.isValid(signature, for: cardSigningMessage(
        inboxID: context.inboxID, senderID: context.senderID, cardBytes: bytes))
    else { throw RipcordError.badSignature }
    let card = try Card.parse(bytes)
    guard card.requestID == context.requestID else { throw RipcordError.envelopeMismatch("request_id") }
    guard card.expiresAt == context.expiresAt else { throw RipcordError.envelopeMismatch("expires_at") }
    guard now <= card.expiresAt else { throw RipcordError.expired }
    return OpenedCard(card: card, bytes: bytes, hash: sha256(bytes))
}
