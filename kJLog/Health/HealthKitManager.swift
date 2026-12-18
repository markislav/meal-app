//
//  HealthKitManager.swift
//  kJLog — Health (@agent-health)
//
//  Reads today's Active Energy (kJ) and Step Count from HealthKit, keeps them
//  live via HKObserverQuery + background delivery as the Apple Watch syncs,
//  and optionally writes Dietary Energy (kJ) back to Apple Health.
//
//  Rules this file follows (CLAUDE.md):
//  - Kilojoules only. Energy is read and written with
//    `HKUnit.jouleUnit(with: .kilo)`. There is no other energy unit and no conversion factor.
//  - HealthKit data never leaves the device. This file makes no network calls.
//

import Foundation
import HealthKit
import Observation

// MARK: - Public contract

/// What the UI and other features may use for Health data.
///
/// The protocol is `@MainActor` because conformers publish observable state
/// that SwiftUI reads on the main actor. A `@MainActor` class is `Sendable`,
/// so conformers satisfy the `Sendable` requirement without `@unchecked`.
@MainActor
protocol HealthDataProviding: Sendable {
    /// Active energy burned from local midnight until now, in kilojoules.
    var todayActiveEnergyKJ: Double { get }
    /// Steps taken from local midnight until now.
    var todaySteps: Int { get }
    /// `true` once the user has been through the HealthKit permission sheet.
    ///
    /// HealthKit never says whether *read* access was granted (a denied read
    /// just returns no samples). So this means "permission was requested",
    /// not "every type was allowed".
    var isAuthorized: Bool { get }

    func requestAuthorization() async throws
    func refreshTodayMetrics() async
    func saveDietaryEnergy(kj: Double, date: Date) async throws
}

nonisolated enum HealthDataError: LocalizedError, Equatable, Sendable {
    case healthDataUnavailable
    case invalidEnergyValue(Double)
    case sharingNotAuthorized

    var errorDescription: String? {
        switch self {
        case .healthDataUnavailable:
            "Apple Health is not available on this device."
        case .invalidEnergyValue(let kj):
            "\(kj) kJ is not a valid energy amount. Enter a number above 0."
        case .sharingNotAuthorized:
            "kJ Log doesn't have permission to save Dietary Energy to Apple Health. You can allow it in Settings › Health › Data Access & Devices."
        }
    }

    /// Shared by the real manager and the mock so both reject the same input.
    static func validateDietaryEnergy(_ kj: Double) throws {
        guard kj.isFinite, kj > 0 else { throw HealthDataError.invalidEnergyValue(kj) }
    }
}

// MARK: - Metrics

/// The quantities kJ Log reads. Units are fixed here and nowhere else.
nonisolated enum HealthMetric: CaseIterable, Sendable {
    case activeEnergy
    case steps

    var identifier: HKQuantityTypeIdentifier {
        switch self {
        case .activeEnergy: .activeEnergyBurned
        case .steps: .stepCount
        }
    }

    var quantityType: HKQuantityType { HKQuantityType(identifier) }

    var unit: HKUnit {
        switch self {
        case .activeEnergy: HealthUnits.kilojoule
        case .steps: .count()
        }
    }
}

nonisolated enum HealthUnits {
    /// The only energy unit used anywhere in kJ Log: `HKUnit.kilojoule()`.
    static var kilojoule: HKUnit { .jouleUnit(with: .kilo) }
}

// MARK: - HealthKit store actor

