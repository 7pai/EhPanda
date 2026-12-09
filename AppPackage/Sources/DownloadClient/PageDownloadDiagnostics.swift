import Foundation
import OSLogExt

private let logger = Logger(category: "PageDownloadDiagnostics")

/// The final attempt's timings. A failure before transfer has no transport or byte count.
struct PageDownloadDiagnostics {
    private(set) var attempt = 0
    private var resolveStart: Date?
    var resolveEnd: Date?
    var downloadStart: Date?
    var outcome = "failed"
    var fileURL: URL?

    mutating func beginAttempt(_ number: Int, date: Date) {
        attempt = number
        resolveStart = date
        resolveEnd = nil
        downloadStart = nil
    }

    func log(pageIndex: Int, workers: Int, transfer: InFlightPageTransfer?, date: Date) {
        let resolveMs = resolveStart.map({ (resolveEnd ?? date).timeIntervalSince($0) * 1_000 }) ?? 0
        let downloadMs = downloadStart.map({ date.timeIntervalSince($0) * 1_000 }) ?? 0
        let transport: String
        if downloadStart != nil, let transfer {
            transport = transfer.startedInBackground ? "bg" : "fg"
        } else {
            transport = fileURL == nil ? "none" : "cache"
        }
        let bytes = savedBytes() ?? (downloadStart == nil ? 0 : transfer?.bytesWritten ?? 0)
        logger.notice(
            """
            Page result=\(outcome, privacy: .public) pageIndex=\(pageIndex, privacy: .public) \
            attempt=\(attempt, privacy: .public) transport=\(transport, privacy: .public) \
            resolveMs=\(Int(max(0, resolveMs)), privacy: .public) \
            downloadMs=\(Int(max(0, downloadMs)), privacy: .public) \
            bytes=\(bytes, privacy: .public) workerCount=\(workers, privacy: .public)
            """
        )
    }

    private func savedBytes() -> Int64? {
        guard let fileURL else { return nil }
        do {
            return try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
        } catch {
            // The transfer byte count still describes a file removed before this diagnostic probe.
            return nil
        }
    }
}
