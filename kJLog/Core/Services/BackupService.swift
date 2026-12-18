import Foundation
import SwiftData

// MARK: - DTOs

nonisolated struct BatchCookDTO: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var createdAt: Date
    var rawWeightGrams: Double
    var kJPer100gRaw: Double
    var cookedWeightGrams: Double
    var remainingCookedGrams: Double
    var isOverrideLocked: Bool
}

nonisolated struct MealEntryDTO: Codable, Sendable, Equatable {
    var id: UUID
    var timestamp: Date
    var name: String
    var kJ: Double
    var portionGrams: Double?
    var isOverrideLocked: Bool
    var modifierTags: [ModifierTag]
    /// Relinked to the `BatchCook` with this id on import.
    var batchID: UUID?
    var sourceTypeRaw: String
}

nonisolated struct StaplePresetDTO: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var kJPer100g: Double
    var defaultPortionGrams: Double
    var isOverrideLocked: Bool
    var modifierTags: [ModifierTag]
    var category: String
    var unitLabel: String
    var kJPerUnit: Double?
    var quickAddIncrements: [Double]
}

/// Top-level backup file. `energyUnit` is always "kJ" and is checked on import.
nonisolated struct BackupEnvelope: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var energyUnit: String
    var exportedAt: Date
    var batchCooks: [BatchCookDTO]
    var mealEntries: [MealEntryDTO]
    var staplePresets: [StaplePresetDTO]
}

// MARK: - Errors

nonisolated enum BackupError: Error, Equatable, LocalizedError {
    case unsupportedSchemaVersion(Int)
    case unsupportedEnergyUnit(String)
    case missingBatch(mealID: UUID, batchID: UUID)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            "This backup was made by a newer version of kJ Log (schema \(v))."
        case .unsupportedEnergyUnit(let u):
            "Backup energy unit \"\(u)\" is not supported. kJ Log only stores kJ."
        case .missingBatch(let mealID, let batchID):
            "Meal \(mealID) refers to batch \(batchID), which is neither in the backup nor on this device."
        }
    }
}

// MARK: - Service

/// Local-only JSON export/import so sideloaded builds survive provisioning expiry.
/// Never touches the network. HealthKit data is not part of the backup.
@MainActor
enum BackupService {

    static let currentSchemaVersion = 2
    static let energyUnit = "kJ"

    /// Serialises every BatchCook, MealEntry and StaplePreset to JSON.
    static func exportJSON(from context: ModelContext) throws -> Data {
        let batches = try context.fetch(FetchDescriptor<BatchCook>(sortBy: [SortDescriptor(\.createdAt)]))
        let meals = try context.fetch(FetchDescriptor<MealEntry>(sortBy: [SortDescriptor(\.timestamp)]))
        let staples = try context.fetch(FetchDescriptor<StaplePreset>(sortBy: [SortDescriptor(\.name)]))

        let envelope = BackupEnvelope(
            schemaVersion: currentSchemaVersion,
            energyUnit: energyUnit,
            exportedAt: .now,
            batchCooks: batches.map { dto($0) },
            mealEntries: meals.map { dto($0) },
            staplePresets: staples.map { dto($0) }
        )
        return try makeEncoder().encode(envelope)
    }

