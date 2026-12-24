// S2 spike, Swift side. Throwaway. Every byte argument and output is lowercase hex.
import CryptoKit
import Foundation
import Security

let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func hx(_ s: String) -> Data {
    guard s.count % 2 == 0 else { die("odd hex length") }
    var out = Data()
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        guard let b = UInt8(s[i..<j], radix: 16) else { die("bad hex") }
        out.append(b)
        i = j
    }
    return out
}

func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

func arg(_ i: Int) -> String {
    let a = CommandLine.arguments
    guard i < a.count else { die("missing argument") }
    return a[i]
}

func enclaveAccess() -> SecAccessControl {
    var error: Unmanaged<CFError>?
    guard let ac = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error)
    else { die("access control: \(String(describing: error?.takeRetainedValue()))") }
    return ac
}

func openWith<K: HPKEDiffieHellmanPrivateKey>(_ key: K, info: Data, aad: Data, enc: Data, ct: Data) throws -> Data {
    var r = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: enc)
    return try r.open(ct, authenticating: aad)
}

func cmd() throws {
    switch arg(1) {
    case "kat":
        let sk = try P256.KeyAgreement.PrivateKey(rawRepresentation: hx("317f915db7bc629c48fe765587897e01e282d3e8445f79f27f65d031a88082b2"))
        let pt = try openWith(sk, info: hx("4f6465206f6e2061204772656369616e2055726e"), aad: hx("436f756e742d30"),
            enc: hx("04c06b4f6bebc7bb495cb797ab753f911aff80aefb86fd8b6fcc35525f3ab5f03e0b21bd31a86c6048af3cb2d98e0d3bf01da5cc4c39ff5370d331a4f1f7d5a4e0"),
            ct: hx("58c61a45059d0c5704560e9d88b564a8b63f1364b8d1fcb3c4c6ddc1d291742465e902cd216f8908da49f8f96f"))
        guard hex(pt) == "4265617574792069732074727574682c20747275746820626561757479" else { die("wrong plaintext \(hex(pt))") }
        print("ok")
    case "keygen-software":
        let k = P256.KeyAgreement.PrivateKey()
        print("\(hex(k.rawRepresentation)) \(hex(k.publicKey.x963Representation))")
    case "keygen-enclave":
        guard SecureEnclave.isAvailable else { die("SecureEnclave.isAvailable is false") }
        let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: enclaveAccess())
        print("\(hex(k.dataRepresentation)) \(hex(k.publicKey.x963Representation))")
    case "open-software":
        let k = try P256.KeyAgreement.PrivateKey(rawRepresentation: hx(arg(2)))
        print(hex(try openWith(k, info: hx(arg(3)), aad: hx(arg(4)), enc: hx(arg(5)), ct: hx(arg(6)))))
    case "open-enclave":
        guard SecureEnclave.isAvailable else { die("SecureEnclave.isAvailable is false") }
        let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: hx(arg(2)))
        print(hex(try openWith(k, info: hx(arg(3)), aad: hx(arg(4)), enc: hx(arg(5)), ct: hx(arg(6)))))
    case "seal":
        let pk = try P256.KeyAgreement.PublicKey(x963Representation: hx(arg(2)))
        var s = try HPKE.Sender(recipientKey: pk, ciphersuite: suite, info: hx(arg(3)))
        let ct = try s.seal(hx(arg(5)), authenticating: hx(arg(4)))
        print("\(hex(s.encapsulatedKey)) \(hex(ct))")
    case "sign":
        let mode = arg(2)
        guard let n = Int(arg(3)) else { die("bad count") }
        var items: [[String: String]] = []
        let pub: Data
        let signer: (Data) throws -> Data
        if mode == "software" {
            let k = P256.Signing.PrivateKey()
            pub = k.publicKey.x963Representation
            signer = { try k.signature(for: $0).rawRepresentation }
        } else if mode == "enclave" {
            guard SecureEnclave.isAvailable else { die("SecureEnclave.isAvailable is false") }
            let k = try SecureEnclave.P256.Signing.PrivateKey(accessControl: enclaveAccess())
            pub = k.publicKey.x963Representation
            signer = { try k.signature(for: $0).rawRepresentation }
        } else { die("mode must be software or enclave") }
        for i in 0..<n {
            let m = Data("ripcord-s2-sig-\(i)".utf8)
            items.append(["msg": hex(m), "sig": hex(try signer(m))])
        }
        let obj: [String: Any] = ["pk": hex(pub), "items": items]
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    case "verify":
        let pk = try P256.Signing.PublicKey(x963Representation: hx(arg(2)))
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: hx(arg(4)))
        guard pk.isValidSignature(sig, for: hx(arg(3))) else { die("bad signature") }
        print("ok")
    default:
        die("unknown command")
    }
}

do { try cmd() } catch { die("error: \(error)") }
