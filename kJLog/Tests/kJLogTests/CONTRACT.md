# Sprint 1 test contract (@agent-qa → @agent-core)

The tests in this folder were written test-first: when they were written, the repo held no
production code. They compile against the API below. Implement it as written (or change
the tests and this file together).

Module name: `kJLog` (tests use `@testable import kJLog`).

Isolation: `BatchMathService`, `ModifierTag`, `LedgerCalendar` and the model initialisers must be
callable from nonisolated test code. If the target uses Xcode's default-MainActor isolation, mark
these `nonisolated`. Only `BackupService` is `@MainActor` (it works on `ModelContext`).

## Core/Services/BatchMathService.swift

```swift
enum BatchMathError: Error, Equatable {
    case invalidRawWeight          // raw <= 0 or non-finite
    case invalidEnergyDensity      // kJ/100g < 0 or non-finite (0 is valid)
    case invalidCookedWeight       // cooked <= 0 (incl. -0.0) or non-finite
    case invalidPortion            // portion < 0 or non-finite (0 is valid → 0 kJ)
    case insufficientRemaining(availableGrams: Double)
}

enum BatchMathService {
    static func totalKJ(rawWeightGrams: Double, kJPer100gRaw: Double) throws -> Double
    static func kJPerCookedGram(totalKJ: Double, cookedWeightGrams: Double) throws -> Double
    static func portionKJ(rawWeightGrams: Double, kJPer100gRaw: Double,
                          cookedWeightGrams: Double, portionGrams: Double) throws -> Double
    /// Half away from zero: 1162.5 → 1163. Do NOT use NumberFormatter's default .halfEven.
    static func displayKJ(_ kJ: Double) -> Int
    /// en_AU → "1,163 kJ". Grouped integer + " kJ".
    static func formattedKJ(_ kJ: Double, locale: Locale) -> String
    /// Density is fixed by the batch's cooked weight. Deducts from
    /// `batch.remainingCookedGrams`; on any throw the batch is not mutated.
    /// Validation order: portion, then cooked weight, then remaining.
    @discardableResult
    static func scoop(_ portionGrams: Double, from batch: BatchCook) throws -> Double
}
```

No result may ever be NaN or ±inf; if a computation would overflow, throw.
Remaining grams must not drift below zero after a scoop that empties the batch
(clamp tiny negative FP residue to 0).

## Core/Models

```swift
struct ModifierTag: Codable, Hashable, Sendable {
    var label: String
    var kJDelta: Double
}

@Model final class BatchCook {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    var rawWeightGrams: Double
    var kJPer100gRaw: Double
    var cookedWeightGrams: Double
    var remainingCookedGrams: Double
    var isOverrideLocked: Bool
    init(id: UUID = UUID(), name: String, createdAt: Date = .now,
         rawWeightGrams: Double, kJPer100gRaw: Double, cookedWeightGrams: Double,
         remainingCookedGrams: Double? = nil,   // nil → cookedWeightGrams
         isOverrideLocked: Bool = false)
}

@Model final class MealEntry: LedgerTimestamped {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var name: String
    var kJ: Double
    var portionGrams: Double?
    var isOverrideLocked: Bool
    var modifierTags: [ModifierTag]      // order is significant
    var batch: BatchCook?
    init(id: UUID = UUID(), timestamp: Date = .now, name: String, kJ: Double,
         portionGrams: Double? = nil, isOverrideLocked: Bool = false,
         modifierTags: [ModifierTag] = [], batch: BatchCook? = nil)
}

@Model final class StaplePreset {
    @Attribute(.unique) var id: UUID
    var name: String
    var kJPer100g: Double
    var defaultPortionGrams: Double
    var isOverrideLocked: Bool
    var modifierTags: [ModifierTag]
    init(id: UUID = UUID(), name: String, kJPer100g: Double, defaultPortionGrams: Double,
         isOverrideLocked: Bool = false, modifierTags: [ModifierTag] = [])
}
```

## Core/Services/BackupService.swift

```swift
@MainActor enum BackupService {
    static func exportJSON(from context: ModelContext) throws -> Data
    static func importJSON(_ data: Data, into context: ModelContext) throws
}
```

- Lossless: Dates must round-trip to the exact `Double` (fractional seconds kept —
  plain `.iso8601` loses them), Doubles exact, `MealEntry.batch` relinked by id.
- Import is an upsert by `id`: importing the same file twice creates no duplicates.
- Import is atomic: malformed JSON throws and leaves the store unchanged
  (decode fully before inserting).
- Locked overrides are restored as stored, never recomputed.
- No `kcal`/`calorie` keys anywhere in the payload.

## Ledger day boundaries (suggested: Core/Services/LedgerCalendar.swift)

```swift
protocol LedgerTimestamped {
    var timestamp: Date { get }
    var kJ: Double { get }
}

struct LedgerCalendar: Sendable {
    static let sydney: LedgerCalendar          // Australia/Sydney, ignores device zone
    let timeZone: TimeZone
    init(timeZone: TimeZone)
    /// [local midnight, next local midnight). 23 h / 25 h on DST days.
    func dayInterval(containing date: Date) -> DateInterval
    /// Half-open: the next midnight is NOT in the day. (DateInterval.contains is
    /// closed at `end` — don't use it for this.)
    func contains(_ date: Date, inDayContaining reference: Date) -> Bool
    /// Keyed by the day's start instant.
    func dailyTotals<S: Sequence>(_ items: S) -> [Date: Double] where S.Element: LedgerTimestamped
}
```

HealthKitManager should build its daily predicates / `HKStatisticsCollectionQuery`
anchors from `LedgerCalendar.sydney.dayInterval(containing:)` so intake and burn
share the same boundaries.

## SourceComplianceTests

Scans `kJLog/` (excluding `Tests/`) from the host filesystem. Fails on any
`kcal`/`calorie`/`4.184`, on networking outside `Features/Capture/`, on networking in any
file that imports HealthKit, and on common third-party analytics SDK imports.

## Features/Capture (Sprint 2, @agent-vision; tests: TakeawayTemplatesTests.swift)

- `TakeawayTemplates.all` ships names and chips only. Every `defaultKJ` and chip `kJMagnitude`
  is `nil` until the user enters it (rule 2). User values persist as a per-unit
  `StaplePreset` (same `id` as the template, category `"Takeaway"`, `kJPerUnit` = `defaultKJ`,
  `modifierTags` = signed chip deltas, `isOverrideLocked = true`), so backups cover them.
- `TakeawayMath.result(for:selection:)` = base + Σ applied deltas in template order. It throws
  `TakeawayMathError` for a missing or invalid base or chip value, an unknown chip, or a
  total below 0. It never clamps or returns a placeholder 0. `TakeawaySelection` is a value
  type, so toggling never mutates the template.
- Logging writes `MealEntry(name:kJ:modifierTags:sourceType: .takeaway)`.
- Cloud Vision: `CloudVisionConsent` defaults to not granted. A sender must take a
  `CloudVisionConsentGrant`, which only `CloudVisionConsent.grant()` can produce. The only
  implementation, `CloudVisionAssistStub`, never transmits.
