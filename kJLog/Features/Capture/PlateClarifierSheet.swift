import SwiftUI

// Plate-Snap Clarifier: right after a photo is taken, ask one or two binary
// questions that change the kJ maths (which bacon cut, whole egg or white, which
// weight the packet spec refers to). Each question takes about 2 seconds.
//
// Everything here runs on device. The clarifier never assigns a kJ value; it only
// records the user's answers so the caller can pick the right packet spec or staple
// (CLAUDE.md rule 2).

// MARK: - Model

/// What the plate seems to contain, so only relevant questions are asked. Set
/// by the caller (the chosen staple, a recent log, or a future on-device classifier).
nonisolated enum ClarifierContext: String, Codable, Sendable, Hashable, CaseIterable {
    case bacon
    case egg
    case weightBasis
}

nonisolated struct ClarifierOption: Codable, Sendable, Hashable, Identifiable {
    /// Stable machine value, e.g. "round-middle".
    let id: String
    let label: String
}

nonisolated struct ClarifierQuestion: Sendable, Hashable, Identifiable {
    let context: ClarifierContext
    let prompt: String
    let first: ClarifierOption
    let second: ClarifierOption

    var id: ClarifierContext { context }
    var options: [ClarifierOption] { [first, second] }
}

/// The answers. A question the user let time out is in `skipped`, never answered
/// with a guess.
nonisolated struct PlateClarification: Sendable, Hashable {
    var answers: [ClarifierContext: ClarifierOption] = [:]
    var skipped: Set<ClarifierContext> = []
    /// True only if the user turned Cloud Vision Assist on for this photo after
    /// consenting. The caller still needs `CloudVisionConsent.grant()` to send anything.
    var cloudAssistRequested = false
}

nonisolated enum ClarifierCatalog {
    static let bacon = ClarifierQuestion(
        context: .bacon,
        prompt: "Which bacon?",
        first: ClarifierOption(id: "round-middle", label: "Round middle bacon"),
        second: ClarifierOption(id: "streaky", label: "Streaky")
    )

    static let egg = ClarifierQuestion(
        context: .egg,
        prompt: "Which egg?",
        first: ClarifierOption(id: "white-only", label: "Egg white only"),
        second: ClarifierOption(id: "whole-fried", label: "Whole fried")
    )

    static let weightBasis = ClarifierQuestion(
        context: .weightBasis,
        prompt: "Which weight is this?",
        first: ClarifierOption(id: "frozen", label: "Frozen weight"),
        second: ClarifierOption(id: "cooked", label: "Cooked weight")
    )

    static func question(for context: ClarifierContext) -> ClarifierQuestion {
        switch context {
        case .bacon: bacon
        case .egg: egg
        case .weightBasis: weightBasis
        }
    }

    /// Questions for the given contexts, deduplicated, in `ClarifierContext.allCases`
    /// order so the sequence is the same every time.
    static func questions(for contexts: some Sequence<ClarifierContext>) -> [ClarifierQuestion] {
        let wanted = Set(contexts)
        return ClarifierContext.allCases.filter(wanted.contains).map(question(for:))
    }
}

// MARK: - Sheet

struct PlateClarifierSheet: View {
    /// How long each question waits before it is skipped.
    static let questionWindow: Duration = .seconds(2)

    let questions: [ClarifierQuestion]
    let onComplete: (PlateClarification) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @State private var index = 0
    @State private var result = PlateClarification()
    @State private var questionStart = Date.now
    /// Per photo. Always starts off, whatever was chosen last time.
    @State private var cloudAssistOn = false
    @State private var showingConsent = false
    @State private var finished = false

    init(contexts: some Sequence<ClarifierContext>, onComplete: @escaping (PlateClarification) -> Void) {
        self.questions = ClarifierCatalog.questions(for: contexts)
        self.onComplete = onComplete
    }

    private var current: ClarifierQuestion? {
        questions.indices.contains(index) ? questions[index] : nil
    }

    /// The timer stops while the consent prompt is up and whenever VoiceOver is
    /// running (a 2-second limit is unusable with a screen reader).
    private var autoAdvances: Bool { !voiceOverEnabled && !showingConsent }

    var body: some View {
        VStack(spacing: 18) {
            if let question = current {
                questionView(question)
            } else {
                HStack {
                    Label("All set", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Done") { finish() }
                        .buttonStyle(.borderedProminent)
                }
            }
            Divider().overlay(Color.white.opacity(0.15))
            cloudAssistToggle
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .presentationDetents([.height(300)])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(showingConsent)
        .task(id: TimerKey(index: index, running: autoAdvances)) {
            // One window per question, then one more on the "All set" step so the
            // user can still turn on the cloud toggle before the sheet closes.
            guard autoAdvances, !finished else { return }
            questionStart = .now
            do { try await Task.sleep(for: Self.questionWindow) } catch { return }
            if current != nil { skipCurrent() } else { finish() }
        }
        .alert(CloudVisionConsent.promptTitle, isPresented: $showingConsent) {
            Button(CloudVisionConsent.denyButton, role: .cancel) { cloudAssistOn = false }
            Button(CloudVisionConsent.allowButton) {
                CloudVisionConsent.recordGrant()
                cloudAssistOn = true
            }
        } message: {
            Text(CloudVisionConsent.promptMessage)
        }
    }

    private func questionView(_ question: ClarifierQuestion) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text(question.prompt).font(.headline)
                Spacer()
                if questions.count > 1 {
                    Text("\(index + 1)/\(questions.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                ForEach(question.options) { option in
                    Button {
                        answer(option, for: question)
                    } label: {
                        Text(option.label)
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                }
            }
            if autoAdvances {
                ProgressView(
                    timerInterval: questionStart...questionStart.addingTimeInterval(2),
                    countsDown: true,
                    label: { EmptyView() },
                    currentValueLabel: { EmptyView() }
                )
                .tint(.secondary)
                .accessibilityHidden(true)
            } else {
                Button("Skip") { skipCurrent() }
                    .font(.footnote)
            }
        }
        .id(question.id)
        .transition(.push(from: .trailing))
    }

    private var cloudAssistToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(CloudVisionConsent.toggleLabel, isOn: Binding(
                get: { cloudAssistOn },
                set: { wantsOn in
                    if !wantsOn {
                        cloudAssistOn = false
                    } else if CloudVisionConsent.isGranted() {
                        cloudAssistOn = true
                    } else {
                        // Leave it off until the user taps Allow.
                        showingConsent = true
                    }
                }
            ))
            .font(.footnote)
            Text(cloudAssistOn
                 ? "Not connected in this build. Nothing will be sent."
                 : "Off: the photo stays on this iPhone.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Flow

    private func answer(_ option: ClarifierOption, for question: ClarifierQuestion) {
        result.answers[question.context] = option
        result.skipped.remove(question.context)
        advance()
    }

    private func skipCurrent() {
        guard let question = current else { return }
        result.skipped.insert(question.context)
        advance()
    }

    private func advance() {
        withAnimation(.snappy) { index = min(index + 1, questions.count) }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        result.cloudAssistRequested = cloudAssistOn && CloudVisionConsent.isGranted()
        onComplete(result)
        dismiss()
    }

    private struct TimerKey: Hashable {
        let index: Int
        let running: Bool
    }
}

#Preview {
    Color.black.sheet(isPresented: .constant(true)) {
        PlateClarifierSheet(contexts: [.bacon, .egg, .weightBasis]) { _ in }
    }
}
