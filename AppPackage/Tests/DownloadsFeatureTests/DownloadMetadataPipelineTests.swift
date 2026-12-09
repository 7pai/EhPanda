@testable import DownloadClient
import Foundation
import Synchronization
import Testing

@Suite
struct DownloadMetadataPipelineTests {
    @Test
    func concurrentMetadataRequestsStayWithinThreePermits() async throws {
        let limiter = DownloadMetadataLimiter()
        let counter = RequestCounter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    try await limiter.withPermit { try await counter.run() }
                }
            }
            try await group.waitForAll()
        }
        #expect(await counter.peak <= 3)
        #expect(await counter.active == 0)
        #expect(await counter.completed == 24)
    }

    @Test
    func queuedCancellationDoesNotConsumeTheNextPermit() async throws {
        let limiter = DownloadMetadataLimiter(limit: 1)
        let entered = AsyncStream.makeStream(of: Void.self)
        let active = Task {
            try await limiter.withPermit {
                entered.continuation.finish()
                try await Task.sleep(for: .seconds(10))
            }
        }
        for await _ in entered.stream {}
        defer { active.cancel() }
        let waiting = Task {
            try await limiter.withPermit {
                Issue.record("A cancelled waiter entered the request")
            }
        }
        await Task.yield()
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        active.cancel()
        await #expect(throws: CancellationError.self) { try await active.value }
        let value = try await limiter.withPermit { 7 }
        #expect(value == 7)
    }

    @Test
    func firstDirectoryIsReadyAndLaterWorkersShareOneFetch() async throws {
        let calls = Mutex([Int]())
        let first = URL(filePath: "/first")
        let second = URL(filePath: "/second")
        let third = URL(filePath: "/third")
        let directory = LazyNormalPageSource(firstPageNumber: 2, firstPage: [81: first]) { number in
            calls.withLock({ $0.append(number) })
            try await Task.sleep(for: .milliseconds(10))
            return [121: second, 122: third]
        }
        #expect(try await directory.thumbnailURL(index: 81, pageNumber: 2) == first)
        #expect(calls.withLock({ $0 }) == [])
        async let firstWorker = directory.thumbnailURL(index: 121, pageNumber: 3)
        async let secondWorker = directory.thumbnailURL(index: 122, pageNumber: 3)
        let urls = try await [firstWorker, secondWorker]
        #expect(urls == [second, third])
        #expect(try await directory.thumbnailURL(index: 122, pageNumber: 3) == third)
        #expect(calls.withLock({ $0 }) == [3])
    }

    @Test
    func aFailedDirectoryFetchCanBeRetried() async throws {
        let calls = Mutex(0)
        let url = URL(filePath: "/recovered")
        let source = LazyNormalPageSource(firstPageNumber: 0, firstPage: [:]) { _ in
            let count = calls.withLock {
                $0 += 1
                return $0
            }
            guard count > 1 else { throw URLError(.timedOut) }
            return [41: url]
        }
        await #expect(throws: URLError.self) { try await source.thumbnailURL(index: 41, pageNumber: 1) }
        #expect(try await source.thumbnailURL(index: 41, pageNumber: 1) == url)
        #expect(calls.withLock({ $0 }) == 2)
    }
}

private actor RequestCounter {
    var active = 0
    var peak = 0
    var completed = 0

    func run() async throws {
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(5))
        completed += 1
    }
}
