import Foundation

/// Construct the viewer, grid and lookup table together. The same server ID
/// can transiently occur in two month responses when a date is corrected.
struct TimelineSnapshot: Sendable {
    private(set) var server: [Asset] = []
    private(set) var local: [Asset] = []
    private(set) var cells: [GridItemRef] = []
    private(set) var index: [String: Int] = [:]
    private(set) var duplicates = 0
    private(set) var placeholders = 0
    private(set) var overlaps = 0
    private(set) var expected = 0

    init(_ months: [TimeBucket], _ lists: [[Asset]?],
         pending: [Asset] = [], counterparts: [String: [String]] = [:]) {
        expected = months.reduce(0) { $0 + $1.count }
        let capacity = zip(months, lists).reduce(0) { $0 + ($1.1?.count ?? $1.0.count) }
        server.reserveCapacity(capacity)
        cells.reserveCapacity(capacity + pending.count)
        index.reserveCapacity(capacity + pending.count)
        for (month, list) in zip(months, lists) {
            guard let list else {
                placeholders += month.count
                for i in 0..<month.count {
                    let cell = GridItemRef.placeholder(bucket: month.timeBucket, index: i)
                    index[cell.id] = cells.count
                    cells.append(cell)
                }
                continue
            }
            for asset in list {
                guard index[asset.id] == nil else { duplicates += 1; continue }
                index[asset.id] = cells.count
                server.append(asset)
                cells.append(.asset(asset, bucket: month.timeBucket))
            }
        }
        // A pending upload can acquire a server ID while its month is being
        // restored. Compare against this snapshot, not the previous UI index.
        for asset in pending.sorted(by: { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }) {
            if index[asset.id] != nil || counterparts[asset.id]?.contains(where: { index[$0] != nil }) == true {
                overlaps += 1
                continue
            }
            index[asset.id] = cells.count
            local.append(asset)
            cells.append(.asset(asset, bucket: "local"))
        }
    }

    var counts: String {
        "expected=\(expected) server=\(server.count) duplicates=\(duplicates) placeholders=\(placeholders) local=\(local.count) overlaps=\(overlaps) cells=\(cells.count)"
    }
}
