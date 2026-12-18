import Foundation

/// Pure raw-to-cooked energy math. All values are kilojoules (kJ) and grams.
///
/// Model: cooking changes weight (water loss/gain) but not energy, so
///   totalKJ          = rawWeightGrams × rawKJPer100g / 100
///   cookedKJPer100g  = totalKJ / cookedWeightGrams × 100
///   portionKJ        = cookedKJPer100g × portionGrams / 100
///
/// Invalid input (zero/negative/NaN/infinite weights or densities) never traps;
/// it yields 0 so callers can show an "incomplete batch" state instead of crashing.
struct BatchMathService: Sendable {

    init() {}

    /// Total energy contained in the raw batch.
    func totalBatchKJ(rawWeightGrams: Double, rawKJPer100g: Double) -> Double {
        guard Self.isPositive(rawWeightGrams), Self.isNonNegative(rawKJPer100g) else { return 0 }
        return rawWeightGrams * rawKJPer100g / 100
    }

    /// kJ per 100 g of the cooked batch.
    func cookedDensityKJPer100g(
        rawWeightGrams: Double,
        rawKJPer100g: Double,
        cookedWeightGrams: Double
    ) -> Double {
        guard Self.isPositive(cookedWeightGrams) else { return 0 }
        let total = totalBatchKJ(rawWeightGrams: rawWeightGrams, rawKJPer100g: rawKJPer100g)
        let density = total / cookedWeightGrams * 100
        return density.isFinite ? density : 0
    }

    /// kJ for a cooked portion weighed in grams.
    func portionKJ(
        rawWeightGrams: Double,
        rawKJPer100g: Double,
        cookedWeightGrams: Double,
        portionGrams: Double
    ) -> Double {
        guard Self.isPositive(portionGrams) else { return 0 }
        let density = cookedDensityKJPer100g(
            rawWeightGrams: rawWeightGrams,
            rawKJPer100g: rawKJPer100g,
            cookedWeightGrams: cookedWeightGrams
        )
        let kj = density * portionGrams / 100
        return kj.isFinite ? kj : 0
    }

    /// Display rounding: nearest whole kJ, halves away from zero. Non-finite → 0; clamps to Int range.
    func roundedKJ(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        let rounded = value.rounded(.toNearestOrAwayFromZero)
        if rounded >= Double(Int.max) { return Int.max }
        if rounded <= Double(Int.min) { return Int.min }
        return Int(rounded)
    }

    // MARK: - Private

    private static func isPositive(_ v: Double) -> Bool { v.isFinite && v > 0 }
    private static func isNonNegative(_ v: Double) -> Bool { v.isFinite && v >= 0 }
}

extension BatchMathService {
    /// Convenience for a persisted batch.
    func cookedDensityKJPer100g(for batch: BatchCook) -> Double {
        cookedDensityKJPer100g(
            rawWeightGrams: batch.rawWeightGrams,
            rawKJPer100g: batch.rawKJPer100g,
            cookedWeightGrams: batch.cookedWeightGrams
        )
    }

    /// Convenience for a persisted batch.
    func portionKJ(for batch: BatchCook, portionGrams: Double) -> Double {
        portionKJ(
            rawWeightGrams: batch.rawWeightGrams,
            rawKJPer100g: batch.rawKJPer100g,
            cookedWeightGrams: batch.cookedWeightGrams,
            portionGrams: portionGrams
        )
    }
}
