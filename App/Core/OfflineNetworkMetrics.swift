import Foundation
import Darwin

/// Aggregate transport timings for offline downloads without retaining URLs or addresses.
final class OfflineNetworkMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var totals = Totals()

    private struct Average {
        var sum = 0.0
        var count = 0
        mutating func add(_ start: Date?, _ end: Date?) {
            guard let start, let end, end >= start else { return }
            sum += end.timeIntervalSince(start)
            count += 1
        }
        var text: String { count == 0 ? "-" : String(format: "%.1f", 1000 * sum / Double(count)) }
    }

    private struct Totals {
        var dns = Average(), connect = Average(), tls = Average(), firstByte = Average(), body = Average()
        var network = 0, reused = 0, cached = 0
        var protocols = Set<String>(), peers = Set<String>()
    }

    static func peer(_ address: String?) -> String {
        guard let address else { return "unknown" }
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let ip = UInt32(bigEndian: v4.s_addr)
            let local = ip >> 24 == 10 || ip >> 24 == 127 || ip >> 20 == 0xac1 ||
                        ip >> 16 == 0xc0a8 || ip >> 16 == 0xa9fe
            return local ? "local-v4" : "public-v4"
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return "unknown" }
        let local = withUnsafeBytes(of: v6) { b in
            b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || address == "::1"
        }
        return local ? "local-v6" : "other-v6"
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock {
            for item in metrics.transactionMetrics {
                if item.resourceFetchType == .localCache { totals.cached += 1; continue }
                guard item.resourceFetchType == .networkLoad else { continue }
                totals.network += 1
                if item.isReusedConnection { totals.reused += 1 }
                switch item.networkProtocolName {
                case "http/1.0": totals.protocols.insert("http/1.0")
                case "http/1.1": totals.protocols.insert("http/1.1")
                case "h2": totals.protocols.insert("h2")
                case "h3": totals.protocols.insert("h3")
                default: totals.protocols.insert("other")
                }
                totals.peers.insert(Self.peer(item.remoteAddress))
                totals.dns.add(item.domainLookupStartDate, item.domainLookupEndDate)
                totals.connect.add(item.connectStartDate, item.secureConnectionStartDate ?? item.connectEndDate)
                totals.tls.add(item.secureConnectionStartDate, item.secureConnectionEndDate)
                totals.firstByte.add(item.requestStartDate, item.responseStartDate)
                totals.body.add(item.responseStartDate, item.responseEndDate)
            }
        }
    }

    func report() -> String {
        let t = lock.withLock { let snapshot = totals; totals = Totals(); return snapshot }
        let protocols = t.protocols.sorted().joined(separator: ",")
        let peers = t.peers.sorted().joined(separator: ",")
        return "transport=\(protocols) peer=\(peers) network=\(t.network) reused=\(t.reused) cache=\(t.cached) "
             + "ms dns=\(t.dns.text) connect=\(t.connect.text) tls=\(t.tls.text) ttfb=\(t.firstByte.text) body=\(t.body.text)"
    }
}
