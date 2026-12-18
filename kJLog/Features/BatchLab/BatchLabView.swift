//
//  BatchLabView.swift
//  kJLog — Features/BatchLab (@agent-ui)
//
//  Raw-to-cooked calculator and scoop logger. All maths goes through
//  `BatchMathService`; its thrown errors are shown inline, never turned into 0.
//

import SwiftUI
import SwiftData

// MARK: - Calculator logic (pure)

nonisolated enum BatchCalculatorField: Hashable, Sendable {
    case rawWeight, energyDensity, cookedWeight
}

nonisolated struct BatchCalculatorResult: Equatable, Sendable {
    var totalKJ: Double?
    var kJPer100gCooked: Double?
    var errors: [BatchCalculatorField: String] = [:]

    var isComplete: Bool { kJPer100gCooked != nil && errors.isEmpty }
}

nonisolated enum BatchCalculator {
    static let notANumber = "Enter a number."

    /// Validates whatever has been typed so far. Each field entered is checked by
    /// `BatchMathService` as soon as it has a value, so an error shows on the
    /// field it belongs to without waiting for the other two.
    static func evaluate(
        rawWeight: NumberInput.Parsed,
        kJPer100gRaw: NumberInput.Parsed,
        cookedWeight: NumberInput.Parsed
    ) -> BatchCalculatorResult {
        var result = BatchCalculatorResult()

        if rawWeight == .invalid { result.errors[.rawWeight] = notANumber }
        if kJPer100gRaw == .invalid { result.errors[.energyDensity] = notANumber }
        if cookedWeight == .invalid { result.errors[.cookedWeight] = notANumber }

        func record(_ error: any Error) {
            let field: BatchCalculatorField
            switch error as? BatchMathError {
            case .invalidRawWeight?: field = .rawWeight
            case .invalidCookedWeight?: field = .cookedWeight
            default: field = .energyDensity
            }
            result.errors[field] = error.localizedDescription
        }

        // Step 1: total energy (needs raw weight and density). Fields entered on
        // their own are checked with a neutral partner value (0 kJ/100 g is
        // valid; 100 g is a valid raw weight).
        switch (rawWeight.value, kJPer100gRaw.value) {
        case let (raw?, density?):
            do { result.totalKJ = try BatchMathService.totalKJ(rawWeightGrams: raw, kJPer100gRaw: density) }
            catch { record(error) }
        case let (raw?, nil):
            do { _ = try BatchMathService.totalKJ(rawWeightGrams: raw, kJPer100gRaw: 0) }
            catch { record(error) }
        case let (nil, density?):
            do { _ = try BatchMathService.totalKJ(rawWeightGrams: 100, kJPer100gRaw: density) }
            catch { record(error) }
        case (nil, nil):
            break
        }

        // Step 2: cooked density.
        if let cooked = cookedWeight.value {
            do {
                let perGram = try BatchMathService.kJPerCookedGram(
                    totalKJ: result.totalKJ ?? 0,
                    cookedWeightGrams: cooked
                )
                if result.totalKJ != nil {
                    let per100 = perGram * 100
                    if per100.isFinite {
                        result.kJPer100gCooked = per100
                    } else {
                        result.errors[.cookedWeight] = BatchMathError.invalidCookedWeight.localizedDescription
                    }
                }
            } catch {
                record(error)
            }
        }

        if !result.errors.isEmpty { result.kJPer100gCooked = nil }
        return result
    }
}

nonisolated extension BatchMathError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidRawWeight:
            "Raw weight must be more than 0 g."
        case .invalidEnergyDensity:
            "kJ per 100 g must be 0 or more."
        case .invalidCookedWeight:
            "Cooked weight must be more than 0 g."
        case .invalidPortion:
            "The portion must be 0 g or more."
        case .insufficientRemaining(let available):
            "Only \(available.formatted(.number.precision(.fractionLength(0...1)))) g left in this batch."
        }
    }
}

// MARK: - View

