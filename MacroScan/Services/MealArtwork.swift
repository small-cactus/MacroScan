import ImageIO
import UIKit

/// Optional menu photo for display only. Always estimate and correct against the original.
struct MealArtwork: Codable, Equatable {
    enum Kind: String, Codable { case menu }
    let kind: Kind
    let jpeg: Data
    var source: String?
    var selected: Bool

    static func fromMenu(_ response: ScanAPIResponse, original: String) -> MealArtwork? {
        var photo: UIImage?
        if let asset = response.menuPhoto, asset.data.count < 900_000,
           let data = Data(base64Encoded: asset.data),
           let image = CGImageSourceCreateWithData(data as CFData, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(image, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 800
           ] as CFDictionary) {
            photo = UIImage(cgImage: cg)
        } else if let box = response.menuCrop, box.count == 4,
                  box.allSatisfy({ (0...100).contains($0) }),
                  let data = Data(base64Encoded: original), let cg = UIImage(data: data)?.cgImage {
            let dx = CGFloat(cg.width) / 100, dy = CGFloat(cg.height) / 100
            let region = CGRect(x: CGFloat(box[0])*dx, y: CGFloat(box[1])*dy,
                                width: CGFloat(box[2]-box[0])*dx, height: CGFloat(box[3]-box[1])*dy)
            guard box[2] > box[0], box[3] > box[1], min(region.width, region.height) >= 112,
                  (0.55...1.85).contains(region.width / region.height),
                  let crop = cg.cropping(to: region.integral) else { return nil }
            photo = UIImage(cgImage: crop)
        }
        guard let photo, min(photo.size.width, photo.size.height) >= 112 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: photo.size)
        let flattened = UIGraphicsImageRenderer(size: photo.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(bounds)
            photo.draw(in: bounds)
        }
        guard let jpeg = flattened.jpegData(compressionQuality: 0.85) else { return nil }
        return MealArtwork(kind: .menu, jpeg: jpeg, source: response.menuPhoto?.source, selected: true)
    }
}

// MealEntry's synthesized decoder uses this overload for its optional artwork.
// An older, unsupported display image must never prevent reading the original
// photo or the rest of the journal. Only menu images survive the next save.
extension KeyedDecodingContainer {
    func decodeIfPresent(_ type: MealArtwork.Type, forKey key: Key) throws -> MealArtwork? {
        try? decode(type, forKey: key)
    }
}
