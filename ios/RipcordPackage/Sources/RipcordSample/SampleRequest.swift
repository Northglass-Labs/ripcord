import Foundation

// The labelled sample request (ADR-009). This module depends on nothing and imports only Foundation, so the sample
// cannot reach a key, a network, a store or the badge. A test checks the manifest entry and every import.

/// One key and value on the sample's card.
public struct SampleField: Equatable, Sendable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// The request the sample shows: built into the app, never signed, never sent.
public struct SampleRequest: Equatable, Sendable {
    public let title: String
    public let body: String
    public let sender: String
    public let fields: [SampleField]

    /// Made up, and plain enough to read at a glance.
    public static let deploy = SampleRequest(
        title: "Deploy the website to production?",
        body: "The release workflow is ready to publish the website from the main branch.",
        sender: "CI runner",
        fields: [
            SampleField(key: "Branch", value: "main"),
            SampleField(key: "Commit", value: "4f2a9c1"),
            SampleField(key: "Target", value: "production"),
        ])
}

/// What the person chose on the sample.
public enum SampleAnswer: Equatable, Sendable { case approve, deny }

/// The sample's whole state: nothing, or the first answer. It is memory only.
public struct SampleSession: Equatable, Sendable {
    public private(set) var answer: SampleAnswer?

    public init() {}

    /// The first answer stands; later ones are ignored.
    public mutating func answer(_ answer: SampleAnswer) {
        if self.answer == nil { self.answer = answer }
    }

    /// Replaces the decision bar once answered; nil until then.
    public var outcomeText: String? {
        switch answer {
        case nil: nil
        case .approve?: SampleCopy.approved
        case .deny?: SampleCopy.denied
        }
    }
}

/// Every word the sample adds around the request.
public enum SampleCopy {
    public static let entry = "Try a sample request"
    public static let banner = "Sample. Not signed, not sent."
    public static let badge = "Sample"
    public static let unsignedLine = "Not signed. A real request shows here which of your computers signed it."
    public static let hint = "Ends the sample. Nothing is signed or sent."
    /// What VoiceOver reads for the sample's buttons. The word "sample" is in the label, so it is said with hints off.
    public static let approveLabel = "Approve sample"
    public static let denyLabel = "Deny sample"
    public static let approved = "You approved the sample. Nothing was sent."
    public static let denied = "You denied the sample. Nothing was sent."
}
