//
//  PreviewSampleData.swift
//  kJLog — Features/Ledger (@agent-ui)
//
//  In-memory SwiftData fixtures for SwiftUI Previews only. Values are
//  illustrative preview fixtures, not nutritional data used by the app.
//

#if DEBUG
import Foundation
import SwiftData

@MainActor
enum PreviewSampleData {
    static func makeContainer(
        meals: Bool = true,
        batches: Bool = true,
        overBudget: Bool = false
    ) -> ModelContainer {
        let container: ModelContainer
        do {
            container = try ModelContainer(
                for: MealEntry.self, BatchCook.self, StaplePreset.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
        } catch {
            fatalError("Preview container failed: \(error)")
        }
        let context = container.mainContext

        for seed in DefaultStaples.all {
            context.insert(seed.makeModel())
        }

        let dayStart = LedgerCalendar.sydney.dayInterval(containing: .now).start
        func at(_ hours: Double) -> Date { dayStart.addingTimeInterval(hours * 3_600) }

        var batch: BatchCook?
        if batches {
            let chicken = BatchCook(
                name: "Chicken breast",
                rawWeightGrams: 1_000,
                kJPer100gRaw: 460,
                cookedWeightGrams: 760,
                remainingCookedGrams: 610
            )
            context.insert(chicken)
            context.insert(BatchCook(
                name: "Jasmine rice",
                rawWeightGrams: 500,
                kJPer100gRaw: 1_480,
                cookedWeightGrams: 1_350
            ))
            batch = chicken
        }

        if meals {
            context.insert(MealEntry(
                timestamp: at(7.5),
                name: "Egg Whites",
                kJ: 182,
                portionGrams: 100,
                sourceType: .staple
            ))
            if let batch {
                context.insert(MealEntry(
                    timestamp: at(12.25),
                    name: batch.name,
                    kJ: 908,
                    portionGrams: 150,
                    modifierTags: [ModifierTag(label: "Hot sauce", kJDelta: 20)],
                    batch: batch,
                    sourceType: .batch
                ))
            }
            context.insert(MealEntry(
                timestamp: at(15),
                name: "Burger (deconstructed)",
                kJ: 2_400,
                isOverrideLocked: true,
                modifierTags: [
                    ModifierTag(label: "No mayo", kJDelta: -410),
                    ModifierTag(label: "No bun", kJDelta: -820),
                ],
                sourceType: .takeaway
            ))
            if overBudget {
                context.insert(MealEntry(
                    timestamp: at(19),
                    name: "Dinner out",
                    kJ: 3_300,
                    isOverrideLocked: true,
                    sourceType: .manual
                ))
            }
        }

        try? context.save()
        return container
    }
}
#endif
