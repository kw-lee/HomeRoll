// swiftc -O App/Core/OfflineDownloads.swift tools/test-offline-downloads.swift -o build/test-offline
import Foundation

private actor Transfers {
    var active = 0
    var peak = 0
    var started = Set<String>()
    var finished: [String] = []

    func fetch(_ id: String) async -> OfflineDownloads.Outcome {
        precondition(started.insert(id).inserted)
        active += 1
        peak = max(peak, active)
        defer { active -= 1; finished.append(id) }
        do {
            try await Task.sleep(for: .milliseconds(Int(id)! % 8 == 0 ? 80 : 5))
        } catch { return .skipped }
        return id == "3" ? .failed : .saved(bytes: 1000, request: 0.01, write: 0.001)
    }
}

@main
struct OfflineDownloadTests {
    @MainActor static func main() async {
        let ids = (0..<64).map(String.init)
        let old = Transfers()
        let start = ContinuousClock.now
        for i in stride(from: 0, to: ids.count, by: 8) {
            await withTaskGroup(of: Void.self) { group in
                for id in ids[i..<(i + 8)] { group.addTask { _ = await old.fetch(id) } }
            }
        }
        let baseline = start.duration(to: .now)
        let current = Transfers()
        let next = ContinuousClock.now
        var metrics = OfflineDownloads.Metrics()
        await OfflineDownloads.run(ids, canStart: { _ in true }, fetch: { await current.fetch($0) },
                                   completed: { metrics.record($0) })
        let elapsed = next.duration(to: .now)
        let order = await current.finished
        let peak = await current.peak
        precondition(peak == 8 && Set(order) == Set(ids))
        precondition(order.firstIndex(of: "9")! < order.firstIndex(of: "0")!)
        let report = metrics.report(force: true)!
        precondition(report.contains("63 saved, 1 failed") && metrics.report(force: true) == nil)
        print("64 simulated transfers: batches \(baseline), rolling \(elapsed), peak \(peak)")

        let gated = Transfers()
        var completed = 0
        await OfflineDownloads.run(ids) { index in
            if index == 8 { try? await Task.sleep(for: .milliseconds(100)) }
            return index < 11
        } fetch: { await gated.fetch($0) } completed: { _ in completed += 1 }
        let started = await gated.started
        precondition(completed == 11 && started == Set(ids.prefix(11)))
        let cancelled = Transfers()
        let task = Task {
            await OfflineDownloads.run(ids, canStart: { _ in true },
                                       fetch: { await cancelled.fetch($0) }, completed: { _ in })
        }
        task.cancel()
        await task.value
        let cancelledIDs = await cancelled.started
        precondition(cancelledIDs.isEmpty)
        print("Refill, failure, gate, cancellation and metrics checks passed")
    }
}
