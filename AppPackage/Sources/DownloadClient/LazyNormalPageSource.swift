import Foundation

/// A gallery run shares one thumbnail map per directory page across all its image workers.
actor LazyNormalPageSource {
    typealias FetchPage = @Sendable (_ pageNumber: Int) async throws -> [Int: URL]

    private struct Request {
        let task: Task<[Int: URL], any Error>
        var readers: Int
    }

    private let fetchPage: FetchPage
    private var pages: [Int: [Int: URL]]
    private var requests: [Int: Request] = [:]

    init(firstPageNumber: Int, firstPage: [Int: URL], fetchPage: @escaping FetchPage) {
        pages = [firstPageNumber: firstPage]
        self.fetchPage = fetchPage
    }

    func thumbnailURL(index page: Int, pageNumber: Int) async throws -> URL? {
        try Task.checkCancellation()
        if let urls = pages[pageNumber] { return urls[page] }

        let task: Task<[Int: URL], any Error>
        if let request = requests[pageNumber] {
            task = request.task
            requests[pageNumber]?.readers += 1
        } else {
            task = Task { [fetchPage] in try await fetchPage(pageNumber) }
            requests[pageNumber] = Request(task: task, readers: 1)
        }
        do {
            let urls = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                Task { await self.cancelReader(of: task, pageNumber: pageNumber) }
            }
            if requests[pageNumber]?.task == task {
                pages[pageNumber] = urls
                requests[pageNumber] = nil
            }
            try Task.checkCancellation()
            return urls[page]
        } catch {
            // A late waiter from a failed fetch must not evict an already-started retry.
            if requests[pageNumber]?.task == task { requests[pageNumber] = nil }
            throw error
        }
    }

    private func cancelReader(of task: Task<[Int: URL], any Error>, pageNumber: Int) {
        guard requests[pageNumber]?.task == task else { return }
        requests[pageNumber]?.readers -= 1
        if requests[pageNumber]?.readers == 0 {
            requests[pageNumber] = nil
            task.cancel()
        }
    }
}
