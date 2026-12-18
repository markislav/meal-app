//
//  LedgerView.swift
//  kJLog — Features/Ledger (@agent-ui)
//
//  Home dashboard: dual progress rings, the 1-tap staple carousel pinned under
//  them, and today's chronological meal feed. Dark mode, kilojoules only.
//  "Today" is the Australia/Sydney ledger day from `LedgerCalendar.sydney`.
//

import SwiftUI
import SwiftData

struct LedgerView: View {
    let health: any HealthDataProviding

    @Environment(\.scenePhase) private var scenePhase
    @State private var day = LedgerCalendar.sydney.dayInterval(containing: .now)
    @State private var showingClarifier = false

    var body: some View {
        // Default staples are seeded once per launch in kJLogApp, not here.
        NavigationStack {
            LedgerDayView(day: day, health: health)
                // A new ledger day rebuilds the feed's @Query with the new bounds.
                .id(day.start)
                .navigationTitle("Ledger")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.black, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingClarifier = true
                        } label: {
                            Label("Plate Clarifier", systemImage: "camera")
                        }
                    }
                }
        }
        .preferredColorScheme(.dark)
        // Test entry point until live camera capture is wired: shows every
        // clarifier question. The answers are not logged yet.
        .sheet(isPresented: $showingClarifier) {
            PlateClarifierSheet(contexts: ClarifierContext.allCases) { _ in }
        }
        .task(id: day.end) {
            // Roll over at Sydney midnight even if the app stays open.
            let wait = day.end.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            rollDayIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            rollDayIfNeeded()
            Task { await health.refreshTodayMetrics() }
        }
    }

    private func rollDayIfNeeded() {
        let current = LedgerCalendar.sydney.dayInterval(containing: .now)
        if current.start != day.start { day = current }
    }
}

// MARK: - Day content

private struct LedgerDayView: View {
    let day: DateInterval
    let health: any HealthDataProviding

    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale

    @Query private var meals: [MealEntry]
    @Query(sort: \StaplePreset.name) private var staples: [StaplePreset]

    @AppStorage(LedgerTargets.intakeBudgetKey) private var intakeBudgetKJ = LedgerTargets.defaultIntakeBudgetKJ
    @AppStorage(LedgerTargets.activeBurnGoalKey) private var activeBurnGoalKJ = LedgerTargets.defaultActiveBurnGoalKJ
    @AppStorage(LedgerTargets.stepGoalKey) private var stepGoal = LedgerTargets.defaultStepGoal

    @State private var specPromptStaple: StaplePreset?
    @State private var overrideMeal: MealEntry?
    @State private var addItemMealID: UUID?
    @State private var errorMessage: String?
    @State private var logHaptic = 0

    init(day: DateInterval, health: any HealthDataProviding) {
        self.day = day
        self.health = health
        let start = day.start
        let end = day.end
        // Half-open [start, end), matching LedgerCalendar.
        _meals = Query(
            filter: #Predicate<MealEntry> { $0.timestamp >= start && $0.timestamp < end },
            sort: \MealEntry.timestamp
        )
    }

