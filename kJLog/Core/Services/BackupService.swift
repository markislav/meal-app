import Foundation
import SwiftData

// MARK: - DTOs

struct MealEntryDTO: Codable, Sendable, Equatable {
    var id: UUID
    var timestamp: Date
    var title: String
    var totalKJ: Double
    var proteinGrams: Double?
    var sourceTypeRaw: String
    var modifiers: [ModifierTag]
    var isOverrideLocked: Bool

    init(_ m: MealEntry) {
        id = m.id
        timestamp = m.timestamp
        title = m.title
        totalKJ = m.totalKJ
        proteinGrams = m.proteinGrams
        sourceTypeRaw = m.sourceTypeRaw
        modifiers = m.modifiers
        isOverrideLocked = m.isOverrideLocked
    }

    func apply(to m: MealEntry) {
        m.timestamp = timestamp
        m.title = title
        m.totalKJ = totalKJ
        m.proteinGrams = proteinGrams
        m.sourceTypeRaw = sourceTypeRaw
        m.modifiers = modifiers
        m.isOverrideLocked = isOverrideLocked
    }

    func makeModel() -> MealEntry {
        let m = MealEntry(id: id, title: title, totalKJ: totalKJ, sourceType: .manual)
        apply(to: m)
        return m
    }
}

struct BatchCookDTO: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var rawWeightGrams: Double
    var rawKJPer100g: Double
    var cookedWeightGrams: Double
    var remainingGrams: Double
    var createdAt: Date

    init(_ b: BatchCook) {
        id = b.id
        name = b.name
        rawWeightGrams = b.rawWeightGrams
        rawKJPer100g = b.rawKJPer100g
        cookedWeightGrams = b.cookedWeightGrams
        remainingGrams = b.remainingGrams
        createdAt = b.createdAt
    }

    func apply(to b: BatchCook) {
        b.name = name
        b.rawWeightGrams = rawWeightGrams
        b.rawKJPer100g = rawKJPer100g
        b.cookedWeightGrams = cookedWeightGrams
        b.remainingGrams = remainingGrams
        b.createdAt = createdAt
    }

    func makeModel() -> BatchCook {
        BatchCook(
            id: id,
            name: name,
            rawWeightGrams: rawWeightGrams,
            rawKJPer100g: rawKJPer100g,
            cookedWeightGrams: cookedWeightGrams,
            remainingGrams: remainingGrams,
            createdAt: createdAt
        )
    }
}

struct StaplePresetDTO: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var baseKJ: Double
    var baseWeightGrams: Double?
    var category: String
    var unitLabel: String
    var quickAddIncrements: [Double]

    init(_ s: StaplePreset) {
        id = s.id
        name = s.name
        baseKJ = s.baseKJ
        baseWeightGrams = s.baseWeightGrams
        category = s.category
        unitLabel = s.unitLabel
        quickAddIncrements = s.quickAddIncrements
    }

    func apply(to s: StaplePreset) {
        s.name = name
        s.baseKJ = baseKJ
        s.baseWeightGrams = baseWeightGrams
        s.category = category
        s.unitLabel = unitLabel
        s.quickAddIncrements = quickAddIncrements
    }

    func makeModel() -> StaplePreset {
        StaplePreset(
            id: id,
            name: name,
            baseKJ: baseKJ,
            baseWeightGrams: baseWeightGrams,
            category: category,
            unitLabel: unitLabel,
            quickAddIncrements: quickAddIncrements
        )
    }
}

/// Top-level backup file. `energyUnit` is always "kJ" and is validated on import.
struct BackupEnvelope: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var energyUnit: String
    var exportedAt: Date
    var mealEntries: [MealEntryDTO]
    var batchCooks: [BatchCookDTO]
    var staplePresets: [StaplePresetDTO]
}

// MARK: - Errors

