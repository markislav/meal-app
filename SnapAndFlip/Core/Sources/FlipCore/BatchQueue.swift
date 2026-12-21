import Foundation

public struct BatchJob: Codable, Hashable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case queued, analyzing, done, failed }

    public let id: UUID
    public let createdAt: Date
    public var cues: CaptureCues
    public var status: Status = .queued
    /// Attempts that reached the backend and failed. Lost signal doesn't count.
    public var attempts = 0
    public var offlineAttempts = 0
    public var nextAttemptAt: Date?
    public var message: String?
    public var result: Valuation?
}

/// Where the queue lives between launches.
public protocol BatchStore: Sendable {
    func loadJobs() throws -> [BatchJob]
    func saveJobs(_ jobs: [BatchJob]) throws
    func loadImage(_ id: UUID) throws -> Data
    func saveImage(_ data: Data, id: UUID) throws
    func removeImage(_ id: UUID)
}

public struct FileBatchStore: BatchStore {
    private let folder: URL

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var index: URL { folder.appending(path: "jobs.json") }
    private func image(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).jpg") }

    public func loadJobs() throws -> [BatchJob] {
        guard FileManager.default.fileExists(atPath: index.path()) else { return [] }
        return try JSONDecoder().decode([BatchJob].self, from: Data(contentsOf: index))
    }
    public func saveJobs(_ jobs: [BatchJob]) throws { try JSONEncoder().encode(jobs).write(to: index, options: .atomic) }
    public func loadImage(_ id: UUID) throws -> Data { try Data(contentsOf: image(id)) }
    public func saveImage(_ data: Data, id: UUID) throws { try data.write(to: image(id), options: .atomic) }
    public func removeImage(_ id: UUID) { try? FileManager.default.removeItem(at: image(id)) }
}

public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// Multiplies each delay so that queued items don't all retry at the same instant.
    public var jitter: @Sendable () -> Double

    public init(maxAttempts: Int = 5, baseDelay: TimeInterval = 2, maxDelay: TimeInterval = 120,
                jitter: @escaping @Sendable () -> Double = { .random(in: 0.8...1.2) }) {
        self.maxAttempts = maxAttempts; self.baseDelay = baseDelay; self.maxDelay = maxDelay; self.jitter = jitter
    }

    public func delay(afterAttempt attempt: Int) -> TimeInterval {
        min(maxDelay, baseDelay * pow(2, Double(max(0, attempt - 1)))) * jitter()
    }
}

