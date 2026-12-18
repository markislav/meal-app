//  BatchMathServiceTests.swift
//  kJLogTests — @agent-qa, Sprint 1
//
//  Pure-logic tests for raw-to-cooked batch maths. kJ only: no kcal, no 4.184.
//  API under test is specified in CONTRACT.md (same folder).

import XCTest
@testable import kJLog

final class BatchMathServiceTests: XCTestCase {

    // MARK: - Golden real-world case

    /// 500 g raw chicken @ 620 kJ/100 g → 400 g cooked → 150 g portion.
    /// 3,100 kJ total ÷ 400 g = 7.75 kJ/g × 150 g = 1,162.5 kJ (exact in binary FP).
    func testGoldenChickenPortionIsExactly1162_5kJ() throws {
        let kJ = try BatchMathService.portionKJ(
            rawWeightGrams: 500,
            kJPer100gRaw: 620,
            cookedWeightGrams: 400,
            portionGrams: 150
        )
        XCTAssertEqual(kJ, 1_162.5, "Golden case must be exact, not approximately equal")
    }

    func testGoldenChickenIntermediateValues() throws {
        let total = try BatchMathService.totalKJ(rawWeightGrams: 500, kJPer100gRaw: 620)
        XCTAssertEqual(total, 3_100)

        let perGram = try BatchMathService.kJPerCookedGram(totalKJ: total, cookedWeightGrams: 400)
        XCTAssertEqual(perGram, 7.75)
    }

    /// 1,162.5 must display as 1,163 (half away from zero). Banker's rounding
    /// (NumberFormatter's default .halfEven) would wrongly yield 1,162.
    func testGoldenChickenRoundsCleanlyTo1163() throws {
        let kJ = try BatchMathService.portionKJ(
            rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 400, portionGrams: 150
        )
        XCTAssertEqual(BatchMathService.displayKJ(kJ), 1_163)
    }

    func testGoldenChickenFormattedStringUsesKilojoulesOnly() throws {
        let kJ = try BatchMathService.portionKJ(
            rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 400, portionGrams: 150
        )
        let text = BatchMathService.formattedKJ(kJ, locale: Locale(identifier: "en_AU"))
        XCTAssertEqual(text, "1,163 kJ")
        XCTAssertFalse(text.localizedCaseInsensitiveContains("cal"))
    }

    func testDisplayRoundingIsHalfAwayFromZeroNotBankers() {
        XCTAssertEqual(BatchMathService.displayKJ(0.5), 1)
        XCTAssertEqual(BatchMathService.displayKJ(2.5), 3)       // banker's → 2
        XCTAssertEqual(BatchMathService.displayKJ(1_162.5), 1_163) // banker's → 1,162
        XCTAssertEqual(BatchMathService.displayKJ(1_163.5), 1_164)
        XCTAssertEqual(BatchMathService.displayKJ(1_162.49), 1_162)
        XCTAssertEqual(BatchMathService.displayKJ(0), 0)
    }

    // MARK: - Cooked weight > raw (water absorption) is valid

    func testCookedHeavierThanRawIsValid() throws {
        // 200 g dry rice @ 1,500 kJ/100 g = 3,000 kJ → 500 g cooked → 6 kJ/g.
        let kJ = try BatchMathService.portionKJ(
            rawWeightGrams: 200, kJPer100gRaw: 1_500, cookedWeightGrams: 500, portionGrams: 100
        )
        XCTAssertEqual(kJ, 600)
    }

    func testZeroEnergyStapleIsValidAndFinite() throws {
        // High-volume ~0 kJ staples are a first-class use case.
        let kJ = try BatchMathService.portionKJ(
            rawWeightGrams: 1_000, kJPer100gRaw: 0, cookedWeightGrams: 800, portionGrams: 250
        )
        XCTAssertEqual(kJ, 0)
        XCTAssertTrue(kJ.isFinite)
    }

