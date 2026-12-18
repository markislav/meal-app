import Foundation

// Takeaway Deconstructor: a local catalog with no network access.
//
// CLAUDE.md rule 2 (exact packet specs over averages): the catalog ships the
// *shape* of each takeaway (its name and which chips make sense) but no kJ
// numbers. Base kJ and every chip's kJ come from the user, usually from the
// menu board or the chain's published nutrition panel. Until a value is entered,
// the template or chip reports `needsValue`. `TakeawayMath` then throws, so the
// user never sees an invented kJ figure or a silent 0.
//
// User-entered values persist as a per-unit `StaplePreset` (category "Takeaway",
// unitLabel "serve", kJPerUnit = defaultKJ, modifierTags = signed chip deltas), so
// they are covered by SwiftData and the JSON backup without a new model.

// MARK: - Chip

/// Whether a chip takes energy away (left off the plate) or adds it.
nonisolated enum ModifierDirection: String, Codable, Sendable, Hashable {
    case deduction
    case addition

    /// Prefix shown on the chip and stored in `ModifierTag.label`.
    var symbol: String { self == .deduction ? "-" : "+" }
}

/// One editable modifier chip on a takeaway template.
nonisolated struct ModifierChip: Codable, Sendable, Hashable, Identifiable {
    /// Stable key, e.g. "bun". Used to match the chip to its stored tag.
    let key: String
    /// Name without the sign, e.g. "Bun".
    var name: String
    var direction: ModifierDirection
    /// The size of the change in kJ, always >= 0. The sign comes from `direction`.
    /// nil means the user hasn't entered it yet.
    var kJMagnitude: Double?

    var id: String { key }

    /// e.g. "- Bun", "+ 1 Large Piece".
    var label: String { "\(direction.symbol) \(name)" }

    var needsValue: Bool { kJMagnitude == nil }

    /// The signed tag stored on a `MealEntry`, or nil until a value is entered.
    var tag: ModifierTag? {
        guard let magnitude = kJMagnitude else { return nil }
        return ModifierTag(label: label, kJDelta: direction == .deduction ? -magnitude : magnitude)
    }
}

// MARK: - Chip catalog

/// The pre-wired chips. Labels are fixed. kJ is entered per template, because
/// "- Sauce" on a burger is not the same as on a burrito bowl.
nonisolated enum ModifierChips {
    static let bun          = ModifierChip(key: "bun",          name: "Bun",             direction: .deduction, kJMagnitude: nil)
    static let riceNoodles  = ModifierChip(key: "rice",         name: "Rice/Vermicelli", direction: .deduction, kJMagnitude: nil)
    static let skin         = ModifierChip(key: "skin",         name: "Skin",            direction: .deduction, kJMagnitude: nil)
    static let sauce        = ModifierChip(key: "sauce",        name: "Sauce",           direction: .deduction, kJMagnitude: nil)
    static let picklesSlaw  = ModifierChip(key: "pickles-slaw", name: "Pickles/Slaw",    direction: .addition,  kJMagnitude: nil)
    static let largePiece   = ModifierChip(key: "large-piece",  name: "1 Large Piece",   direction: .addition,  kJMagnitude: nil)

    static let all: [ModifierChip] = [bun, riceNoodles, skin, sauce, picklesSlaw, largePiece]
}

// MARK: - Template

/// A frequent takeaway style. A value type: toggling chips never changes it
/// (see `TakeawaySelection`).
nonisolated struct TakeawayTemplate: Codable, Sendable, Hashable, Identifiable {
    /// Stable id. It is also the id of the `StaplePreset` that stores the user's values.
    let id: UUID
    var name: String
    var symbolName: String
    /// kJ for one standard serve as ordered. nil until the user enters it.
    var defaultKJ: Double?
    /// Display and storage order. `MealEntry.modifierTags` keeps this order.
    var chips: [ModifierChip]

    var needsValue: Bool { defaultKJ == nil || chips.contains(where: \.needsValue) }

    func chip(_ key: String) -> ModifierChip? { chips.first { $0.key == key } }
}

