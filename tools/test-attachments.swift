// Run from the project root on macOS:
// swiftc -swift-version 6 Shared/AppGroup.swift Attachments/*.swift FilesProvider/PhotoItem.swift tools/test-attachments.swift -o build/test-attachments && build/test-attachments
import Foundation
import FileProvider
import ImageIO
import UniformTypeIdentifiers

@main
struct AttachmentTests {
    static func main() throws {
        let id = UUID()
        let album = UUID()
        let body = try AttachmentLibrary.searchBody(.album(album), filename: "cat", cursor: "next")
        let request = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let filter = request["filter"] as! [String: Any]
        precondition(request["cursor"] as? String == "next")
        precondition(filter["albumIds"] as? [String: [String]] == ["any": [album.uuidString.lowercased()]])
        precondition(filter["type"] as? [String: String] == ["eq": "IMAGE"])
        precondition(filter["visibility"] as? [String: String] == ["eq": "timeline"])
        precondition(filter["originalFileName"] as? [String: String] == ["like": "%cat%"])
        let favorites = try AttachmentLibrary.searchBody(.favorites, filename: "", cursor: nil)
        let favoriteBody = try JSONSerialization.jsonObject(with: favorites) as! [String: Any]
        let favoriteFilter = favoriteBody["filter"] as! [String: Any]
        precondition(favoriteFilter["isFavorite"] as? [String: Bool] == ["eq": true])
        precondition(favoriteBody["cursor"] == nil)

        func asset(_ visibility: String?, type: String = "IMAGE", trashed: Bool = false) -> AttachmentPhoto {
            AttachmentPhoto(id: id, type: type, visibility: visibility, isTrashed: trashed,
                            fileCreatedAt: "2026-12-31T00:00:00.000Z", updatedAt: nil,
                            originalFileName: "../../a:b.jpg")
        }
        for state in ["hidden", "archive", "locked", nil] { precondition(!asset(state).visible) }
        precondition(!asset("timeline", type: "VIDEO").visible)
        precondition(!asset("timeline", trashed: true).visible)
        let photo = asset("timeline")
        precondition(photo.visible && !photo.filename.contains("/") && !photo.filename.contains(":"))
        let parent = ItemID(album.uuidString)
        let item = PhotoItem(photo: photo, parent: parent)
        precondition(item.itemIdentifier.location?.parent == parent && item.itemIdentifier.location?.photo == id)
        precondition(item.itemIdentifier != PhotoItem(photo: photo, parent: .recent).itemIdentifier)
        precondition(item.capabilities == .allowsReading && item.contentType == .jpeg)
        precondition(ItemID("../bad").location == nil)

        let context = CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let source = NSMutableData()
        let encoder = CGImageDestinationCreateWithData(source, UTType.jpeg.identifier as CFString, 1, nil)!
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 37.0, kCGImagePropertyGPSLatitudeRef: "N"]
        CGImageDestinationAddImage(encoder, context.makeImage()!, [kCGImagePropertyGPSDictionary: gps,
                                                                    kCGImagePropertyOrientation: 6] as CFDictionary)
        precondition(CGImageDestinationFinalize(encoder))
        func properties(_ data: Data) -> NSDictionary {
            let image = CGImageSourceCreateWithData(data as CFData, nil)!
            return CGImageSourceCopyPropertiesAtIndex(image, 0, nil)! as NSDictionary
        }
        precondition(properties(source as Data)[kCGImagePropertyGPSDictionary] != nil)
        let output = try AttachmentLibrary.render(source as Data, maxPixels: 64)
        let metadata = properties(output)
        precondition(metadata[kCGImagePropertyGPSDictionary] == nil)
        precondition(metadata[kCGImagePropertyPixelWidth] as? Int == 32)
        precondition(metadata[kCGImagePropertyPixelHeight] as? Int == 64)
        do {
            _ = try AttachmentLibrary.render(Data(), maxPixels: 256)
            fatalError("Invalid image accepted")
        } catch AttachmentError.invalidImage {}
        print("Attachment filters, visibility, file identifiers, JPEG orientation, size and GPS checks passed.")
    }
}
