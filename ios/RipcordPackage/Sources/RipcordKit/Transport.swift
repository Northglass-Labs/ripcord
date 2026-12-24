import Foundation
import RipcordCore

/// What can go wrong talking to the hub or the relay. Cases carry no tokens, keys or card content.
public enum NetError: Error, Equatable, Sendable {
    /// The server address is not in canonical form (SPEC section 4.2).
    case badURL
    /// The server could not be reached (DNS, connect, TLS, timeout); the text is a short code.
    case unreachable(String)
    /// The server answered an unexpected status: its status, its error code (or `http_<status>`)
    /// and the `Retry-After` seconds when numeric.
    case status(Int, code: String, retryAfter: Int?)
    /// The server sent, or the caller supplied, something that does not fit the protocol; the text names the part.
    case badResponse(String)

    /// True when the server says the credential or the object is gone (status 401 or 404).
    public var isGone: Bool {
        if case .status(let status, _, _) = self { return status == 401 || status == 404 }
        return false
    }
}

/// The largest response body read, in bytes.
let bodyLimit = 65_536

/// Refuses every redirect, so a hostile server cannot move a bearer token to another host.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// One server, one session: builds requests, reads bodies within the cap and maps errors.
struct Transport: Sendable {
    let base: String
    let session: URLSession

    init(url: String, session: URLSession) throws {
        guard isCanonicalHubURL(url) else { throw NetError.badURL }
        base = url
        self.session = session
    }

    /// Sends a request and returns the body of the expected success status. The whole call, body
    /// included, has a wall-clock deadline of `timeout` seconds: `URLRequest.timeoutInterval` only
    /// bounds idle time, so a hostile server could otherwise trickle a body for far longer. A call that
    /// runs out of time throws `.unreachable("timeout")`; the caller's own cancellation still throws
    /// `CancellationError`.
    func send(
        _ method: String, _ path: String, token: String? = nil, body: Data? = nil, timeout: TimeInterval = 15,
        success: Int
    ) async throws -> Data {
        try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask { try await perform(method, path, token: token, body: body, timeout: timeout, success: success) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw NetError.unreachable("timeout") }
            guard let data = first else { throw NetError.unreachable("timeout") }
            return data
        }
    }

    private func perform(
        _ method: String, _ path: String, token: String?, body: Data?, timeout: TimeInterval, success: Int
    ) async throws -> Data {
        guard let url = URL(string: base + path) else { throw NetError.badURL }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if let token {
            guard isToken(token) else { throw NetError.badResponse("token") }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: RefuseRedirects())
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw NetError.unreachable("network error \(error.code.rawValue)")
        } catch {
            throw NetError.unreachable("network error")
        }
        guard let http = response as? HTTPURLResponse else { throw NetError.badResponse("response") }

        // Stop reading as soon as the cap is passed, so a hostile body cannot fill memory.
        var data = Data()
        var overflow = response.expectedContentLength > Int64(bodyLimit)
        if !overflow {
            do {
                for try await byte in bytes {
                    if data.count >= bodyLimit {
                        overflow = true
                        break
                    }
                    data.append(byte)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw NetError.unreachable("network error")
            }
        }

        if http.statusCode == success {
            if overflow { throw NetError.badResponse("size") }
            return data
        }
        if (200...299).contains(http.statusCode) { throw NetError.badResponse("status") }
        throw NetError.status(
            http.statusCode, code: overflow ? "http_\(http.statusCode)" : errorCode(http.statusCode, data),
            retryAfter: retryAfter(http))
    }

    private func errorCode(_ status: Int, _ data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let code = object["error"] as? String, isErrorCode(code)
        {
            return code
        }
        return "http_\(status)"
    }

    private func isErrorCode(_ code: String) -> Bool {
        (1...64).contains(code.utf8.count)
            && code.utf8.allSatisfy {
                ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z")) || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
                    || $0 == UInt8(ascii: "_")
            }
    }

    private func retryAfter(_ http: HTTPURLResponse) -> Int? {
        guard let text = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
            !text.isEmpty, text.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") })
        else { return nil }
        return Int(text)
    }
}

// MARK: - Body building and response reading

/// A JSON string literal for `text`.
func jsonQuoted(_ text: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: (try? encoder.encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
}

/// A JSON object of string values in the order given.
func jsonObjectBody(_ pairs: [(String, String)]) -> Data {
    Data(("{" + pairs.map { "\(jsonQuoted($0.0)):\(jsonQuoted($0.1))" }.joined(separator: ",") + "}").utf8)
}

func checkID(_ id: String) throws {
    guard isValidID(id) else { throw NetError.badResponse("id") }
}

func parseObject(_ data: Data) throws -> [String: Any] {
    guard String(data: data, encoding: .utf8) != nil,
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw NetError.badResponse("json") }
    return object
}

func stringField(_ object: [String: Any], _ key: String) throws -> String {
    guard let value = object[key] as? String else { throw NetError.badResponse(key) }
    return value
}

func idField(_ object: [String: Any], _ key: String) throws -> String {
    let value = try stringField(object, key)
    guard isValidID(value) else { throw NetError.badResponse(key) }
    return value
}

func tokenField(_ object: [String: Any], _ key: String) throws -> String {
    let value = try stringField(object, key)
    guard isToken(value) else { throw NetError.badResponse(key) }
    return value
}

func numberField(_ object: [String: Any], _ key: String) throws -> UInt64 {
    guard let value = object[key], let number = exactUInt64(value) else { throw NetError.badResponse(key) }
    return number
}
