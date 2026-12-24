import LocalAuthentication

/// Which biometric this iPhone has, for the words and symbol on a biometric approval.
enum BiometryKind: Equatable {
    case faceID, touchID, opticID, none

    /// Its name in a sentence. Without one that can be used now, both: a critical answer has no other way, because its key
    /// is bound to the enrolled face or finger and never to the passcode.
    var name: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        case .none: "Face ID or Touch ID"
        }
    }

    /// The enrolled biometry, or `.none` when there is none or it cannot be used now.
    static func current() -> BiometryKind {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return .none }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        default: return .none
        }
    }
}