    func testZeroPortionIsZeroKJ() throws {
        let kJ = try BatchMathService.portionKJ(
            rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 400, portionGrams: 0
        )
        XCTAssertEqual(kJ, 0)
    }

    // MARK: - Guardrails: never NaN / ±inf

    func testZeroCookedWeightThrowsInsteadOfInfinity() {
        XCTAssertThrowsError(
            try BatchMathService.portionKJ(
                rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 0, portionGrams: 150
            )
        ) { error in
            XCTAssertEqual(error as? BatchMathError, .invalidCookedWeight)
        }
        XCTAssertThrowsError(try BatchMathService.kJPerCookedGram(totalKJ: 3_100, cookedWeightGrams: 0)) {
            XCTAssertEqual($0 as? BatchMathError, .invalidCookedWeight)
        }
    }

    func testNegativeZeroCookedWeightThrows() {
        XCTAssertThrowsError(try BatchMathService.kJPerCookedGram(totalKJ: 3_100, cookedWeightGrams: -0.0)) {
            XCTAssertEqual($0 as? BatchMathError, .invalidCookedWeight)
        }
    }

    func testNegativeCookedWeightThrows() {
        for cooked in [-0.0001, -1, -400, -Double.greatestFiniteMagnitude] {
            XCTAssertThrowsError(
                try BatchMathService.portionKJ(
                    rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: cooked, portionGrams: 150
                ),
                "cooked = \(cooked)"
            ) { XCTAssertEqual($0 as? BatchMathError, .invalidCookedWeight) }
        }
    }

    func testNonFiniteCookedWeightThrows() {
        for cooked in [Double.nan, .infinity, -.infinity, .signalingNaN] {
            XCTAssertThrowsError(
                try BatchMathService.portionKJ(
                    rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: cooked, portionGrams: 150
                ),
                "cooked = \(cooked)"
            ) { XCTAssertEqual($0 as? BatchMathError, .invalidCookedWeight) }
        }
    }

    /// 3,100 / 5e-324 overflows to +inf in IEEE-754. The service must either
    /// reject it or return a finite value — never leak inf into the ledger.
    func testSubnormalCookedWeightNeverProducesInfinity() {
        do {
            let kJ = try BatchMathService.portionKJ(
                rawWeightGrams: 500, kJPer100gRaw: 620,
                cookedWeightGrams: .leastNonzeroMagnitude, portionGrams: 150
            )
            XCTAssertTrue(kJ.isFinite, "Got non-finite \(kJ)")
        } catch {
            XCTAssertNotNil(error as? BatchMathError, "Unexpected error type \(error)")
        }
    }

    func testInvalidRawWeightThrows() {
        for raw in [0, -1, Double.nan, .infinity] {
            XCTAssertThrowsError(try BatchMathService.totalKJ(rawWeightGrams: raw, kJPer100gRaw: 620), "raw = \(raw)") {
                XCTAssertEqual($0 as? BatchMathError, .invalidRawWeight)
            }
        }
    }

    func testInvalidEnergyDensityThrows() {
        for density in [-0.01, -620, Double.nan, .infinity] {
            XCTAssertThrowsError(try BatchMathService.totalKJ(rawWeightGrams: 500, kJPer100gRaw: density), "density = \(density)") {
                XCTAssertEqual($0 as? BatchMathError, .invalidEnergyDensity)
            }
        }
    }

    func testInvalidPortionThrows() {
        for portion in [-1, -150, Double.nan, .infinity] {
            XCTAssertThrowsError(
                try BatchMathService.portionKJ(
                    rawWeightGrams: 500, kJPer100gRaw: 620, cookedWeightGrams: 400, portionGrams: portion
                ),
                "portion = \(portion)"
            ) { XCTAssertEqual($0 as? BatchMathError, .invalidPortion) }
        }
    }

    // MARK: - Leftover deduction across multiple scoops

