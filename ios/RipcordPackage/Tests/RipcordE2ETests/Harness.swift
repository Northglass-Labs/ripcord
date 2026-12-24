#if os(macOS)
    import Foundation
    import RipcordCore
    import RipcordKit
    import Testing

    /// The local hub, from `RIPCORD_E2E_HUB`; nil when end-to-end tests are off.
    func e2eHub() -> String? {
        let value = ProcessInfo.processInfo.environment["RIPCORD_E2E_HUB"]
        return (value?.isEmpty ?? true) ? nil : value
    }

    /// The local relay, from `RIPCORD_E2E_RELAY`.
    func e2eRelay() -> String { ProcessInfo.processInfo.environment["RIPCORD_E2E_RELAY"] ?? "http://127.0.0.1:8788" }

    /// The real `ripcord` command-line tool, from `RIPCORD_CLI`.
    func cliPath() -> String { ProcessInfo.processInfo.environment["RIPCORD_CLI"] ?? "ripcord" }

    /// Every temporary phone and CLI home of a run, so they can be removed at the end.
    enum E2EScratch {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var made: [URL] = []

        /// A new directory with mode 0700 that `removeAll()` deletes.
        static func make(_ prefix: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            remember(url)
            return url
        }

        private static func remember(_ url: URL) {
            lock.lock()
            made.append(url)
            lock.unlock()
        }

        /// Deletes every directory `make` returned.
        static func removeAll() {
            lock.lock()
            let urls = made
            made = []
            lock.unlock()
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Removes the run's temporary phones and CLI homes once every test of the suite it is applied to has finished.
    struct RemovesScratch: SuiteTrait, TestScoping {
        func provideScope(
            for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
        ) async throws {
            defer { E2EScratch.removeAll() }
            try await function()
        }

        func scopeProvider(for test: Test, testCase: Test.Case?) -> RemovesScratch? {
            // Once around the whole suite, never around each test case.
            test.isSuite && testCase == nil ? self : nil
        }
    }

    /// The parent of the end-to-end suites. They share the local hub, whose rate limits count pairings, so they run one
    /// after the other.
    @Suite("End-to-end (real CLI, hub and relay)", .serialized, .enabled(if: e2eHub() != nil), RemovesScratch())
    enum E2E {}

    /// A phone that keeps everything in memory and temporary directories, talks to the local relay, and has a
    /// fixed fake APNs token. The local relay has no APNs credentials, so its pushes fail; that is expected.
    func tempPhone(name: String) throws -> PhoneContext {
        let root = try E2EScratch.make("ripcord-phone")
        let state = StateStore(directory: root.appendingPathComponent("state"))
        try state.save(AppState(deviceName: name))
        return PhoneContext(
            secrets: MemorySecretStore(), state: state, archive: CardArchive(directory: root.appendingPathComponent("cards")),
            keys: SoftwareKeyFactory(), relay: try RelayClient(url: e2eRelay()), session: .shared,
            apnsToken: { String(repeating: "0", count: 64) }, apnsEnv: "sandbox")
    }

    struct HarnessError: Error, CustomStringConvertible {
        let description: String
    }

    /// The time in Unix seconds, as the app's code takes it.
    func now() -> UInt64 { UInt64(Date().timeIntervalSince1970) }

    /// Refreshes the inbox until it shows a card with this title, or throws.
    func waitForItem(_ inbox: Inbox, title: String, timeout: TimeInterval = 30) async throws -> InboxItem {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let item = await inbox.refresh(now: now()).first(where: { $0.card?.title == title }) { return item }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw HarnessError(description: "the inbox never showed the card")
    }

    /// Output of a child process, collected from a pipe on a dispatch queue.
    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var ended = false

        func append(_ data: Data) {
            lock.lock()
            buffer.append(data)
            lock.unlock()
        }

        func finish() {
            lock.lock()
            ended = true
            lock.unlock()
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: buffer, as: UTF8.self)
        }

        /// True once the pipe reached its end.
        var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return ended
        }
    }

    func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
    }

    /// A child process. Its output arrives on a dispatch queue (never a cooperative thread) and every wait is a
    /// `Task.sleep` loop.
    final class Child: @unchecked Sendable {
        let process = Process()
        let output = Collector()
        let errors = Collector()
        private let input = Pipe()
        private let outPipe = Pipe()
        private let errPipe = Pipe()

        /// Starts `executable` with `arguments` and `environment`. With `mergeErrors` false, stderr goes to its own
        /// collector; true merges it into `output` (a pseudo-terminal merges them anyway).
        init(executable: String, arguments: [String], environment: [String: String], mergeErrors: Bool = false) throws {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = environment
            process.standardInput = input
            process.standardOutput = outPipe
            process.standardError = mergeErrors ? outPipe : errPipe
            Self.collect(outPipe, into: output)
            if mergeErrors { errors.finish() } else { Self.collect(errPipe, into: errors) }
            do {
                try process.run()
            } catch {
                clearHandlers()
                throw error
            }
        }

        private static func collect(_ pipe: Pipe, into collector: Collector) {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    collector.finish()
                } else {
                    collector.append(data)
                }
            }
        }

        private func clearHandlers() {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
        }

        /// Writes to the child's standard input.
        func send(_ text: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        }

        /// Waits for the process to exit and for its output to end, then returns the status.
        func exitStatus(timeout: TimeInterval) async throws -> Int32 {
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
            guard !process.isRunning else {
                stop()
                throw HarnessError(description: "the process did not exit")
            }
            // The last bytes can arrive just after the exit.
            while !(output.isFinished && errors.isFinished) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            clearHandlers()
            return process.terminationStatus
        }

        /// Waits until the (ANSI-free) output matches `pattern` and returns the match.
        func waitForMatch(_ pattern: String, timeout: TimeInterval) async throws -> String? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let text = stripANSI(output.text)
                if let range = text.range(of: pattern, options: .regularExpression) { return String(text[range]) }
                if !process.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            return nil
        }

        /// Stops the process if it still runs and lets go of its pipes.
        func stop() {
            if process.isRunning { process.terminate() }
            clearHandlers()
        }
    }

    /// One running `ripcord pair` or `ripcord setup`.
    struct PairRun {
        /// The invite URI the CLI printed.
        let invite: String
        fileprivate let child: Child

        /// Waits for the `[y/N]` prompt and returns the six-digit code it shows, without its space.
        func promptCode(timeout: TimeInterval = 30) async throws -> String {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let text = stripANSI(child.output.text)
                if text.contains("[y/N]"),
                    let range = text.range(of: "\\(code [0-9]{3} [0-9]{3}\\)", options: .regularExpression)
                {
                    return text[range].filter(\.isNumber).description
                }
                if !child.process.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw HarnessError(description: "no pairing prompt from the CLI")
        }

        /// Answers the prompt, only after it has appeared.
        func answer(_ yes: Bool) async throws {
            _ = try await promptCode()
            try child.send(yes ? "y\n" : "n\n")
        }

        /// Waits until the terminal shows `text`.
        func see(_ text: String, timeout: TimeInterval = 30) async throws {
            let pattern = NSRegularExpression.escapedPattern(for: text)
            guard try await child.waitForMatch(pattern, timeout: timeout) != nil else {
                throw HarnessError(description: "the CLI never showed: \(text)")
            }
        }

        /// Types one line.
        func type(_ line: String) throws { try child.send(line + "\n") }

        /// Everything the terminal has shown so far.
        var screen: String { stripANSI(child.output.text) }

        /// Waits for the CLI to exit and returns its status.
        func wait(timeout: TimeInterval = 60) async throws -> Int32 { try await child.exitStatus(timeout: timeout) }

        /// Stops the CLI if it still runs.
        func stop() { child.stop() }
    }

    /// What `ripcord ask --json` printed and how it exited.
    struct AskResult: Sendable {
        /// The exit status: 0 approved, 1 denied, 2 timeout, 3 error, 4 only invalid answers, 5 no answer yet.
        let status: Int32
        /// The report's `decision`.
        let decision: String?
        /// The report's `action_id`.
        let actionID: String?
        /// The report's `device`.
        let device: String?
        /// The report's `request_id`.
        let requestID: String?
        /// The report's `error`.
        let error: String?
    }

    /// One running `ripcord ask`.
    struct AskRun {
        fileprivate let child: Child

        /// Waits for the CLI to exit and reads its one JSON line.
        func result(timeout: TimeInterval = 90) async throws -> AskResult {
            let status = try await child.exitStatus(timeout: timeout)
            let line = child.output.text.split(separator: "\n").last { $0.hasPrefix("{") }
            guard let line, let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                throw HarnessError(description: "no JSON report (status \(status))")
            }
            return AskResult(
                status: status, decision: object["decision"] as? String, actionID: object["action_id"] as? String,
                device: object["device"] as? String, requestID: object["request_id"] as? String,
                error: object["error"] as? String)
        }

        /// Stops the CLI if it still runs.
        func stop() { child.stop() }
    }

    enum LocalCLI {
        private static func environment(_ home: URL) -> [String: String] {
            var env = ProcessInfo.processInfo.environment
            env["RIPCORD_HOME"] = home.path
            env["TERM"] = "xterm"
            return env
        }

        /// Makes a new CLI home: a directory with mode 0700, removed at the end of the run.
        static func newHome() throws -> URL { try E2EScratch.make("ripcord-cli") }

        /// Runs `ripcord pair` up to its invite.
        static func pair(home: URL, hub: String, name: String) async throws -> PairRun {
            try await untilInvite("pair", environment: environment(home), hub: hub, name: name)
        }

        /// Runs `ripcord setup` up to its invite, for a person whose home folder is `userHome`. It looks for agents and
        /// adds files nowhere else, so the variables that move an agent's folder are taken out.
        static func setup(home: URL, userHome: URL, hub: String, name: String) async throws -> PairRun {
            var env = environment(home)
            env["HOME"] = userHome.path
            env["CLAUDE_CONFIG_DIR"] = nil
            env["CODEX_HOME"] = nil
            return try await untilInvite("setup", environment: env, hub: hub, name: name)
        }

        /// Runs `command` on a pseudo-terminal and returns once it has printed its whole invite line. When the local
        /// hub answers `rate_limited` (5 pairing slots a minute) it waits 60 s and tries again, up to 3 times.
        private static func untilInvite(
            _ command: String, environment: [String: String], hub: String, name: String
        ) async throws -> PairRun {
            for attempt in 0..<4 {
                let child = try Child(
                    executable: "/usr/bin/script",
                    arguments: ["-q", "/dev/null", cliPath(), command, "--hub", hub, "--name", name],
                    environment: environment, mergeErrors: true)
                // The invite is complete only when its line ends.
                if let invite = try await child.waitForMatch("ripcord://pair\\?[^\\s]+(?=\\n)", timeout: 30) {
                    return PairRun(invite: invite, child: child)
                }
                child.stop()
                try await Task.sleep(for: .milliseconds(200))
                let text = stripANSI(child.output.text)
                if text.contains("rate_limited"), attempt < 3 {
                    try await Task.sleep(for: .seconds(60))
                    continue
                }
                throw HarnessError(description: "the CLI printed no invite (status \(child.process.terminationStatus))")
            }
            throw HarnessError(description: "rate limited")
        }

        /// `ripcord devices` for this home.
        static func devices(home: URL) async throws -> String {
            let child = try Child(
                executable: cliPath(), arguments: ["devices"], environment: environment(home), mergeErrors: true)
            _ = try await child.exitStatus(timeout: 30)
            return child.output.text
        }

        /// Starts `ripcord ask <title> --json` and returns at once; the caller answers on the phone, then reads
        /// `result()`.
        static func ask(
            home: URL, title: String, body: String? = nil, severity: String? = nil, timeout: Int? = nil,
            wait: Int? = nil, key: String? = nil
        ) throws -> AskRun {
            var arguments = ["ask", title, "--json"]
            if let body { arguments += ["--body", body] }
            if let severity { arguments += ["--severity", severity] }
            if let timeout { arguments += ["--timeout", String(timeout)] }
            if let wait { arguments += ["--wait", String(wait)] }
            if let key { arguments += ["--key", key] }
            return AskRun(child: try Child(executable: cliPath(), arguments: arguments, environment: environment(home)))
        }

        /// What a push names, from the CLI home's one stored link.
        struct Link: Decodable {
            let hub: String
            let inboxID: String
            let senderID: String

            enum CodingKeys: String, CodingKey {
                case hub
                case inboxID = "inbox_id"
                case senderID = "sender_id"
            }
        }

        static func link(home: URL) throws -> Link {
            struct Stored: Decodable { let links: [Link] }
            let stored = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: home.appendingPathComponent("links.json")))
            guard let link = stored.links.first else { throw HarnessError(description: "the CLI stored no link") }
            return link
        }

        /// Runs `ripcord notify` to the end and returns its exit status.
        static func notify(home: URL, title: String, body: String) async throws -> Int32 {
            let child = try Child(
                executable: cliPath(), arguments: ["notify", title, "--body", body], environment: environment(home))
            return try await child.exitStatus(timeout: 60)
        }

        /// Runs `ripcord notify` to the end and returns what it printed on stderr, where the push report goes.
        static func notifyErrors(home: URL, title: String) async throws -> String {
            let child = try Child(
                executable: cliPath(), arguments: ["notify", title], environment: environment(home))
            _ = try await child.exitStatus(timeout: 60)
            // exitStatus waits for both pipes to reach their end, within the same 60 s. A stderr that did not end
            // would be missing its last bytes, so that fails here rather than as a confusing assertion later.
            guard child.errors.isFinished else { throw HarnessError(description: "the CLI's stderr did not reach its end") }
            return stripANSI(child.errors.text)
        }
    }

    /// Pairs `phone` with a fresh `ripcord pair` run in `home` and returns the sender the phone stored.
    func pairPhone(_ phone: PhoneContext, home: URL, hub: String, senderName: String) async throws -> SenderRecord {
        let run = try await LocalCLI.pair(home: home, hub: hub, name: senderName)
        defer { run.stop() }
        let session = PairingSession(invite: try Invite.parse(run.invite), context: phone)
        let code = try await session.claim()
        let waiting = Task { try await session.waitForConfirmation() }
        guard try await run.promptCode() == code else { throw HarnessError(description: "the codes differ") }
        try await run.answer(true)
        let sender = try await waiting.value
        guard try await run.wait() == 0 else { throw HarnessError(description: "the CLI did not finish pairing") }
        return sender
    }
#endif
