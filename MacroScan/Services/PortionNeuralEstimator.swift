import Foundation
#if os(iOS)
import CoreML
import UIKit

/// On-device MacroNet-2026 unified RGB + 3D LiDAR portion & calorie estimator (~15–28 ms on Apple Neural Engine, $0).
/// Runs completely locally before `/scan` leaves the phone, supplying `cameraEvidence.neuralPrior` for both
/// LiDAR/stereo iPhones (`source = "rgbd"`) and single-camera RGB-only iPhones (`source = "rgb"`).
/// Gracefully returns `nil` when the CoreML bundle is absent or inference fails.
actor PortionNeuralEstimator {
    static let shared = PortionNeuralEstimator()

    private static let modelName = "MacroNet2026"
    private static let imageSize = 384

    private var cachedModel: MLModel?
    private var loadAttempted = false
    private var cachedZeroGeo: MLMultiArray?
    private var cachedZeroPhys: MLMultiArray?
    private var cachedHasDepthFalse: MLMultiArray?
    private var cachedLiveRGB: MLMultiArray?
    private var liveRGBBytes = [UInt8](repeating: 0, count: 384 * 384 * 4)

    func warmUp() {
        _ = loadModelIfAvailable()
    }

    func estimate(image: UIImage, sample: CameraSample?, parallaxImage: UIImage? = nil) -> CameraSample.NeuralPrior? {
        guard let model = loadModelIfAvailable() else { return nil }
        guard let rgbCHW = extractRGB01(from: image, size: Self.imageSize) else { return nil }

        let geo = sample?.depth?.neuralGeometry(orientation: sample?.exifOrientation ?? 1)
        let hasDepth = geo != nil
        let geo6 = geo?.geo6 ?? [Float](repeating: 0, count: 6 * 64 * 64)
        let rawPhys9 = geo?.rawPhys9 ?? [Float](repeating: 0, count: 9)

        guard let pass1 = runInference(model: model, rgb: rgbCHW, geo6: geo6, rawPhys9: rawPhys9, hasDepth: hasDepth) else {
            return nil
        }

        // On real iPhone hardware (~26 ms total on ANE with Mixed FP16/INT8):
        // - If a crisp pre-shutter parallax frame was captured ~0.2-0.4s before shutter, Pass 2
        //   evaluates that second real camera viewpoint (true multi-view fusion at $0!).
        // - Otherwise with LiDAR: run a decorrelated RGB-only second pass (45% RGBD + 55% RGB).
        // - Otherwise RGB-only: run 2-pass horizontal-flip RGB TTA.
        // On CPU-only Simulator, keep 1-pass so debug/CI scan tests stay fast.
        #if targetEnvironment(simulator)
        let pass2: InferenceOutput? = nil
        #else
        let pass2: InferenceOutput?
        let zeroGeo = [Float](repeating: 0, count: 6 * 64 * 64)
        let zeroPhys = [Float](repeating: 0, count: 9)
        if let parallaxImage, let parallaxRGB = extractRGB01(from: parallaxImage, size: Self.imageSize) {
            pass2 = runInference(model: model, rgb: parallaxRGB, geo6: zeroGeo, rawPhys9: zeroPhys, hasDepth: false)
        } else if hasDepth {
            pass2 = runInference(model: model, rgb: rgbCHW, geo6: zeroGeo, rawPhys9: zeroPhys, hasDepth: false)
        } else {
            let rgbFlip = horizontalFlip(rgbCHW, channels: 3, height: Self.imageSize, width: Self.imageSize)
            pass2 = runInference(model: model, rgb: rgbFlip, geo6: zeroGeo, rawPhys9: zeroPhys, hasDepth: false)
        }
        #endif

        let grams: Double
        let calories: Double
        let sigma: Double
        if let p2 = pass2 {
            if hasDepth {
                grams = 0.45 * pass1.grams + 0.55 * p2.grams
                calories = 0.45 * pass1.calories + 0.55 * p2.calories
                sigma = 0.50 * (pass1.sigma + p2.sigma)
            } else {
                // Geometric mean in linear space == arithmetic mean in log space
                grams = sqrt(pass1.grams * p2.grams)
                calories = sqrt(pass1.calories * p2.calories)
                sigma = sqrt(pass1.sigma * p2.sigma)
            }
        } else {
            grams = pass1.grams
            calories = pass1.calories
            sigma = pass1.sigma
        }

        guard grams.isFinite, calories.isFinite, sigma.isFinite,
              (5...5000).contains(grams), (5...8000).contains(calories), (0.05...2.5).contains(sigma) else {
            return nil
        }
        let ed = calories / grams
        guard (0.10...9.2).contains(ed) else { return nil }

        return CameraSample.NeuralPrior(
            grams: (grams * 10).rounded() / 10,
            calories: (calories * 10).rounded() / 10,
            sigma: (sigma * 1000).rounded() / 1000,
            source: hasDepth ? "rgbd" : "rgb"
        )
    }

    /// Runs a single fast RGB pass (~13 ms on ANE) using preallocated CoreML tensors and zero UIKit
    /// offscreen renderers to extract MacroNet2026's real `12×12` spatial calorie-density map (`144` floats in `[0, 1]`).
    func liveSaliencyMap(from image: UIImage) -> [Float]? {
        guard let model = loadModelIfAvailable(),
              let cg = image.cgImage else { return nil }
        let sz = Self.imageSize
        if cachedZeroGeo == nil {
            cachedZeroGeo = try? makeMultiArray(shape: [1, 6, 64, 64], values: [Float](repeating: 0, count: 6 * 64 * 64))
            cachedZeroPhys = try? makeMultiArray(shape: [1, 9], values: [Float](repeating: 0, count: 9))
            cachedHasDepthFalse = try? makeMultiArray(shape: [1], values: [0.0])
            cachedLiveRGB = try? MLMultiArray(shape: [1, 3, NSNumber(value: sz), NSNumber(value: sz)], dataType: .float32)
        }
        guard let rgbArr = cachedLiveRGB,
              let geoArr = cachedZeroGeo,
              let phArr = cachedZeroPhys,
              let hdArr = cachedHasDepthFalse else { return nil }

        let bytesPerRow = sz * 4
        guard let ctx = CGContext(
            data: &liveRGBBytes,
            width: sz,
            height: sz,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sz, height: sz))

        let plane = sz * sz
        let inv255: Float = 1.0 / 255.0
        let dst = rgbArr.dataPointer.bindMemory(to: Float.self, capacity: 3 * plane)
        let d1 = dst + plane
        let d2 = d1 + plane
        liveRGBBytes.withUnsafeBufferPointer { src in
            guard let s = src.baseAddress else { return }
            for i in 0..<plane {
                let off = i &* 4
                dst[i] = Float(s[off]) * inv255
                d1[i] = Float(s[off &+ 1]) * inv255
                d2[i] = Float(s[off &+ 2]) * inv255
            }
        }

        do {
            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "rgb01": MLFeatureValue(multiArray: rgbArr),
                "geo6": MLFeatureValue(multiArray: geoArr),
                "raw_phys9": MLFeatureValue(multiArray: phArr),
                "has_depth": MLFeatureValue(multiArray: hdArr),
            ])
            let output = try model.prediction(from: provider)
            guard let salArr = output.featureValue(for: "saliency12")?.multiArrayValue, salArr.count == 144 else {
                return nil
            }
            var vals = [Float](repeating: 0, count: 144)
            for i in 0..<144 {
                vals[i] = salArr[i].floatValue
            }
            return vals
        } catch {
            return nil
        }
    }

    private func loadModelIfAvailable() -> MLModel? {
        if let cachedModel { return cachedModel }
        guard !loadAttempted else { return nil }
        loadAttempted = true
        guard let url = Self.findModelURL(named: Self.modelName) else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        if let model = try? MLModel(contentsOf: url, configuration: config) {
            cachedModel = model
            return model
        }
        return nil
    }

    private static func findModelURL(named name: String) -> URL? {
        for ext in ["mlmodelc", "mlpackage"] {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                return url
            }
            if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Models/CoreML") {
                return url
            }
        }
        return nil
    }

    private struct InferenceOutput {
        let grams: Double
        let calories: Double
        let sigma: Double
        let saliency12: [Float]?
    }

    private func runInference(
        model: MLModel,
        rgb: [Float],
        geo6: [Float],
        rawPhys9: [Float],
        hasDepth: Bool
    ) -> InferenceOutput? {
        do {
            let sz = Self.imageSize
            let rgbArr = try makeMultiArray(shape: [1, 3, sz, sz], values: rgb)
            let geoArr = try makeMultiArray(shape: [1, 6, 64, 64], values: geo6)
            let phArr = try makeMultiArray(shape: [1, 9], values: rawPhys9)
            let hdArr = try makeMultiArray(shape: [1], values: [hasDepth ? 1.0 : 0.0])

            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "rgb01": MLFeatureValue(multiArray: rgbArr),
                "geo6": MLFeatureValue(multiArray: geoArr),
                "raw_phys9": MLFeatureValue(multiArray: phArr),
                "has_depth": MLFeatureValue(multiArray: hdArr),
            ])
            let output = try model.prediction(from: provider)
            guard let pred = output.featureValue(for: "prediction")?.multiArrayValue, pred.count >= 3 else {
                return nil
            }
            var saliency: [Float]? = nil
            if let salArr = output.featureValue(for: "saliency12")?.multiArrayValue, salArr.count == 144 {
                var vals = [Float](repeating: 0, count: 144)
                for i in 0..<144 {
                    vals[i] = salArr[i].floatValue
                }
                saliency = vals
            }
            return InferenceOutput(
                grams: pred[0].doubleValue,
                calories: pred[1].doubleValue,
                sigma: pred[2].doubleValue,
                saliency12: saliency
            )
        } catch {
            return nil
        }
    }

    private func makeMultiArray(shape: [Int], values: [Float]) throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        let dst = arr.dataPointer.bindMemory(to: Float.self, capacity: values.count)
        values.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                dst.initialize(from: base, count: values.count)
            }
        }
        return arr
    }

    private func extractRGB01(from image: UIImage, size: Int) -> [Float]? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        guard let cg = rendered.cgImage else { return nil }
        let bytesPerRow = size * 4
        var rgba = [UInt8](repeating: 0, count: size * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))

        let plane = size * size
        var chw = [Float](repeating: 0, count: 3 * plane)
        let inv255: Float = 1.0 / 255.0
        rgba.withUnsafeBufferPointer { src in
            chw.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                let d1 = d + plane
                let d2 = d1 + plane
                for i in 0..<plane {
                    let off = i &* 4
                    d[i] = Float(s[off]) * inv255
                    d1[i] = Float(s[off &+ 1]) * inv255
                    d2[i] = Float(s[off &+ 2]) * inv255
                }
            }
        }
        return chw
    }

    private func horizontalFlip(_ src: [Float], channels: Int, height: Int, width: Int) -> [Float] {
        var out = [Float](repeating: 0, count: src.count)
        let plane = height * width
        src.withUnsafeBufferPointer { sBuf in
            out.withUnsafeMutableBufferPointer { dBuf in
                guard let s = sBuf.baseAddress, let d = dBuf.baseAddress else { return }
                for c in 0..<channels {
                    let cOff = c &* plane
                    for y in 0..<height {
                        let rowOff = cOff &+ y &* width
                        let last = width &- 1
                        for x in 0..<width {
                            d[rowOff &+ (last &- x)] = s[rowOff &+ x]
                        }
                    }
                }
            }
        }
        return out
    }
}
#endif
