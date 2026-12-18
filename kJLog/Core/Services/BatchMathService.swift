import Foundation

/// Why a batch-maths call was rejected. Every invalid input throws one of these;
/// no function in `BatchMathService` returns NaN, ±inf or a silent 0 for bad input.
nonisolated enum BatchMathError: Error, Equatable, Sendable {
    /// Raw weight is <= 0 or non-finite.
    case invalidRawWeight
    /// kJ per 100 g raw is < 0 or non-finite. 0 is valid (zero-energy staples).
    case invalidEnergyDensity
    /// Cooked weight is <= 0 (including -0.0) or non-finite.
    case invalidCookedWeight
    /// Portion is < 0 or non-finite. 0 is valid and yields 0 kJ.
    case invalidPortion
    /// The scoop is larger than what is left in the batch.
    case insufficientRemaining(availableGrams: Double)
}

/// Pure raw-to-cooked energy maths. All values are kilojoules (kJ) and grams.
///
/// Cooking changes weight (water loss or gain) but not energy, so
///   totalKJ          = rawWeightGrams × kJPer100gRaw / 100
///   kJPerCookedGram  = totalKJ / cookedWeightGrams
///   portionKJ        = kJPerCookedGram × portionGrams
nonisolated enum BatchMathService {

    /// Total energy contained in the raw batch.
    static func totalKJ(rawWeightGrams: Double, kJPer100gRaw: Double) throws -> Double {
        guard rawWeightGrams.isFinite, rawWeightGrams > 0 else { throw BatchMathError.invalidRawWeight }
        guard kJPer100gRaw.isFinite, kJPer100gRaw >= 0 else { throw BatchMathError.invalidEnergyDensity }
        let total = rawWeightGrams * kJPer100gRaw / 100
        guard total.isFinite else { throw BatchMathError.invalidRawWeight }
        return total
    }

    /// Energy per gram of the cooked batch.
    static func kJPerCookedGram(totalKJ: Double, cookedWeightGrams: Double) throws -> Double {
        // `> 0` is false for both 0.0 and -0.0.
        guard cookedWeightGrams.isFinite, cookedWeightGrams > 0 else { throw BatchMathError.invalidCookedWeight }
        guard totalKJ.isFinite, totalKJ >= 0 else { throw BatchMathError.invalidEnergyDensity }
        let perGram = totalKJ / cookedWeightGrams
        // A subnormal cooked weight can overflow to +inf.
        guard perGram.isFinite else { throw BatchMathError.invalidCookedWeight }
        return perGram
    }

    /// kJ for a cooked portion weighed in grams.
    static func portionKJ(
        rawWeightGrams: Double,
        kJPer100gRaw: Double,
        cookedWeightGrams: Double,
        portionGrams: Double
    ) throws -> Double {
        try validatePortion(portionGrams)
        let total = try totalKJ(rawWeightGrams: rawWeightGrams, kJPer100gRaw: kJPer100gRaw)
        let perGram = try kJPerCookedGram(totalKJ: total, cookedWeightGrams: cookedWeightGrams)
        return try energy(perGram: perGram, grams: portionGrams)
    }

    /// Display rounding: nearest whole kJ, halves away from zero (1162.5 → 1163).
    /// Non-finite input shows as 0; values beyond `Int`'s range clamp.
    static func displayKJ(_ kJ: Double) -> Int {
        guard kJ.isFinite else { return 0 }
        let rounded = kJ.rounded(.toNearestOrAwayFromZero)
        if rounded >= Double(Int.max) { return Int.max }
        if rounded <= Double(Int.min) { return Int.min }
        return Int(rounded)
    }

    /// Grouped whole kJ followed by " kJ", e.g. en_AU → "1,163 kJ".
    /// Rounding is done by `displayKJ` first, so the formatter never applies half-even.
    static func formattedKJ(_ kJ: Double, locale: Locale) -> String {
        let value = displayKJ(kJ)
        return value.formatted(.number.locale(locale).grouping(.automatic)) + " kJ"
    }

    /// Takes `portionGrams` out of `batch` and returns its kJ.
    ///
    /// Density is fixed by the batch's cooked weight, not by what is left.
    /// Validation order: portion, then cooked weight, then remaining. On any
    /// throw the batch is not changed.
    @discardableResult
    static func scoop(_ portionGrams: Double, from batch: BatchCook) throws -> Double {
        try validatePortion(portionGrams)
        let cooked = batch.cookedWeightGrams
        guard cooked.isFinite, cooked > 0 else { throw BatchMathError.invalidCookedWeight }

        let available = max(0, batch.remainingCookedGrams)
        // Tolerate FP residue (e.g. 133.3 + 133.3 + 133.4 vs 400) so the last
        // scoop of an awkwardly split batch still empties it.
        let tolerance = cooked * 1e-12
        guard portionGrams <= available + tolerance else {
            throw BatchMathError.insufficientRemaining(availableGrams: available)
        }

        let total = try totalKJ(rawWeightGrams: batch.rawWeightGrams, kJPer100gRaw: batch.kJPer100gRaw)
        let perGram = try kJPerCookedGram(totalKJ: total, cookedWeightGrams: cooked)
        let kJ = try energy(perGram: perGram, grams: portionGrams)

        let left = available - portionGrams
        batch.remainingCookedGrams = left <= tolerance ? 0 : left
        return kJ
    }

    // MARK: - Private

    private static func validatePortion(_ grams: Double) throws {
        guard grams.isFinite, grams >= 0 else { throw BatchMathError.invalidPortion }
    }

    private static func energy(perGram: Double, grams: Double) throws -> Double {
        let kJ = perGram * grams
        guard kJ.isFinite else { throw BatchMathError.invalidPortion }
        return kJ
    }
}
