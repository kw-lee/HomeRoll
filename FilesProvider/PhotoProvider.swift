import FileProvider

// File Provider callbacks lack Sendable annotations. Each callback is owned by one task.
final class PhotoProvider: NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing {
    private let domain: NSFileProviderDomain

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
    }

    func invalidate() {}

    func enumerator(for folder: ItemID, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        do {
            return PhotoEnumerator(library: try AttachmentLibrary(domain: domain.identifier.rawValue), folder: folder)
        } catch { throw providerError(error) }
    }

    func item(for identifier: ItemID, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let key = domain.identifier.rawValue
        nonisolated(unsafe) let finish = completionHandler
        let task = Task {
            do {
                let library = try AttachmentLibrary(domain: key)
                let item: PhotoItem
                if identifier == .rootContainer {
                    item = PhotoItem(identifier, "HomeRoll")
                } else if let folder = PhotoItem.folders.first(where: { $0.itemIdentifier == identifier }) {
                    item = folder
                } else if let location = identifier.location {
                    item = PhotoItem(photo: try await library.photo(location.photo), parent: location.parent)
                } else if let id = UUID(uuidString: identifier.rawValue),
                          let album = try await library.albums().first(where: { $0.id == id }) {
                    item = PhotoItem(album: album)
                } else { throw AttachmentError.unavailable }
                try library.validate()
                finish(item, nil)
            } catch { finish(nil, providerError(error)) }
        }
        return progress(task)
    }

    func fetchContents(for identifier: ItemID, version: NSFileProviderItemVersion?, request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let key = domain.identifier.rawValue
        let directory = try? NSFileProviderManager(for: domain)?.temporaryDirectoryURL()
        nonisolated(unsafe) let finish = completionHandler
        let task = Task {
            do {
                let library = try AttachmentLibrary(domain: key)
                guard let location = identifier.location, let directory else { throw AttachmentError.unavailable }
                let photo = try await library.photo(location.photo)
                let item = PhotoItem(photo: photo, parent: location.parent)
                let data = try await library.jpeg(photo.id, thumbnail: false)
                item.documentSize = NSNumber(value: data.count)
                let url = directory.appendingPathComponent(UUID().uuidString + ".jpg")
                try library.validate()
                try data.write(to: url, options: .atomic)
                finish(url, item, nil)
            } catch { finish(nil, nil, providerError(error)) }
        }
        return progress(task)
    }

    func fetchThumbnails(for identifiers: [ItemID], requestedSize: CGSize,
                         perThumbnailCompletionHandler: @escaping (ItemID, Data?, Error?) -> Void,
                         completionHandler: @escaping (Error?) -> Void) -> Progress {
        let key = domain.identifier.rawValue
        nonisolated(unsafe) let finish = completionHandler
        nonisolated(unsafe) let emit = perThumbnailCompletionHandler
        let task = Task {
            do {
                let library = try AttachmentLibrary(domain: key)
                for identifier in identifiers {
                    try library.validate()
                    do {
                        guard let location = identifier.location else { throw AttachmentError.unavailable }
                        let photo = try await library.photo(location.photo)
                        let data = try await library.jpeg(photo.id, thumbnail: true)
                        emit(identifier, data, nil)
                    } catch { emit(identifier, nil, providerError(error)) }
                }
                finish(nil)
            } catch { finish(providerError(error)) }
        }
        return progress(task)
    }

    private func progress(_ task: Task<Void, Never>) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        progress.cancellationHandler = { task.cancel() }
        Task { await task.value; progress.completedUnitCount = 1 }
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields,
                    contents url: URL?, options: NSFileProviderCreateItemOptions, request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, CocoaError(.fileWriteNoPermission))
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields, contents: URL?, options: NSFileProviderModifyItemOptions,
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, CocoaError(.fileWriteNoPermission))
        return Progress()
    }

    func deleteItem(identifier: ItemID, baseVersion: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions,
                    request: NSFileProviderRequest, completionHandler: @escaping (Error?) -> Void) -> Progress {
        completionHandler(CocoaError(.fileWriteNoPermission))
        return Progress()
    }
}
