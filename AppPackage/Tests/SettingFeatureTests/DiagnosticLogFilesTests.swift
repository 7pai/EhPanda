import AppModels
import Foundation
@testable import LogsClient
import OSLog
import Synchronization
import Testing

@Suite
struct DiagnosticLogFilesTests {
    @Test
    func credentialsAreRedactedAndOperationalContextSurvives() {
        let message = """
            https://node.hath.network/file?password=s1&pass=s2&token=s3&sk=s4&page=32
            ipb_member_id=s5; ipb_pass_hash=s6; igneous=s7
            Cookie: session=s8; unrelated=s9
            Set-Cookie: s10; HttpOnly
            AUTHORIZATION: Basic s11
                s12
            HTTP 403 elapsed=425ms error=-1001
            """
        let expected = """
            https://node.hath.network/file?password=[REDACTED]&pass=[REDACTED]&token=[REDACTED]&sk=[REDACTED]&page=32
            ipb_member_id=[REDACTED]; ipb_pass_hash=[REDACTED]; igneous=[REDACTED]
            Cookie: [REDACTED]
            Set-Cookie: [REDACTED]
            AUTHORIZATION: [REDACTED]
            HTTP 403 elapsed=425ms error=-1001
            """
        #expect(DiagnosticLogSanitizer.sanitize(message) == expected)
    }

    @Test
    func quotedCredentialsAndLocalHomeNamesAreRedacted() {
        let message = #"token="value \"with\" spaces" password='two words' path=/Users/Test Account/Logs/archived"#
        let expected = "token=[REDACTED] password=[REDACTED] path=/Users/[REDACTED]/Logs/archived"
        #expect(DiagnosticLogSanitizer.sanitize(message) == expected)
    }