/// Owns the `HKHealthStore` and every query. All HealthKit I/O happens here,
/// off the main actor.
actor HealthStoreService {
    private let store: HKHealthStore
    private var observerQueries: [HKObserverQuery] = []

    init(store: HKHealthStore = HKHealthStore()) {
        self.store = store
    }

    private static var readTypes: Set<HKObjectType> {
        Set(HealthMetric.allCases.map(\.quantityType))
    }

    private static var shareTypes: Set<HKSampleType> {
        [HKQuantityType(.dietaryEnergyConsumed)]
    }

    /// Today's query window: ledger midnight to now. Uses the same
    /// `LedgerCalendar` as the intake ledger so burn and intake share day
    /// boundaries (Australia/Sydney, whatever the device's time zone).
    /// Recomputed on every query, so it follows midnight.
    nonisolated static func todayInterval(now: Date = .now, ledger: LedgerCalendar = .sydney) -> DateInterval {
        DateInterval(start: ledger.dayInterval(containing: now).start, end: now)
    }

    // MARK: Authorization

    func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthDataError.healthDataUnavailable }
        try await store.requestAuthorization(toShare: Self.shareTypes, read: Self.readTypes)
    }

    /// `true` when the permission sheet has already been shown for every type
    /// kJ Log uses, i.e. HealthKit would not show it again.
    func hasCompletedAuthorizationRequest() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        let status = try? await store.statusForAuthorizationRequest(toShare: Self.shareTypes, read: Self.readTypes)
        return status == .unnecessary
    }

    // MARK: Reading

    /// Cumulative sum of `metric` from local midnight to now, in the metric's
    /// unit (kJ for active energy). No samples today returns 0.
    func todaySum(of metric: HealthMetric) async throws -> Double {
        let interval = Self.todayInterval()
        let predicate = HKQuery.predicateForSamples(
            withStart: interval.start,
            end: interval.end,
            options: .strictStartDate
        )

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: metric.quantityType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, statistics, error in
                if let error {
                    if let hkError = error as? HKError, hkError.code == .errorNoData {
                        continuation.resume(returning: 0)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                let value = statistics?.sumQuantity()?.doubleValue(for: metric.unit) ?? 0
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }

    // MARK: Live updates

    /// Registers an `HKObserverQuery` per metric and enables background
    /// delivery, so HealthKit wakes the app when the Watch syncs new samples.
    ///
    /// Call once per launch, as early as possible (from the App's init or
    /// `.task` on the root scene); HealthKit only delivers background updates
    /// to observer queries that are running. Calling it again does nothing.
    ///
    /// Observers start even if enabling background delivery fails (for example
    /// a build without the background-delivery entitlement); that error is
    /// thrown afterwards.
    func startObserving(onUpdate: @escaping @Sendable () async -> Void) async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthDataError.healthDataUnavailable }
        guard observerQueries.isEmpty else { return }

        for metric in HealthMetric.allCases {
            let query = HKObserverQuery(sampleType: metric.quantityType, predicate: nil) { _, completionHandler, error in
                let completion = ObserverCompletion(handler: completionHandler)
                guard error == nil else {
                    completion.finish()
                    return
                }
                Task {
                    await onUpdate()
                    // Always call this: HealthKit stops background delivery
                    // after repeated missed completion handlers.
                    completion.finish()
                }
            }
            store.execute(query)
            observerQueries.append(query)
        }

        // iOS caps some types (including steps and active energy) at hourly
        // background wake-ups; `.immediate` asks for the fastest allowed.
        // Foreground observer updates are not throttled.
        for metric in HealthMetric.allCases {
            try await store.enableBackgroundDelivery(for: metric.quantityType, frequency: .immediate)
        }
    }

    func stopObserving() async {
        for query in observerQueries {
            store.stop(query)
        }
        observerQueries.removeAll()
        try? await store.disableAllBackgroundDelivery()
    }

    // MARK: Writing

    /// Saves one Dietary Energy sample in kilojoules.
    func saveDietaryEnergy(kj: Double, date: Date) async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw HealthDataError.healthDataUnavailable }
        try HealthDataError.validateDietaryEnergy(kj)

        let type = HKQuantityType(.dietaryEnergyConsumed)
        guard store.authorizationStatus(for: type) == .sharingAuthorized else {
            throw HealthDataError.sharingNotAuthorized
        }

        let quantity = HKQuantity(unit: HealthUnits.kilojoule, doubleValue: kj)
        let sample = HKQuantitySample(type: type, quantity: quantity, start: date, end: date)
        try await store.save(sample)
    }
}

/// Carries HealthKit's observer completion handler into a `Task`. HealthKit
/// allows calling it from any thread, and it is called exactly once.
private nonisolated struct ObserverCompletion: @unchecked Sendable {
    let handler: () -> Void
    func finish() { handler() }
}

// MARK: - Live manager

/// The app's HealthKit source of truth for the UI.
///
/// Wiring (App layer):
/// ```swift
/// @State private var health = HealthKitManager()
/// // on launch:
/// .task { await health.start() }
/// // when the scene becomes active:
/// .onChange(of: scenePhase) { _, phase in
///     if phase == .active { Task { await health.refreshTodayMetrics() } }
/// }
/// ```
@MainActor
@Observable
final class HealthKitManager: HealthDataProviding {
    private(set) var todayActiveEnergyKJ: Double = 0
    private(set) var todaySteps: Int = 0
    private(set) var isAuthorized: Bool = false
    /// When today's figures were last read successfully.
    private(set) var lastRefreshed: Date?
    /// The last read or observer error, for an optional status line.
    private(set) var lastErrorDescription: String?

    @ObservationIgnored private let service: HealthStoreService
    @ObservationIgnored private var isObserving = false
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var dayChangeObserver: (any NSObjectProtocol)?

    init(service: HealthStoreService = HealthStoreService()) {
        self.service = service
    }

    /// Launch entry point. If permission was already requested on an earlier
    /// launch, starts live updates and loads today's figures. It never shows
    /// the permission sheet; call `requestAuthorization()` for that.
    func start() async {
        isAuthorized = await service.hasCompletedAuthorizationRequest()
        guard isAuthorized else { return }
        await startObserving()
        await refreshTodayMetrics()
    }