struct BatchLabView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale

    @Query(
        filter: #Predicate<BatchCook> { $0.remainingCookedGrams > 0 },
        sort: \BatchCook.createdAt,
        order: .reverse
    )
    private var activeBatches: [BatchCook]

    @State private var batchName = ""
    @State private var rawWeightText = ""
    @State private var kJPer100gRawText = ""
    @State private var cookedWeightText = ""
    @State private var saveError: String?

    @State private var selectedBatchID: UUID?
    @State private var scoopGrams: Double = 0
    @State private var scoopError: String?
    @State private var lastLogged: String?
    @State private var logHaptic = 0

    @FocusState private var focusedField: BatchLabInputField?

    private var calculation: BatchCalculatorResult {
        BatchCalculator.evaluate(
            rawWeight: NumberInput.parse(rawWeightText, locale: locale),
            kJPer100gRaw: NumberInput.parse(kJPer100gRawText, locale: locale),
            cookedWeight: NumberInput.parse(cookedWeightText, locale: locale)
        )
    }

    private var selectedBatch: BatchCook? {
        activeBatches.first { $0.id == selectedBatchID } ?? activeBatches.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    calculatorSection
                    scoopSection
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Batch Lab")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact(weight: .light), trigger: logHaptic)
        .onChange(of: selectedBatch?.id) { _, _ in
            scoopGrams = 0
            scoopError = nil
        }
    }

    // MARK: Calculator

    private var calculatorSection: some View {
        let result = calculation
        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "New batch", systemImage: "flask")

            TextField("Batch name (optional)", text: $batchName)
                .focused($focusedField, equals: .name)
                .submitLabel(.next)
                .onSubmit { focusedField = .raw }
                .fieldBackground(isInvalid: false)

            CalculatorField(
                title: "Raw Weight (g)",
                placeholder: "e.g. 1000",
                text: $rawWeightText,
                error: result.errors[.rawWeight],
                focus: $focusedField,
                field: .raw
            )

            CalculatorField(
                title: "Raw kJ/100g",
                placeholder: "From the packet",
                text: $kJPer100gRawText,
                error: result.errors[.energyDensity],
                focus: $focusedField,
                field: .density
            )

            CalculatorField(
                title: "Cooked Weight (g)",
                placeholder: "Weigh after cooking",
                text: $cookedWeightText,
                error: result.errors[.cookedWeight],
                focus: $focusedField,
                field: .cooked
            )

            DensityReadout(result: result, rawWeight: NumberInput.parse(rawWeightText, locale: locale).value)

            Button(action: saveBatch) {
                Label("Save Batch", systemImage: "tray.and.arrow.down.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.mint)
            .controlSize(.large)
            .disabled(!result.isComplete)

            if let saveError {
                Text(saveError).font(.caption).foregroundStyle(.red)
            }
        }
    }

    // MARK: Scoop

    @ViewBuilder
    private var scoopSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "Scoop Portion", systemImage: "scalemass")

            if activeBatches.isEmpty {
                Text("Save a batch above to start scooping portions from it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                batchPicker
                if let batch = selectedBatch {
                    ScoopCard(
                        batch: batch,
                        grams: $scoopGrams,
                        error: scoopError,
                        lastLogged: lastLogged,
                        onLog: { log(scoopGrams, from: batch) }
                    )
                }
            }
        }
    }

    private var batchPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(activeBatches) { batch in
                    let isSelected = batch.id == selectedBatch?.id
                    Button {
                        selectedBatchID = batch.id
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                if batch.isOverrideLocked {
                                    Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.yellow)
                                }
                                Text(batch.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            Text(LedgerFormat.grams(batch.remainingCookedGrams, locale: locale) + " left")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? Color.mint.opacity(0.22) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Actions

    private func saveBatch() {
        let result = calculation
        guard result.isComplete,
              let raw = NumberInput.parse(rawWeightText, locale: locale).value,
              let density = NumberInput.parse(kJPer100gRawText, locale: locale).value,
              let cooked = NumberInput.parse(cookedWeightText, locale: locale).value
        else { return }

        let trimmed = batchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Batch · " + LedgerFormat.day(.now, locale: locale) : trimmed
        let batch = BatchCook(name: name, rawWeightGrams: raw, kJPer100gRaw: density, cookedWeightGrams: cooked)

        do {
            modelContext.insert(batch)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            saveError = error.localizedDescription
            return
        }

        saveError = nil
        batchName = ""
        rawWeightText = ""
        kJPer100gRawText = ""
        cookedWeightText = ""
        focusedField = nil
        selectedBatchID = batch.id
        scoopGrams = 0
    }

    private func log(_ grams: Double, from batch: BatchCook) {
        do {
            let meal = try LedgerActions.logScoop(grams, from: batch, in: modelContext)
            try modelContext.save()
            lastLogged = "Logged " + LedgerFormat.grams(grams, locale: locale)
                + " · " + LedgerFormat.kJ(meal.kJ, locale: locale)
            scoopError = nil
            scoopGrams = 0
            logHaptic += 1
        } catch {
            modelContext.rollback()
            scoopError = error.localizedDescription
        }
    }
}

// MARK: - Pieces

private enum BatchLabInputField: Hashable { case name, raw, density, cooked }

private struct SectionTitle: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.title3.weight(.bold))
    }
}

