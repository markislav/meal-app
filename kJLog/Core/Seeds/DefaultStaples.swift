import Foundation
import SwiftData

/// Plain, Sendable description of a seed preset (SwiftData models are not Sendable).
nonisolated struct StapleSeed: Sendable, Hashable {
    let id: UUID
    let name: String
    /// Packet spec for weighed staples. 0 for per-unit staples.
    let kJPer100g: Double
    /// Usual serve in grams for weighed staples. 0 for per-unit staples.
    let defaultPortionGrams: Double
    /// Set for per-unit staples (scoop, serve, flat kJ); nil for weighed ones.
    let kJPerUnit: Double?
    let category: String
    let unitLabel: String
    let quickAddIncrements: [Double]
    /// True when no exact packet spec has been supplied yet. The kJ value is 0 and the UI
    /// must prompt the user to enter their packet's kJ before the preset is used.
    /// (CLAUDE.md rule 2: never inject generic nutritional averages.)
    let requiresPacketSpec: Bool

    func makeModel() -> StaplePreset {
        StaplePreset(
            id: id,
            name: name,
            kJPer100g: kJPer100g,
            defaultPortionGrams: defaultPortionGrams,
            category: category,
            unitLabel: unitLabel,
            kJPerUnit: kJPerUnit,
            quickAddIncrements: quickAddIncrements
        )
    }
}

nonisolated enum DefaultStaples {

    /// Bump when the seed list changes so new seeds are added on existing installs.
    static let seedVersion = 1
    static let seedVersionDefaultsKey = "kJLog.defaultStaples.seedVersion"

    /// Stable IDs so seeds dedupe across reinstalls and JSON backup/restore.
    static let all: [StapleSeed] = [
        StapleSeed(
            id: UUID(uuidString: "6B1E0C52-6E1A-4C1E-9A01-000000000001")!,
            name: "Egg Whites",
            kJPer100g: 182,
            defaultPortionGrams: 100,
            kJPerUnit: nil,
            category: "Protein",
            unitLabel: "g",
            quickAddIncrements: [50, 100, 150, 200],
            requiresPacketSpec: false
        ),
        StapleSeed(
            id: UUID(uuidString: "6B1E0C52-6E1A-4C1E-9A01-000000000002")!,
            name: "Daily Greens",
            kJPer100g: 0,
            defaultPortionGrams: 0,
            kJPerUnit: 60,
            category: "Supplement",
            unitLabel: "scoop",
            quickAddIncrements: [1],
            requiresPacketSpec: false
        ),
        StapleSeed(
            id: UUID(uuidString: "6B1E0C52-6E1A-4C1E-9A01-000000000003")!,
            name: "Veg Base",
            kJPer100g: 0,
            defaultPortionGrams: 100,
            kJPerUnit: nil,
            category: "Volume",
            unitLabel: "g",
            quickAddIncrements: [100, 200, 300],
            requiresPacketSpec: true
        ),
        // Flat kJ buffer: 1 kJ per "kJ" unit, so each chip adds exactly its value.
        StapleSeed(
            id: UUID(uuidString: "6B1E0C52-6E1A-4C1E-9A01-000000000004")!,
            name: "Sauce/Seasoning Buffer",
            kJPer100g: 0,
            defaultPortionGrams: 0,
            kJPerUnit: 1,
            category: "Modifier",
            unitLabel: "kJ",
            quickAddIncrements: [50, 90, 100],
            requiresPacketSpec: false
        ),
        StapleSeed(
            id: UUID(uuidString: "6B1E0C52-6E1A-4C1E-9A01-000000000005")!,
            name: "Coffee Modifier",
            kJPer100g: 0,
            defaultPortionGrams: 0,
            kJPerUnit: 0,
            category: "Modifier",
            unitLabel: "serve",
            quickAddIncrements: [1],
            requiresPacketSpec: true
        ),
    ]

    /// IDs of seeds still awaiting a user-entered packet spec.
    static var idsRequiringPacketSpec: Set<UUID> {
        Set(all.filter(\.requiresPacketSpec).map(\.id))
    }

    /// Idempotently inserts default staples.
    ///
    /// - Runs at most once per `seedVersion` (tracked in `defaults`), so a staple the
    ///   user deleted is not resurrected on the next launch.
    /// - Within a run, skips any seed whose id or (case-insensitive) name already exists,
    ///   so it never duplicates restored or user-created presets and never overwrites
    ///   user-edited packet specs.
    @discardableResult
    static func seedIfNeeded(
        context: ModelContext,
        defaults: UserDefaults = .standard
    ) throws -> Int {
        guard defaults.integer(forKey: seedVersionDefaultsKey) < seedVersion else { return 0 }

        let existing = try context.fetch(FetchDescriptor<StaplePreset>())
        let existingIDs = Set(existing.map(\.id))
        let existingNames = Set(existing.map { normalized($0.name) })

        var inserted = 0
        for seed in all
        where !existingIDs.contains(seed.id) && !existingNames.contains(normalized(seed.name)) {
            context.insert(seed.makeModel())
            inserted += 1
        }

        if inserted > 0 { try context.save() }
        defaults.set(seedVersion, forKey: seedVersionDefaultsKey)
        return inserted
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