    @Test
    func recentExportDrainsCurrentFileBeforeSelectingNewestFive() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for sequence in 1...5 {
            try Self.entry("marker-\(sequence)").write(to: fixture.runURL(sequence))
        }
        let current = fixture.runURL(6)
        let finalEntry = try Self.entry("marker-6 sk=latest-secret HTTP 403")
        let drained = Mutex([URL]())
        let url = try await fixture.files.export(
            .recentRuns(currentRunURL: current), summary: fixture.summary
        ) { url in
            drained.withLock({ $0.append(url) })
            do {
                try finalEntry.write(to: url)
            } catch {
                Issue.record(error)
            }
        }
        let report = try String(contentsOf: url, encoding: .utf8)
        #expect(drained.withLock({ $0 }) == [current])
        #expect(report.hasPrefix("[Environment]"))
        #expect(report.contains("runFileCount=6"))
        #expect(report.contains("buildNumber=159"))
        #expect(report.contains("galleryHost=ExHentai"))
        #expect(!report.contains("marker-1"))
        #expect(!report.contains("latest-secret"))
        #expect(report.contains("HTTP 403"))
        #expect(!report.contains(fixture.root.path))
        let markers = try (2...6).map { sequence in
            try #require(report.range(of: "marker-\(sequence)")?.lowerBound)
        }
        #expect(markers == markers.sorted())
        #expect(report.contains(current.lastPathComponent))
        #expect(report.components(separatedBy: "entries=1").count - 1 == 5)
    }

    @Test
    func currentExportIncludesFirstDrainOnAFreshInstall() async throws {
        let fixture = try Fixture(createLogs: false)
        defer { fixture.cleanUp() }
        let active = fixture.runURL(1)
        let entry = try Self.entry("first tick")
        let url = try await fixture.files.export(
            .currentView(selectedRunURL: nil, currentRunURL: active), summary: fixture.summary
        ) { url in
            do {
                try FileManager.default.createDirectory(at: fixture.logs, withIntermediateDirectories: true)
                try entry.write(to: url)
            } catch {
                Issue.record(error)
            }
        }
        let report = try String(contentsOf: url, encoding: .utf8)
        #expect(report.contains("runFileCount=1"))
        #expect(report.contains("first tick"))
    }

    @Test
    func archivedSelectionReplacesOldExportAndNeverDrainsLiveRun() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let archived = fixture.runURL(1)
        try Self.entry("archived-message").write(to: archived)
        let stale = try await fixture.files.export(
            .currentView(selectedRunURL: nil, currentRunURL: nil), summary: fixture.summary
        ) { _ in Issue.record("An empty scope has no current run to flush") }
        let empty = try String(contentsOf: stale, encoding: .utf8)
        #expect(empty.contains("[No log entries]"))
        #expect(empty.contains("buildNumber=159"))

        let result = try await fixture.files.export(
            .currentView(selectedRunURL: archived, currentRunURL: fixture.runURL(2)),
            summary: fixture.summary
        ) { _ in Issue.record("An archived selection cannot consume the live run's cursor") }
        let report = try String(contentsOf: result, encoding: .utf8)
        #expect(report.contains("archived-message"))
        #expect(!report.contains("[No log entries]"))
        let exports = try FileManager.default.contentsOfDirectory(atPath: result.deletingLastPathComponent().path)
        #expect(exports == [result.lastPathComponent])
    }

    @Test
    func oversizedRunKeepsItsRecentEntriesWithinTheByteLimit() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let archived = fixture.runURL(1)
        let limit = 2 * 1024 * 1024
        var data = try Self.entry(String(repeating: "x", count: limit + 100))
        data.append(try Self.entry("final-marker"))
        try data.write(to: archived)
        let url = try await fixture.files.export(
            .currentView(selectedRunURL: archived, currentRunURL: nil), summary: fixture.summary
        ) { _ in Issue.record("An archived run has no live entries") }
        let report = try Data(contentsOf: url)
        let text = try #require(String(data: report, encoding: .utf8))
        #expect(report.count <= limit)
        #expect(text.localizedCaseInsensitiveContains("truncated"))
        #expect(text.contains("final-marker"))
    }

    @Test
    func pruneHonorsAgeCountAndActiveFileWhilePreservingUnrelatedItems() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let expired = fixture.runURL(1, ageDays: 9)
        let active = fixture.runURL(2, ageDays: 8)
        let unrelated = fixture.logs.appending(path: "notes.jsonl")
        let trailingDot = fixture.logs.appending(path: expired.lastPathComponent + ".")
        let folder = fixture.runURL(3, ageDays: 10)
        let child = folder.appending(path: "child")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in [expired, active, unrelated, trailingDot, child] {
            try Data().write(to: url)
        }
        let expiredCount = await fixture.files.prune(
            referenceDate: fixture.date, maxAgeDays: 7, maxFileCount: 30, excludingURL: active
        )
        #expect(expiredCount == 1)
        #expect(!FileManager.default.fileExists(atPath: expired.path))
        for sequence in 1...31 {
            try Data().write(to: fixture.runURL(sequence))
        }
        let count = await fixture.files.prune(
            referenceDate: fixture.date, maxAgeDays: 7, maxFileCount: 30, excludingURL: active
        )
        #expect(count == 2)
        for url in [fixture.runURL(1), fixture.runURL(2)] {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        for url in [active, unrelated, trailingDot, child, fixture.runURL(3), fixture.runURL(31)] {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test
    func pruneLeavesLegacyLowercaseDirectoryIntact() async throws {
        let fixture = try Fixture(createLogs: false)
        defer { fixture.cleanUp() }
        let legacy = fixture.root.appending(path: "logs")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let oldFile = legacy.appending(path: fixture.runURL(1, ageDays: 10).lastPathComponent)
        try Data().write(to: oldFile)
        let count = await fixture.files.prune(
            referenceDate: fixture.date, maxAgeDays: 7, maxFileCount: 30, excludingURL: nil
        )
        #expect(count == 0)
        #expect(FileManager.default.fileExists(atPath: oldFile.path))
    }

    private static func entry(_ message: String) throws -> Data {
        let entry = AppActivityLog(date: .distantPast, category: "Download", level: .notice, message: message)
        var data = try JSONEncoder().encode(entry)
        data.append(0x0A)
        return data
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let files: DiagnosticLogFiles
        let logs: URL

        init(createLogs: Bool = true) throws {
            logs = root.appending(path: "Logs")
            files = DiagnosticLogFiles(logsDirectory: logs, exportDirectory: root.appending(path: "exports"))
            try FileManager.default.createDirectory(at: createLogs ? logs : root, withIntermediateDirectories: true)
        }

        func runURL(_ sequence: Int, ageDays: Int = 0) -> URL {
            let offset = sequence - 60 - ageDays * 86_400
            let name = RunLogFile.fileName(date: date.addingTimeInterval(Double(offset)), runCount: sequence)
            return logs.appending(path: name)
        }

        var summary: DiagnosticExportSummary {
            .init(
                exportDate: date, appVersion: "3.0.0", buildNumber: "159", systemVersion: "26.0.1",
                deviceModel: "iPhone", galleryHost: .exhentai, downloadThreadLimit: 3,
                downloadAllowCellular: false, downloadAutoRetryFailedPages: true, bypassSNIFiltering: false,
                verboseDiagnostics: true, runFileCount: 0
            )
        }

        func cleanUp() {
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record(error)
            }
        }
    }
}
