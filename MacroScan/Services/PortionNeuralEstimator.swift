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

    /// Real 192×192 dense per-pixel calorie-density (`kcal/g`) and food probability field
    /// predicted directly by CalorieMap2026 (natively multimodal RGB + 3D LiDAR ConvNeXt-Small FPN,
    /// 36,864 real neural cells), with automatic fallback to MacroNet2026 if absent.
    struct DenseCalorieField: Equatable, Sendable {
        let width: Int
        let height: Int
        let kcalPerGram: [Float]
        let foodProb: [Float]
        let saliency12: [Float]
        let modelName: String

        init(
            width: Int,
            height: Int,
            kcalPerGram: [Float],
            foodProb: [Float],
            saliency12: [Float],
            modelName: String = "CalorieMap2026"
        ) {
            self.width = width
            self.height = height
            self.kcalPerGram = kcalPerGram
            self.foodProb = foodProb
            self.saliency12 = saliency12
            self.modelName = modelName
        }

        func sample(normalizedX: Double, normalizedY: Double) -> (kcalPerGram: Float, foodProb: Float) {
            guard width > 0, height > 0,
                  kcalPerGram.count == width * height,
                  foodProb.count == width * height else {
                return (0, 0)
            }
            let x = min(width - 1, max(0, Int((normalizedX * Double(width)).rounded(.down))))
            let y = min(height - 1, max(0, Int((normalizedY * Double(height)).rounded(.down))))
            let idx = y * width + x
            return (kcalPerGram[idx], foodProb[idx])
        }
    }

    private static let modelName = "MacroNet2026"
    private static let denseModelName = "CalorieMap2026"
    private static let imageSize = 384

    private var cachedModel: MLModel?
    private var loadAttempted = false
    private var cachedDenseModel: MLModel?
    private var denseLoadAttempted = false
    private var cachedZeroGeo: MLMultiArray?
    private var cachedZeroPhys: MLMultiArray?
    private var cachedHasDepthFalse: MLMultiArray?
    private var cachedLiveGeo: MLMultiArray?
    private var cachedHasDepthTrue: MLMultiArray?
    private var cachedLiveRGB: MLMultiArray?
    private var liveRGBBytes = [UInt8](repeating: 0, count: 384 * 384 * 4)

    func warmUp() {
        _ = loadModelIfAvailable()
        _ = loadDenseModelIfAvailable()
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

    /// Runs a single fast natively multimodal RGB (+ optional 3D LiDAR `geo6`) pass (~13 ms on ANE)
    /// using preallocated CoreML tensors to extract CalorieMap2026's real `192×192` dense calorie-density
    /// (`kcal/g`) + plate-free food probability field (falling back to MacroNet2026 if absent).
    func liveDenseCalorieField(from image: UIImage, liveGeo6: [Float]? = nil) -> DenseCalorieField? {
        let output: MLFeatureProvider
        let usedModel: String
        if let denseOut = runLiveDensePass(from: image, liveGeo6: liveGeo6) {
            output = denseOut
            usedModel = Self.denseModelName
        } else if let fallbackOut = runLiveRGBPass(from: image, liveGeo6: liveGeo6) {
            output = fallbackOut
            usedModel = Self.modelName
        } else {
            return nil
        }
        guard let densArr = output.featureValue(for: "density192")?.multiArrayValue,
              let probArr = output.featureValue(for: "foodProb192")?.multiArrayValue,
              let kcal = Self.extractFloatArray(densArr, expectedCount: 192 * 192),
              let prob = Self.extractFloatArray(probArr, expectedCount: 192 * 192) else {
            return nil
        }
        let sal12: [Float]
        if let salArr = output.featureValue(for: "saliency12")?.multiArrayValue,
           let parsed = Self.extractFloatArray(salArr, expectedCount: 144) {
            sal12 = parsed
        } else {
            sal12 = Self.downsampleTo12(kcal: kcal, prob: prob, width: 192, height: 192)
        }
        return DenseCalorieField(
            width: 192,
            height: 192,
            kcalPerGram: kcal,
            foodProb: prob,
            saliency12: sal12,
            modelName: usedModel
        )
    }

    /// Runs a single fast RGB pass (~15 ms on ANE) using preallocated CoreML tensors and zero UIKit
    /// offscreen renderers to extract MacroNet2026's real `12×12` spatial calorie-density map (`144` floats in `[0, 1]`).
    func liveSaliencyMap(from image: UIImage) -> [Float]? {
        guard let output = runLiveRGBPass(from: image, liveGeo6: nil),
              let salArr = output.featureValue(for: "saliency12")?.multiArrayValue else {
            return nil
        }
        return Self.extractFloatArray(salArr, expectedCount: 144)
    }

    /// Builds a 6-channel `64×64` 3D LiDAR geometry tensor (`[H_mm/100, log(dA/25), nx, ny, nz, fg_mask]`)
    /// matching `PortionMeter.neuralGeometry()` directly from any upright metric depth map (live ARKit or still LiDAR).
    nonisolated static func buildGeo6(
        uprightWidth srcW: Int,
        uprightHeight srcH: Int,
        heightsMM: [Float],
        zMM: [Float],
        tanHalfFOV: SIMD2<Float>
    ) -> [Float]? {
        guard srcW >= 8, srcH >= 8,
              heightsMM.count == srcW * srcH,
              zMM.count == srcW * srcH else { return nil }
        let S = 64
        var hm64 = [Float](repeating: 0, count: S * S)
        var da64 = [Float](repeating: 25.0, count: S * S)
        let fx = Float(srcW) / max(0.35, 2.0 * tanHalfFOV.x)
        let fy = Float(srcH) / max(0.35, 2.0 * tanHalfFOV.y)
        var anyValid = false

        for y in 0..<S {
            let fySrc = (Float(y) + 0.5) * Float(srcH) / Float(S) - 0.5
            let y0 = max(0, min(srcH - 1, Int(floor(fySrc))))
            let y1 = min(srcH - 1, y0 + 1)
            let wy = max(0, min(1, fySrc - Float(y0)))
            for x in 0..<S {
                let fxSrc = (Float(x) + 0.5) * Float(srcW) / Float(S) - 0.5
                let x0 = max(0, min(srcW - 1, Int(floor(fxSrc))))
                let x1 = min(srcW - 1, x0 + 1)
                let wx = max(0, min(1, fxSrc - Float(x0)))
                let i00 = y0 * srcW + x0, i10 = y0 * srcW + x1
                let i01 = y1 * srcW + x0, i11 = y1 * srcW + x1
                let hTop = heightsMM[i00] * (1 - wx) + heightsMM[i10] * wx
                let hBot = heightsMM[i01] * (1 - wx) + heightsMM[i11] * wx
                let hVal = min(250.0, max(0.0, hTop * (1 - wy) + hBot * wy))
                let zTop = zMM[i00] * (1 - wx) + zMM[i10] * wx
                let zBot = zMM[i01] * (1 - wx) + zMM[i11] * wx
                let zVal = zTop * (1 - wy) + zBot * wy
                hm64[y * S + x] = hVal
                if zVal >= 120.0 && zVal <= 1500.0 {
                    da64[y * S + x] = max(1.0, (zVal / fx) * (zVal / fy))
                    if hVal >= 4.0 { anyValid = true }
                }
            }
        }
        guard anyValid else { return nil }

        let planeSize = S * S
        var geo6 = [Float](repeating: 0, count: 6 * planeSize)
        let scaleX = Float(srcW) / Float(S)
        let scaleY = Float(srcH) / Float(S)
        for y in 0..<S {
            let ym = max(0, y - 1), yp = min(S - 1, y + 1)
            for x in 0..<S {
                let xm = max(0, x - 1), xp = min(S - 1, x + 1)
                let idx = y * S + x
                let hmVal = hm64[idx]
                let daVal = max(1.0, da64[idx])
                let px = sqrt(daVal) * scaleX
                let py = sqrt(daVal) * scaleY
                let dx = min(4.0, max(-4.0, (hm64[y * S + xp] - hm64[y * S + xm]) / (2.0 * px + 1e-4)))
                let dy = min(4.0, max(-4.0, (hm64[yp * S + x] - hm64[ym * S + x]) / (2.0 * py + 1e-4)))
                let inv = 1.0 / sqrt(dx * dx + dy * dy + 1.0)
                geo6[0 * planeSize + idx] = min(2.5, max(0.0, hmVal / 100.0))
                geo6[1 * planeSize + idx] = min(2.5, max(-2.5, log(daVal / 25.0)))
                geo6[2 * planeSize + idx] = -dx * inv
                geo6[3 * planeSize + idx] = -dy * inv
                geo6[4 * planeSize + idx] = inv
                geo6[5 * planeSize + idx] = hmVal > 0.5 ? 1.0 : 0.0
            }
        }
        return geo6
    }

    private func prepareLiveInputs(
        from image: UIImage,
        liveGeo6: [Float]?
    ) -> (rgb: MLMultiArray, geo: MLMultiArray, hasDepth: MLMultiArray, zeroPhys: MLMultiArray)? {
        guard let cg = image.cgImage else { return nil }
        let sz = Self.imageSize
        if cachedZeroGeo == nil {
            cachedZeroGeo = try? makeMultiArray(shape: [1, 6, 64, 64], values: [Float](repeating: 0, count: 6 * 64 * 64))
            cachedZeroPhys = try? makeMultiArray(shape: [1, 9], values: [Float](repeating: 0, count: 9))
            cachedHasDepthFalse = try? makeMultiArray(shape: [1], values: [0.0])
            cachedLiveGeo = try? MLMultiArray(shape: [1, 6, 64, 64], dataType: .float32)
            cachedHasDepthTrue = try? makeMultiArray(shape: [1], values: [1.0])
            cachedLiveRGB = try? MLMultiArray(shape: [1, 3, NSNumber(value: sz), NSNumber(value: sz)], dataType: .float32)
        }
        guard let rgbArr = cachedLiveRGB,
              let zeroGeoArr = cachedZeroGeo,
              let phArr = cachedZeroPhys,
              let hdFalseArr = cachedHasDepthFalse else { return nil }

        let geoArr: MLMultiArray
        let hdArr: MLMultiArray
        if let liveGeo6, liveGeo6.count == 6 * 64 * 64,
           let liveGeoArr = cachedLiveGeo,
           let hdTrueArr = cachedHasDepthTrue {
            liveGeoArr.withUnsafeMutableBytes { raw, strides in
                let gDst = raw.bindMemory(to: Float.self)
                let sC = strides.count >= 4 ? strides[1] : 64 * 64
                let sY = strides.count >= 4 ? strides[2] : 64
                let sX = strides.count >= 4 ? strides[3] : 1
                if sC == 64 * 64 && sY == 64 && sX == 1 {
                    for i in 0..<min(liveGeo6.count, gDst.count) {
                        gDst[i] = liveGeo6[i]
                    }
                } else {
                    for c in 0..<6 {
                        let cSrc = c &* 4096
                        let cDst = c &* sC
                        for y in 0..<64 {
                            let rSrc = cSrc &+ y &* 64
                            let rDst = cDst &+ y &* sY
                            for x in 0..<64 {
                                gDst[rDst &+ x &* sX] = liveGeo6[rSrc &+ x]
                            }
                        }
                    }
                }
            }
            geoArr = liveGeoArr
            hdArr = hdTrueArr
        } else {
            geoArr = zeroGeoArr
            hdArr = hdFalseArr
        }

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
        rgbArr.withUnsafeMutableBytes { raw, strides in
            let dst = raw.bindMemory(to: Float.self)
            let sC = strides.count >= 4 ? strides[1] : plane
            let sY = strides.count >= 4 ? strides[2] : sz
            let sX = strides.count >= 4 ? strides[3] : 1
            liveRGBBytes.withUnsafeBufferPointer { src in
                guard let s = src.baseAddress else { return }
                if sC == plane && sY == sz && sX == 1 {
                    for i in 0..<plane {
                        let off = i &* 4
                        dst[i] = Float(s[off]) * inv255
                        dst[plane &+ i] = Float(s[off &+ 1]) * inv255
                        dst[(plane &* 2) &+ i] = Float(s[off &+ 2]) * inv255
                    }
                } else {
                    for y in 0..<sz {
                        let rowOff = y &* sz
                        let dstRow = y &* sY
                        for x in 0..<sz {
                            let off = (rowOff &+ x) &* 4
                            let dOff = dstRow &+ x &* sX
                            dst[dOff] = Float(s[off]) * inv255
                            dst[sC &+ dOff] = Float(s[off &+ 1]) * inv255
                            dst[(sC &* 2) &+ dOff] = Float(s[off &+ 2]) * inv255
                        }
                    }
                }
            }
        }
        return (rgbArr, geoArr, hdArr, phArr)
    }

    private func runLiveDensePass(from image: UIImage, liveGeo6: [Float]?) -> MLFeatureProvider? {
        guard let model = loadDenseModelIfAvailable(),
              let inputs = prepareLiveInputs(from: image, liveGeo6: liveGeo6) else { return nil }
        do {
            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "rgb01": MLFeatureValue(multiArray: inputs.rgb),
                "geo6": MLFeatureValue(multiArray: inputs.geo),
                "has_depth": MLFeatureValue(multiArray: inputs.hasDepth),
            ])
            return try model.prediction(from: provider)
        } catch {
            return nil
        }
    }

    private func runLiveRGBPass(from image: UIImage, liveGeo6: [Float]?) -> MLFeatureProvider? {
        guard let model = loadModelIfAvailable(),
              let inputs = prepareLiveInputs(from: image, liveGeo6: liveGeo6) else { return nil }
        do {
            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "rgb01": MLFeatureValue(multiArray: inputs.rgb),
                "geo6": MLFeatureValue(multiArray: inputs.geo),
                "raw_phys9": MLFeatureValue(multiArray: inputs.zeroPhys),
                "has_depth": MLFeatureValue(multiArray: inputs.hasDepth),
            ])
            return try model.prediction(from: provider)
        } catch {
            return nil
        }
    }

    private static func extractFloatArray(_ arr: MLMultiArray, expectedCount: Int) -> [Float]? {
        guard arr.count == expectedCount else { return nil }
        let shape = arr.shape.map(\.intValue)
        let strides = arr.strides.map(\.intValue)
        if shape.count == 3 && shape[0] == 1 {
            let h = shape[1], w = shape[2]
            let sy = strides[1], sx = strides[2]
            guard h * w == expectedCount else { return nil }
            return arr.withUnsafeBytes { raw in
                var out = [Float](repeating: 0, count: expectedCount)
                switch arr.dataType {
                case .float32:
                    let ptr = raw.bindMemory(to: Float.self)
                    for y in 0..<h {
                        let dstRow = y &* w
                        let srcRow = y &* sy
                        for x in 0..<w { out[dstRow &+ x] = ptr[srcRow &+ x &* sx] }
                    }
                case .float16:
                    let ptr = raw.bindMemory(to: Float16.self)
                    for y in 0..<h {
                        let dstRow = y &* w
                        let srcRow = y &* sy
                        for x in 0..<w { out[dstRow &+ x] = Float(ptr[srcRow &+ x &* sx]) }
                    }
                case .double:
                    let ptr = raw.bindMemory(to: Double.self)
                    for y in 0..<h {
                        let dstRow = y &* w
                        let srcRow = y &* sy
                        for x in 0..<w { out[dstRow &+ x] = Float(ptr[srcRow &+ x &* sx]) }
                    }
                default:
                    for i in 0..<expectedCount { out[i] = arr[i].floatValue }
                }
                return out
            }
        }
        var out = [Float](repeating: 0, count: expectedCount)
        for i in 0..<expectedCount { out[i] = arr[i].floatValue }
        return out
    }

    private static func downsampleTo12(kcal: [Float], prob: [Float], width: Int, height: Int) -> [Float] {
        var out = [Float](repeating: 0, count: 144)
        let bx = max(1, width / 12)
        let by = max(1, height / 12)
        for gy in 0..<12 {
            for gx in 0..<12 {
                var sum: Float = 0
                var cnt: Float = 0
                for dy in 0..<by {
                    let y = min(height - 1, gy * by + dy)
                    let row = y * width
                    for dx in 0..<bx {
                        let x = min(width - 1, gx * bx + dx)
                        let idx = row + x
                        sum += min(1.0, max(0.0, kcal[idx] / 4.5)) * min(1.0, max(0.0, prob[idx]))
                        cnt += 1
                    }
                }
                out[gy * 12 + gx] = sum / max(1, cnt)
            }
        }
        return out
    }

    private func loadDenseModelIfAvailable() -> MLModel? {
        if let cachedDenseModel { return cachedDenseModel }
        guard !denseLoadAttempted else { return nil }
        denseLoadAttempted = true
        guard let url = Self.findModelURL(named: Self.denseModelName) else { return nil }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif
        if let model = try? MLModel(contentsOf: url, configuration: config) {
            cachedDenseModel = model
            return model
        }
        return nil
    }

    private func loadModelIfAvailable() -> MLModel? {
        if let cachedModel { return cachedModel }
        guard !loadAttempted else { return nil }
        loadAttempted = true
        guard let url = Self.findModelURL(named: Self.modelName) else { return nil }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif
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
