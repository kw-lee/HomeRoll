import Foundation
import ImageIO
import UniformTypeIdentifiers

struct AttachmentAlbum: Decodable, Identifiable, Hashable {
    let id: UUID
    let albumName: String
}

struct AttachmentPhoto: Decodable, Identifiable {
    let id: UUID
    let type: String
    let visibility: String?
    let isTrashed: Bool?
    let fileCreatedAt: String
    let updatedAt: String?
    let originalFileName: String?
    struct Exif: Decodable { let fileSizeInByte: Int? }
    var exifInfo: Exif? = nil

    var visible: Bool { type == "IMAGE" && visibility == "timeline" && isTrashed != true }
    var filename: String {
        let stem = ((originalFileName ?? "Photo") as NSString).deletingPathExtension
        let safe = stem.unicodeScalars.prefix(36).filter { CharacterSet.alphanumerics.contains($0) }
        return "\(String(String.UnicodeScalarView(safe)))-\(id.uuidString.prefix(12)).jpg"
    }
}

enum AttachmentError: Error { case signedOut, unavailable, invalidImage }

struct AttachmentLibrary {
    enum Collection: Hashable { case recent, favorites, album(UUID) }
    struct Page: Decodable {
        var items: [AttachmentPhoto]
        let nextCursor: String?
    }
    private struct Response: Decodable { let assets: Page }
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    let access: AppGroup.Access

    init(domain: String? = nil) throws {
        guard let current = AppGroup.loadAccess(), domain == nil || current.filesDomain == domain else {
            throw AttachmentError.signedOut
        }
        access = current
    }

    func validate() throws {
        try Task.checkCancellation()
        guard AppGroup.loadAccess() == access else { throw AttachmentError.signedOut }
    }

    private func load(_ path: String, body: Data? = nil, query: [URLQueryItem] = []) async throws -> Data {
        try validate()
        guard let base = URL(string: access.server) else { throw AttachmentError.signedOut }
        var url = base.appendingPathComponent("api/" + path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer " + access.token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        try validate()
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401: throw AttachmentError.signedOut
        case 403, 404: throw AttachmentError.unavailable
        default: throw URLError(.badServerResponse)
        }
    }

    func albums() async throws -> [AttachmentAlbum] {
        try JSONDecoder().decode([AttachmentAlbum].self, from: await load("albums"))
            .sorted { $0.albumName.localizedStandardCompare($1.albumName) == .orderedAscending }
    }

    static func searchBody(_ collection: Collection, filename: String, cursor: String?) throws -> Data {
        var filter: [String: Any] = ["visibility": ["eq": "timeline"], "type": ["eq": "IMAGE"]]
        switch collection {
        case .recent: break
        case .favorites: filter["isFavorite"] = ["eq": true]
        case .album(let id): filter["albumIds"] = ["any": [id.uuidString.lowercased()]]
        }
        if !filename.isEmpty { filter["originalFileName"] = ["like": "%\(filename)%"] }
        var body: [String: Any] = ["filter": filter, "size": 60, "withExif": true,
                                  "orderBy": ["field": "fileCreatedAt", "direction": "desc"]]
        if let cursor { body["cursor"] = cursor }
        return try JSONSerialization.data(withJSONObject: body)
    }

    func photos(_ collection: Collection, filename: String = "", cursor: String? = nil) async throws -> Page {
        let body = try Self.searchBody(collection, filename: filename, cursor: cursor)
        let data = try await load("search/metadata", body: body)
        var page = try JSONDecoder().decode(Response.self, from: data).assets
        page.items.removeAll { !$0.visible }
        return page
    }

    func photo(_ id: UUID) async throws -> AttachmentPhoto {
        let data = try await load("assets/" + id.uuidString.lowercased())
        let photo = try JSONDecoder().decode(AttachmentPhoto.self, from: data)
        guard photo.id == id, photo.visible else { throw AttachmentError.unavailable }
        return photo
    }

    func jpeg(_ id: UUID, thumbnail: Bool) async throws -> Data {
        let data = try await load("assets/\(id.uuidString.lowercased())/thumbnail", query: [
            .init(name: "size", value: thumbnail ? "thumbnail" : "preview"),
            .init(name: "edited", value: "true")
        ])
        return try Self.render(data, maxPixels: thumbnail ? 256 : 2048)
    }

    // Re-encode pixels only. Never copy source EXIF, GPS or other metadata.
    static func render(_ data: Data, maxPixels: Int) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let target = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw AttachmentError.invalidImage }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.91] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw AttachmentError.invalidImage }
        return output as Data
    }
}
