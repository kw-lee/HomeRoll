import Foundation

/// Only the scheduler runs on the main actor. Transfers and writes run in child tasks.
enum OfflineDownloads {
    static let limit = 8

    enum Outcome: Sendable {
        case saved(bytes: Int, request: TimeInterval, write: TimeInterval)
        case skipped, failed
    }

    /// Refill each free slot independently so one slow response cannot stall the queue.
    @MainActor
    static func run(_ ids: [String], canStart: (Int) async -> Bool,
                    fetch: @escaping @Sendable (String) async -> Outcome,
                    completed: (Outcome) -> Void) async {
        await withTaskGroup(of: Outcome.self) { group in
            var active = 0
            for (index, id) in ids.enumerated() {
                if active == limit, let result = await group.next() {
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
