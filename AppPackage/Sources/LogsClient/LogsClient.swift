import AppModels
import AppTools
import ComposableArchitecture
import Foundation
import OSLogExt

private let logger = Logger(category: .init(describing: LogsClient.self))

public struct LogsClient: Sendable {
    /// Flushes the single process drain and returns all persisted entries awaiting publication
    /// to the live view, including entries an intervening diagnostic export already wrote.
    public var drainNewEntries: @Sendable (_ url: URL) async -> [AppActivityLog]
    /// Reads back a previously written per-run jsonl file.
    public var readRunFile: @Sendable (_ url: URL) async throws -> [AppActivityLog]
    /// Lists the persisted per-run log files, newest run first.
    public var listRunFiles: @Sendable () async -> [RunLogFile]
    /// Derives the next run count for the given day from the existing log files
    /// (`max + 1` among that day's files, or `1` — so the count resets each new day).
    ///
    /// Synchronous, because it is a directory listing and its caller needs the answer inside a
    /// reduce step: the pump establishes the run from the reduce that starts it, so the run is
    /// derived exactly once per process by construction rather than by whichever effect wins.
    public var nextRunCount: @Sendable (_ date: Date) -> Int
    /// The jsonl file URL for a given run.
    public var currentRunFileURL: @Sendable (_ runCount: Int, _ date: Date) -> URL
    public var exportDiagnosticLogs: @Sendable (_ scope: DiagnosticExportScope, _ summary: DiagnosticExportSummary)
        async throws -> URL
    public var pruneOldRunFiles: @Sendable (_ referenceDate: Date, _ maxAgeDays: Int, _ maxFileCount: Int,
                                            _ excludingURL: URL?) async -> Int
}

extension LogsClient {
    /// The one drain this process owns. One per process, exactly like the pump it serves: two
    /// drains would be two cursors, which is the split ownership `RunLogDrain` exists to end.
    private static let liveDrain = RunLogDrain(
        fetch: readProcessLogEntries(after:),
        append: appendEntries(_:to:)
    )
    private static let diagnosticFiles = DiagnosticLogFiles(
        logsDirectory: FileUtil.logsDirectoryURL,
        exportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("EhPandaDiagnostics")
    )

    /// Reads activity-log entries emitted by this process since `after` (or since boot when `after`
    /// is `nil`), sorted oldest-first.
    private static func readProcessLogEntries(after: Date?) throws -> [AppActivityLog] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position = after.map(store.position(date:))
            ?? store.position(timeIntervalSinceLatestBoot: .zero)
        let predicate = NSPredicate(format: "subsystem BEGINSWITH %@", Defaults.App.identifier)
        let entries = Array(try store.getEntries(at: position, matching: predicate))
        let logEntries = entries.compactMap({ $0 as? OSLogEntryLog })
        if logEntries.count != entries.count {
            logger.warning("""
                Some log entries could not be read as OSLogEntryLog. \
                Read \(logEntries.count, privacy: .public) of \(entries.count, privacy: .public).
                """)
        }
        let logs = logEntries
            .filter({ $0.subsystem.caseInsensitiveContains(Defaults.App.identifier) })
            .map(AppActivityLog.init(osLog:))
            .sorted(by: { $0.date < $1.date })
        guard let after else { return logs }
        return logs.filter({ $0.date > after })
    }

    /// Appends entries to a per-run jsonl file, creating it (and the logs directory) when needed.
    private static func appendEntries(_ logs: [AppActivityLog], to url: URL) throws {
        guard !logs.isEmpty else { return }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        var payload = Data()
        for log in logs {
            payload.append(try encoder.encode(log))
            payload.append(0x0A)
        }

        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            // Closing is best-effort after the authoritative append operations finish,
            // so a failure is logged rather than replacing the append's own outcome.
            defer {
                do {
                    try handle.close()
                } catch {
                    logger.error("Failed to close the run-file handle: \(error)")
                }
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
        } else {
            try payload.write(to: url, options: .atomic)
        }
    }

    public static let live: Self = .init(
        drainNewEntries: { url in await liveDrain.drainForPump(into: url) },
        readRunFile: { url in
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            return data.split(separator: 0x0A).compactMap { line -> AppActivityLog? in
                do {
                    return try decoder.decode(AppActivityLog.self, from: Data(line))
                } catch {
                    // A malformed line is intentionally skipped so the remaining run log stays readable.
                    return nil
                }
            }
        },
        listRunFiles: { DiagnosticLogFiles.runFiles(in: FileUtil.logsDirectoryURL) },
        nextRunCount: { date in
            let today = RunLogFile.dayString(for: date)
            let todayCounts = DiagnosticLogFiles.runFiles(in: FileUtil.logsDirectoryURL)
                .filter({ RunLogFile.dayString(for: $0.date) == today })
                .map(\.runCount)
            return (todayCounts.max() ?? 0) + 1
        },
        currentRunFileURL: { runCount, date in
            FileUtil.logsDirectoryURL.appendingPathComponent(
                RunLogFile.fileName(date: date, runCount: runCount)
            )
        },
        exportDiagnosticLogs: { scope, summary in
            try await diagnosticFiles.export(scope, summary: summary) { url in
                await liveDrain.flushForExport(into: url)
            }
        },
        pruneOldRunFiles: { date, days, count, excludingURL in
            await diagnosticFiles.prune(referenceDate: date, maxAgeDays: days, maxFileCount: count,
                                        excludingURL: excludingURL)
        }
    )
}

// MARK: API
public enum LogsClientKey: DependencyKey {
    public static let liveValue = LogsClient.live
    public static let previewValue = LogsClient.noop
    public static let testValue = LogsClient.unimplemented
}

extension DependencyValues {
    public var logsClient: LogsClient {
        get { self[LogsClientKey.self] }
        set { self[LogsClientKey.self] = newValue }
    }
}

// MARK: Test
extension LogsClient {
    public static let noop: Self = .init(
        drainNewEntries: { _ in [] },
        readRunFile: { _ in [] },
        listRunFiles: { [] },
        nextRunCount: { _ in 1 },
        currentRunFileURL: { _, _ in FileUtil.logsDirectoryURL },
        exportDiagnosticLogs: { _, _ in throw CocoaError(.fileNoSuchFile) },
        pruneOldRunFiles: { _, _, _, _ in 0 }
    )

    public static func placeholder<Result>() -> Result { fatalError() }

    public static let unimplemented: Self = .init(
        drainNewEntries: IssueReporting.unimplemented(placeholder: placeholder()),
        readRunFile: IssueReporting.unimplemented(placeholder: placeholder()),
        listRunFiles: IssueReporting.unimplemented(placeholder: placeholder()),
        nextRunCount: IssueReporting.unimplemented(placeholder: placeholder()),
        currentRunFileURL: IssueReporting.unimplemented(placeholder: placeholder()),
        exportDiagnosticLogs: IssueReporting.unimplemented(placeholder: placeholder()),
        pruneOldRunFiles: IssueReporting.unimplemented(placeholder: 0)
    )
}
