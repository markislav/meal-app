//
//  kJLogApp.swift
//  kJLog — App
//
//  Wires the app together: the SwiftData store, default staple seeding,
//  the HealthKit manager, and the root `ContentView` tab bar.
//
//  Rules this file follows (CLAUDE.md):
//  - Offline-first: one on-disk SwiftData store, no cloud sync.
//  - If the store cannot open, the app says so instead of silently starting
//    an empty in-memory store, which would look like the user's log was lost.
//

import OSLog
import SwiftData
import SwiftUI

@main
struct kJLogApp: App {
    @Environment(\.scenePhase) private var scenePhase

    /// `nil` only if the on-disk store failed to open; see `storeError`.
    private let modelContainer: ModelContainer?
    private let storeError: String?

    @State private var health: HealthKitManager

    private static let log = Logger(subsystem: "kJLog", category: "App")

    init() {
        do {
            let container = try ModelContainer(for: MealEntry.self, BatchCook.self, StaplePreset.self)
            modelContainer = container
            storeError = nil
            Self.seedDefaultStaples(in: container)
        } catch {
            Self.log.error("ModelContainer failed to open: \(error.localizedDescription, privacy: .public)")
            modelContainer = nil
            storeError = error.localizedDescription
        }

        let manager = HealthKitManager()
        _health = State(initialValue: manager)

        // Started from init, not from a view's `.task`, because HealthKit can
        // relaunch the app in the background to deliver observer updates, and
        // no scene appears then. Observer queries must be registered on every
        // launch for background delivery to keep working. `start()` never
        // shows the permission sheet and does nothing until permission has
        // been requested once.
        Task { await manager.start() }
    }

    var body: some Scene {
        WindowGroup {
            if let modelContainer {
                ContentView(health: health)
                    .environment(health)
                    .modelContainer(modelContainer)
            } else {
                StoreUnavailableView(message: storeError ?? "Unknown error.")
            }
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            // Returning to the foreground: the Watch may have synced while
            // the app was suspended, so re-read today's burn and steps.
            guard newPhase == .active, oldPhase != .active else { return }
            Task { await health.refreshTodayMetrics() }
        }
    }

    /// Runs once per launch. `seedIfNeeded` is idempotent and versioned, so it
    /// never resurrects deleted staples or overwrites user packet specs.
    /// A seeding failure is logged and does not block the app.
    @MainActor
    private static func seedDefaultStaples(in container: ModelContainer) {
        do {
            try DefaultStaples.seedIfNeeded(context: container.mainContext)
        } catch {
            log.error("Default staple seeding failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Shown when the local store cannot be opened. Nothing is created or
/// overwritten, so existing data stays on disk for a fixed build to read.
private struct StoreUnavailableView: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("Can't open your kJ Log", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text("Your data has not been changed. Restart the app; if this keeps happening, update to a newer build.\n\n\(message)")
        }
    }
}