private struct CalculatorField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let error: String?
    let focus: FocusState<BatchLabInputField?>.Binding
    let field: BatchLabInputField

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .keyboardType(.decimalPad)
                .focused(focus, equals: field)
                .font(.title3.monospacedDigit())
                .fieldBackground(isInvalid: error != nil)
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: error)
    }
}

private struct DensityReadout: View {
    let result: BatchCalculatorResult
    let rawWeight: Double?

    @Environment(\.locale) private var locale

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Cooked density")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let per100 = result.kJPer100gCooked {
                    Text(LedgerFormat.kJ(per100, locale: locale) + " / 100 g")
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: per100))
                        .foregroundStyle(.mint)
                } else {
                    Text(result.errors.isEmpty ? "Fill in all three fields" : "Fix the fields above")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if let total = result.totalKJ, result.errors.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Batch total")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(LedgerFormat.kJ(total, locale: locale))
                        .font(.headline)
                        .monospacedDigit()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.snappy, value: result)
    }
}

private struct ScoopCard: View {
    let batch: BatchCook
    @Binding var grams: Double
    let error: String?
    let lastLogged: String?
    let onLog: () -> Void

    @Environment(\.locale) private var locale

    private var remaining: Double { max(0, batch.remainingCookedGrams) }

    /// Whole grams while dragging; the far end snaps to the exact remainder so
    /// the last scoop can empty the batch.
    private var sliderGrams: Binding<Double> {
        Binding(
            get: { min(grams, remaining) },
            set: { newValue in grams = newValue >= remaining ? remaining : newValue.rounded() }
        )
    }

    /// Live preview from the batch's stored figures. Throws are shown, not hidden.
    private var preview: Result<Double, any Error> {
        Result {
            try BatchMathService.portionKJ(
                rawWeightGrams: batch.rawWeightGrams,
                kJPer100gRaw: batch.kJPer100gRaw,
                cookedWeightGrams: batch.cookedWeightGrams,
                portionGrams: min(grams, remaining)
            )
        }
    }

    private var per100Cooked: Double? {
        guard let total = try? BatchMathService.totalKJ(rawWeightGrams: batch.rawWeightGrams, kJPer100gRaw: batch.kJPer100gRaw),
              let perGram = try? BatchMathService.kJPerCookedGram(totalKJ: total, cookedWeightGrams: batch.cookedWeightGrams)
        else { return nil }
        return perGram * 100
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(batch.name).font(.headline)
                Spacer()
                Text(
                    LedgerFormat.grams(remaining, locale: locale)
                        + " of "
                        + LedgerFormat.grams(batch.cookedWeightGrams, locale: locale)
                        + " left"
                )
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            if let per100Cooked {
                Text(LedgerFormat.kJ(per100Cooked, locale: locale) + " / 100 g cooked")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline) {
                switch preview {
                case .success(let kJ):
                    Text(LedgerFormat.kJ(kJ, locale: locale))
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: kJ))
                case .failure(let failure):
                    Label(failure.localizedDescription, systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                Spacer()
                Text(LedgerFormat.grams(min(grams, remaining), locale: locale))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.mint)
            }

            Slider(value: sliderGrams, in: 0...remaining) {
                Text("Portion grams")
            } minimumValueLabel: {
                Text("0 g").font(.caption2).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(LedgerFormat.grams(remaining, locale: locale))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .tint(.mint)

            HStack(spacing: 8) {
                ForEach([-10.0, -1.0, 1.0, 10.0], id: \.self) { delta in
                    Button(delta > 0 ? "+\(Int(delta)) g" : "−\(Int(-delta)) g") {
                        grams = min(remaining, max(0, min(grams, remaining) + delta))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .monospacedDigit()
                }
                Spacer()
                Button("All") { grams = remaining }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Button(action: onLog) {
                Label("Log Scoop", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.mint)
            .controlSize(.large)
            .disabled(grams <= 0 || (try? preview.get()) == nil)

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let lastLogged {
                Label(lastLogged, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private extension View {
    func fieldBackground(isInvalid: Bool) -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isInvalid ? Color.red.opacity(0.8) : Color.clear, lineWidth: 1)
            }
    }
}

#if DEBUG
#Preview("Batch Lab") {
    BatchLabView()
        .modelContainer(PreviewSampleData.makeContainer())
}

#Preview("Batch Lab — no batches") {
    BatchLabView()
        .modelContainer(PreviewSampleData.makeContainer(meals: false, batches: false))
}
#endif