enum BackupError: Error, Equatable, LocalizedError {
    case unsupportedSchemaVersion(Int)
    case unsupportedEnergyUnit(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            "This backup was made by a newer version of kJ Log (schema \(v))."
        case .unsupportedEnergyUnit(let u):
            "Backup energy unit \"\(u)\" is not supported. kJ Log only stores kJ."
        }
    }
}

// MARK: - Service

/// Local-only JSON export/import so sideloaded builds survive provisioning expiry.
/// Never touches the network. HealthKit data is not part of the backup.
struct BackupService: Sendable {

    static let currentSchemaVersion = 1
    static let energyUnit = "kJ"

    init() {}

    /// Serialises every MealEntry, BatchCook and StaplePreset to pretty-printed JSON.
    func exportAll(context: ModelContext) throws -> Data {
        let envelope = BackupEnvelope(
            schemaVersion: Self.currentSchemaVersion,
            energyUnit: Self.energyUnit,
            exportedAt: .now,
            mealEntries: try context
                .fetch(FetchDescriptor<MealEntry>(sortBy: [SortDescriptor(\.timestamp)]))
                .map(MealEntryDTO.init),
            batchCooks: try context
                .fetch(FetchDescriptor<BatchCook>(sortBy: [SortDescriptor(\.createdAt)]))
                .map(BatchCookDTO.init),
            staplePresets: try context
                .fetch(FetchDescriptor<StaplePreset>(sortBy: [SortDescriptor(\.name)]))
                .map(StaplePresetDTO.init)
        )
        return try Self.makeEncoder().encode(envelope)
    }

    /// Merges a backup into the store, upserting by `id`.
    ///
    /// - The whole file is decoded and validated before anything is written, so a
    ///   corrupt or incompatible file leaves the store untouched.
    /// - Records in the backup replace local records with the same id; local records
    ///   absent from the backup are kept (import never deletes data).
    /// - On a save failure the context is rolled back.
    func importAll(from data: Data, into context: ModelContext) throws {
        let envelope = try Self.makeDecoder().decode(BackupEnvelope.self, from: data)

        guard envelope.schemaVersion <= Self.currentSchemaVersion else {
            throw BackupError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        guard envelope.energyUnit == Self.energyUnit else {
            throw BackupError.unsupportedEnergyUnit(envelope.energyUnit)
        }

        do {
            try upsert(envelope.mealEntries, into: context, id: \MealEntry.id,
                       dtoID: \.id, apply: { $0.apply(to: $1) }, make: { $0.makeModel() })
            try upsert(envelope.batchCooks, into: context, id: \BatchCook.id,
                       dtoID: \.id, apply: { $0.apply(to: $1) }, make: { $0.makeModel() })
            try upsert(envelope.staplePresets, into: context, id: \StaplePreset.id,
                       dtoID: \.id, apply: { $0.apply(to: $1) }, make: { $0.makeModel() })
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    // MARK: - Private

    private func upsert<Model: PersistentModel, DTO>(
        _ dtos: [DTO],
        into context: ModelContext,
        id modelID: KeyPath<Model, UUID>,
        dtoID: KeyPath<DTO, UUID>,
        apply: (DTO, Model) -> Void,
        make: (DTO) -> Model
    ) throws {
        var existing: [UUID: Model] = [:]
        for model in try context.fetch(FetchDescriptor<Model>()) {
            existing[model[keyPath: modelID]] = model
        }
        for dto in dtos {
            let key = dto[keyPath: dtoID]
            if let model = existing[key] {
                apply(dto, model)
            } else {
                let model = make(dto)
                context.insert(model)
                existing[key] = model // guards against duplicate ids within one file
            }
        }
    }

    private static let isoFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Fractional seconds keep meal timestamps lossless across a round trip.
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(date.formatted(Self.isoFractional))
        }
        return e
    }

    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let string = try c.decode(String.self)
            if let date = try? Date(string, strategy: Self.isoFractional) { return date }
            if let date = try? Date(string, strategy: Date.ISO8601FormatStyle()) { return date }
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "Invalid ISO-8601 date: \(string)")
        }
        return d
    }
}
