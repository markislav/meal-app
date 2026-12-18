//
//  LedgerSupport.swift
//  kJLog — Features/Ledger (@agent-ui)
//
//  Small pure helpers shared by the Ledger and BatchLab screens: editable
//  targets, locale-aware number parsing, display formatting and the
//  StaplePreset conveniences the 1-tap carousel needs. Kilojoules only.
//

import Foundation

// MARK: - Targets

/// Daily targets. Defaults come from CLAUDE.md; a Settings screen edits them
/// through the same `@AppStorage` keys.
nonisolated enum LedgerTargets {
    static let intakeBudgetKey = "kJLog.targets.intakeBudgetKJ"
    static let activeBurnGoalKey = "kJLog.targets.activeBurnGoalKJ"
    static let stepGoalKey = "kJLog.targets.stepGoal"

    static let defaultIntakeBudgetKJ: Double = 6_000
    static let defaultActiveBurnGoalKJ: Double = 3_180
    static let defaultStepGoal: Int = 20_000

    /// value / goal for a ring. A non-positive or non-finite goal gives 0, never NaN.
    static func progress(_ value: Double, of goal: Double) -> Double {
        guard goal.isFinite, goal > 0, value.isFinite else { return 0 }
        return max(0, value / goal)
    }
}

// MARK: - Number input

/// Parses what the user typed into a number field, honouring the locale's
/// decimal separator ("1,5" in de_DE, "1.5" in en_AU).
nonisolated enum NumberInput {
    enum Parsed: Equatable, Sendable {
        case empty
        case invalid
        case value(Double)

        var value: Double? {
            if case .value(let v) = self { v } else { nil }
        }
    }

    static func parse(_ text: String, locale: Locale) -> Parsed {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if let v = try? Double(trimmed, format: .number.locale(locale)), v.isFinite {
            return .value(v)
        }
        if let v = Double(trimmed), v.isFinite {
            return .value(v)
        }
        return .invalid
    }
}

// MARK: - Formatting

nonisolated enum LedgerFormat {
    /// "1,163 kJ" — always via `BatchMathService` so rounding is half-away-from-zero.
    static func kJ(_ value: Double, locale: Locale) -> String {
        BatchMathService.formattedKJ(value, locale: locale)
    }

    /// Signed kJ for modifier chips: "+120 kJ" / "−410 kJ".
    static func signedKJ(_ value: Double, locale: Locale) -> String {
        let magnitude = kJ(abs(value), locale: locale)
        return BatchMathService.displayKJ(value) < 0 ? "−" + magnitude : "+" + magnitude
    }

    static func number(_ value: Double, locale: Locale) -> String {
        value.formatted(.number.locale(locale).precision(.fractionLength(0...1)))
    }

    static func grams(_ value: Double, locale: Locale) -> String {
        number(value, locale: locale) + " g"
    }

    /// Clock time in the ledger's zone (Australia/Sydney), not the device's.
    static func time(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            timeZone: LedgerCalendar.sydney.timeZone
        ))
    }

    /// "Friday 18 Dec" in the ledger's zone.
    static func day(_ date: Date, locale: Locale) -> String {
        date.formatted(
            Date.FormatStyle(locale: locale, timeZone: LedgerCalendar.sydney.timeZone)
                .weekday(.wide).day().month(.abbreviated)
        )
    }
}

// MARK: - Staple conveniences

nonisolated extension StaplePreset {
    /// True while a seeded staple still has no user-entered packet spec.
    /// Entering the spec sets `isOverrideLocked`, which clears this for good
    /// (and survives JSON backup, because the lock is backed up).
    var requiresPacketSpec: Bool {
        !isOverrideLocked && DefaultStaples.idsRequiringPacketSpec.contains(id)
    }

    var isPerUnit: Bool { kJPerUnit != nil }

    /// The quantity a single tap logs: the usual serve for weighed staples,
    /// the first quick-add increment (or 1) for per-unit staples.
    var oneTapQuantity: Double {
        if isPerUnit {
            return quickAddIncrements.first(where: { $0 > 0 }) ?? 1
        }
        if defaultPortionGrams > 0 { return defaultPortionGrams }
        return quickAddIncrements.first(where: { $0 > 0 }) ?? 100
    }

    /// kJ logged for `quantity`, packet spec plus the staple's modifier tags.
    func loggedKJ(forQuantity quantity: Double) -> Double {
        kJ(forQuantity: quantity) + modifierTags.reduce(0) { $0 + $1.kJDelta }
    }

    /// "100 g", "1 scoop", "50 kJ".
    func quantityLabel(_ quantity: Double, locale: Locale) -> String {
        let amount = LedgerFormat.number(quantity, locale: locale)
        return isPerUnit ? "\(amount) \(unitLabel)" : "\(amount) g"
    }

    /// What the packet-spec prompt asks for: "kJ per 100 g" or "kJ per serve".
    var packetSpecUnitLabel: String {
        isPerUnit ? "kJ per \(unitLabel)" : "kJ per 100 g"
    }
}
