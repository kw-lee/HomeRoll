import FileProvider

final class PhotoEnumerator: NSObject, NSFileProviderEnumerator {
    private let library: AttachmentLibrary
    private let folder: ItemID
    private let lock = NSLock()
    private var active: Task<Void, Never>?

    init(library: AttachmentLibrary, folder: ItemID) {
        self.library = library
        self.folder = folder
    }

    func invalidate() { lock.withLock { active?.cancel() } }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        nonisolated(unsafe) let receiver = observer
        let task = Task { [library, folder] in
            do {
                try library.validate()
                var next: NSFileProviderPage?
                let results: [PhotoItem]
                switch folder {
                case .workingSet, .trashContainer:
                    results = []
                case .rootContainer:
                    results = PhotoItem.folders
                case .albums:
                    results = try await library.albums().map(PhotoItem.init(album:))
                default:
                    guard let collection = folder.collection else { throw AttachmentError.unavailable }
                    let initial = page.rawValue == NSFileProviderPage.initialPageSortedByDate as Data ||
                        page.rawValue == NSFileProviderPage.initialPageSortedByName as Data
                    let cursor = initial ? nil : String(data: page.rawValue, encoding: .utf8)
                    let batch = try await library.photos(collection, cursor: cursor)
                    results = batch.items.map { PhotoItem(photo: $0, parent: folder) }
                    next = batch.nextCursor.map { NSFileProviderPage(Data($0.utf8)) }
                }
                try library.validate()
                receiver.didEnumerate(results)
                receiver.finishEnumerating(upTo: next)
            } catch { receiver.finishEnumeratingWithError(providerError(error)) }
        }
        lock.withLock { active = task }
    }

    // Immich search cursors describe pages, not changes. Ask Files for a fresh
    // listing when the previous snapshot expires, without indexing the library.
    private var anchor: NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(Data(String(Int(Date().timeIntervalSince1970 / 60)).utf8))
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(anchor)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from previous: NSFileProviderSyncAnchor) {
        let current = anchor
        if folder == .workingSet || previous == current {
            observer.finishEnumeratingChanges(upTo: current, moreComing: false)
        } else {
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
        }
    }
}
