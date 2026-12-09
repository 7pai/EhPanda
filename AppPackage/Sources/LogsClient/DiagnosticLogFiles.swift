import AppModels
import AppTools
import Darwin
import Foundation
import OSLogExt

private let logger = Logger(category: "DiagnosticLogFiles")

/// Serializes retention and export snapshots. The only suspension is the current-run flush,
/// before reading files or touching the share directory.
actor DiagnosticLogFiles {
    private let logsDirectory: URL
    private let exportDirectory: URL

    init(logsDirectory: URL, exportDirectory: URL) {
        self.logsDirectory = logsDirectory
        self.exportDirectory = exportDirectory
    }

    func export(
        _ scope: DiagnosticExportScope,
        summary: DiagnosticExportSummary,
        drainCurrentRun: @Sendable (URL) async -> Void
    ) async throws -> URL {
        var files = Self.runFiles(in: logsDirectory)
        if let currentURL = scope.currentRunURL, let current = RunLogFile(fileURL: currentURL),
           canFlush(currentURL) {
            // The first flush may create the file. Include it when deciding whether this scope
            // needs the flush, then rescan for the actual results and persisted file count.
            let candidates = files.filter({ !Self.sameFile($0.url, currentURL) }) + [current]
            let selection = scope.runs(from: candidates.sorted(by: Self.newestFirst))
            if selection.contains(where: { Self.sameFile($0.url, currentURL) }) {
                await drainCurrentRun(currentURL)
                files = Self.runFiles(in: logsDirectory)
            }
        }
        var snapshot = summary
        snapshot.runFileCount = files.count
        return try DiagnosticLogExporter.write(
            summary: snapshot, runs: scope.runs(from: files).reversed(), directory: exportDirectory
        )
    }

    func prune(referenceDate: Date, maxAgeDays: Int, maxFileCount: Int, excludingURL: URL?) -> Int {
        // Keep deletions anchored to the opened directory even if its path is later replaced
        // with a symlink. unlinkat without AT_REMOVEDIR cannot remove a directory.
        let descriptor = open(logsDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return 0 }
        defer { close(descriptor) }
        let files = Self.runFiles(in: logsDirectory)
        let protectedPath = excludingURL.map(Self.canonicalPath)
        let protected = files.first(where: { Self.canonicalPath($0.url) == protectedPath })
        var remainingSlots = max(0, max(0, maxFileCount) - (protected == nil ? 0 : 1))
        let cutoff = referenceDate.addingTimeInterval(-Double(max(0, maxAgeDays)) * 86_400)
        var deleted = 0
        for file in files where file != protected {
            if file.date >= cutoff, remainingSlots > 0 {
                remainingSlots -= 1
                continue
            }
            let name = file.url.lastPathComponent
            if unlinkat(descriptor, name, 0) == 0 {
                deleted += 1
            } else {
                let code = errno
                logger.error("Failed to prune run \(name, privacy: .public): errno \(code, privacy: .public)")
            }
        }
        return deleted
    }

    static func runFiles(in directory: URL) -> [RunLogFile] {
        do {
            guard try isLogsDirectory(directory) else { return [] }
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
            )
            return urls.compactMap { url -> RunLogFile? in
                guard url.pathExtension == Defaults.FilePath.activityLogExtension,
                      let file = RunLogFile(fileURL: url)
                else { return nil }
                do {
                    return try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true ? file : nil
                } catch {
                    // Files can disappear independently between listing and inspecting their type.
                    return nil
                }
            }
            .sorted(by: newestFirst)
        } catch {
            // A fresh install has no Logs directory until the first successful drain.
            return []
        }
    }

    private func canFlush(_ url: URL) -> Bool {
        guard Self.sameFile(url.deletingLastPathComponent(), logsDirectory) else { return false }
        do {
            guard try Self.isLogsDirectory(logsDirectory) else { return false }
            return try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    private static func isLogsDirectory(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.nameKey, .isDirectoryKey, .isSymbolicLinkKey])
        // On a case-insensitive volume the URL ending in Logs can resolve to a legacy "logs".
        return values.name == Defaults.FilePath.logs && values.isDirectory == true && values.isSymbolicLink != true
    }

    fileprivate static func sameFile(_ lhs: URL, _ rhs: URL?) -> Bool {
        lhs.standardizedFileURL.path == rhs?.standardizedFileURL.path
    }

    private static func canonicalPath(_ url: URL) -> String {
        // The same existing file can have different URL spellings on case-insensitive volumes.
        do {
            return try url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath ?? url.standardizedFileURL.path
        } catch {
            return url.standardizedFileURL.path
        }
    }

    private static func newestFirst(_ lhs: RunLogFile, _ rhs: RunLogFile) -> Bool {
        lhs.date != rhs.date ? lhs.date > rhs.date : lhs.runCount > rhs.runCount
    }
}

private extension DiagnosticExportScope {
    var currentRunURL: URL? {
        switch self {
        case .currentView(_, let current), .recentRuns(_, let current): current
        }
    }

    func runs(from files: [RunLogFile]) -> [RunLogFile] {
        switch self {
        case .currentView(let selected, let current):
            files.filter({ DiagnosticLogFiles.sameFile($0.url, selected ?? current) })
        case .recentRuns(let limit, _):
            Array(files.prefix(max(0, limit)))
        }
    }
}
