//
//  MealOverrideSheet.swift
//  kJLog — Features/Ledger (@agent-ui)
//
//  Snap a meal straight to a flat total (e.g. an estimate → 3,000 kJ) and lock
//  it. A locked total is the source of truth and is never recomputed.
//

import SwiftUI
import SwiftData

struct MealOverrideSheet: View {
    let meal: MealEntry

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale

    @State private var targetKJ: Double
    @State private var sliderMax: Double
    @State private var exactText = ""
    @State private var errorMessage: String?
    @State private var snapHaptic = 0

    static let step: Double = 50
    static let snapPoints: [Double] = [500, 1_000, 1_500, 2_000, 2_500, 3_000, 4_000, 5_000]

    init(meal: MealEntry) {
        self.meal = meal
        let current = meal.kJ.isFinite ? max(0, meal.kJ) : 0
        _targetKJ = State(initialValue: current)
        _sliderMax = State(initialValue: Self.sliderMax(covering: current))
    }

    /// At least 6,000 kJ, and always room above the current value, rounded up to 1,000.
    private static func sliderMax(covering value: Double) -> Double {
        max(6_000, ((value * 1.25) / 1_000).rounded(.up) * 1_000)
    }

    private var exactParsed: NumberInput.Parsed { NumberInput.parse(exactText, locale: locale) }
    private var exactValue: Double? {
        guard let v = exactParsed.value, v >= 0 else { return nil }
        return v
    }
    private var isUnchanged: Bool {
        meal.isOverrideLocked && BatchMathService.displayKJ(targetKJ) == BatchMathService.displayKJ(meal.kJ)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    header
                    bigValue
                    controls
                    snapGrid
                    exactEntry
                    actions
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Lock Total")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .sensoryFeedback(.selection, trigger: snapHaptic)
    }

    // MARK: Sections

    private var header: some View {
        VStack(spacing: 4) {
            Text(meal.name)
                .font(.headline)
                .multilineTextAlignment(.center)
            HStack(spacing: 4) {
                if meal.isOverrideLocked {
                    Image(systemName: "lock.fill").foregroundStyle(.yellow)
                }
                Text("Now " + LedgerFormat.kJ(meal.kJ, locale: locale))
                    .monospacedDigit()
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private var bigValue: some View {
        Text(LedgerFormat.kJ(targetKJ, locale: locale))
            .font(.system(size: 52, weight: .bold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText(value: targetKJ))
            .animation(.snappy, value: targetKJ)
            .minimumScaleFactor(0.5)
            .lineLimit(1)
            .accessibilityLabel("Locked total")
            .accessibilityValue(LedgerFormat.kJ(targetKJ, locale: locale))
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Slider(value: $targetKJ, in: 0...sliderMax, step: Self.step) {
                Text("Locked total")
            } minimumValueLabel: {
                Text("0").font(.caption2).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(LedgerFormat.number(sliderMax, locale: locale))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .tint(.yellow)

            Stepper(value: $targetKJ, in: 0...sliderMax, step: Self.step) {
                Text("Fine-tune ±\(LedgerFormat.kJ(Self.step, locale: locale))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var snapGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(Self.snapPoints, id: \.self) { point in
                let isSelected = BatchMathService.displayKJ(point) == BatchMathService.displayKJ(targetKJ)
                Button {
                    targetKJ = point
                    snapHaptic += 1
                } label: {
                    Text(LedgerFormat.number(point, locale: locale))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? Color.yellow.opacity(0.25) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .foregroundStyle(isSelected ? Color.yellow : Color.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LedgerFormat.kJ(point, locale: locale))
            }
        }
    }

    private var exactEntry: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("Exact kJ", text: $exactText)
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                Button("Set") {
                    guard let exactValue else { return }
                    sliderMax = max(sliderMax, Self.sliderMax(covering: exactValue))
                    targetKJ = exactValue
                    exactText = ""
                    snapHaptic += 1
                }
                .buttonStyle(.bordered)
                .disabled(exactValue == nil)
            }
            if exactParsed == .invalid || (exactParsed.value.map { $0 < 0 } ?? false) {
                Text("Enter a number of 0 or more.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button(action: lock) {
                Label("Lock at " + LedgerFormat.kJ(targetKJ, locale: locale), systemImage: "lock.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .foregroundStyle(.black)
            .controlSize(.large)
            .disabled(isUnchanged)

            if meal.isOverrideLocked {
                Button("Remove Lock", systemImage: "lock.open", role: .destructive, action: unlock)
                    .font(.subheadline)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Text("A locked total is the source of truth: batch maths and modifiers won't recompute it. Removing the lock keeps the current total.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Actions

    private func lock() {
        do {
            try LedgerActions.lockOverride(meal, totalKJ: targetKJ)
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
        }
    }

    private func unlock() {
        do {
            LedgerActions.unlockOverride(meal)
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
        }
    }
}

#if DEBUG
#Preview("Override sheet") {
    let container = PreviewSampleData.makeContainer()
    let meal = (try? container.mainContext.fetch(FetchDescriptor<MealEntry>()))?.first
        ?? MealEntry(name: "Takeaway estimate", kJ: 2_870)
    MealOverrideSheet(meal: meal)
        .modelContainer(container)
}
#endif
