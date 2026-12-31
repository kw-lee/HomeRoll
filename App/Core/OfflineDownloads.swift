import Foundation

/// Only the scheduler runs on the main actor. Transfers and writes run in child tasks.
enum OfflineDownloads {
    static let levels = [4, 8, 12, 16, 24, 32]
    // Reserve the higher limits for adaptive probes on small thumbnails.
    static let thumbnailLevels = levels + [48, 64]
    static let initial = 8

    /// Probe one step at a time. Compare completed files per second within the same
    /// kind of download, so a few unusually large responses cannot trigger a ramp-up.
    struct Controller {
        private let steps: [Int]
        private(set) var limit: Int
        private(set) var mode: Int
        private var start: TimeInterval
        private var saved = 0, failed = 0
        private var latency = 0.0
        private var reference: (rate: Double, latency: Double)?
        private var probing = false
        private var hold = 0
        private(set) var rate: Double?

        init(mode: Int = 0, thumbnail: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            steps = thumbnail ? thumbnailLevels : levels
            self.mode = levels.contains(mode) ? mode : 0
            limit = self.mode == 0 ? initial : self.mode
            start = now
        }

        mutating func resetWindow(now: TimeInterval) {
            start = now
            saved = 0
            failed = 0
            latency = 0
        }

        mutating func record(_ outcome: Outcome, now: TimeInterval) {
            switch outcome {
            case let .saved(_, request, write):
                saved += 1
                latency += request + write
            case .failed: failed += 1
            case .skipped: return
            }
            let elapsed = now - start
            guard elapsed >= 5, saved + failed >= 12 || elapsed >= 15 else { return }
            defer { resetWindow(now: now) }
            let speed = Double(saved) / elapsed
            rate = speed > 0 ? speed : nil
            guard mode == 0, let index = steps.firstIndex(of: limit) else { return }
            let mean = latency / Double(max(1, saved))
            let errors = failed >= 2 && failed * 20 >= saved + failed
            let slow = reference.map { mean > max(0.25, $0.latency * 1.6) } ?? false
            let stalled = reference.map { speed < $0.rate * (probing ? 1.08 : 0.75) } ?? false
            if errors || saved == 0 || slow || stalled || mean > 2 {
                limit = steps[max(0, index - 1)]
                hold = 3
                reference = nil
                probing = false
                return
            }
            reference = (speed, mean)
            probing = false
            if hold > 0 { hold -= 1; return }
            if failed == 0, index + 1 < steps.count {
                limit = steps[index + 1]
                probing = true
            }
        }
    }

    enum Outcome: Sendable {
        case saved(bytes: Int, request: TimeInterval, write: TimeInterval)
        case skipped, failed
    }

    /// Refill each free slot independently so one slow response cannot stall the queue.
    @MainActor
    static func run(_ ids: [String], slots: () -> Int = { initial }, canStart: (Int) async -> Bool,
                    fetch: @escaping @Sendable (String) async -> Outcome,
                    completed: (Outcome) -> Void) async {
        await withTaskGroup(of: Outcome.self) { group in
            var active = 0
            for (index, id) in ids.enumerated() {
                // Drain surplus work on a decrease without cancelling useful transfers.
                while active >= max(1, slots()), let result = await group.next() {
                    completed(result)
                    active -= 1
                }
                guard !Task.isCancelled, await canStart(index), !Task.isCancelled else { break }
                group.addTask { await fetch(id) }
                active += 1
            }
            for await result in group { completed(result) }
        }
    }

    /// Aggregate only timings and byte counts. Never log asset IDs or server URLs.
    struct Metrics {
        private var start = ProcessInfo.processInfo.systemUptime
        private var saved = 0, failed = 0, bytes = 0
        private var request = 0.0, write = 0.0

        mutating func record(_ outcome: Outcome) {
            switch outcome {
            case let .saved(size, transferTime, writeTime):
                saved += 1
                bytes += size
                request += transferTime
                write += writeTime
            case .failed: failed += 1
            case .skipped: break
            }
        }

        mutating func report(force: Bool = false) -> String? {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard saved + failed > 0, force || elapsed >= 30 else { return nil }
            let ms = 1000 / Double(max(1, saved))
            let rate = Double(bytes) / max(0.001, elapsed) / 1_000_000
            let message = String(format: "%d saved, %d failed, %.2f MB/s, mean request %.1f ms, write %.1f ms",
                                 saved, failed, rate, request * ms, write * ms)
            self = Metrics()
            return message
        }
    }
}
