import RipcordCore
import RipcordKit
import SwiftUI

/// What a badge or an outcome line means: always a symbol and a word, with a colour that only reinforces them.
enum Meaning: CaseIterable, Equatable {
    case critical, warning, info, notice
    case approved, denied, expired, withdrawn, answeredElsewhere, blocked, sending
    /// The labelled sample request (ADR-009): not a severity or an outcome, so it spends no meaning colour.
    case sample

    var word: String {
        switch self {
        case .critical: "Critical"
        case .warning: "Warning"
        case .info: "Info"
        case .notice: "Notice"
        case .approved: "Approved"
        case .denied: "Denied"
        case .expired: "Expired"
        case .withdrawn: "Withdrawn"
        case .answeredElsewhere: "Answered elsewhere"
        case .blocked: "Blocked"
        case .sending: "Sending answer"
        case .sample: "Sample"
        }
    }

    var symbol: String {
        switch self {
        case .critical: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .notice: "bell.fill"
        case .approved: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .expired: "clock.badge.xmark"
        case .withdrawn: "arrow.uturn.backward.circle"
        case .answeredElsewhere: "iphone.and.arrow.forward"
        case .blocked: "hand.raised.fill"
        case .sending: "arrow.up.circle"
        case .sample: "rectangle.dashed"
        }
    }

    var color: Color {
        switch self {
        case .critical, .denied, .blocked: .red
        case .warning: Palette.amber
        case .info, .notice: .blue
        case .approved: .green
        case .expired, .withdrawn, .answeredElsewhere, .sending: .secondary
        case .sample: Palette.quiet
        }
    }

    static func severity(_ severity: Severity) -> Meaning {
        switch severity {
        case .critical: .critical
        case .warning: .warning
        case .info: .info
        }
    }

    /// The meaning of a card's state; nil while it still waits for a person, `.sending` while an answer goes out.
    static func outcome(_ state: CardState) -> Meaning? {
        switch state {
        case .pending: nil
        case .answering: .sending
        case .approved: .approved
        case .denied: .denied
        case .expired: .expired
        case .withdrawn: .withdrawn
        case .answeredElsewhere: .answeredElsewhere
        case .notice: .notice
        case .blocked: .blocked
        }
    }
}
