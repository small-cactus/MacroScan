import Vision
import ImageIO
import CoreImage
import CoreML
import UIKit

/// Generated locally for display only. Always estimate and correct against the original.
struct MealArtwork: Codable, Equatable {
    enum Kind: String, Codable { case menu, cutout }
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

/// Serializes concurrent camera jobs and keeps one lazy Core ML model per process.
actor MealSegmenter {
    static let shared = MealSegmenter()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private lazy var model: MLModel? = {
        guard let url = Bundle.main.url(forResource: "FoodMask", withExtension: "mlmodelc") else { return nil }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #endif
        return try? MLModel(contentsOf: url, configuration: config)
    }()

    func segment(_ jpeg: String) -> UIImage? {
        guard !Task.isCancelled, ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              let data = Data(base64Encoded: jpeg), let image = UIImage(data: data)?.cgImage,
              let model, let constraint = model.modelDescription.inputDescriptionsByName["photo"]?.imageConstraint,
              let input = try? MLFeatureValue(cgImage: image, constraint: constraint, options: [
                .cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue
              ]),
              let provider = try? MLDictionaryFeatureProvider(dictionary: ["photo": input]),
              let result = try? model.prediction(from: provider),
              let scores = result.featureValue(for: "mask")?.multiArrayValue,
              scores.count == 512 * 512, !Task.isCancelled else { return nil }
        guard scores.shape.map({ $0.intValue }) == [1,512,512],
              scores.strides[1].intValue == 512, scores.strides[2].intValue == 1,
              scores.dataType == .float16 || scores.dataType == .float32 else { return nil }
        var mask = Data(count: scores.count)
        let area = mask.withUnsafeMutableBytes { bytes -> Int in
            let pixels = bytes.bindMemory(to: UInt8.self)
            let raw = scores.dataPointer
            let half = scores.dataType == .float16
            var foreground = 0
            for i in 0..<scores.count {
                let score = half ? Float(raw.assumingMemoryBound(to: Float16.self)[i]) : raw.assumingMemoryBound(to: Float.self)[i]
                guard score.isFinite else { return 0 }
                if score > 0 { foreground += 1 }
                pixels[i] = UInt8(min(255, max(0, 128 + score * 120)))
            }
            return foreground
        }
        guard area > scores.count / 20, area < scores.count * 19 / 20 else { return nil }
        let original = CIImage(cgImage: image)
        let ratio = min(1, 720 / max(original.extent.width, original.extent.height))
        let photo = original.transformed(by: .init(scaleX: ratio, y: ratio))
        let box = photo.extent.integral
        let matte = CIImage(bitmapData: mask, bytesPerRow: 512, size: CGSize(width: 512, height: 512),
                            format: .L8, colorSpace: nil)
            .transformed(by: .init(scaleX: box.width / 512, y: box.height / 512))
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.5])
        let background = CIImage(color: CIColor(red: 0.96, green: 0.96, blue: 0.95)).cropped(to: box)
        let cutout = photo.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: matte
        ])
        guard let frame = context.createCGImage(cutout, from: box) else { return nil }
        return UIImage(cgImage: frame)
    }
}
