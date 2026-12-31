import Foundation
import Network
import UIKit

/// Vorschaubilder dauerhaft auf dem iPhone – damit die Mediathek auch ohne Verbindung zum Server
/// durchblätterbar ist (wie „Speicher optimieren“ bei Apple: Vorschau da, Original nur mit Netz).
/// Liegt in Application Support (iOS räumt es nicht weg) und ist vom iPhone-Backup ausgenommen.
/// Datei je Objekt: `<id>_<thumbhash-Anfang>` – ändert der Server die Vorschau (Bearbeitung), passt der Name nicht mehr.
final class OfflineStore: @unchecked Sendable {
    static let shared = OfflineStore()
    enum Kind: String, CaseIterable { case thumbnail, preview }

    private let root: URL
    private let lock = NSLock()
    private var keys: [Kind: [String: String]] = [:]     // id → Dateiname
    private var sizes: [Kind: Int] = [:]
    private(set) var ready = false
    private var trackedIDs = Set<String>()
    private var trackedCounts: [Kind: Int] = [:]

    init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("offline")
        for k in Kind.allCases { try? FileManager.default.createDirectory(at: root.appendingPathComponent(k.rawValue), withIntermediateDirectories: true) }
        var r = root; var v = URLResourceValues(); v.isExcludedFromBackup = true; try? r.setResourceValues(v)
        Task.detached(priority: .utility) { self.scan() }
    }

    /// Bestand einlesen (81 000 Dateien ≈ 0,3 s, im Hintergrund).
    private func scan() {
        var k: [Kind: [String: String]] = [:], s: [Kind: Int] = [:]
        for kind in Kind.allCases {
            var map: [String: String] = [:], total = 0
            let dir = root.appendingPathComponent(kind.rawValue)
            if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let u as URL in e where !u.hasDirectoryPath {
                    let name = u.lastPathComponent
                    guard let us = name.firstIndex(of: "_") else { continue }
                    map[String(name[..<us])] = name
                    total += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                }
            }
            k[kind] = map; s[kind] = total
        }
        lock.withLock {
            keys = k; sizes = s; ready = true
            recount()
        }
        Task { @MainActor in OfflineSync.shared.kick() }
    }

    private func name(_ id: String) -> String? {
        guard let h = ImageCache.shared.hash(id) else { return nil }
        let safe = String(h.prefix(12)).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return "\(id)_\(safe)"
    }
    private func url(_ kind: Kind, _ name: String) -> URL {
        root.appendingPathComponent(kind.rawValue).appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
    }

    /// Aktuelle Vorschau liegt auf dem iPhone?
    func has(_ kind: Kind, _ id: String) -> Bool {
        guard let n = name(id) else { return false }
        lock.lock(); defer { lock.unlock() }
        return keys[kind]?[id] == n
    }

    func data(_ kind: Kind, _ id: String) -> Data? {
        // The index may still be loading at launch. The current hash gives us
        // the exact filename, so we can read it directly while scan() runs.
        guard let n = name(id) else { return nil }
        guard lock.withLock({ !ready || keys[kind]?[id] == n }) else { return nil }
        let u = url(kind, n)
        if kind == .preview { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path) }   // für „älteste zuerst löschen“
        return try? Data(contentsOf: u)
    }

    @discardableResult
    func store(_ kind: Kind, _ id: String, _ d: Data) -> Bool {
        guard let n = name(id) else { return false }
        let u = url(kind, n)
        lock.lock(); let oldName = keys[kind]?[id]; lock.unlock()
        let oldSize = oldName.flatMap { (try? url(kind, $0).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 } ?? 0
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? d.write(to: u, options: .atomic)) != nil else { return false }
        lock.lock()
        if keys[kind]?[id] == nil && trackedIDs.contains(id) { trackedCounts[kind, default: 0] += 1 }
        keys[kind, default: [:]][id] = n
        sizes[kind, default: 0] += d.count - oldSize
        lock.unlock()
        if let oldName, oldName != n {
            let ou = url(kind, oldName)
            try? FileManager.default.removeItem(at: ou)
        }
        return true
    }

    func count(_ kind: Kind) -> Int { lock.lock(); defer { lock.unlock() }; return keys[kind]?.count ?? 0 }
    // Count only assets in the current library. Rebuild once per timeline revision,
    // then maintain the counters during writes and eviction instead of scanning on each poll.
    func track(_ ids: Set<String>) {
        lock.withLock {
            trackedIDs = ids
            recount()
        }
    }
    private func recount() {
        trackedCounts = [:]
        guard !trackedIDs.isEmpty else { return }
        for kind in Kind.allCases {
            trackedCounts[kind] = keys[kind]?.keys.reduce(0) { trackedIDs.contains($1) ? $0 + 1 : $0 }
        }
    }
    func trackedCount(_ kind: Kind) -> Int { lock.withLock { trackedCounts[kind] ?? 0 } }
    func bytes(_ kind: Kind) -> Int { lock.lock(); defer { lock.unlock() }; return sizes[kind] ?? 0 }

    /// Große Vorschauen über der Grenze: die am längsten nicht angesehenen zuerst löschen.
    func evict(_ kind: Kind, limit: Int) {
        guard bytes(kind) > limit else { return }
        let dir = root.appendingPathComponent(kind.rawValue)
        var files: [(URL, Date, Int)] = []
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) {
            for case let u as URL in e where !u.hasDirectoryPath {
                let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                files.append((u, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0))
            }
        }
        var total = files.reduce(0) { $0 + $1.2 }
        for (u, _, s) in files.sorted(by: { $0.1 < $1.1 }) where total > limit {
            try? FileManager.default.removeItem(at: u); total -= s
            let name = u.lastPathComponent
            if let us = name.firstIndex(of: "_") {
                let id = String(name[..<us])
                lock.withLock {
                    guard keys[kind]?[id] == name else { return }
                    keys[kind]?[id] = nil
                    if trackedIDs.contains(id) { trackedCounts[kind, default: 0] -= 1 }
                }
            }
        }
        lock.lock(); sizes[kind] = total; lock.unlock()
    }

    func clear() {
        for k in Kind.allCases {
            let d = root.appendingPathComponent(k.rawValue)
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        lock.withLock { keys = [:]; sizes = [:]; trackedCounts = [:] }
    }
}

