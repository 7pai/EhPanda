import Foundation

/// Incoming bytes across all workers for one gallery, averaged over the last three seconds.
struct DownloadSpeedTracker: Sendable {
    private struct Sample: Sendable {
        let date: Date
        let bytes: Int64
    }

    private static let window: TimeInterval = 3
    private var samples = [Sample]()

    /// Each URLSession attempt has its own monotonically increasing byte counter.
    @discardableResult
    mutating func record(bytesWritten: Int64, previous: inout Int64, at date: Date) -> Bool {
        guard bytesWritten > previous else { return false }
        samples.removeAll(where: { date.timeIntervalSince($0.date) >= Self.window })
        samples.append(Sample(date: date, bytes: bytesWritten - previous))
        previous = bytesWritten
        return true
    }

    func bytesPerSecond(at date: Date) -> Int64? {
        let bytes = samples.reduce(0.0) { total, sample in
            let age = date.timeIntervalSince(sample.date)
            return (0..<Self.window).contains(age) ? total + Double(sample.bytes) : total
        }
        guard bytes > 0 else { return nil }
        return max(1, Int64(exactly: (bytes / Self.window).rounded(.down)) ?? .max)
    }
}

extension DownloadCoordinator {
    func downloadSpeed(for gid: String) -> Int64? {
        downloadSpeeds[gid]?.bytesPerSecond(at: now())
    }

    /// A final tick also publishes expiration when a silent transfer sends no further callbacks.
    func startSpeedUpdatesIfNeeded() {
        guard speedUpdateTask == nil else { return }
        speedUpdateTask = Task { [weak self, clock] in
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self, await self.publishDownloadSpeeds() else { return }
            }
        }
    }

    private func publishDownloadSpeeds() async -> Bool {
        guard !Task.isCancelled else { return false }
        let date = now()
        downloadSpeeds = downloadSpeeds.filter({ $0.value.bytesPerSecond(at: date) != nil })
        let hasSamples = !downloadSpeeds.isEmpty
        if !hasSamples { speedUpdateTask = nil }
        await notifyObservers()
        return hasSamples
    }
}
