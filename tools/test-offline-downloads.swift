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
    static func testController() {
        func window(_ c: inout OfflineDownloads.Controller, _ end: Double, _ count: Int,
                    request: Double = 0.12, failures: Int = 0) {
            for i in 0..<count {
                let outcome: OfflineDownloads.Outcome = i < failures ? .failed :
                    .saved(bytes: 20000, request: request, write: 0.004)
                c.record(outcome, now: i == count - 1 ? end : end - 1)
            }
        }
        var auto = OfflineDownloads.Controller(now: 0)
        precondition(auto.limit == 8)
        window(&auto, 5, 160)
        precondition(auto.limit == 12)
        window(&auto, 10, 230)
        precondition(auto.limit == 16)
        window(&auto, 15, 235)
        precondition(auto.limit == 12)
        for end in [20.0, 25, 30] {
            window(&auto, end, 220)
            precondition(auto.limit == 12)
        }
        window(&auto, 35, 220, failures: 22)
        precondition(auto.limit == 8)
        window(&auto, 40, 210)
        window(&auto, 45, 215, request: 0.8)
        precondition(auto.limit == 4)
        window(&auto, 50, 20, failures: 20)
        precondition(auto.limit == 4)
        var fast = OfflineDownloads.Controller(now: 0)
        for i in 1...6 { window(&fast, Double(i * 5), 40 * i) }
        precondition(fast.limit == 32)
        var thumbnails = OfflineDownloads.Controller(thumbnail: true, now: 0)
        for (i, expected) in [12, 16, 24, 32, 48, 64, 64].enumerated() {
            window(&thumbnails, Double((i + 1) * 5), 40 * (i + 1))
            precondition(thumbnails.limit == expected)
        }
        var plateau = OfflineDownloads.Controller(thumbnail: true, now: 0)
        for i in 1...5 { window(&plateau, Double(i * 5), i * 40) }
        precondition(plateau.limit == 48)
        var slow = plateau
        window(&slow, 30, 240, request: 0.7)
        precondition(slow.limit == 32)
        var probe = plateau
        window(&probe, 30, 240)
        precondition(probe.limit == 64)
        window(&probe, 35, 250)
        precondition(probe.limit == 48)
        window(&plateau, 30, 215)
        precondition(plateau.limit == 32)
        print("Thumbnail probes at 48 and 64, rollback below 8% gain, and preview cap at 32 passed")
        var fixed = OfflineDownloads.Controller(mode: 16, now: 0)
        window(&fixed, 5, 40, failures: 25)
        precondition(fixed.limit == 16)
        print("Adaptive growth, plateau, cooldown, latency, failure and fixed limits passed")
    }

    @MainActor static func main() async {
        testController()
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
        let resizing = Transfers()
        var slots = 4, received = 0
        await OfflineDownloads.run(ids, slots: { slots }, canStart: { _ in true },
                                   fetch: { await resizing.fetch($0) }) { _ in
            received += 1
            if received == 4 { slots = 16 }
            if received == 25 { slots = 4 }
        }
        let resizedPeak = await resizing.peak
        precondition(received == ids.count && resizedPeak == 16)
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
