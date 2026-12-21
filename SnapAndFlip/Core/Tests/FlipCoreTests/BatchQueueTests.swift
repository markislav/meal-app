import Foundation
import Synchronization
import Testing
@testable import FlipCore

final class StubValuer: Valuing {
    struct State { var current = 0, peak = 0, calls = 0 }
    let state = Mutex(State())
    let answer: @Sendable (Int) async throws(ValuationError) -> Valuation

    init(_ answer: @escaping @Sendable (_ call: Int) async throws(ValuationError) -> Valuation) { self.answer = answer }

    func value(_ request: ValuationRequest) async throws(ValuationError) -> Valuation {
        let call = state.withLock { s in s.current += 1; s.calls += 1; s.peak = max(s.peak, s.current); return s.calls }
        defer { state.withLock { $0.current -= 1 } }
        return try await answer(call)
    }
}

@Suite(.timeLimit(.minutes(1))) struct BatchQueueTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "flip-\(UUID())")
    let fast = RetryPolicy(maxAttempts: 3, baseDelay: 0.01, maxDelay: 0.05, jitter: { 1 })

    func queue(_ valuer: StubValuer) throws -> BatchQueueActor {
        BatchQueueActor(store: try FileBatchStore(folder: folder), valuer: valuer, policy: fast)
    }
    @discardableResult func wait(_ queue: BatchQueueActor, until done: ([BatchJob]) -> Bool) async -> [BatchJob] {
        for await jobs in await queue.updates() where done(jobs) { return jobs }
        return []
    }

    @Test func neverRunsMoreThanThreeAtOnce() async throws {
        let v = try sample()
        let valuer = StubValuer { _ in try? await Task.sleep(for: .milliseconds(10)); return v }
        let queue = try queue(valuer)
        for _ in 0..<30 { try await queue.enqueue(id: UUID(), jpeg: Data([1]), cues: .init()) }
        await wait(queue) { $0.count == 30 && $0.allSatisfy { $0.status == .done } }
        #expect(valuer.state.withLock(\.peak) == 3)
        #expect(valuer.state.withLock(\.calls) == 30)
    }

    @Test func retriesServerErrorsThenSucceeds() async throws {
        let v = try sample()
        let queue = try queue(StubValuer { call throws(ValuationError) in if call < 3 { throw .server(status: 503) }; return v })
        try await queue.enqueue(id: UUID(), jpeg: Data([1]), cues: .init())
        let jobs = await wait(queue) { $0.first?.status == .done }
        #expect(jobs.first?.attempts == 2)
    }

    @Test func givesUpAfterTheLimitAndCanBeRetriedByHand() async throws {
        let v = try sample(), id = UUID()
        let valuer = StubValuer { call throws(ValuationError) in if call <= 3 { throw .server(status: 500) }; return v }
        let queue = try queue(valuer)
        try await queue.enqueue(id: id, jpeg: Data([1]), cues: .init())
        await wait(queue) { $0.first?.status == .failed }
        #expect(valuer.state.withLock(\.calls) == 3)
        await queue.retry([id])
        await wait(queue) { $0.first?.status == .done }
    }

    @Test func aBadTokenFailsAtOnce() async throws {
        let valuer = StubValuer { _ throws(ValuationError) in throw .unauthorised }
        let queue = try queue(valuer)
        try await queue.enqueue(id: UUID(), jpeg: Data([1]), cues: .init())
        await wait(queue) { $0.first?.status == .failed }
        #expect(valuer.state.withLock(\.calls) == 1)
    }

    @Test func lostSignalNeverUsesUpAttempts() async throws {
        let v = try sample()
        let queue = try queue(StubValuer { call throws(ValuationError) in if call < 8 { throw .offline }; return v })
        try await queue.enqueue(id: UUID(), jpeg: Data([1]), cues: .init())
        let jobs = await wait(queue) { $0.first?.status == .done }
        #expect(jobs.first?.attempts == 0)
    }

    @Test func waitsWhileOfflineAndResumes() async throws {
        let v = try sample()
        let valuer = StubValuer { _ in v }
        let queue = try queue(valuer)
        await queue.setOnline(false)
        try await queue.enqueue(id: UUID(), jpeg: Data([1]), cues: .init())
        try await Task.sleep(for: .milliseconds(50))
        #expect(valuer.state.withLock(\.calls) == 0)
        await queue.setOnline(true)
        await wait(queue) { $0.first?.status == .done }
    }

    @Test func survivesARestartMidFlight() async throws {
        let v = try sample(), id = UUID()
        let first = try queue(StubValuer { _ in try? await Task.sleep(for: .seconds(30)); return v })
        try await first.enqueue(id: id, jpeg: Data([1, 2]), cues: .init(textLines: ["AKUBRA"]))
        #expect(await first.snapshot.first?.status == .analyzing)

        let second = try queue(StubValuer { _ in v })
        await second.restore()
        let jobs = await wait(second) { $0.first?.status == .done }
        #expect(jobs.map(\.id) == [id])
        #expect(jobs.first?.cues.textLines == ["AKUBRA"])
        await first.cancel([id])
    }

    @Test func finishedResultsAreKeptUntilAcknowledged() async throws {
        let v = try sample(), id = UUID()
        let first = try queue(StubValuer { _ in v })
        try await first.enqueue(id: id, jpeg: Data([1]), cues: .init())
        await wait(first) { $0.first?.status == .done }

        let second = try queue(StubValuer { _ in v })
        await second.restore()
        #expect(await second.snapshot.first?.result == v)
        await second.acknowledge([id])
        #expect(await second.snapshot.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()) == ["jobs.json"])
    }

    @Test func aCancelledRunCannotFinishItsReplacement() async throws {
        let v = try sample(), id = UUID()
        let valuer = StubValuer { call throws(ValuationError) in
            if call == 1 { try? await Task.sleep(for: .seconds(30)); throw .unauthorised }
            try? await Task.sleep(for: .milliseconds(40))
            return v
        }
        let queue = try queue(valuer)
        try await queue.enqueue(id: id, jpeg: Data([1]), cues: .init())
        while valuer.state.withLock(\.calls) == 0 { await Task.yield() }
        await queue.cancel([id])
        #expect(await queue.snapshot.isEmpty)
        try await queue.enqueue(id: id, jpeg: Data([1]), cues: .init())
        let jobs = await wait(queue) { $0.first?.status == .done || $0.first?.status == .failed }
        #expect(jobs.first?.status == .done)
    }

    @Test func backoffDoublesUpToACap() {
        let policy = RetryPolicy(baseDelay: 2, maxDelay: 10, jitter: { 1 })
        #expect((1...5).map(policy.delay(afterAttempt:)) == [2, 4, 8, 10, 10])
    }
}
