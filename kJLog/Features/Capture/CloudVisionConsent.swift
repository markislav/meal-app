import Foundation

// Opt-in gate for any future cloud Vision/AI assist (CLAUDE.md rule 5,
// App Store Review Guideline 5.1.2).
//
// Nothing in this file, or anywhere else in the app, sends a photo yet. The only
// `CloudVisionAssist` is `CloudVisionAssistStub`, which never transmits. A real
// client must take a `CloudVisionConsentGrant`, and the only way to get one is
// `CloudVisionConsent.grant()` after the user has said yes in the consent prompt.
// HealthKit data must never be passed to this path.

/// Bump `version` whenever the disclosure text, the destination or what is sent
/// changes, so earlier consent no longer applies and the user is asked again.
nonisolated enum CloudVisionConsent {
    static let version = 1
    static let defaultsKey = "kJLog.capture.cloudVisionConsentVersion"

    static let toggleLabel = "Use Cloud Vision Assist (Sends Photo)"

    static let promptTitle = "Send this photo for analysis?"
    static let promptMessage = """
        Cloud Vision Assist sends the photo you just took to a third-party image \
        analysis service to suggest what is on the plate.

        • Sent: this photo only.
        • Never sent: your Apple Health data, your ledger, your kJ targets or any other photo.
        • You can turn this off at any time. Your logs keep working without it.

        Nothing is sent unless you tap Allow.
        """
    static let allowButton = "Allow"
    static let denyButton = "Don't Allow"

    /// Off unless the user agreed to the current disclosure version.
    static func isGranted(in defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: defaultsKey) == version
    }

    /// Call only from the consent prompt's Allow action.
    static func recordGrant(in defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: defaultsKey)
    }

    static func revoke(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    /// A token that proves consent exists right now. nil when not granted.
    static func grant(in defaults: UserDefaults = .standard) -> CloudVisionConsentGrant? {
        isGranted(in: defaults) ? CloudVisionConsentGrant(version: version) : nil
    }
}

/// Proof that the user opted in. Only `CloudVisionConsent.grant()` can create one.
nonisolated struct CloudVisionConsentGrant: Sendable {
    let version: Int
    fileprivate init(version: Int) { self.version = version }
}

/// Context-sensitive suggestions a future assist could return.
nonisolated struct CloudVisionSuggestion: Sendable, Hashable {
    let contexts: Set<ClarifierContext>
}

nonisolated enum CloudVisionAssistError: Error, Equatable, Sendable {
    /// No cloud provider is configured in this build.
    case notAvailable
}

/// A future cloud assist. Requiring a grant makes "no consent, no upload" a
/// compile-time rule.
nonisolated protocol CloudVisionAssist: Sendable {
    func analyze(photo: Data, consent: CloudVisionConsentGrant) async throws -> CloudVisionSuggestion
}

/// The only implementation in this build. It never sends anything.
nonisolated struct CloudVisionAssistStub: CloudVisionAssist {
    func analyze(photo: Data, consent: CloudVisionConsentGrant) async throws -> CloudVisionSuggestion {
        throw CloudVisionAssistError.notAvailable
    }
}
