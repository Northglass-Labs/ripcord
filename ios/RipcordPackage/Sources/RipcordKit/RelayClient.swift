import Foundation
import RipcordCore

/// The phone's side of the relay API (SPEC section 8.7). The `device_secret` travels only in the
/// `Authorization` header.
public struct RelayClient: Sendable {
    private let transport: Transport

    /// The relay's canonical URL.
    public var url: String { transport.base }

    /// Makes a client for one relay. Throws `.badURL` unless `url` is a canonical URL (SPEC section 4.2).
    public init(url: String, session: URLSession = .shared) throws {
        transport = try Transport(url: url, session: session)
    }

    /// R2: registers this phone's APNs token; returns the `device_secret`.
    public func register(apnsToken: String, env: String) async throws -> String {
        let body = try Self.deviceBody(apnsToken, env)
        let data = try await transport.send("POST", "/v1/devices", body: body, success: 201)
        return try tokenField(try parseObject(data), "device_secret")
    }

    /// R3: replaces the APNs token.
    public func update(secret: String, apnsToken: String, env: String) async throws {
        let body = try Self.deviceBody(apnsToken, env)
        _ = try await transport.send("PUT", "/v1/devices", token: secret, body: body, success: 204)
    }

    /// R4: removes this phone from the relay, which revokes every capability.
    public func remove(secret: String) async throws {
        _ = try await transport.send("DELETE", "/v1/devices", token: secret, success: 204)
    }

    /// R5: mints a push capability and its `cap_id` (64 lowercase hex characters).
    public func newCap(secret: String) async throws -> (cap: String, capID: String) {
        let data = try await transport.send("POST", "/v1/caps", token: secret, success: 201)
        let object = try parseObject(data)
        let capID = try stringField(object, "cap_id")
        guard Self.isCapID(capID) else { throw NetError.badResponse("cap_id") }
        return (try tokenField(object, "push_cap"), capID)
    }

    /// R6: revokes one capability.
    public func revokeCap(secret: String, capID: String) async throws {
        guard Self.isCapID(capID) else { throw NetError.badResponse("id") }
        _ = try await transport.send("DELETE", "/v1/caps/\(capID)", token: secret, success: 204)
    }

    private static func isCapID(_ text: String) -> Bool {
        text.utf8.count == 64
            && text.utf8.allSatisfy {
                ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
            }
    }

    private static func deviceBody(_ apnsToken: String, _ env: String) throws -> Data {
        let hex = apnsToken.utf8.allSatisfy {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
                || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "F"))
        }
        guard hex, (64...200).contains(apnsToken.utf8.count), apnsToken.utf8.count % 2 == 0 else {
            throw NetError.badResponse("apns_token")
        }
        guard env == "sandbox" || env == "production" else { throw NetError.badResponse("env") }
        return jsonObjectBody([("apns_token", apnsToken), ("env", env)])
    }
}
