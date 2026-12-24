import Foundation
import Testing

@testable import RipcordSample

/// ADR-009: the sample is a labelled request that signs and sends nothing, behind a boundary the compiler enforces.
@Suite struct SampleRequestTests {
    /// The package root, found from this file: `.../ios/RipcordPackage/Tests/RipcordSampleTests/<file>`.
    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func imports(in source: String) -> [String] {
        source.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.first == "import" || (words.first == "@testable" && words.dropFirst().first == "import") else { return nil }
            return String(words.last ?? "")
        }
    }

    private static func swiftFiles(under directory: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    @Test func sample_module_depends_on_nothing() throws {
        let manifest = try String(contentsOf: Self.packageRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let entry = try #require(manifest.split(separator: "\n").first { $0.contains(#".target(name: "RipcordSample""#) })
        #expect(entry.trimmingCharacters(in: .whitespaces) == #".target(name: "RipcordSample"),"#)
        #expect(!entry.contains("dependencies:"))

        let files = Self.swiftFiles(under: Self.packageRoot.appendingPathComponent("Sources/RipcordSample"))
        #expect(!files.isEmpty)
        for file in files {
            let found = Self.imports(in: try String(contentsOf: file, encoding: .utf8))
            #expect(found == ["Foundation"], "\(file.lastPathComponent) imports \(found)")
        }
    }

    /// What would break ADR-009's boundary in the Swift files under `folder`, one line per problem: an import other
    /// than SwiftUI and RipcordSample, or a name of the code that signs, sends, stores or badges.
    private static func boundaryProblems(in folder: URL) throws -> [String] {
        let forbidden = [
            "AppModel", "PhoneContext", "Answering", "HubClient", "RelayClient", "CardArchive", "StateStore", "SecretStore",
            "URLSession", "AppBadge", "UNUserNotificationCenter", "UserDefaults",
        ]
        var problems: [String] = []
        for file in swiftFiles(under: folder).sorted(by: { $0.path < $1.path }) {
            let source = try String(contentsOf: file, encoding: .utf8)
            let extra = Set(imports(in: source)).subtracting(["SwiftUI", "RipcordSample"])
            for name in extra.sorted() { problems.append("\(file.lastPathComponent) imports \(name)") }
            for word in forbidden where source.contains(word) { problems.append("\(file.lastPathComponent) names \(word)") }
        }
        return problems
    }

    /// Every file in the app's Sample folder, not only the view that exists today.
    @Test func the_sample_folder_imports_only_swiftui_and_the_sample() throws {
        let folder = Self.packageRoot.deletingLastPathComponent().appendingPathComponent("App/Sample")
        #expect(Self.swiftFiles(under: folder).map(\.lastPathComponent).contains("SampleRequestView.swift"))
        #expect(try Self.boundaryProblems(in: folder) == [])
    }

    @Test func a_new_file_in_the_sample_folder_is_checked_too() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ripcord-sample-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Parts"), withIntermediateDirectories: true)
        try "import SwiftUI\nimport RipcordSample\nstruct A {}\n".write(
            to: folder.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "import SwiftUI\nimport RipcordKit\nstruct B { let model: AppModel? = nil }\n".write(
            to: folder.appendingPathComponent("Parts/B.swift"), atomically: true, encoding: .utf8)
        #expect(try Self.boundaryProblems(in: folder) == ["B.swift imports RipcordKit", "B.swift names AppModel"])
    }

    @Test func approving_and_denying_say_nothing_was_sent() {
        var session = SampleSession()
        #expect(session.outcomeText == nil)
        session.answer(.approve)
        #expect(session.outcomeText == "You approved the sample. Nothing was sent.")
        var other = SampleSession()
        other.answer(.deny)
        #expect(other.outcomeText == "You denied the sample. Nothing was sent.")
    }

    @Test func the_first_answer_stands() {
        var session = SampleSession()
        session.answer(.deny)
        session.answer(.approve)
        #expect(session.answer == .deny)
        #expect(session.outcomeText == SampleCopy.denied)
    }

    @Test func the_sample_reads_as_the_spec_says() {
        let sample = SampleRequest.deploy
        #expect(sample.title == "Deploy the website to production?")
        #expect(sample.body == "The release workflow is ready to publish the website from the main branch.")
        #expect(sample.sender == "CI runner")
        #expect(sample.fields == [
            SampleField(key: "Branch", value: "main"),
            SampleField(key: "Commit", value: "4f2a9c1"),
            SampleField(key: "Target", value: "production"),
        ])
        #expect(SampleCopy.banner == "Sample. Not signed, not sent.")
        #expect(SampleCopy.entry == "Try a sample request")
        // What VoiceOver reads for the buttons, so the sample never sounds like a real request with hints off.
        #expect(SampleCopy.approveLabel == "Approve sample")
        #expect(SampleCopy.denyLabel == "Deny sample")
    }
}
