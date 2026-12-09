import AppModels
import Foundation
import OSLogExt

private let logger = Logger(category: "DiagnosticLogExporter")

enum DiagnosticLogExporter {
    private static let tailByteLimit = 2 * 1_024 * 1_024
    private static let filePrefix = "ehpanda-diagnostics-"

    static func write(summary: DiagnosticExportSummary, runs: [RunLogFile], directory: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        for old in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        where old.pathExtension == "log" && old.lastPathComponent.hasPrefix(filePrefix) {
            if try old.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                try manager.removeItem(at: old)
            }
        }

        let date = summary.exportDate.ISO8601Format().replacingOccurrences(of: ":", with: "")
        let url = directory.appendingPathComponent("\(filePrefix)\(date)-\(UUID().uuidString.prefix(8)).log")
        try Data("\(summary.formattedHeader)\n".utf8).write(to: url, options: .atomic)
        let output = try FileHandle(forWritingTo: url)
        defer { close(output) }
        try output.seekToEnd()

        var hasEntries = false
        for run in runs {
            let section: Section
            do {
                section = try readTail(of: run)
            } catch {
                let code = (error as NSError).code
                let runCount = run.runCount
                logger.warning("Cannot read run \(runCount, privacy: .public): \(code, privacy: .public)")
                continue
            }
            let name = run.url.lastPathComponent
            let header = "\n[Run \(name) start=\(run.date.ISO8601Format()) entries=\(section.count)]\n"
            try output.write(contentsOf: Data(header.utf8))
            if section.truncated {
                try output.write(contentsOf: Data("[Earlier entries truncated at the 2 MiB run limit]\n".utf8))
            }
            try output.write(contentsOf: section.lines)
            hasEntries = hasEntries || section.count > 0
        }
        if !hasEntries {
            try output.write(contentsOf: Data("\n[No log entries]\n".utf8))
        }
        return url
    }

    private struct Section {
        var lines = Data()
        var count = 0
        let truncated: Bool
    }

    /// Seek before decoding, so a single huge JSON line cannot force a whole-file allocation.
    /// One look-behind byte distinguishes a line boundary from a partial first record.
    private static func readTail(of run: RunLogFile) throws -> Section {
        let handle = try FileHandle(forReadingFrom: run.url)
        defer { close(handle) }
        let size = try handle.seekToEnd()
        let truncated = size > UInt64(tailByteLimit)
        let offset = truncated ? size - UInt64(tailByteLimit) - 1 : 0
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: Int(size - offset)) ?? Data()
        var tail = data[...]
        if truncated {
            tail = tail.drop(while: { $0 != 0x0A }).dropFirst()
        }

        let decoder = JSONDecoder()
        var section = Section(truncated: truncated)
        for line in tail.split(separator: 0x0A) {
            let entry: AppActivityLog
            do {
                entry = try decoder.decode(AppActivityLog.self, from: line)
            } catch {
                // Match the on-device viewer: an incomplete or malformed record has no safe text.
                continue
            }
            let category = singleLine(DiagnosticLogSanitizer.sanitize(entry.category))
            let message = singleLine(DiagnosticLogSanitizer.sanitize(entry.message))
            let timestamp = entry.date.ISO8601Format(.init(includingFractionalSeconds: true))
            let level = String(localized: entry.level.title)
            section.lines.append(contentsOf: "\(timestamp) [\(level)] [\(category)] \(message)\n".utf8)
            section.count += 1
        }
        return section
    }

    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: "\\n")
    }

    private static func close(_ handle: FileHandle) {
        do {
            try handle.close()
        } catch {
            let code = (error as NSError).code
            logger.error("Failed to close diagnostic file: \(code, privacy: .public)")
        }
    }
}
