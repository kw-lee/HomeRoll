#if HOMEROLL_BENCHMARK && targetEnvironment(simulator)
import UIKit

extension LaunchBenchmark {
    private enum Failure: Error { case merge, grid, alignment }

    @MainActor
    private final class Source: NSObject, UICollectionViewDataSource {
        var count = 0
        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }
        func collectionView(_ view: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            view.dequeueReusableCell(withReuseIdentifier: "test", for: indexPath)
        }
    }

    /// Runs in the seed process, outside the launch timing window.
    @MainActor func verifyTimeline() throws {
        func asset(_ id: String) -> Asset {
            Asset(id: id, isImage: true, isFavorite: false, date: .distantPast, ratio: 1,
                  durationMs: nil, livePhotoVideoId: nil, city: nil, country: nil)
        }
        let months = ["2008-01-01", "2008-02-01"].map { TimeBucket(timeBucket: $0, count: 2) }
        let pending = ["local:z", "local:b", "local:a", "local:c"].map(asset)
        let links = ["local:b": ["b"], "local:c": ["original", "edited"]]
        let old = [asset("a"), asset("b")]
        let new = [asset("b"), asset("edited")]
        let partial = TimelineSnapshot(months, [nil, new], pending: pending, counterparts: links)
        let full = TimelineSnapshot(months, [old, new], pending: pending, counterparts: links)
        guard partial.placeholders == 2, partial.cells.count == 6, partial.index["b"] == 2,
              full.server.map(\.id) == ["a", "b", "edited"], full.local.map(\.id) == ["local:a", "local:z"],
              full.duplicates == 1, full.overlaps == 2, full.placeholders == 0,
              full.index.count == 5, full.cells.count == 5,
              full.cells.enumerated().allSatisfy({ full.index[$0.element.id] == $0.offset }) else { throw Failure.merge }

        let layout = GridLayout()
        let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 640), collectionViewLayout: layout)
        let source = Source()
        view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "test")
        view.dataSource = source
        for columns in [3, 5, GridZoom.dense] {
            layout.columns = columns
            layout.alignNewest = true
            var baseline: [CGFloat]?
            for count in [512, 220_022, 220_023, 231_167] {
                source.count = count
                view.reloadData()
                view.layoutIfNeeded()
                let end = layout.collectionViewContentSize.height
                let tail = layout.layoutAttributesForElements(in: CGRect(x: 0, y: end - 500, width: 390, height: 500)) ?? []
                guard tail.last?.indexPath.item == count - 1, tail.count >= columns,
                      tail.allSatisfy({ $0.indexPath.item < count && $0.indexPath.item >= 0 }),
                      layout.layoutAttributesForItem(at: IndexPath(item: count, section: 0)) == nil else { throw Failure.grid }
                let xs = tail.suffix(columns).map(\.frame.minX)
                guard Set(xs).count == columns, baseline == nil || xs == baseline else { throw Failure.alignment }
                baseline = xs
            }
        }
        layout.alignNewest = false
        layout.columns = 3
        source.count = 5
        view.reloadData()
        view.layoutIfNeeded()
        guard layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.origin == .zero else {
            throw Failure.alignment
        }
    }
}
#endif
