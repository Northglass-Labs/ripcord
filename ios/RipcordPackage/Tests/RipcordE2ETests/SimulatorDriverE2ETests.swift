#if os(macOS)
    import Foundation
    import Testing

    /// The simulator's UDID, from `RIPCORD_E2E_SIMULATOR`; nil when the simulator run is off.
    func e2eSimulator() -> String? {
        let value = ProcessInfo.processInfo.environment["RIPCORD_E2E_SIMULATOR"]
        return (value?.isEmpty ?? true) ? nil : value
    }

    /// `xcrun simctl` calls the driver makes.
    enum Simctl {
        /// Runs `xcrun simctl <arguments>` with `input` on its standard input and returns the exit status.
        static func run(_ arguments: [String], input: String? = nil) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["simctl"] + arguments
            let stdin = Pipe()
            process.standardInput = stdin
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            if let input { try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
            try stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            return process.terminationStatus
        }

        /// Puts `text` on the simulator's pasteboard.
        static func paste(_ text: String, to udid: String) throws {
            guard try run(["pbcopy", udid], input: text) == 0 else {
                throw HarnessError(description: "simctl pbcopy failed")
            }
        }

        /// Delivers a push to the app, in the shape the relay sends it.
        static func push(_ link: LocalCLI.Link, requestID: String, to bundleID: String, on udid: String) throws {
            let payload: [String: Any] = [
                "aps": ["alert": "Ripcord: new request", "mutable-content": 1],
                "s": [
                    "h": link.hub, "i": link.inboxID, "s": link.senderID, "r": requestID,
                    "x": Int(Date().timeIntervalSince1970) + 180,
                ],
            ]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            guard try run(["push", udid, bundleID, "-"], input: json) == 0 else {
                throw HarnessError(description: "simctl push failed")
            }
        }

        /// Waits until the app is installed on the simulator (the UI test run installs it).
        static func waitForApp(_ bundleID: String, on udid: String, timeout: TimeInterval) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if try run(["get_app_container", udid, bundleID]) == 0 { return }
                try await Task.sleep(for: .seconds(1))
            }
            throw HarnessError(description: "the app was not installed on the simulator")
        }
    }

    extension E2E {
        /// The computer's side of the simulator run: it pairs with the real app and asks it for answers while
        /// `EndToEndUITests` taps through the app. `scripts/ios-test.sh e2e` starts both.
        @Suite("Simulator run, computer side", .enabled(if: e2eSimulator() != nil))
        struct SimulatorDriverE2ETests {
            private let hub = e2eHub() ?? ""
            private let udid = e2eSimulator() ?? ""

            @Test func drive_the_simulator_run() async throws {
                try await Simctl.waitForApp("com.northglass.ripcord", on: udid, timeout: 600)
                // The app is installed a moment before the UI test reaches the Pair screen; the invite waits on the
                // pasteboard and the slot lives for 10 minutes.
                try await Task.sleep(for: .seconds(3))
                // Whatever an earlier run left on the pasteboard must not be pasted as the invite.
                try Simctl.paste(" ", to: udid)
                let home = try LocalCLI.newHome()
                let pair = try await LocalCLI.pair(home: home, hub: hub, name: "studio mac")
                defer { pair.stop() }
                try Simctl.paste(pair.invite, to: udid)
                // The phone claims the slot after the UI test taps Paste; the CLI then shows the prompt.
                _ = try await pair.promptCode(timeout: 120)
                // The UI test reads the code on the phone before the computer confirms it.
                try await Task.sleep(for: .seconds(4))
                try await pair.answer(true)
                #expect(try await pair.wait() == 0)

                let approve = try LocalCLI.ask(home: home, title: "e2e approve", timeout: 180)
                defer { approve.stop() }
                let approved = try await approve.result(timeout: 200)
                #expect(approved.status == 0)
                #expect(approved.decision == "approved")

                // The second one is opened from its notification while it waits, the way most requests are reached.
                // `--wait` hands back its ID, and asking again with the same key looks for the answer, as an agent does.
                let link = try LocalCLI.link(home: home)
                func askAgain() async throws -> AskResult {
                    let run = try LocalCLI.ask(home: home, title: "e2e deny", timeout: 240, wait: 2, key: "e2e-deny")
                    defer { run.stop() }
                    return try await run.result(timeout: 60)
                }
                var denied = try await askAgain()
                #expect(denied.status == 5)
                let openID = try #require(denied.requestID)
                for _ in 0..<20 where denied.decision == "pending" {
                    try Simctl.push(link, requestID: openID, to: "com.northglass.ripcord", on: udid)
                    try await Task.sleep(for: .seconds(8))
                    denied = try await askAgain()
                }
                #expect(denied.status == 1)
                #expect(denied.decision == "denied")

                #expect(try await LocalCLI.notify(home: home, title: "e2e notice", body: "Nothing to answer") == 0)

                // The phone looks at its history, then goes to the home screen, where a notification for the request it
                // approved first is tapped. The push is repeated: an early one may arrive while the app is in front.
                let approvedID = try #require(approved.requestID)
                try await Task.sleep(for: .seconds(20))
                for _ in 0..<5 {
                    try Simctl.push(link, requestID: approvedID, to: "com.northglass.ripcord", on: udid)
                    try await Task.sleep(for: .seconds(6))
                }
            }
        }
    }
#endif
