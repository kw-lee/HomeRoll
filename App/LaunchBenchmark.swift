#if HOMEROLL_BENCHMARK && targetEnvironment(simulator)
import SwiftUI
import os

/// Isolated entry point for tools/benchmark-launch.sh. No login or backup services.
@main
struct LaunchBenchmark: App {
    final class Counts: Sendable {
        private let counts = OSAllocatedUnfairLock(initialState: [String: Int]())
        func record(_ id: String) { counts.withLock { $0[id, default: 0] += 1 } }
        var snapshot: [String: Int] { counts.withLock { $0 } }
    }
    nonisolated static let decodes = Counts()
    private let start = CACurrentMediaTime()
    private let controller = GridController()
    private let timeline: TimelineStore
    private let output = URL.documentsDirectory.appendingPathComponent("benchmark.txt")

    init() {
        UserDefaults.standard.register(defaults: ["timeline.user": "benchmark"])
        timeline = TimelineStore()
    }

    var body: some Scene {
        WindowGroup {
            PhotoGrid(items: timeline.gridCells, columns: 5, topInset: 0, controller: controller,
                      fit: false, selection: nil, highlight: nil, me: "benchmark",
                      onTop: { _ in }, onShow: { _ in }, onColumns: { _ in },
                      onOpen: { _, _ in }, onToggle: { _ in }, onSelect: { _ in }, menu: { _ in UIMenu() },
                      alignNewest: true)
                .task {
                    do {
                        let result: String
                        if CommandLine.arguments.contains("--seed") {
                            try verifyTimeline()
                            try seed()
                            result = "seeded; timeline checks passed"
                        } else {
                            result = try await measure()
                        }
                        try result.write(to: output, atomically: true, encoding: .utf8)
                    } catch {
                        try? "error: \(error)".write(to: output, atomically: true, encoding: .utf8)
                    }
                }
        }
    }

    /// Generate 220 months of metadata and disk thumbnails for the latest month.
    private func seed() throws {
        let dir = URL.cachesDirectory.appendingPathComponent("timeline-benchmark")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var months = [[String: Any]]()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format)
        for m in 0..<220 {
            let date = String(format: "%04d-%02d-01", 2008 + m / 12, m % 12 + 1)
            months.append(["timeBucket": date, "count": 1000])
            let ids = (0..<1000).map { "bench-\(m * 1000 + $0)" }
            let data: [String: Any] = [
                "id": ids, "isImage": Array(repeating: true, count: 1000),
                "isFavorite": Array(repeating: false, count: 1000),
                "ratio": Array(repeating: 1, count: 1000),
                "livePhotoVideoId": Array(repeating: NSNull(), count: 1000),
                "thumbhash": Array(repeating: "benchmark", count: 1000),
                "fileCreatedAt": (0..<1000).map { date + String(format: "T00:%02d:%02d", $0 / 60, $0 % 60) }
            ]
            try JSONSerialization.data(withJSONObject: data).write(to: dir.appendingPathComponent("b-\(date).json"))
            if m == 219 {
                for (i, id) in ids.enumerated() {
                    let jpeg = renderer.jpegData(withCompressionQuality: 0.85) { ctx in
                        UIColor(hue: CGFloat(i % 31) / 31, saturation: 0.5, brightness: 0.9, alpha: 1).setFill()
                        ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
                        (String(i) as NSString).draw(at: CGPoint(x: 32, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 80)])
                    }
                    ImageCache.shared.setHash(id, "benchmark")
                    OfflineStore.shared.store(.thumbnail, id, jpeg)
                }
            }
        }
        try JSONSerialization.data(withJSONObject: months).write(to: dir.appendingPathComponent("buckets.json"))
    }

    /// Sample assigned images, not physical display presentation times.
    private func measure() async throws -> String {
        await timeline.showCached()
        var first = -1, full = -1, blanks = 0, restored = -1
        var seen = Set<String>()
        while CACurrentMediaTime() - start < 45 {
            try await Task.sleep(for: .milliseconds(10))
            guard let grid = controller.benchmarkGrid else { continue }
            let cells = grid.visibleCells.compactMap { $0 as? AssetCell }
            guard !cells.isEmpty else { continue }
            let ms = Int((CACurrentMediaTime() - start) * 1000)
            if restored < 0 && timeline.allLoaded.count == 220_000 { restored = ms }
            let ready = cells.filter { $0.image.image != nil }
            if first < 0 && !ready.isEmpty { first = ms }
            if full < 0 {
                guard cells.count == ready.count, cells.contains(where: { $0.id == "bench-219999" }) else { continue }
                full = ms
            }
            seen.formUnion(ready.map(\.id))
            guard seen.count >= 500 else {
                // Move one row at a time, allowing layout and prefetch between steps.
                if cells.count == ready.count {
                    grid.contentOffset.y -= cells[0].bounds.height + 2
                } else { blanks += 1 }
                continue
            }
            let counts = Self.decodes.snapshot
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            let sweep = "first_ms=\(first) full_ms=\(full) sweep_end_ms=\(ms) seen=\(seen.count) blank_samples=\(blanks) decodes=\(counts.values.reduce(0,+)) distinct=\(counts.count) peak_rss_bytes=\(usage.ru_maxrss)"
            while restored < 0 {
                try await Task.sleep(for: .milliseconds(10))
                let elapsed = Int((CACurrentMediaTime() - start) * 1000)
                guard elapsed < 45_000 else { return "error: incomplete restore \(timeline.allLoaded.count)" }
                if timeline.allLoaded.count == 220_000 { restored = elapsed }
            }
            getrusage(RUSAGE_SELF, &usage)
            guard timeline.gridCells.count == 220_000, timeline.gridIndex.count == 220_000,
                  timeline.allLoaded.enumerated().allSatisfy({ i, asset in
                      asset.id == "bench-\(i)" && timeline.gridIndex[asset.id] == i && timeline.gridCells[i].id == asset.id
                  }) else { return "error: inconsistent restored grid" }
            return sweep + " restored_ms=\(restored) final_peak_rss_bytes=\(usage.ru_maxrss)"
        }
        return "error: timeout first=\(first) full=\(full) seen=\(seen.count)"
    }
}
#endif
