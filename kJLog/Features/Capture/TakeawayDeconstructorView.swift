import SwiftUI
import SwiftData

/// A fast sheet for logging a takeaway: pick a base item, toggle what was left off or
/// added, watch the total update, then Log.
///
/// No network. Values come from the user, are stored as a per-unit `StaplePreset`
/// (see `TakeawayTemplates`) and are logged as a `MealEntry` whose `modifierTags`
/// keep the chip order.
struct TakeawayDeconstructorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    /// False when shown as a tab root, where there is nothing to cancel back to.
    @Environment(\.isPresented) private var isPresented
    @Environment(\.locale) private var locale

    @Query private var presets: [StaplePreset]

    @State private var selectedID: UUID = TakeawayTemplates.all[0].id
    @State private var selection = TakeawaySelection()
    @State private var editing: TakeawayTemplate?
    @State private var saveError: String?

    /// Called after the entry is saved.
    var onLogged: (MealEntry) -> Void = { _ in }

    // MARK: Derived

    private var templates: [TakeawayTemplate] {
        let stored = Dictionary(
            presets.filter { $0.category == TakeawayTemplates.presetCategory }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return TakeawayTemplates.all.map { TakeawayTemplates.merged($0, with: stored[$0.id]) }
    }

    private var template: TakeawayTemplate {
        templates.first { $0.id == selectedID } ?? templates[0]
    }

    private var outcome: Result<TakeawayResult, TakeawayMathError> {
        do { return .success(try TakeawayMath.result(for: template, selection: selection)) }
        catch let error as TakeawayMathError { return .failure(error) }
        catch { return .failure(.invalidDefaultKJ) }
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    templatePicker
                    totalCard
                    chipGrid
                }
                .padding()
            }
            .background(Color.black)
            .safeAreaInset(edge: .bottom) { logBar }
            .navigationTitle("Takeaway")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isPresented {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit kJ") { editing = template }
                }
            }
            .sheet(item: $editing) { draft in
                TakeawayTemplateEditor(template: draft) { saved in save(saved) }
            }
            .alert("Couldn't save", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private var templatePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(templates) { item in
                    let isSelected = item.id == selectedID
                    Button {
                        selectedID = item.id
                        selection = TakeawaySelection()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: item.symbolName).font(.title3)
                            Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(item.defaultKJ.map { BatchMathService.formattedKJ($0, locale: locale) } ?? "Set kJ")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(item.defaultKJ == nil ? .orange : .secondary)
                        }
                        .frame(width: 128, alignment: .leading)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(isSelected ? Color.accentColor.opacity(0.25) : Color.white.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var totalCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch outcome {
            case .success(let result):
                Text(BatchMathService.formattedKJ(result.totalKJ, locale: locale))
                    .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: result.totalKJ))
                    .animation(.snappy, value: result.totalKJ)
                if !result.appliedTags.isEmpty {
                    Text("Base \(BatchMathService.formattedKJ(result.defaultKJ, locale: locale))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            case .failure(let error):
                Text("— kJ")
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                Label(error.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                if error == .missingDefaultKJ {
                    Button("Enter kJ") { editing = template }
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }

    private var chipGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            ForEach(template.chips) { chip in
                ModifierChipButton(
                    chip: chip,
                    isOn: selection.isApplied(chip.key),
                    locale: locale
                ) {
                    if chip.needsValue {
                        // A chip without a value can't be applied. Open the editor instead.
                        editing = template
                    } else {
                        selection = selection.toggling(chip.key)
                    }
                }
            }
        }
    }

    private var logBar: some View {
        Button {
            log()
        } label: {
            Text("Log")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .disabled((try? outcome.get()) == nil)
        .padding()
        .background(.ultraThinMaterial)
    }

    // MARK: Actions

    private func log() {
        guard case .success(let result) = outcome else { return }
        let entry = MealEntry(
            name: template.name,
            kJ: result.totalKJ,
            modifierTags: result.appliedTags,
            sourceType: .takeaway
        )
        modelContext.insert(entry)
        do {
            try modelContext.save()
            // Clear the chips so a tab-root instance is ready for the next order.
            selection = TakeawaySelection()
            onLogged(entry)
            if isPresented { dismiss() }
        } catch {
            modelContext.delete(entry)
            saveError = error.localizedDescription
        }
    }

    private func save(_ edited: TakeawayTemplate) {
        if let existing = presets.first(where: { $0.id == edited.id }) {
            TakeawayTemplates.apply(edited, to: existing)
        } else {
            modelContext.insert(TakeawayTemplates.makePreset(for: edited))
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            saveError = error.localizedDescription
        }
        // Drop toggles for chips that no longer have a value.
        let valued = Set(edited.chips.filter { !$0.needsValue }.map(\.key))
        selection = TakeawaySelection(appliedKeys: selection.appliedKeys.intersection(valued))
    }
}

// MARK: - Chip button

private struct ModifierChipButton: View {
    let chip: ModifierChip
    let isOn: Bool
    let locale: Locale
    let action: () -> Void

    private var tint: Color { chip.direction == .deduction ? .green : .orange }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chip.label).font(.subheadline.weight(.semibold))
                Text(deltaText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(chip.needsValue ? .orange : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Capsule().fill(isOn ? tint.opacity(0.3) : Color.white.opacity(0.06)))
            .overlay(Capsule().strokeBorder(isOn ? tint : Color.white.opacity(0.15), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint(chip.needsValue ? "Opens the editor to enter this modifier's kJ" : "")
    }

    private var deltaText: String {
        guard let tag = chip.tag else { return "Set kJ" }
        let magnitude = BatchMathService.formattedKJ(abs(tag.kJDelta), locale: locale)
        return "\(chip.direction.symbol)\(magnitude)"
    }
}

// MARK: - Editor

/// Edits a template's base kJ and each chip's kJ. Fields left blank stay unset.
private struct TakeawayTemplateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    let template: TakeawayTemplate
    let onSave: (TakeawayTemplate) -> Void

    @State private var baseText = ""
    @State private var chipTexts: [String: String] = [:]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    kJField("Base kJ", text: $baseText)
                } header: {
                    Text(template.name)
                } footer: {
                    Text("Use the kJ on the menu board or the chain's nutrition panel for the item as ordered.")
                }
                Section {
                    ForEach(template.chips) { chip in
                        kJField(chip.label, text: Binding(
                            get: { chipTexts[chip.key, default: ""] },
                            set: { chipTexts[chip.key] = $0 }
                        ))
                    }
                } header: {
                    Text("Modifiers")
                } footer: {
                    Text("Enter each amount as a positive number. “-” chips subtract it and “+” chips add it.")
                }
            }
            .navigationTitle("Edit kJ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(edited)
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
            .onAppear(perform: load)
        }
        .preferredColorScheme(.dark)
    }

    private func kJField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("kJ", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 120)
                .foregroundStyle(parse(text.wrappedValue) == .invalid ? .red : .primary)
            Text("kJ").foregroundStyle(.secondary)
        }
    }

    // MARK: Parsing

    private enum Parsed: Equatable { case empty, value(Double), invalid }

    private func parse(_ text: String) -> Parsed {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .empty }
        guard let value = try? Double(trimmed, format: .number.locale(locale)),
              value.isFinite, value >= 0 else { return .invalid }
        return .value(value)
    }

    private var isValid: Bool {
        parse(baseText) != .invalid && chipTexts.values.allSatisfy { parse($0) != .invalid }
    }

    private var edited: TakeawayTemplate {
        var result = template
        if case .value(let v) = parse(baseText) { result.defaultKJ = v } else { result.defaultKJ = nil }
        result.chips = template.chips.map { chip in
            var chip = chip
            if case .value(let v) = parse(chipTexts[chip.key, default: ""]) { chip.kJMagnitude = v } else { chip.kJMagnitude = nil }
            return chip
        }
        return result
    }

    private func load() {
        let format = FloatingPointFormatStyle<Double>.number.locale(locale).grouping(.never)
        baseText = template.defaultKJ.map { $0.formatted(format) } ?? ""
        for chip in template.chips {
            chipTexts[chip.key] = chip.kJMagnitude.map { $0.formatted(format) } ?? ""
        }
    }
}

#Preview {
    TakeawayDeconstructorView()
        .modelContainer(for: [MealEntry.self, BatchCook.self, StaplePreset.self], inMemory: true)
}
