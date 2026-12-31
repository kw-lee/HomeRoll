import FileProvider
import UniformTypeIdentifiers

typealias ItemID = NSFileProviderItemIdentifier

extension ItemID {
    static let recent = ItemID("recent")
    static let favorites = ItemID("favorites")
    static let albums = ItemID("albums")

    var collection: AttachmentLibrary.Collection? {
        if self == .recent { return .recent }
        if self == .favorites { return .favorites }
        if let id = UUID(uuidString: rawValue) { return .album(id) }
        return nil
    }

    // One asset may occur in multiple folders. Files requires a stable, unique
    // identifier for each occurrence and exactly one parent per identifier.
    var location: (parent: ItemID, photo: UUID)? {
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let photo = UUID(uuidString: String(parts[1])) else { return nil }
        let parent = ItemID(String(parts[0]))
        guard parent.collection != nil else { return nil }
        return (parent, photo)
    }
}

final class PhotoItem: NSObject, NSFileProviderItem {
    let itemIdentifier: ItemID
    let parentItemIdentifier: ItemID
    let filename: String
    let contentType: UTType
    var documentSize: NSNumber?
    let itemVersion: NSFileProviderItemVersion
    let contentModificationDate: Date?
    var capabilities: NSFileProviderItemCapabilities {
        #if targetEnvironment(simulator)
        // CoreSimulator 27.3 fails to set the immutable flag on read-only
        // placeholders (EPERM). All mutation callbacks still reject writes.
        [.allowsReading, .allowsWriting]
        #else
        [.allowsReading]
        #endif
    }

    static var folders: [PhotoItem] {
        [PhotoItem(.recent, String(localized: "Recent", table: "Attachments")),
         PhotoItem(.favorites, String(localized: "Favorites", table: "Attachments")),
         PhotoItem(.albums, String(localized: "Albums", table: "Attachments"))]
    }

    init(_ id: ItemID, _ name: String, parent: ItemID = .rootContainer) {
        itemIdentifier = id
        parentItemIdentifier = parent
        filename = name
        contentType = .folder
        contentModificationDate = nil
        itemVersion = .init(contentVersion: Data([1]), metadataVersion: Data(name.utf8))
    }

    convenience init(album: AttachmentAlbum) {
        let name = safeFilename(String(album.albumName.prefix(40)), fallback: "Album")
        self.init(ItemID(album.id.uuidString), "\(name) (\(album.id.uuidString.prefix(8)))", parent: .albums)
    }

    init(photo: AttachmentPhoto, parent: ItemID) {
        itemIdentifier = ItemID(parent.rawValue + "." + photo.id.uuidString)
        parentItemIdentifier = parent
        filename = photo.filename
        contentType = .jpeg
        // A nil size becomes an empty file in Files. Use the source size
        // until fetchContents provides the exact size of the exported JPEG.
        documentSize = NSNumber(value: max(1, photo.exifInfo?.fileSizeInByte ?? 1))
        contentModificationDate = (try? Date(photo.fileCreatedAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(photo.fileCreatedAt, strategy: .iso8601))
        let version = Data((photo.updatedAt ?? photo.fileCreatedAt).utf8)
        itemVersion = .init(contentVersion: version, metadataVersion: version)
    }
}

func providerError(_ error: Error) -> Error {
    switch error {
    case AttachmentError.signedOut: NSFileProviderError(.notAuthenticated)
    case AttachmentError.unavailable: NSFileProviderError(.noSuchItem)
    case is CancellationError: CocoaError(.userCancelled)
    case is URLError: NSFileProviderError(.serverUnreachable)
    default: error
    }
}
