//  BackupServiceTests.swift
//  kJLogTests — @agent-qa, Sprint 1
//
//  Round-trip safety for local JSON export/import. This is what protects a
//  sideloaded build when its 7-day provisioning profile expires, so equality
//  is asserted field-by-field and exactly (no accuracy tolerances).

import XCTest
import SwiftData
@testable import kJLog

@MainActor
final class BackupServiceTests: XCTestCase {

    // MARK: - Fixtures

    /// Containers made by this test. A `ModelContext` does not keep its
    /// container alive, and SwiftData crashes if the container is released
    /// while its context is still in use, so the test holds them here.
    private var containers: [ModelContainer] = []

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: MealEntry.self, BatchCook.self, StaplePreset.self,
            configurations: config
        )
        containers.append(container)
        return container
    }

    // Fixed IDs/dates so failures are reproducible. Sub-second timestamps catch
    // lossy date strategies (e.g. plain .iso8601 drops fractional seconds).
    private let batchID = UUID(uuidString: "B0000000-0000-0000-0000-000000000001")!
    private let lockedMealID = UUID(uuidString: "E0000000-0000-0000-0000-000000000001")!
    private let takeawayMealID = UUID(uuidString: "E0000000-0000-0000-0000-000000000002")!
    private let stapleID = UUID(uuidString: "5A000000-0000-0000-0000-000000000001")!
    private let lockedStapleID = UUID(uuidString: "5A000000-0000-0000-0000-000000000002")!

    private var takeawayTags: [ModifierTag] { [
        ModifierTag(label: "No mayo", kJDelta: -410),
        ModifierTag(label: "Extra pickles", kJDelta: 12.5),
        ModifierTag(label: "No bun", kJDelta: -820.25),
    ] }

    private func seed(_ context: ModelContext) throws {
        let batch = BatchCook(
            id: batchID,
            name: "Chicken breast",
            createdAt: Date(timeIntervalSince1970: 1_768_442_400.125),
            rawWeightGrams: 500,
            kJPer100gRaw: 620,
            cookedWeightGrams: 400,
            remainingCookedGrams: 250,
            isOverrideLocked: true
        )
        context.insert(batch)

        let lockedMeal = MealEntry(
            id: lockedMealID,
            timestamp: Date(timeIntervalSince1970: 1_768_481_999.987),
            name: "Chicken scoop",
            kJ: 1_162.5,
            portionGrams: 150,
            isOverrideLocked: true,
            modifierTags: [],
            batch: batch
        )
        context.insert(lockedMeal)

        let takeawayMeal = MealEntry(
            id: takeawayMealID,
            timestamp: Date(timeIntervalSince1970: 1_768_482_000.0),
            name: "Burger (deconstructed)",
            kJ: 2_731.3,
            portionGrams: nil,
            isOverrideLocked: false,
            modifierTags: takeawayTags,
            batch: nil
        )
        context.insert(takeawayMeal)

        context.insert(StaplePreset(
            id: stapleID,
            name: "Zucchini noodles",
            kJPer100g: 87.3,
            defaultPortionGrams: 300,
            isOverrideLocked: false,
            modifierTags: [ModifierTag(label: "Spray oil", kJDelta: 37)]
        ))
        context.insert(StaplePreset(
            id: lockedStapleID,
            name: "Packet oats (label spec)",
            kJPer100g: 1_590,
            defaultPortionGrams: 40,
            isOverrideLocked: true,
            modifierTags: []
        ))

        try context.save()
    }

    private func clearAll(_ context: ModelContext) throws {
        // Delete children before parents; individual deletes avoid batch-delete
        // relationship constraint issues in the in-memory store.
        for m in try context.fetch(FetchDescriptor<MealEntry>()) { context.delete(m) }
        for b in try context.fetch(FetchDescriptor<BatchCook>()) { context.delete(b) }
        for s in try context.fetch(FetchDescriptor<StaplePreset>()) { context.delete(s) }
        try context.save()
    }

    private func counts(_ context: ModelContext) throws -> (meals: Int, batches: Int, staples: Int) {
        (
            try context.fetchCount(FetchDescriptor<MealEntry>()),
            try context.fetchCount(FetchDescriptor<BatchCook>()),
            try context.fetchCount(FetchDescriptor<StaplePreset>())
        )
    }

    // MARK: - Value snapshots (models are invalid after deletion, so compare values)

    private struct MealSnap: Equatable {
        let id: UUID, timestamp: Date, name: String, kJ: Double, portionGrams: Double?
        let isOverrideLocked: Bool, modifierTags: [ModifierTag], batchID: UUID?
        init(_ m: MealEntry) {
            id = m.id; timestamp = m.timestamp; name = m.name; kJ = m.kJ; portionGrams = m.portionGrams
            isOverrideLocked = m.isOverrideLocked; modifierTags = m.modifierTags; batchID = m.batch?.id
        }
    }

    private struct BatchSnap: Equatable {
        let id: UUID, name: String, createdAt: Date, rawWeightGrams: Double, kJPer100gRaw: Double
        let cookedWeightGrams: Double, remainingCookedGrams: Double, isOverrideLocked: Bool
        init(_ b: BatchCook) {
            id = b.id; name = b.name; createdAt = b.createdAt; rawWeightGrams = b.rawWeightGrams
            kJPer100gRaw = b.kJPer100gRaw; cookedWeightGrams = b.cookedWeightGrams
            remainingCookedGrams = b.remainingCookedGrams; isOverrideLocked = b.isOverrideLocked
        }
    }

    private struct StapleSnap: Equatable {
        let id: UUID, name: String, kJPer100g: Double, defaultPortionGrams: Double
        let isOverrideLocked: Bool, modifierTags: [ModifierTag]
        init(_ s: StaplePreset) {
            id = s.id; name = s.name; kJPer100g = s.kJPer100g; defaultPortionGrams = s.defaultPortionGrams
            isOverrideLocked = s.isOverrideLocked; modifierTags = s.modifierTags
        }
    }

    private func snapshot(_ context: ModelContext) throws -> (meals: [MealSnap], batches: [BatchSnap], staples: [StapleSnap]) {
        (
            try context.fetch(FetchDescriptor<MealEntry>()).map(MealSnap.init).sorted { $0.id.uuidString < $1.id.uuidString },
            try context.fetch(FetchDescriptor<BatchCook>()).map(BatchSnap.init).sorted { $0.id.uuidString < $1.id.uuidString },
            try context.fetch(FetchDescriptor<StaplePreset>()).map(StapleSnap.init).sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }

    // MARK: - Round trip

    func testExportClearImportRoundTripPreservesEveryFieldExactly() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        try seed(context)

        let before = try snapshot(context)
        XCTAssertEqual(before.meals.count, 2)
        XCTAssertEqual(before.batches.count, 1)
        XCTAssertEqual(before.staples.count, 2)

        let json = try BackupService.exportJSON(from: context)
        XCTAssertFalse(json.isEmpty)

        try clearAll(context)
        let empty = try counts(context)
        XCTAssertEqual(empty.meals + empty.batches + empty.staples, 0, "Container must be empty before re-import")

        try BackupService.importJSON(json, into: context)
        let after = try snapshot(context)

        XCTAssertEqual(after.meals, before.meals)
        XCTAssertEqual(after.batches, before.batches)
        XCTAssertEqual(after.staples, before.staples)
    }

    func testRoundTripPreservesOverrideLocksAndModifierTagOrder() throws {
        let context = try makeInMemoryContainer().mainContext
        try seed(context)
        let json = try BackupService.exportJSON(from: context)
        try clearAll(context)
        try BackupService.importJSON(json, into: context)

        let meals = try context.fetch(FetchDescriptor<MealEntry>())
        let locked = try XCTUnwrap(meals.first { $0.id == lockedMealID })
        let takeaway = try XCTUnwrap(meals.first { $0.id == takeawayMealID })

        XCTAssertTrue(locked.isOverrideLocked)
        XCTAssertEqual(locked.kJ, 1_162.5, "Locked override value must not be recomputed on import")
        XCTAssertFalse(takeaway.isOverrideLocked)
        XCTAssertEqual(takeaway.modifierTags, takeawayTags, "Tag order and values must be preserved")
        XCTAssertEqual(locked.modifierTags, [], "Empty arrays must stay empty, not become nil/defaults")

        let staples = try context.fetch(FetchDescriptor<StaplePreset>())
        XCTAssertEqual(staples.first { $0.id == lockedStapleID }?.isOverrideLocked, true)
        XCTAssertEqual(staples.first { $0.id == stapleID }?.isOverrideLocked, false)

        let batch = try XCTUnwrap(try context.fetch(FetchDescriptor<BatchCook>()).first)
        XCTAssertTrue(batch.isOverrideLocked)
        XCTAssertEqual(batch.remainingCookedGrams, 250, "Leftover state must survive the round trip")
    }

    func testRoundTripRelinksMealToItsBatch() throws {
        let context = try makeInMemoryContainer().mainContext
        try seed(context)
        let json = try BackupService.exportJSON(from: context)
        try clearAll(context)
        try BackupService.importJSON(json, into: context)

        let meal = try XCTUnwrap(try context.fetch(FetchDescriptor<MealEntry>()).first { $0.id == lockedMealID })
        let batch = try XCTUnwrap(meal.batch)
        XCTAssertEqual(batch.id, batchID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BatchCook>()), 1, "Relationship must not duplicate the batch")
    }

    func testExportIsReimportableIntoAFreshContainer() throws {
        // Simulates reinstall after provisioning expiry: a brand-new store.
        let source = try makeInMemoryContainer().mainContext
        try seed(source)
        let before = try snapshot(source)
        let json = try BackupService.exportJSON(from: source)

        let fresh = try makeInMemoryContainer().mainContext
        try BackupService.importJSON(json, into: fresh)
        let after = try snapshot(fresh)

        XCTAssertEqual(after.meals, before.meals)
        XCTAssertEqual(after.batches, before.batches)
        XCTAssertEqual(after.staples, before.staples)
    }

    func testImportingSameBackupTwiceDoesNotDuplicate() throws {
        let context = try makeInMemoryContainer().mainContext
        try seed(context)
        let json = try BackupService.exportJSON(from: context)

        try BackupService.importJSON(json, into: context)
        try BackupService.importJSON(json, into: context)

        let c = try counts(context)
        XCTAssertEqual(c.meals, 2)
        XCTAssertEqual(c.batches, 1)
        XCTAssertEqual(c.staples, 2)
    }

    func testCorruptBackupThrowsAndLeavesStoreUntouched() throws {
        let context = try makeInMemoryContainer().mainContext
        try seed(context)
        let before = try snapshot(context)

        let garbage = Data(#"{"meals": [{"id": "not-a-uuid"}], "trunc"#.utf8)
        XCTAssertThrowsError(try BackupService.importJSON(garbage, into: context))

        let after = try snapshot(context)
        XCTAssertEqual(after.meals, before.meals)
        XCTAssertEqual(after.batches, before.batches)
        XCTAssertEqual(after.staples, before.staples)
    }

    func testExportedJSONIsValidAndKilojouleOnly() throws {
        let context = try makeInMemoryContainer().mainContext
        try seed(context)
        let json = try BackupService.exportJSON(from: context)

        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: json))
        let text = try XCTUnwrap(String(data: json, encoding: .utf8)).lowercased()
        // (No "4.184" check here: numeric payloads could contain it by coincidence.)
        for forbidden in ["kcal", "calorie"] {
            XCTAssertFalse(text.contains(forbidden), "Backup must not contain '\(forbidden)'")
        }
    }

    func testEmptyStoreRoundTrips() throws {
        let context = try makeInMemoryContainer().mainContext
        let json = try BackupService.exportJSON(from: context)
        try BackupService.importJSON(json, into: context)
        let c = try counts(context)
        XCTAssertEqual(c.meals + c.batches + c.staples, 0)
    }
}
