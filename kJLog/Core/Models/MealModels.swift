import Foundation
import SwiftData

// MARK: - Source Type

/// Where a logged meal's energy figure came from.
enum MealSourceType: String, Codable, CaseIterable, Sendable {
    case staple
    case batch
    case takeaway
    case manual
}

// MARK: - Modifier Tag

/// A signed kJ adjustment attached to a meal (e.g. "+ sauce", "no cheese").
/// `deltaKJ` may be negative for removals in the Takeaway Deconstructor.
struct ModifierTag: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var label: String
    var deltaKJ: Double

    init(id: UUID = UUID(), label: String, deltaKJ: Double) {
        self.id = id
        self.label = label
        self.deltaKJ = deltaKJ
    }
}

// MARK: - Meal Entry

/// A single logged meal. All energy values are kilojoules (kJ).
@Model
final class MealEntry {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var title: String
    /// Final kJ for the entry, modifiers included. Source of truth when `isOverrideLocked` is true.
    var totalKJ: Double
    var proteinGrams: Double?
    var sourceTypeRaw: String
    var modifiers: [ModifierTag]
    /// When true, `totalKJ` was entered/edited manually and must never be recomputed.
    var isOverrideLocked: Bool

    /// Typed accessor for `sourceTypeRaw`. Unknown raw values fall back to `.manual`.
    var sourceType: MealSourceType {
        get { MealSourceType(rawValue: sourceTypeRaw) ?? .manual }
        set { sourceTypeRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        title: String,
        totalKJ: Double,
        proteinGrams: Double? = nil,
        sourceType: MealSourceType,
        modifiers: [ModifierTag] = [],
        isOverrideLocked: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.title = title
        self.totalKJ = totalKJ
        self.proteinGrams = proteinGrams
        self.sourceTypeRaw = sourceType.rawValue
        self.modifiers = modifiers
        self.isOverrideLocked = isOverrideLocked
    }
}

// MARK: - Batch Cook

/// A raw-to-cooked batch. Energy is conserved through cooking; only weight changes,
/// so cooked density is derived from raw specs (see `BatchMathService`).
@Model
final class BatchCook {
    @Attribute(.unique) var id: UUID
    var name: String
    var rawWeightGrams: Double
    var rawKJPer100g: Double
    var cookedWeightGrams: Double
    /// Cooked grams still available to portion out.
    var remainingGrams: Double
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        rawWeightGrams: Double,
        rawKJPer100g: Double,
        cookedWeightGrams: Double,
        remainingGrams: Double? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.rawWeightGrams = rawWeightGrams
        self.rawKJPer100g = rawKJPer100g
        self.cookedWeightGrams = cookedWeightGrams
        self.remainingGrams = remainingGrams ?? cookedWeightGrams
        self.createdAt = createdAt
    }
}

// MARK: - Staple Preset

/// A frequently logged staple with exact packet specs.
///
/// Semantics:
/// - `baseKJ` is the energy of one "base unit".
/// - If `baseWeightGrams` is set, the base unit is that many grams (e.g. 182 kJ per 100 g)
///   and `quickAddIncrements` are gram amounts.
/// - If `baseWeightGrams` is nil, the base unit is one `unitLabel` (e.g. 60 kJ per scoop)
///   and `quickAddIncrements` are counts of that unit.
@Model
final class StaplePreset {
    @Attribute(.unique) var id: UUID
    var name: String
    var baseKJ: Double
    var baseWeightGrams: Double?
    var category: String
    var unitLabel: String
    var quickAddIncrements: [Double]

    init(
        id: UUID = UUID(),
        name: String,
        baseKJ: Double,
        baseWeightGrams: Double? = nil,
        category: String,
        unitLabel: String,
        quickAddIncrements: [Double] = []
    ) {
        self.id = id
        self.name = name
        self.baseKJ = baseKJ
        self.baseWeightGrams = baseWeightGrams
        self.category = category
        self.unitLabel = unitLabel
        self.quickAddIncrements = quickAddIncrements
    }

    /// kJ for a quantity expressed in this preset's increment units (grams or unit count).
    /// Returns 0 for non-positive or non-finite input rather than producing negative/NaN energy.
    func kJ(forQuantity quantity: Double) -> Double {
        guard quantity.isFinite, quantity > 0, baseKJ.isFinite else { return 0 }
        if let grams = baseWeightGrams {
            guard grams.isFinite, grams > 0 else { return 0 }
            return baseKJ * quantity / grams
        }
        return baseKJ * quantity
    }
}