    func requestAuthorization() async throws {
        try await service.requestAuthorization()
        isAuthorized = await service.hasCompletedAuthorizationRequest()
        guard isAuthorized else { return }
        await startObserving()
        await refreshTodayMetrics()
    }

    func refreshTodayMetrics() async {
        guard isAuthorized else { return }

        refreshGeneration += 1
        let generation = refreshGeneration

        async let energyKJ = service.todaySum(of: .activeEnergy)
        async let steps = service.todaySum(of: .steps)

        do {
            let (energyValue, stepValue) = try await (energyKJ, steps)
            // A newer refresh started while this one was waiting; let it win.
            guard generation == refreshGeneration else { return }
            todayActiveEnergyKJ = energyValue
            todaySteps = Int(stepValue.rounded())
            lastRefreshed = .now
            lastErrorDescription = nil
        } catch {
            guard generation == refreshGeneration else { return }
            lastErrorDescription = error.localizedDescription
        }
    }

    func saveDietaryEnergy(kj: Double, date: Date) async throws {
        try await service.saveDietaryEnergy(kj: kj, date: date)
    }

    /// Stops observer queries and background delivery (for example if the
    /// user turns Health sync off in Settings).
    func stopObserving() async {
        if let dayChangeObserver {
            NotificationCenter.default.removeObserver(dayChangeObserver)
        }
        dayChangeObserver = nil
        isObserving = false
        await service.stopObserving()
    }

    private func startObserving() async {
        guard !isObserving else { return }
        isObserving = true

        // Midnight rollover: today's window restarts, so re-read at once
        // instead of showing yesterday's totals until the next Watch sync.
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshTodayMetrics()
            }
        }

        do {
            try await service.startObserving { [weak self] in
                await self?.refreshTodayMetrics()
            }
        } catch {
            lastErrorDescription = error.localizedDescription
        }
    }
}

// MARK: - Mock (Previews & tests)

#if DEBUG
/// In-memory stand-in for SwiftUI Previews and @agent-qa unit tests.
/// It never touches HealthKit.
@MainActor
@Observable
final class MockHealthKitManager: HealthDataProviding {
    struct DietaryEnergyEntry: Equatable, Sendable {
        let kj: Double
        let date: Date
    }

    var todayActiveEnergyKJ: Double
    var todaySteps: Int
    var isAuthorized: Bool

    /// If set, `requestAuthorization()` throws this instead of authorizing.
    var authorizationError: HealthDataError?
    /// If set, `saveDietaryEnergy` throws this after validation.
    var saveError: HealthDataError?
    /// If set, `refreshTodayMetrics()` applies these values, simulating a
    /// Watch sync.
    var nextRefresh: (activeEnergyKJ: Double, steps: Int)?

    private(set) var requestAuthorizationCallCount = 0
    private(set) var refreshCallCount = 0
    private(set) var savedDietaryEntries: [DietaryEnergyEntry] = []

    init(todayActiveEnergyKJ: Double = 0, todaySteps: Int = 0, isAuthorized: Bool = true) {
        self.todayActiveEnergyKJ = todayActiveEnergyKJ
        self.todaySteps = todaySteps
        self.isAuthorized = isAuthorized
    }

    func requestAuthorization() async throws {
        requestAuthorizationCallCount += 1
        if let authorizationError { throw authorizationError }
        isAuthorized = true
    }

    func refreshTodayMetrics() async {
        refreshCallCount += 1
        guard isAuthorized, let nextRefresh else { return }
        todayActiveEnergyKJ = nextRefresh.activeEnergyKJ
        todaySteps = nextRefresh.steps
    }

    func saveDietaryEnergy(kj: Double, date: Date) async throws {
        try HealthDataError.validateDietaryEnergy(kj)
        guard isAuthorized else { throw HealthDataError.sharingNotAuthorized }
        if let saveError { throw saveError }
        savedDietaryEntries.append(DietaryEnergyEntry(kj: kj, date: date))
    }
}

extension MockHealthKitManager {
    /// Mid-afternoon: partway to the 3,180 kJ burn and 20,000 step goals.
    static var preview: MockHealthKitManager {
        MockHealthKitManager(todayActiveEnergyKJ: 1_845, todaySteps: 11_420)
    }

    /// Both goals met.
    static var goalsMet: MockHealthKitManager {
        MockHealthKitManager(todayActiveEnergyKJ: 3_412, todaySteps: 21_087)
    }

    /// Permission not yet requested.
    static var unauthorized: MockHealthKitManager {
        MockHealthKitManager(isAuthorized: false)
    }
}
#endif
