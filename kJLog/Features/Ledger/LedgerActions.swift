//
//  LedgerActions.swift
//  kJLog — Features/Ledger (@agent-ui)
//
//  Every write the Ledger and BatchLab screens make, kept out of the views so
//  it can be unit-tested against an in-memory ModelContainer. Callers save the
//  context (and roll it back on a thrown error).
//

import Foundation
import SwiftData

nonisolated enum LedgerActionError: LocalizedError, Equatable, Sendable {
    /// A seeded staple has no packet spec yet; logging it would record a made-up 0 kJ.
    case packetSpecRequired(stapleName: String)
    case invalidPacketSpec
    case invalidQuantity
    case emptyItemName
    case invalidItemEnergy
    case invalidOverride
    /// A batch meal without a portion weight cannot be scooped again.
    case missingPortion

    var errorDescription: String? {
        switch self {
        case .packetSpecRequired(let name):
            "Enter the kJ from the \(name) packet before logging it."
        case .invalidPacketSpec:
            "Enter the packet's kJ as a number of 0 or more."
        case .invalidQuantity:
            "Enter a quantity above 0."
        case .emptyItemName:
            "Give the item a name."
        case .invalidItemEnergy:
            "Enter the item's kJ as a number other than 0."
        case .invalidOverride:
            "The locked total must be a number of 0 kJ or more."
        case .missingPortion:
            "This batch meal has no portion weight, so it can't be scooped again."
        }
    }
}

@MainActor
enum LedgerActions {

    // MARK: Staples

    /// Logs one staple as a new meal. Throws instead of logging a staple that
    /// still needs its packet spec.
    @discardableResult
    static func logStaple(
        _ staple: StaplePreset,
        quantity: Double,
        at date: Date = .now,
        in context: ModelContext
    ) throws -> MealEntry {
        guard !staple.requiresPacketSpec else {
            throw LedgerActionError.packetSpecRequired(stapleName: staple.name)
        }
        guard quantity.isFinite, quantity > 0 else { throw LedgerActionError.invalidQuantity }

        let name = staple.isPerUnit && quantity != 1
            ? "\(staple.name) × \(LedgerFormat.number(quantity, locale: .current))"
            : staple.name
        let meal = MealEntry(
            timestamp: date,
            name: name,
            kJ: staple.loggedKJ(forQuantity: quantity),
            portionGrams: staple.isPerUnit ? nil : quantity,
            modifierTags: staple.modifierTags,
            sourceType: .staple
        )
        context.insert(meal)
        return meal
    }

    /// Stores the user's packet spec on a staple and locks it, so seeds never
    /// overwrite it and `requiresPacketSpec` turns off.
    static func applyPacketSpec(_ kJ: Double, to staple: StaplePreset) throws {
        guard kJ.isFinite, kJ >= 0 else { throw LedgerActionError.invalidPacketSpec }
        if staple.isPerUnit {
            staple.kJPerUnit = kJ
        } else {
            staple.kJPer100g = kJ
        }
        staple.isOverrideLocked = true
    }

    // MARK: Feed

    /// Copies a meal to `date`. A batch meal is scooped again, so the batch's
    /// remaining grams stay true (throws if the batch doesn't have enough left).
    @discardableResult
    static func duplicate(_ meal: MealEntry, at date: Date = .now, in context: ModelContext) throws -> MealEntry {
        if let batch = meal.batch {
            guard let grams = meal.portionGrams else { throw LedgerActionError.missingPortion }
            try BatchMathService.scoop(grams, from: batch)
        }
        let copy = MealEntry(
            timestamp: date,
            name: meal.name,
            kJ: meal.kJ,
            portionGrams: meal.portionGrams,
            isOverrideLocked: meal.isOverrideLocked,
            modifierTags: meal.modifierTags,
            batch: meal.batch,
            sourceType: meal.sourceType
        )
        context.insert(copy)
        return copy
    }

    /// Deletes a meal. A batch scoop's grams go back into its batch (never
    /// above the cooked weight).
    static func delete(_ meal: MealEntry, in context: ModelContext) {
        if let batch = meal.batch, let grams = meal.portionGrams, grams.isFinite, grams > 0 {
            batch.remainingCookedGrams = min(batch.cookedWeightGrams, batch.remainingCookedGrams + grams)
        }
        context.delete(meal)
    }

    /// "+ Add Item": appends a labelled kJ item to an existing meal.
    ///
    /// This is an explicit user edit, not a recompute, so it applies to locked
    /// meals too: the locked total moves by exactly the item's kJ and stays locked.
    static func addItem(label: String, kJ: Double, to meal: MealEntry) throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LedgerActionError.emptyItemName }
        guard kJ.isFinite, kJ != 0 else { throw LedgerActionError.invalidItemEnergy }
        meal.modifierTags.append(ModifierTag(label: trimmed, kJDelta: kJ))
        meal.kJ += kJ
    }

    // MARK: Overrides

    /// Locks a meal at a flat total the user chose.
    static func lockOverride(_ meal: MealEntry, totalKJ: Double) throws {
        guard totalKJ.isFinite, totalKJ >= 0 else { throw LedgerActionError.invalidOverride }
        meal.kJ = totalKJ
        meal.isOverrideLocked = true
    }

    /// Removes the lock. The total is kept as it is; nothing is recomputed.
    static func unlockOverride(_ meal: MealEntry) {
        meal.isOverrideLocked = false
    }

    // MARK: Batches

    /// Scoops `grams` out of `batch` and logs it as a meal. On a throw the
    /// batch is unchanged and nothing is inserted.
    @discardableResult
    static func logScoop(
        _ grams: Double,
        from batch: BatchCook,
        at date: Date = .now,
        in context: ModelContext
    ) throws -> MealEntry {
        guard grams.isFinite, grams > 0 else { throw LedgerActionError.invalidQuantity }
        let kJ = try BatchMathService.scoop(grams, from: batch)
        let meal = MealEntry(
            timestamp: date,
            name: batch.name,
            kJ: kJ,
            portionGrams: grams,
            batch: batch,
            sourceType: .batch
        )
        context.insert(meal)
        return meal
    }
}
