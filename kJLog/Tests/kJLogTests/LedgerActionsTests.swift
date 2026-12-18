//  LedgerActionsTests.swift
//  kJLogTests — @agent-ui, Sprint 2
//
//  Logic behind the Ledger and BatchLab screens: staple logging, packet-spec
//  gating, duplicate/delete with batch inventory, overrides and the inline
//  batch calculator.

import XCTest
import SwiftData
@testable import kJLog

@MainActor
final class LedgerActionsTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }

    override func setUp() async throws {
        container = try ModelContainer(
            for: MealEntry.self, BatchCook.self, StaplePreset.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    override func tearDown() async throws {
        container = nil
    }

    private func seed(named name: String) -> StaplePreset {
        let model = DefaultStaples.all.first(where: { $0.name == name })!.makeModel()
        context.insert(model)
        return model
    }

    private func meals() throws -> [MealEntry] {
        try context.fetch(FetchDescriptor<MealEntry>(sortBy: [SortDescriptor(\.timestamp)]))
    }

    // MARK: Staples

    func testOneTapLogsWeighedStapleAtUsualServe() throws {
        let eggWhites = seed(named: "Egg Whites")
        XCTAssertFalse(eggWhites.requiresPacketSpec)

        let meal = try LedgerActions.logStaple(eggWhites, quantity: eggWhites.oneTapQuantity, in: context)

        XCTAssertEqual(meal.kJ, 182)
        XCTAssertEqual(meal.portionGrams, 100)
        XCTAssertEqual(meal.sourceType, .staple)
        XCTAssertFalse(meal.isOverrideLocked)
    }

    func testPerUnitStapleUsesFirstIncrement() throws {
        let buffer = seed(named: "Sauce/Seasoning Buffer")
        XCTAssertEqual(buffer.oneTapQuantity, 50)

        let meal = try LedgerActions.logStaple(buffer, quantity: buffer.oneTapQuantity, in: context)

        XCTAssertEqual(meal.kJ, 50)
        XCTAssertNil(meal.portionGrams)
    }

    func testStapleNeedingPacketSpecIsNeverLoggedAsZero() throws {
        let veg = seed(named: "Veg Base")
        XCTAssertTrue(veg.requiresPacketSpec)

        XCTAssertThrowsError(try LedgerActions.logStaple(veg, quantity: 100, in: context)) { error in
            XCTAssertEqual(error as? LedgerActionError, .packetSpecRequired(stapleName: "Veg Base"))
        }
        XCTAssertTrue(try meals().isEmpty)
    }

    func testPacketSpecLocksStapleAndUnblocksLogging() throws {
        let veg = seed(named: "Veg Base")
        try LedgerActions.applyPacketSpec(105, to: veg)

        XCTAssertTrue(veg.isOverrideLocked)
        XCTAssertFalse(veg.requiresPacketSpec)
        XCTAssertEqual(veg.kJPer100g, 105)

        let meal = try LedgerActions.logStaple(veg, quantity: 200, in: context)
        XCTAssertEqual(meal.kJ, 210)
    }

    func testPerUnitPacketSpecSetsKJPerUnit() throws {
        let coffee = seed(named: "Coffee Modifier")
        try LedgerActions.applyPacketSpec(140, to: coffee)
        XCTAssertEqual(coffee.kJPerUnit, 140)
        XCTAssertEqual(coffee.packetSpecUnitLabel, "kJ per serve")
    }

    func testInvalidPacketSpecRejected() {
        let veg = seed(named: "Veg Base")
        XCTAssertThrowsError(try LedgerActions.applyPacketSpec(-1, to: veg))
        XCTAssertThrowsError(try LedgerActions.applyPacketSpec(.nan, to: veg))
        XCTAssertTrue(veg.requiresPacketSpec)
    }

    // MARK: Feed

    func testDuplicateBatchMealScoopsAgain() throws {
        let batch = BatchCook(name: "Chicken", rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 400)
        context.insert(batch)
        let meal = try LedgerActions.logScoop(150, from: batch, in: context)
        XCTAssertEqual(batch.remainingCookedGrams, 250)

        let copy = try LedgerActions.duplicate(meal, in: context)

        XCTAssertEqual(copy.kJ, meal.kJ)
        XCTAssertNotEqual(copy.id, meal.id)
        XCTAssertTrue(copy.batch === batch)
        XCTAssertEqual(batch.remainingCookedGrams, 100)
    }

    func testDuplicateFailsWhenBatchRunsOut() throws {
        let batch = BatchCook(name: "Rice", rawWeightGrams: 500, kJPer100gRaw: 1_480, cookedWeightGrams: 400)
        context.insert(batch)
        let meal = try LedgerActions.logScoop(300, from: batch, in: context)

        XCTAssertThrowsError(try LedgerActions.duplicate(meal, in: context)) { error in
            XCTAssertEqual(error as? BatchMathError, .insufficientRemaining(availableGrams: 100))
        }
        XCTAssertEqual(batch.remainingCookedGrams, 100)
    }

    func testDeleteReturnsScoopToBatch() throws {
        let batch = BatchCook(name: "Chicken", rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 400)
        context.insert(batch)
        let meal = try LedgerActions.logScoop(150, from: batch, in: context)
        try context.save()

        LedgerActions.delete(meal, in: context)
        try context.save()

        XCTAssertEqual(batch.remainingCookedGrams, 400)
        XCTAssertTrue(try meals().isEmpty)
    }

    func testAddItemAppendsTagAndMovesTotal() throws {
        let meal = MealEntry(name: "Burger", kJ: 2_400, isOverrideLocked: true)
        context.insert(meal)

        try LedgerActions.addItem(label: "  Chips  ", kJ: 1_100, to: meal)

        XCTAssertEqual(meal.kJ, 3_500)
        XCTAssertTrue(meal.isOverrideLocked)
        XCTAssertEqual(meal.modifierTags, [ModifierTag(label: "Chips", kJDelta: 1_100)])
        XCTAssertThrowsError(try LedgerActions.addItem(label: " ", kJ: 100, to: meal))
        XCTAssertThrowsError(try LedgerActions.addItem(label: "Air", kJ: 0, to: meal))
    }

    // MARK: Overrides

    func testLockOverrideSetsFlatTotal() throws {
        let meal = MealEntry(name: "Takeaway", kJ: 2_871.4)
        try LedgerActions.lockOverride(meal, totalKJ: 3_000)
        XCTAssertEqual(meal.kJ, 3_000)
        XCTAssertTrue(meal.isOverrideLocked)

        LedgerActions.unlockOverride(meal)
        XCTAssertFalse(meal.isOverrideLocked)
        XCTAssertEqual(meal.kJ, 3_000)

        XCTAssertThrowsError(try LedgerActions.lockOverride(meal, totalKJ: -50))
        XCTAssertThrowsError(try LedgerActions.lockOverride(meal, totalKJ: .infinity))
    }

    // MARK: Batch calculator

    func testCalculatorShowsCookedDensity() {
        let result = BatchCalculator.evaluate(
            rawWeight: .value(500),
            kJPer100gRaw: .value(620),
            cookedWeight: .value(400)
        )
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.totalKJ, 3_100)
        XCTAssertEqual(result.kJPer100gCooked!, 775, accuracy: 1e-9)
    }

    func testCalculatorErrorsLandOnTheirField() {
        let result = BatchCalculator.evaluate(
            rawWeight: .value(0),
            kJPer100gRaw: .invalid,
            cookedWeight: .value(-0.0)
        )
        XCTAssertFalse(result.isComplete)
        XCTAssertNil(result.kJPer100gCooked)
        XCTAssertNotNil(result.errors[.rawWeight])
        XCTAssertEqual(result.errors[.energyDensity], BatchCalculator.notANumber)
        XCTAssertNotNil(result.errors[.cookedWeight])
    }

    func testCalculatorChecksFieldsAsTheyAreTyped() {
        let result = BatchCalculator.evaluate(rawWeight: .empty, kJPer100gRaw: .value(-5), cookedWeight: .empty)
        XCTAssertNotNil(result.errors[.energyDensity])
        XCTAssertNil(result.errors[.rawWeight])

        let empty = BatchCalculator.evaluate(rawWeight: .empty, kJPer100gRaw: .empty, cookedWeight: .empty)
        XCTAssertTrue(empty.errors.isEmpty)
        XCTAssertFalse(empty.isComplete)
    }

    func testNumberInputHonoursLocale() {
        XCTAssertEqual(NumberInput.parse("1,5", locale: Locale(identifier: "de_DE")), .value(1.5))
        XCTAssertEqual(NumberInput.parse("1.5", locale: Locale(identifier: "en_AU")), .value(1.5))
        XCTAssertEqual(NumberInput.parse("  ", locale: Locale(identifier: "en_AU")), .empty)
        XCTAssertEqual(NumberInput.parse("abc", locale: Locale(identifier: "en_AU")), .invalid)
    }

    func testRingProgressNeverNaN() {
        XCTAssertEqual(LedgerTargets.progress(3_000, of: 6_000), 0.5)
        XCTAssertEqual(LedgerTargets.progress(100, of: 0), 0)
        XCTAssertEqual(LedgerTargets.progress(.nan, of: 6_000), 0)
    }
}