    private var totalIntakeKJ: Double {
        LedgerCalendar.sydney.dailyTotals(meals)[day.start] ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            HeroHeader(
                day: day,
                intakeKJ: totalIntakeKJ,
                intakeBudgetKJ: intakeBudgetKJ,
                activeEnergyKJ: health.todayActiveEnergyKJ,
                activeBurnGoalKJ: activeBurnGoalKJ,
                steps: health.todaySteps,
                stepGoal: stepGoal,
                isAuthorized: health.isAuthorized,
                onConnectHealth: connectHealth
            )

            StapleCarousel(
                staples: staples,
                onTap: handleStapleTap,
                onLogQuantity: logStaple
            )

            if let staple = specPromptStaple {
                PacketSpecPrompt(
                    staple: staple,
                    onSave: { saveSpecAndLog(staple, kJ: $0) },
                    onCancel: { withAnimation(.snappy) { specPromptStaple = nil } }
                )
                .id(staple.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            feed
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.snappy, value: specPromptStaple?.id)
        .sensoryFeedback(.impact(weight: .light), trigger: logHaptic)
        .sheet(item: $overrideMeal) { meal in
            MealOverrideSheet(meal: meal)
        }
        .alert(
            "Couldn't update the ledger",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            ),
            presenting: errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    // MARK: Feed

    private var feed: some View {
        List {
            Section {
                if meals.isEmpty {
                    Text("Nothing logged yet today. Tap a staple above to start.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                ForEach(meals) { meal in
                    MealCard(
                        meal: meal,
                        isAddingItem: addItemMealID == meal.id,
                        onEditTotal: { overrideMeal = meal },
                        onToggleAddItem: { toggleAddItem(for: meal) },
                        onAddItem: { label, kJ in addItem(label: label, kJ: kJ, to: meal) }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            delete(meal)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            duplicate(meal)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        .tint(.indigo)
                    }
                }
            } header: {
                HStack {
                    Text("Today's meals")
                    Spacer()
                    Text(meals.count == 1 ? "1 item" : "\(meals.count) items")
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await health.refreshTodayMetrics() }
    }

    // MARK: Actions

    private func handleStapleTap(_ staple: StaplePreset) {
        if staple.requiresPacketSpec {
            specPromptStaple = staple
        } else {
            logStaple(staple, quantity: staple.oneTapQuantity)
        }
    }

    private func logStaple(_ staple: StaplePreset, quantity: Double) {
        if perform({ try LedgerActions.logStaple(staple, quantity: quantity, in: modelContext) }) {
            logHaptic += 1
        }
    }

    private func saveSpecAndLog(_ staple: StaplePreset, kJ: Double) {
        let logged = perform {
            try LedgerActions.applyPacketSpec(kJ, to: staple)
            try LedgerActions.logStaple(staple, quantity: staple.oneTapQuantity, in: modelContext)
        }
        if logged {
            logHaptic += 1
            specPromptStaple = nil
        }
    }

    private func duplicate(_ meal: MealEntry) {
        if perform({ try LedgerActions.duplicate(meal, in: modelContext) }) {
            logHaptic += 1
        }
    }

    private func delete(_ meal: MealEntry) {
        if addItemMealID == meal.id { addItemMealID = nil }
        perform { LedgerActions.delete(meal, in: modelContext) }
    }

    private func toggleAddItem(for meal: MealEntry) {
        withAnimation(.snappy) {
            addItemMealID = addItemMealID == meal.id ? nil : meal.id
        }
    }

    /// Returns the error message to show inline, or nil on success.
    private func addItem(label: String, kJ: Double, to meal: MealEntry) -> String? {
        do {
            try LedgerActions.addItem(label: label, kJ: kJ, to: meal)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            return error.localizedDescription
        }
        logHaptic += 1
        withAnimation(.snappy) { addItemMealID = nil }
        return nil
    }

    private func connectHealth() {
        Task {
            do {
                try await health.requestAuthorization()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Runs a write and saves. On failure the context is rolled back and the
    /// error is shown; returns whether it succeeded.
    @discardableResult
    private func perform(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            try modelContext.save()
            return true
        } catch {
            modelContext.rollback()
            errorMessage = error.localizedDescription
            return false
        }
    }
}

// MARK: - Hero header

private struct HeroHeader: View {
    let day: DateInterval
    let intakeKJ: Double
    let intakeBudgetKJ: Double
    let activeEnergyKJ: Double
    let activeBurnGoalKJ: Double
    let steps: Int
    let stepGoal: Int
    let isAuthorized: Bool
    let onConnectHealth: () -> Void

    @Environment(\.locale) private var locale

    private var remainingKJ: Double { intakeBudgetKJ - intakeKJ }
    private var isOverBudget: Bool { BatchMathService.displayKJ(remainingKJ) < 0 }
    private var intakeProgress: Double { LedgerTargets.progress(intakeKJ, of: intakeBudgetKJ) }
    private var burnProgress: Double { LedgerTargets.progress(activeEnergyKJ, of: activeBurnGoalKJ) }
    private var showsNoDataHint: Bool { isAuthorized && activeEnergyKJ == 0 && steps == 0 }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(LedgerFormat.day(day.start, locale: locale))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !isAuthorized {
                    Button("Connect Apple Health", systemImage: "heart.fill", action: onConnectHealth)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(.pink)
                        .controlSize(.small)
                }
            }

            HStack(alignment: .top, spacing: 16) {
                intakeColumn
                burnColumn
            }

            if showsNoDataHint {
                Label("No data yet — check Apple Health permissions if needed", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var intakeColumn: some View {
        VStack(spacing: 10) {
            ProgressRing(progress: intakeProgress, tint: isOverBudget ? .orange : .mint) {
                RingCenter(
                    value: LedgerFormat.kJ(intakeKJ, locale: locale),
                    caption: "of " + LedgerFormat.kJ(intakeBudgetKJ, locale: locale)
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Intake")
            .accessibilityValue(
                "\(LedgerFormat.kJ(intakeKJ, locale: locale)) of \(LedgerFormat.kJ(intakeBudgetKJ, locale: locale))"
            )

            Pill(
                systemImage: isOverBudget ? "exclamationmark.triangle.fill" : "fork.knife",
                text: isOverBudget
                    ? LedgerFormat.kJ(-remainingKJ, locale: locale) + " over"
                    : LedgerFormat.kJ(remainingKJ, locale: locale) + " left",
                tint: isOverBudget ? .orange : .mint
            )
        }
        .frame(maxWidth: .infinity)
    }

    private var burnColumn: some View {
        VStack(spacing: 10) {
            ProgressRing(progress: burnProgress, tint: .pink) {
                RingCenter(
                    value: LedgerFormat.kJ(activeEnergyKJ, locale: locale),
                    caption: "of " + LedgerFormat.kJ(activeBurnGoalKJ, locale: locale)
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Active burn")
            .accessibilityValue(
                "\(LedgerFormat.kJ(activeEnergyKJ, locale: locale)) of \(LedgerFormat.kJ(activeBurnGoalKJ, locale: locale))"
            )

            Pill(
                systemImage: "figure.walk",
                text: steps.formatted(.number.locale(locale))
                    + " / "
                    + stepGoal.formatted(.number.locale(locale)),
                tint: steps >= stepGoal && stepGoal > 0 ? .green : .secondary
            )
            .accessibilityLabel("Steps")
        }
        .frame(maxWidth: .infinity)
    }
}

private struct RingCenter: View {
    let value: String
    let caption: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
    }
}

/// A ring that fills to 100% and then draws a second, brighter lap for overflow.
private struct ProgressRing<Center: View>: View {
    let progress: Double
    let tint: Color
    @ViewBuilder let center: Center

    private var lineWidth: CGFloat { 12 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.16), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(progress, 1))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if progress > 1 {
                Circle()
                    .trim(from: 0, to: min(progress - 1, 1))
                    .stroke(tint.mix(with: .white, by: 0.35), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: .black.opacity(0.5), radius: 2)
            }
            center
        }
        .frame(width: 136, height: 136)
        .animation(.smooth, value: progress)
    }
}

private struct Pill: View {
    let systemImage: String
    let text: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

// MARK: - Staple carousel

private struct StapleCarousel: View {
    let staples: [StaplePreset]
    let onTap: (StaplePreset) -> Void
    let onLogQuantity: (StaplePreset, Double) -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                if staples.isEmpty {
                    Text("No staples yet")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(staples) { staple in
                    Button {
                        onTap(staple)
                    } label: {
                        StapleChip(staple: staple)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if !staple.requiresPacketSpec {
                            ForEach(staple.quickAddIncrements.filter { $0 > 0 }, id: \.self) { quantity in
                                Button("Log \(staple.quantityLabel(quantity, locale: locale))") {
                                    onLogQuantity(staple, quantity)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
    }
}

private struct StapleChip: View {
    let staple: StaplePreset

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(staple.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if staple.requiresPacketSpec {
                Label("Set packet kJ", systemImage: "square.and.pencil")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.yellow)
            } else {
                let quantity = staple.oneTapQuantity
                Text(
                    staple.quantityLabel(quantity, locale: locale)
                        + " · "
                        + LedgerFormat.kJ(staple.loggedKJ(forQuantity: quantity), locale: locale)
                )
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if staple.requiresPacketSpec {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.yellow.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHint(staple.requiresPacketSpec ? "Enter the packet's kJ first" : "Logs it now")
    }
}

// MARK: - Packet spec prompt

/// Shown instead of logging when a staple has no packet spec yet.
private struct PacketSpecPrompt: View {
    let staple: StaplePreset
    let onSave: (Double) -> Void
    let onCancel: () -> Void

    @Environment(\.locale) private var locale
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var parsed: NumberInput.Parsed { NumberInput.parse(text, locale: locale) }
    private var validValue: Double? {
        guard let v = parsed.value, v >= 0 else { return nil }
        return v
    }
    private var showsError: Bool {
        parsed == .invalid || (parsed.value.map { $0 < 0 } ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(staple.name): enter your packet's kJ")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Cancel", systemImage: "xmark", action: onCancel)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("0", text: $text)
                    .keyboardType(.decimalPad)
                    .focused($isFocused)
                    .font(.title3.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: 120)
                Text(staple.packetSpecUnitLabel)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save & Log") {
                    if let validValue { onSave(validValue) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(validValue == nil)
            }

            Text(showsError
                 ? "Enter a number of 0 or more."
                 : "From the nutrition panel. kJ Log never guesses a value.")
                .font(.caption)
                .foregroundStyle(showsError ? Color.red : Color.secondary)
        }
        .padding(14)
        .background(Color.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onAppear { isFocused = true }
    }
}

// MARK: - Meal card

private struct MealCard: View {
    let meal: MealEntry
    let isAddingItem: Bool
    let onEditTotal: () -> Void
    let onToggleAddItem: () -> Void
    /// Returns an inline error message, or nil when the item was added.
    let onAddItem: (String, Double) -> String?

    @Environment(\.locale) private var locale
    @State private var itemName = ""
    @State private var itemKJText = ""
    @State private var itemError: String?
    @FocusState private var focusedField: ItemField?

    private enum ItemField { case name, kJ }

    private var subtitle: String {
        var parts = [LedgerFormat.time(meal.timestamp, locale: locale)]
        if let grams = meal.portionGrams {
            parts.append(LedgerFormat.grams(grams, locale: locale))
        }
        if meal.batch != nil { parts.append("Batch") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onEditTotal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meal.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    if meal.isOverrideLocked {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("Locked total")
                    }
                    Text(LedgerFormat.kJ(meal.kJ, locale: locale))
                        .font(.system(.body, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityHint("Lock a total for this meal")

            if !meal.modifierTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(meal.modifierTags.enumerated()), id: \.offset) { _, tag in
                            Text("\(tag.label) \(LedgerFormat.signedKJ(tag.kJDelta, locale: locale))")
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.08), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if isAddingItem {
                addItemForm
            } else {
                Button("Add Item", systemImage: "plus", action: onToggleAddItem)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .tint(.mint)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onChange(of: isAddingItem) { _, adding in
            if adding {
                focusedField = .name
            } else {
                itemName = ""
                itemKJText = ""
                itemError = nil
            }
        }
    }

    private var addItemForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Item", text: $itemName)
                    .focused($focusedField, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .kJ }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                TextField("kJ", text: $itemKJText)
                    .keyboardType(.numbersAndPunctuation)
                    .focused($focusedField, equals: .kJ)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .frame(width: 90)
                Button("Add", action: submitItem)
                    .buttonStyle(.borderedProminent)
                    .tint(.mint)
                Button("Cancel", systemImage: "xmark", action: onToggleAddItem)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            if let itemError {
                Text(itemError)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if meal.isOverrideLocked {
                Text("Adds to the locked total.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func submitItem() {
        switch NumberInput.parse(itemKJText, locale: locale) {
        case .value(let kJ):
            itemError = onAddItem(itemName, kJ)
        case .empty, .invalid:
            itemError = LedgerActionError.invalidItemEnergy.errorDescription
        }
    }
}

// MARK: - Previews

#if DEBUG
#Preview("Ledger — mid-afternoon") {
    LedgerView(health: MockHealthKitManager.preview)
        .modelContainer(PreviewSampleData.makeContainer())
}

#Preview("Ledger — over budget, goals met") {
    LedgerView(health: MockHealthKitManager.goalsMet)
        .modelContainer(PreviewSampleData.makeContainer(overBudget: true))
}

#Preview("Ledger — empty, no Health data") {
    LedgerView(health: MockHealthKitManager(todayActiveEnergyKJ: 0, todaySteps: 0, isAuthorized: true))
        .modelContainer(PreviewSampleData.makeContainer(meals: false))
}

#Preview("Ledger — Health not connected") {
    LedgerView(health: MockHealthKitManager.unauthorized)
        .modelContainer(PreviewSampleData.makeContainer())
}
#endif