/// Ist der eigene Server gerade erreichbar? (aus den echten Anfragen, nicht geraten) + WLAN ja/nein.
@MainActor @Observable
final class Connectivity {
    static let shared = Connectivity()
    private(set) var serverOffline = false
    private(set) var onWiFi = false
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { p in
            let wifi = p.status == .satisfied && !p.isExpensive && !p.isConstrained
            Task { @MainActor in
                Connectivity.shared.onWiFi = wifi
                if p.status != .satisfied { Connectivity.shared.serverOffline = true }
                OfflineSync.shared.kick()
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    nonisolated static func report(_ error: Error?) {
        let offline: Bool
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost, .dnsLookupFailed,
                 .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed: offline = true
            default: return
            }
        } else if error == nil { offline = false } else { return }
        Task { @MainActor in
            if Connectivity.shared.serverOffline != offline { Connectivity.shared.serverOffline = offline }
        }
    }
}

/// Cache recent thumbnails and previews before processing the rest of the library.
@MainActor @Observable
final class OfflineSync {
    static let shared = OfflineSync()
    var enabled = UserDefaults.standard.object(forKey: "offline.enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "offline.enabled")
            if enabled { kick() } else { stop() }
        }
    }
    /// Für Nicht-MainActor-Code (Bild-Cache): Offline-Speicher eingeschaltet?
    nonisolated static var enabledFlag: Bool { UserDefaults.standard.object(forKey: "offline.enabled") as? Bool ?? true }
    /// Grenze für große Vorschauen in GB, 0 = alle
    var previewLimitGB = UserDefaults.standard.object(forKey: "offline.previewGB") as? Int ?? 0 {
        didSet { UserDefaults.standard.set(previewLimitGB, forKey: "offline.previewGB"); kick() }
    }
    var downloadMode = UserDefaults.standard.integer(forKey: "offline.parallelism") {
        didSet { UserDefaults.standard.set(downloadMode, forKey: "offline.parallelism") }
    }
    private(set) var downloadLimit = OfflineDownloads.initial
    private(set) var remainingSeconds: Int?
    private(set) var running = false
    private(set) var note = ""
    /// Beim Scrollen/Zoomen keine Hintergrund-Downloads (Verbindungen und Rechenzeit gehören dann den Kacheln)
    @ObservationIgnored private var busyUntil = Date.distantPast
    func userBusy(_ on: Bool) { busyUntil = on ? .distantFuture : Date().addingTimeInterval(1) }
    /// Statistik für die Einstellungen (wird beim Laufen nachgeführt)
    private(set) var thumbs = 0
    private(set) var previews = 0
    private(set) var thumbBytes = 0
    private(set) var previewBytes = 0
    private(set) var total = 0
    @ObservationIgnored weak var timeline: TimelineStore? {
        didSet { if oldValue !== timeline { trackedVersion = nil } }
    }
    @ObservationIgnored private var trackedVersion: Int?
    @ObservationIgnored private(set) var savedBytes = 0
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// iPhone muss mindestens so viel frei behalten
    static let minFree: Int64 = 10 << 30

    func refreshStats() {
        let s = OfflineStore.shared
        let all = timeline?.allLoaded ?? []
        if trackedVersion != timeline?.version {
            s.track(Set(all.map(\.id)))
            trackedVersion = timeline?.version
        }
        thumbs = s.trackedCount(.thumbnail); previews = s.trackedCount(.preview)
        thumbBytes = s.bytes(.thumbnail); previewBytes = s.bytes(.preview)
        total = all.count
    }

    /// Bei Bedarf starten (WLAN da, eingeschaltet, Zeitleiste geladen); stoppt selbst ohne WLAN.
    func kick() {
        guard enabled, Connectivity.shared.onWiFi, !Connectivity.shared.serverOffline, task == nil,
              let t = timeline, !t.allLoaded.isEmpty, !t.restoring, OfflineStore.shared.ready else { return }
        let current = runID
        task = Task {
            guard !Task.isCancelled else { return }
            await run(t)
            guard current == runID else { return }
            task = nil; running = false
        }
    }
    func stop() {
        runID += 1
        task?.cancel(); task = nil; running = false; note = ""
    }

    private func freeSpace() -> Int64 {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return (try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
    }

    /// Nachts im Hintergrund-Auftrag (nach dem Backup): laufen lassen, bis fertig oder iOS abbricht.
    func runAndWait() async {
        kick()
        while let t = task { await t.value }
    }

    private func run(_ t: TimelineStore) async {
        running = true
        await t.loadForOfflineSync()
        guard !Task.isCancelled, enabled else { return }
        let s = OfflineStore.shared
        // Neueste zuerst – das schaut man am häufigsten an
        let all = t.allLoaded.reversed().map(\.id)
        let recent = min(500, all.count)
        for (kind, ids) in [(OfflineStore.Kind.thumbnail, all.prefix(recent)),
                            (.preview, all.prefix(recent)), (.thumbnail, all.dropFirst(recent)),
                            (.preview, all.dropFirst(recent))] where !ids.isEmpty {
            guard !Task.isCancelled, enabled else { return }
            if kind == .preview, previewLimitGB != 0 {
                let limit = max(0, previewLimitGB) << 30
                if s.bytes(kind) >= limit { s.evict(kind, limit: limit); continue }
            }
            let todo = await Task.detached(priority: .utility) {
                ids.filter { ImageCache.shared.hash($0) != nil && !s.has(kind, $0) }
            }.value
            guard !Task.isCancelled else { return }
            guard !todo.isEmpty else { continue }
            note = kind == .thumbnail ? String(localized: "Kleine Vorschauen") : String(localized: "Große Vorschauen")
            var metrics = OfflineDownloads.Metrics()
            let network = OfflineNetworkMetrics()
            var controller = OfflineDownloads.Controller(mode: downloadMode, thumbnail: kind == .thumbnail)
            var completed = 0
            var lastUpdate = ProcessInfo.processInfo.systemUptime
            remainingSeconds = nil
            downloadLimit = controller.limit
            var lowSpace = false
            await OfflineDownloads.run(todo, slots: { controller.limit }) { index in
                let paused = Date() < busyUntil
                if paused { remainingSeconds = nil }
                while Date() < busyUntil, !Task.isCancelled, enabled,
                      Connectivity.shared.onWiFi, !Connectivity.shared.serverOffline {
                    try? await Task.sleep(for: .milliseconds(300))
                }
                guard !Task.isCancelled, enabled, Connectivity.shared.onWiFi,
                      !Connectivity.shared.serverOffline else { return false }
                if paused {
                    controller = OfflineDownloads.Controller(mode: downloadMode, thumbnail: kind == .thumbnail)
                    downloadLimit = controller.limit
                }
                if kind == .preview, previewLimitGB != 0, s.bytes(kind) >= max(0, previewLimitGB) << 30 { return false }
                // Keep the original disk-space check frequency without waiting for a batch.
                if index % OfflineDownloads.initial == 0, freeSpace() < Self.minFree {
                    lowSpace = true
                    return false
                }
                return true
            } fetch: { id in
                await ImageCache.shared.fetchToStore(id, kind, metrics: network)
            } completed: { outcome in
                guard !Task.isCancelled else { return }
                if case let .saved(bytes, _, _) = outcome { savedBytes += bytes }
                let now = ProcessInfo.processInfo.systemUptime
                let previous = controller.limit
                if controller.mode != downloadMode {
                    controller = OfflineDownloads.Controller(mode: downloadMode, thumbnail: kind == .thumbnail, now: now)
                }
                controller.record(outcome, now: now)
                completed += 1
                if controller.limit != previous {
                    downloadLimit = controller.limit
                    PerfLog.mark("Offline \(kind.rawValue) slots \(previous) -> \(controller.limit)")
                }
                if now - lastUpdate >= 1 {
                    lastUpdate = now
                    // Estimate only the current queue. A storage cap can stop it early.
                    remainingSeconds = controller.rate.map { Int(Double(todo.count - completed) / $0) }
                }
                metrics.record(outcome)
                if let report = metrics.report() { PerfLog.mark("Offline \(kind.rawValue): \(report) slots=\(controller.limit) \(network.report())") }
            }
            guard !Task.isCancelled else { return }
            if let report = metrics.report(force: true) { PerfLog.mark("Offline \(kind.rawValue): \(report) slots=\(controller.limit) \(network.report())") }
            if lowSpace { note = String(localized: "iPhone-Speicher fast voll – pausiert"); return }
            guard enabled, Connectivity.shared.onWiFi, !Connectivity.shared.serverOffline else { note = ""; return }
            if kind == .preview, previewLimitGB != 0 {
                s.evict(kind, limit: max(0, previewLimitGB) << 30)
            }
        }
        note = ""
    }
}
