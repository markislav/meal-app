import Foundation
import SwiftData

// Every type here is `nonisolated` so it can be used from nonisolated code
// (tests, services, background contexts) when the app target uses Swift 6
// default-MainActor isolation.

// MARK: - Source Type

/// Where a logged meal's energy figure came from.
nonisolated enum MealSourceType: String, Codable, CaseIterable, Sendable {
    case staple
    case batch
    case takeaway
    case manual
}

// MARK: - Modifier Tag

/// A signed kJ adjustment attached to a meal or staple (e.g. "+ sauce", "No mayo").
/// `kJDelta` is negative for removals in the Takeaway Deconstructor.
/// Order within an array is significant and is preserved by backups.
nonisolated struct ModifierTag: Codable, Hashable, Sendable {
    var label: String
    var kJDelta: Double

    init(label: String, kJDelta: Double) {
        self.label = label
        self.kJDelta = kJDelta
    }
}

// MARK: - Ledger

/// Anything that contributes kJ to a ledger day.
nonisolated protocol LedgerTimestamped {
    var timestamp: Date { get }
    var kJ: Double { get }
}

// MARK: - Batch Cook

/// A raw-to-cooked batch. Energy is conserved through cooking; only weight changes,
/// so cooked density comes from raw specs (see `BatchMathService`).
@Model
nonisolated final class BatchCook {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    var rawWeightGrams: Double
    var kJPer100gRaw: Double
    var cookedWeightGrams: Double
    /// Cooked grams still available to portion out.
    var remainingCookedGrams: Double
    /// When true, the batch's figures were entered by hand and must never be recomputed.
    var isOverrideLocked: Bool

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = .now,
        rawWeightGrams: Double,
        kJPer100gRaw: Double,
        cookedWeightGrams: Double,
        remainingCookedGrams: Double? = nil,
        isOverrideLocked: Bool = false
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.rawWeightGrams = rawWeightGrams
        self.kJPer100gRaw = kJPer100gRaw
        self.cookedWeightGrams = cookedWeightGrams
        self.remainingCookedGrams = remainingCookedGrams ?? cookedWeightGrams
        self.isOverrideLocked = isOverrideLocked
    }
}

// MARK: - Meal Entry

/// A single logged meal. All energy values are kilojoules (kJ).
@Model
nonisolated final class MealEntry: LedgerTimestamped {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var name: String
    /// Final kJ for the entry, modifiers included. Source of truth when `isOverrideLocked` is true.
    var kJ: Double
    var portionGrams: Double?
    /// When true, `kJ` was entered or edited by hand and must never be recomputed.
    var isOverrideLocked: Bool
    var modifierTags: [ModifierTag]
    /// The batch this portion was scooped from, if any.
    var batch: BatchCook?
    var sourceTypeRaw: String

    /// Typed accessor for `sourceTypeRaw`. Unknown raw values fall back to `.manual`.
    var sourceType: MealSourceType {
        get { MealSourceType(rawValue: sourceTypeRaw) ?? .manual }
        set { sourceTypeRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        name: String,
        kJ: Double,
        portionGrams: Double? = nil,
        isOverrideLocked: Bool = false,
        modifierTags: [ModifierTag] = [],
        batch: BatchCook? = nil,
        sourceType: MealSourceType? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.name = name
        self.kJ = kJ
        self.portionGrams = portionGrams
        self.isOverrideLocked = isOverrideLocked
        self.modifierTags = modifierTags
        self.batch = batch
        self.sourceTypeRaw = (sourceType ?? (batch != nil ? .batch : .manual)).rawValue
    }
}

// MARK: - Staple Preset

/// A frequently logged staple with exact packet specs.
///
/// - Weighed staples: `kJPer100g` is the packet spec and `defaultPortionGrams` the usual serve.
/// - Per-unit staples (scoops, serves, flat kJ buffers): `kJPerUnit` is set and
///   quantities are counts of `unitLabel`. `kJPer100g` is then unused (0).
@Model
nonisolated final class StaplePreset {
    @Attribute(.unique) var id: UUID
    var name: String
    var kJPer100g: Double
    var defaultPortionGrams: Double
    /// When true, the packet spec was set by hand and must never be replaced by a seed.
    var isOverrideLocked: Bool
    var modifierTags: [ModifierTag]
    var category: String
    var unitLabel: String
    var kJPerUnit: Double?
    var quickAddIncrements: [Double]

    init(
        id: UUID = UUID(),
        name: String,
        kJPer100g: Double,
        defaultPortionGrams: Double,
        isOverrideLocked: Bool = false,
        modifierTags: [ModifierTag] = [],
        category: String = "",
        unitLabel: String = "g",
        kJPerUnit: Double? = nil,
        quickAddIncrements: [Double] = []
    ) {
        self.id = id
        self.name = name
        self.kJPer100g = kJPer100g
        self.defaultPortionGrams = defaultPortionGrams
        self.isOverrideLocked = isOverrideLocked
        self.modifierTags = modifierTags
        self.category = category
        self.unitLabel = unitLabel
        self.kJPerUnit = kJPerUnit
        self.quickAddIncrements = quickAddIncrements
    }

    /// kJ for a quantity in this preset's units (grams, or a count of `unitLabel`),
    /// before modifiers. Non-positive or non-finite input gives 0, never negative or NaN energy.
    func kJ(forQuantity quantity: Double) -> Double {
        guard quantity.isFinite, quantity > 0 else { return 0 }
        let value: Double
        if let perUnit = kJPerUnit {
            value = perUnit * quantity
        } else {
            value = kJPer100g * quantity / 100
        }
        return value.isFinite ? value : 0
    }
}
