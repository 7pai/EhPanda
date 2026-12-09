import AppModels
@testable import DownloadClient
import Foundation
import Testing

struct DownloadSpeedTrackerTests {
    @Test
    func aggregatesWorkersAndExpiresEarlierSamples() {
        var tracker = DownloadSpeedTracker()
        var first: Int64 = 0
        var second: Int64 = 0
        let start = Date(timeIntervalSince1970: 10)
        tracker.record(bytesWritten: 3_000, previous: &first, at: start)
        tracker.record(bytesWritten: 6_000, previous: &second, at: start.addingTimeInterval(1))
        #expect(tracker.bytesPerSecond(at: start.addingTimeInterval(2)) == 3_000)
        #expect(tracker.bytesPerSecond(at: start.addingTimeInterval(3)) == 2_000)
        #expect(tracker.bytesPerSecond(at: start.addingTimeInterval(4)) == nil)
    }

    @Test
    func delayedAndDuplicateTotalsDoNotDoubleCountOrExtendTheWindow() {
        var tracker = DownloadSpeedTracker()
        var previous: Int64 = 0
        let start = Date(timeIntervalSince1970: 10)
        tracker.record(bytesWritten: 300, previous: &previous, at: start)
        let next = start.addingTimeInterval(2)
        #expect(!tracker.record(bytesWritten: 100, previous: &previous, at: next))
        #expect(!tracker.record(bytesWritten: 300, previous: &previous, at: next))
        tracker.record(bytesWritten: 600, previous: &previous, at: next)
        #expect(tracker.bytesPerSecond(at: next) == 200)
        #expect(tracker.bytesPerSecond(at: start.addingTimeInterval(3)) == 100)
    }

    @Test
    func runtimeOptionsPreserveTheStoredLimitAndClampOnlyTheWorkerCount() {
        var setting = Setting()
        #expect(setting.downloadRequestOptions.workerCount == 4)
        #expect(!setting.downloadRequestOptions.verboseDiagnostics)
        setting.downloadThreadLimit = 1
        setting.isVerboseDiagnosticLogsEnabled = true
        #expect(setting.downloadRequestOptions.workerCount == 1)
        #expect(setting.downloadRequestOptions.verboseDiagnostics)
        #expect(DownloadRequestOptions(threadLimit: -5).workerCount == 1)
        #expect(DownloadRequestOptions(threadLimit: 100).workerCount == 10)
    }
}