nonisolated enum TakeawayTemplates {

    /// `StaplePreset.category` for stored takeaway templates.
    static let presetCategory = "Takeaway"
    static let presetUnitLabel = "serve"

    static let burger = TakeawayTemplate(
        id: UUID(uuidString: "7A4D2E10-3C55-4B8E-8F21-000000000001")!,
        name: "Burger",
        symbolName: "takeoutbag.and.cup.and.straw",
        defaultKJ: nil,
        chips: [ModifierChips.bun, ModifierChips.sauce, ModifierChips.picklesSlaw]
    )

    static let charcoalChicken = TakeawayTemplate(
        id: UUID(uuidString: "7A4D2E10-3C55-4B8E-8F21-000000000002")!,
        name: "Charcoal Chicken",
        symbolName: "flame",
        defaultKJ: nil,
        chips: [ModifierChips.skin, ModifierChips.sauce, ModifierChips.picklesSlaw, ModifierChips.largePiece]
    )

    static let noodleSalad = TakeawayTemplate(
        id: UUID(uuidString: "7A4D2E10-3C55-4B8E-8F21-000000000003")!,
        name: "Vietnamese Noodle Salad",
        symbolName: "leaf",
        defaultKJ: nil,
        chips: [ModifierChips.riceNoodles, ModifierChips.sauce, ModifierChips.picklesSlaw]
    )

    static let burritoBowl = TakeawayTemplate(
        id: UUID(uuidString: "7A4D2E10-3C55-4B8E-8F21-000000000004")!,
        name: "Burrito Bowl",
        symbolName: "fork.knife",
        defaultKJ: nil,
        chips: [ModifierChips.riceNoodles, ModifierChips.sauce, ModifierChips.picklesSlaw, ModifierChips.largePiece]
    )

    static let all: [TakeawayTemplate] = [burger, charcoalChicken, noodleSalad, burritoBowl]

    // MARK: Preset bridge

    /// Lays the user's stored values over the built-in template. Keys are matched by
    /// label, and a stored tag's sign must match the chip direction; otherwise the
    /// chip stays unset rather than guessing.
    static func merged(_ template: TakeawayTemplate, with preset: StaplePreset?) -> TakeawayTemplate {
        guard let preset else { return template }
        var result = template
        if let base = preset.kJPerUnit, base.isFinite, base >= 0 {
            result.defaultKJ = base
        }
        result.chips = template.chips.map { chip in
            var chip = chip
            if let tag = preset.modifierTags.first(where: { $0.label == chip.label }),
               tag.kJDelta.isFinite,
               chip.direction == .deduction ? tag.kJDelta <= 0 : tag.kJDelta >= 0 {
                chip.kJMagnitude = abs(tag.kJDelta)
            }
            return chip
        }
        return result
    }

    /// Writes the template's entered values into `preset` (created by the caller with
    /// `makePreset`). Only chips that have a value are stored.
    static func apply(_ template: TakeawayTemplate, to preset: StaplePreset) {
        preset.name = template.name
        preset.category = presetCategory
        preset.unitLabel = presetUnitLabel
        preset.kJPer100g = 0
        preset.defaultPortionGrams = 0
        preset.kJPerUnit = template.defaultKJ
        preset.quickAddIncrements = [1]
        preset.modifierTags = template.chips.compactMap(\.tag)
        // The user typed these figures. Nothing may recompute or reseed them.
        preset.isOverrideLocked = true
    }

    static func makePreset(for template: TakeawayTemplate) -> StaplePreset {
        let preset = StaplePreset(id: template.id, name: template.name, kJPer100g: 0, defaultPortionGrams: 0)
        apply(template, to: preset)
        return preset
    }
}

// MARK: - Selection & maths

nonisolated enum TakeawayMathError: Error, Equatable, Sendable {
    /// The template has no base kJ yet.
    case missingDefaultKJ
    /// Base kJ is negative or non-finite.
    case invalidDefaultKJ
    /// A selected chip has no kJ yet.
    case missingChipValue(label: String)
    /// A chip's kJ is negative or non-finite.
    case invalidChipValue(label: String)
    /// A selected key isn't on this template.
    case unknownChip(key: String)
    /// The deductions remove more energy than the base meal holds.
    case deductionsExceedBase(totalKJ: Double)
}

