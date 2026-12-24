import Foundation
import Testing

/// The parent of every suite that uses `StubProtocol`. Its state is global, so suites that script it must not
/// run at the same time: `.serialized` on a parent covers every suite nested in it.
@Suite(.serialized) enum StubbedNetwork {}

/// One request the stub saw.
struct Recorded: Sendable {
    let method: String
    let url: String
    let headers: [String: String]
    let body: Data
    let timeout: TimeInterval

    var bodyText: String { String(decoding: body, as: UTF8.self) }
    func header(_ name: String) -> String? {
        headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }
}

/// What the stub answers.
enum Reply: Sendable {
    case response(Int, headers: [String: String] = [:], body: Data = Data())
    /// Signals a redirect through the loading system; only a refusing delegate stops it.
    case redirect(to: String)
    case fail(URLError.Code)
    /// Sends the headers, then one space every 0.05 s for `seconds` (so an idle timeout never fires), then finishes.
    case trickle(seconds: Double)

    static func json(_ status: Int = 200, _ text: String, headers: [String: String] = [:]) -> Reply {
        .response(status, headers: headers, body: Data(text.utf8))
    }
}

/// A `URLProtocol` that records requests and answers scripted replies in order. The state is global,
/// so suites that use it run serialized.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var seen: [Recorded] = []

    nonisolated(unsafe) private static var hook: (@Sendable (Recorded) -> Void)?

    /// `onRequest` runs for each request, after it is recorded and before its reply, to simulate something else
    /// happening while the call is in flight.
    static func script(_ scripted: [Reply], onRequest: (@Sendable (Recorded) -> Void)? = nil) {
        lock.lock()
        defer { lock.unlock() }
        replies = scripted
        seen = []
        hook = onRequest
    }

    static var recorded: [Recorded] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let entry = Recorded(
            method: request.httpMethod ?? "GET", url: request.url?.absoluteString ?? "",
            headers: request.allHTTPHeaderFields ?? [:], body: body, timeout: request.timeoutInterval)
        Self.lock.lock()
        Self.seen.append(entry)
        let reply = Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        let hook = Self.hook
        Self.lock.unlock()
        hook?(entry)

        guard let reply, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch reply {
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .redirect(let target):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            // Like the network protocol: if the task's delegate refuses the redirect, the 302 is the answer.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .trickle(let seconds):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{".utf8))
            DispatchQueue.global().async { [weak self] in
                let end = Date().addingTimeInterval(seconds)
                while Date() < end {
                    Thread.sleep(forTimeInterval: 0.05)
                    guard let self, !self.stopped else { return }
                    self.client?.urlProtocol(self, didLoad: Data(" ".utf8))
                }
                guard let self, !self.stopped else { return }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        case .response(let status, let headers, let data):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private let stoppedLock = NSLock()
    nonisolated(unsafe) private var stoppedFlag = false
    private var stopped: Bool {
        stoppedLock.lock()
        defer { stoppedLock.unlock() }
        return stoppedFlag
    }

    override func stopLoading() {
        stoppedLock.lock()
        stoppedFlag = true
        stoppedLock.unlock()
    }
}
