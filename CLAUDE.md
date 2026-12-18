# kJ Log — Native iOS Architecture & Agent Contract

## Mission
Build **kJ Log**, a zero-bloat, offline-first native iOS 18+ meal tracker tailored for kilojoule precision, raw-to-cooked batch math, deconstructed takeaway modifications, high-volume low-kJ staples, and live Apple Watch HealthKit sync.

## Hard Non-Negotiables
1. **Kilojoules (kJ) ONLY:** Never introduce calories/kcal, unit toggles, or hidden 4.184 conversions. All storage, math, HealthKit queries, and UI display strictly use `kJ`.
2. **Exact Packet Specs Over Averages:** Do not silently inject generic nutritional baselines. User-entered packet specs and explicit manual overrides (`isOverrideLocked = true`) are the source of truth.
3. **Targets (Default Values, Editable in Settings):**
   - Daily Intake Budget: `6,000 kJ`
   - Active Energy Burn Goal: `3,180 kJ` (HealthKit `.kilojoule()`)
   - Step Goal: `20,000 steps` (HealthKit)
4. **Offline-First & 7-Day Provisioning Safety:** All data persists locally in SwiftData. Include full local JSON export/import so sideloaded builds never lose data when Xcode provisioning profiles expire.
5. **Privacy & Entitlements:** HealthKit data MUST never leave the device, sync to third-party analytics, or be sent to any AI/LLM endpoint. Any optional Vision/AI photo or text fallback requires an explicit opt-in consent prompt before transmitting data.

## Tech Stack
- **Platform:** iOS 18.0+ / Swift 6 / SwiftUI / SwiftData / HealthKit
- **State:** `@Observable` (no legacy `ObservableObject` unless required by a system delegate)
- **Concurrency:** Swift Structured Concurrency (`async/await`, `@MainActor` for UI, `actor` for HealthKit/Persistence services)
- **Testing:** XCTest (pure logic tests for math & date boundaries)

## Directory Structure
```text
kJLog/
├── App/
│   ├── kJLogApp.swift
│   ├── kJLog.entitlements
│   └── Info.plist
├── Core/
│   ├── Models/          # @Model SwiftData schemas (@agent-core)
│   ├── Services/        # BatchMathService, BackupService (@agent-core)
│   └── Seeds/           # Default StaplePresets (@agent-core)
├── Health/
│   └── HealthKitManager.swift (@agent-health)
├── Features/
│   ├── Ledger/          # Home Dashboard, Rings, Feed (@agent-ui)
│   ├── BatchLab/        # Raw-to-Cooked UI (@agent-ui)
│   └── Capture/         # Plate-Snap, Clarifier, Takeaway Deconstructor (@agent-vision)
└── Tests/
    └── kJLogTests/      # Unit tests (@agent-qa)