/// Which chips are toggled on for one order. A value type: toggling returns a
/// new selection and never touches the template.
nonisolated struct TakeawaySelection: Sendable, Hashable {
    private(set) var appliedKeys: Set<String> = []

    init(appliedKeys: Set<String> = []) { self.appliedKeys = appliedKeys }

    func isApplied(_ key: String) -> Bool { appliedKeys.contains(key) }

    func applying(_ key: String) -> TakeawaySelection {
        var copy = self; copy.appliedKeys.insert(key); return copy
    }

    func unapplying(_ key: String) -> TakeawaySelection {
        var copy = self; copy.appliedKeys.remove(key); return copy
    }

    func toggling(_ key: String) -> TakeawaySelection {
        isApplied(key) ? unapplying(key) : applying(key)
    }
}

/// The result of applying a selection to a template.
nonisolated struct TakeawayResult: Sendable, Hashable {
    let defaultKJ: Double
    /// In template order, signed (deductions negative).
    let appliedTags: [ModifierTag]
    let totalKJ: Double
}

/// Pure kJ maths for the deconstructor. No I/O, no mutation.
nonisolated enum TakeawayMath {

    /// base + Σ deltas of the applied chips, in template order.
    ///
    /// Throws instead of returning a placeholder: missing base or chip values,
    /// negative or non-finite inputs, unknown keys, or a total below 0.
    static func result(for template: TakeawayTemplate, selection: TakeawaySelection) throws -> TakeawayResult {
        guard let base = template.defaultKJ else { throw TakeawayMathError.missingDefaultKJ }
        guard base.isFinite, base >= 0 else { throw TakeawayMathError.invalidDefaultKJ }

        let knownKeys = Set(template.chips.map(\.key))
        if let unknown = selection.appliedKeys.subtracting(knownKeys).sorted().first {
            throw TakeawayMathError.unknownChip(key: unknown)
        }

        var tags: [ModifierTag] = []
        for chip in template.chips where selection.isApplied(chip.key) {
            guard let magnitude = chip.kJMagnitude else {
                throw TakeawayMathError.missingChipValue(label: chip.label)
            }
            guard magnitude.isFinite, magnitude >= 0, let tag = chip.tag else {
                throw TakeawayMathError.invalidChipValue(label: chip.label)
            }
            tags.append(tag)
        }

        let total = try total(defaultKJ: base, applying: tags)
        return TakeawayResult(defaultKJ: base, appliedTags: tags, totalKJ: total)
    }

    /// base + Σ tag deltas. The low-level helper for any list of `ModifierTag`s.
    static func total(defaultKJ: Double, applying tags: [ModifierTag]) throws -> Double {
        guard defaultKJ.isFinite, defaultKJ >= 0 else { throw TakeawayMathError.invalidDefaultKJ }
        var total = defaultKJ
        for tag in tags {
            guard tag.kJDelta.isFinite else { throw TakeawayMathError.invalidChipValue(label: tag.label) }
            total += tag.kJDelta
        }
        guard total.isFinite else { throw TakeawayMathError.invalidDefaultKJ }
        // Clear the FP residue left when deductions exactly cancel the base.
        if abs(total) <= defaultKJ * 1e-12 { total = 0 }
        guard total >= 0 else { throw TakeawayMathError.deductionsExceedBase(totalKJ: total) }
        return total
    }

    /// The inverse of `total`: takes `tags` back off a total that already includes them.
    static func total(_ currentKJ: Double, unapplying tags: [ModifierTag]) throws -> Double {
        let inverted = tags.map { ModifierTag(label: $0.label, kJDelta: -$0.kJDelta) }
        return try total(defaultKJ: currentKJ, applying: inverted)
    }
}

// MARK: - User-facing messages

extension TakeawayMathError {
    nonisolated var message: String {
        switch self {
        case .missingDefaultKJ:
            "Enter this order's kJ from the menu board or nutrition panel."
        case .invalidDefaultKJ:
            "The base kJ must be a number of 0 or more."
        case .missingChipValue(let label):
            "Enter a kJ value for “\(label)” before applying it."
        case .invalidChipValue(let label):
            "“\(label)” needs a kJ value of 0 or more."
        case .unknownChip(let key):
            "Unknown modifier “\(key)”."
        case .deductionsExceedBase(let total):
            "Deductions take away more than the meal contains (\(BatchMathService.formattedKJ(total, locale: .current)))."
        }
    }
}