    private func makeGoldenBatch() -> BatchCook {
        BatchCook(
            name: "Chicken breast",
            rawWeightGrams: 500,
            kJPer100gRaw: 620,
            cookedWeightGrams: 400
        )
    }

    func testNewBatchStartsWithFullCookedWeightRemaining() {
        XCTAssertEqual(makeGoldenBatch().remainingCookedGrams, 400)
    }

    func testThreeScoopsDeductExactlyAndConserveEnergy() throws {
        let batch = makeGoldenBatch()

        let s1 = try BatchMathService.scoop(150, from: batch)
        XCTAssertEqual(s1, 1_162.5)
        XCTAssertEqual(batch.remainingCookedGrams, 250)

        let s2 = try BatchMathService.scoop(150, from: batch)
        XCTAssertEqual(s2, 1_162.5, "Density is fixed by cooked weight, not by what's left")
        XCTAssertEqual(batch.remainingCookedGrams, 100)

        let s3 = try BatchMathService.scoop(100, from: batch)
        XCTAssertEqual(s3, 775)
        XCTAssertEqual(batch.remainingCookedGrams, 0)

        XCTAssertEqual(s1 + s2 + s3, 3_100, "Sum of scoops must equal whole-batch kJ")
    }

    func testAwkwardScoopsSumToBatchTotalWithinFloatingPointTolerance() throws {
        let batch = makeGoldenBatch()
        var eaten = 0.0
        for grams in [133.3, 133.3, 133.4] {
            eaten += try BatchMathService.scoop(grams, from: batch)
        }
        XCTAssertEqual(eaten, 3_100, accuracy: 1e-9)
        XCTAssertEqual(batch.remainingCookedGrams, 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(batch.remainingCookedGrams, 0, "Remaining must never go negative")
    }

    func testManySmallScoopsDoNotDrift() throws {
        let batch = makeGoldenBatch()
        var eaten = 0.0
        for _ in 0..<40 { eaten += try BatchMathService.scoop(10, from: batch) }
        XCTAssertEqual(eaten, 3_100, accuracy: 1e-9)
        XCTAssertEqual(batch.remainingCookedGrams, 0, accuracy: 1e-9)
    }

    func testOverScoopThrowsAndLeavesRemainingUntouched() throws {
        let batch = makeGoldenBatch()
        _ = try BatchMathService.scoop(300, from: batch)
        XCTAssertEqual(batch.remainingCookedGrams, 100)

        XCTAssertThrowsError(try BatchMathService.scoop(150, from: batch)) { error in
            XCTAssertEqual(error as? BatchMathError, .insufficientRemaining(availableGrams: 100))
        }
        XCTAssertEqual(batch.remainingCookedGrams, 100, "Failed scoop must not mutate the batch")
    }

    func testScoopFromEmptyBatchThrows() throws {
        let batch = makeGoldenBatch()
        _ = try BatchMathService.scoop(400, from: batch)
        XCTAssertThrowsError(try BatchMathService.scoop(1, from: batch)) {
            XCTAssertEqual($0 as? BatchMathError, .insufficientRemaining(availableGrams: 0))
        }
    }

    func testInvalidScoopAmountsThrowAndDoNotMutate() {
        let batch = makeGoldenBatch()
        for grams in [-1, Double.nan, .infinity] {
            XCTAssertThrowsError(try BatchMathService.scoop(grams, from: batch), "grams = \(grams)") {
                XCTAssertEqual($0 as? BatchMathError, .invalidPortion)
            }
        }
        XCTAssertEqual(batch.remainingCookedGrams, 400)
    }

    func testScoopFromBatchWithCorruptCookedWeightThrows() {
        let batch = makeGoldenBatch()
        batch.cookedWeightGrams = 0
        XCTAssertThrowsError(try BatchMathService.scoop(50, from: batch)) {
            XCTAssertEqual($0 as? BatchMathError, .invalidCookedWeight)
        }
    }
}