    /// Merges a backup into the store, upserting by `id`.
    ///
    /// - The whole file is decoded and checked before anything is written, so a
    ///   corrupt or incompatible file leaves the store unchanged.
    /// - Records in the backup replace local records with the same id; local records
    ///   absent from the backup are kept (import never deletes data).
    /// - Stored values are restored as-is: locked overrides are never recomputed.
    /// - On a save failure the context is rolled back.
    static func importJSON(_ data: Data, into context: ModelContext) throws {
        let envelope = try makeDecoder().decode(BackupEnvelope.self, from: data)

        guard envelope.schemaVersion <= currentSchemaVersion else {
            throw BackupError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        guard envelope.energyUnit == energyUnit else {
            throw BackupError.unsupportedEnergyUnit(envelope.energyUnit)
        }

        var batchesByID = Dictionary(
            try context.fetch(FetchDescriptor<BatchCook>()).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let mealsByID = Dictionary(
            try context.fetch(FetchDescriptor<MealEntry>()).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let staplesByID = Dictionary(
            try context.fetch(FetchDescriptor<StaplePreset>()).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Check every batch link before the first write.
        let knownBatchIDs = Set(batchesByID.keys).union(envelope.batchCooks.map(\.id))
        for meal in envelope.mealEntries {
            if let batchID = meal.batchID, !knownBatchIDs.contains(batchID) {
                throw BackupError.missingBatch(mealID: meal.id, batchID: batchID)
            }
        }

        do {
            for d in envelope.batchCooks {
                let b = batchesByID[d.id] ?? {
                    let new = BatchCook(id: d.id, name: d.name, rawWeightGrams: d.rawWeightGrams,
                                        kJPer100gRaw: d.kJPer100gRaw, cookedWeightGrams: d.cookedWeightGrams)
                    context.insert(new)
                    return new
                }()
                b.name = d.name
                b.createdAt = d.createdAt
                b.rawWeightGrams = d.rawWeightGrams
                b.kJPer100gRaw = d.kJPer100gRaw
                b.cookedWeightGrams = d.cookedWeightGrams
                b.remainingCookedGrams = d.remainingCookedGrams
                b.isOverrideLocked = d.isOverrideLocked
                batchesByID[d.id] = b
            }

            var mealsByID = mealsByID
            for d in envelope.mealEntries {
                let m = mealsByID[d.id] ?? {
                    let new = MealEntry(id: d.id, name: d.name, kJ: d.kJ)
                    context.insert(new)
                    return new
                }()
                m.timestamp = d.timestamp
                m.name = d.name
                m.kJ = d.kJ
                m.portionGrams = d.portionGrams
                m.isOverrideLocked = d.isOverrideLocked
                m.modifierTags = d.modifierTags
                m.batch = d.batchID.flatMap { batchesByID[$0] }
                m.sourceTypeRaw = d.sourceTypeRaw
                mealsByID[d.id] = m
            }

            var staplesByID = staplesByID
            for d in envelope.staplePresets {
                let s = staplesByID[d.id] ?? {
                    let new = StaplePreset(id: d.id, name: d.name, kJPer100g: d.kJPer100g,
                                           defaultPortionGrams: d.defaultPortionGrams)
                    context.insert(new)
                    return new
                }()
                s.name = d.name
                s.kJPer100g = d.kJPer100g
                s.defaultPortionGrams = d.defaultPortionGrams
                s.isOverrideLocked = d.isOverrideLocked
                s.modifierTags = d.modifierTags
                s.category = d.category
                s.unitLabel = d.unitLabel
                s.kJPerUnit = d.kJPerUnit
                s.quickAddIncrements = d.quickAddIncrements
                staplesByID[d.id] = s
            }

            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    // MARK: - Mapping

    private static func dto(_ b: BatchCook) -> BatchCookDTO {
        BatchCookDTO(id: b.id, name: b.name, createdAt: b.createdAt, rawWeightGrams: b.rawWeightGrams,
                     kJPer100gRaw: b.kJPer100gRaw, cookedWeightGrams: b.cookedWeightGrams,
                     remainingCookedGrams: b.remainingCookedGrams, isOverrideLocked: b.isOverrideLocked)
    }

    private static func dto(_ m: MealEntry) -> MealEntryDTO {
        MealEntryDTO(id: m.id, timestamp: m.timestamp, name: m.name, kJ: m.kJ, portionGrams: m.portionGrams,
                     isOverrideLocked: m.isOverrideLocked, modifierTags: m.modifierTags,
                     batchID: m.batch?.id, sourceTypeRaw: m.sourceTypeRaw)
    }

    private static func dto(_ s: StaplePreset) -> StaplePresetDTO {
        StaplePresetDTO(id: s.id, name: s.name, kJPer100g: s.kJPer100g, defaultPortionGrams: s.defaultPortionGrams,
                        isOverrideLocked: s.isOverrideLocked, modifierTags: s.modifierTags,
                        category: s.category, unitLabel: s.unitLabel, kJPerUnit: s.kJPerUnit,
                        quickAddIncrements: s.quickAddIncrements)
    }

    // MARK: - Coding

    /// Dates are written as their exact `timeIntervalSinceReferenceDate` Double, so they
    /// round-trip bit-for-bit. (ISO-8601 strings keep milliseconds at best.)
    nonisolated static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .deferredToDate
        e.nonConformingFloatEncodingStrategy = .throw
        return e
    }

    nonisolated static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .deferredToDate
        return d
    }
}