/// Values photos in the background, a few at a time, surviving bad reception and restarts.
/// Finished jobs stay until `acknowledge`, so a result can't be lost between here and the database.
public actor BatchQueueActor {
    private let store: any BatchStore
    private let valuer: any Valuing
    private let maxInFlight: Int
    private let policy: RetryPolicy

    private var jobs: [BatchJob] = []
    private var running: [UUID: (run: UUID, task: Task<Void, Never>)] = [:]
    private var wake: Task<Void, Never>?
    private var isOnline = true
    private var observers: [UUID: AsyncStream<[BatchJob]>.Continuation] = [:]

    public init(store: any BatchStore, valuer: any Valuing, maxInFlight: Int = 3, policy: RetryPolicy = RetryPolicy()) {
        self.store = store; self.valuer = valuer; self.maxInFlight = max(1, maxInFlight); self.policy = policy
    }

    public var snapshot: [BatchJob] { jobs }

    /// The current jobs straight away, then again after every change. Only the latest is kept for a slow reader.
    public func updates() -> AsyncStream<[BatchJob]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [BatchJob].self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        continuation.yield(jobs)
        return stream
    }

    /// Loads saved jobs and starts work. Anything interrupted mid-flight goes back in the queue.
    public func restore() {
        // An unreadable file means starting empty; the app re-queues unfinished items from its database.
        let saved = (try? store.loadJobs()) ?? []
        let known = Set(jobs.map(\.id))
        jobs = saved.filter { !known.contains($0.id) }.map { job in
            var job = job
            if job.status == .analyzing { job.status = .queued }
            job.nextAttemptAt = nil
            return job
        } + jobs
        changed()
    }

    public func enqueue(id: UUID, jpeg: Data, cues: CaptureCues) throws {
        guard !jobs.contains(where: { $0.id == id }) else { return }
        try store.saveImage(jpeg, id: id)
        jobs.append(BatchJob(id: id, createdAt: .now, cues: cues))
        changed()
    }

    public func retry(_ ids: Set<UUID>) {
        for i in jobs.indices where ids.contains(jobs[i].id) && jobs[i].status == .failed {
            jobs[i].status = .queued
            jobs[i].attempts = 0
            jobs[i].nextAttemptAt = nil
            jobs[i].message = nil
        }
        changed()
    }

    /// Drops jobs, stopping any in flight.
    public func cancel(_ ids: Set<UUID>) {
        for id in ids {
            running.removeValue(forKey: id)?.task.cancel()
            store.removeImage(id)
        }
        jobs.removeAll { ids.contains($0.id) }
        changed()
    }

    /// Call once finished results are safely stored elsewhere.
    public func acknowledge(_ ids: Set<UUID>) {
        let finished = ids.intersection(jobs.filter { $0.status == .done }.map(\.id))
        guard !finished.isEmpty else { return }
        jobs.removeAll { finished.contains($0.id) }
        changed()
    }

    public func setOnline(_ online: Bool) {
        let returned = online && !isOnline
        isOnline = online
        if returned {
            for i in jobs.indices where jobs[i].offlineAttempts > 0 {
                jobs[i].offlineAttempts = 0
                jobs[i].nextAttemptAt = nil
            }
        }
        changed()
    }

    // MARK: Work

    private func changed() {
        startReadyJobs()
        // If saving fails (a full disk), the work carries on in memory and the next change tries again.
        try? store.saveJobs(jobs)
        for observer in observers.values { observer.yield(jobs) }
    }

    private func startReadyJobs() {
        wake?.cancel()
        wake = nil
        guard isOnline else { return }
        let now = Date.now
        for i in jobs.indices where running.count < maxInFlight {
            guard jobs[i].status == .queued, jobs[i].nextAttemptAt.map({ $0 <= now }) ?? true else { continue }
            jobs[i].status = .analyzing
            jobs[i].nextAttemptAt = nil
            jobs[i].message = nil
            let job = jobs[i], run = UUID()
            running[job.id] = (run, Task { await self.perform(job, run: run) })
        }
        guard running.count < maxInFlight,
              let next = jobs.filter({ $0.status == .queued }).compactMap(\.nextAttemptAt).min() else { return }
        wake = Task {
            try? await Task.sleep(for: .seconds(max(0.01, next.timeIntervalSinceNow)))
            if !Task.isCancelled { self.changed() }
        }
    }

    private func perform(_ job: BatchJob, run: UUID) async {
        guard let jpeg = try? store.loadImage(job.id) else {
            finish(job.id, run: run, .failure(.rejected(message: "The saved photo is missing. Take it again.")))
            return
        }
        do {
            finish(job.id, run: run, .success(try await valuer.value(ValuationRequest(jpeg: jpeg, cues: job.cues))))
        } catch {
            finish(job.id, run: run, .failure(error))
        }
    }

    private func finish(_ id: UUID, run: UUID, _ outcome: Result<Valuation, ValuationError>) {
        // A cancelled job, or one queued again under the same id, must not be touched by an old run.
        guard running[id]?.run == run else { return }
        running[id] = nil
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }

        switch outcome {
        case .success(let valuation):
            jobs[i].status = .done
            jobs[i].result = valuation
            store.removeImage(id)
        case .failure(let error):
            jobs[i].message = error.message
            jobs[i].status = .queued
            switch error {
            case .offline:
                jobs[i].offlineAttempts += 1
                jobs[i].nextAttemptAt = .now + policy.delay(afterAttempt: jobs[i].offlineAttempts)
            case .rateLimited, .server:
                jobs[i].attempts += 1
                var delay = policy.delay(afterAttempt: jobs[i].attempts)
                if case .rateLimited(let after?) = error { delay = max(delay, after) }
                jobs[i].nextAttemptAt = .now + delay
                if jobs[i].attempts >= policy.maxAttempts { jobs[i].status = .failed }
            case .notConfigured, .unauthorised, .rejected, .unexpectedResponse:
                jobs[i].status = .failed
            }
            if jobs[i].status == .failed { jobs[i].nextAttemptAt = nil }
        }
        changed()
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }
}
