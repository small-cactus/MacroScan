import Foundation
#if os(iOS)
import CoreML
import UIKit

/// On-device CalorieMap2026 v4 + MacroNet2026 v4 unified RGB + 3D LiDAR mass, calorie & macro estimator
/// (~27 ms total on Apple Neural Engine, $0).
///
/// Pipeline:
///   1. `CalorieMap2026 v4` (`192×192`) predicts real per-pixel `foodProb`, `kcal/g`, and physical bulk density
///      `rho (g/cm³)` — robust across clear plastic bags, dark curries/stews, plates, bowls, and cutting boards.
///   2. Universal Multi-Plane + Connected-3D-Object-Mound physics bundle computes 4 physically equivariant
///      mass anchors (`m_2ring`, `m_inner`, `m_0`, `m_mound`) from native `256×192` LiDAR depth — simultaneously
///      handling flat boards, raised scales, deep bowls, and clear-bagged items while rejecting separate clutter.
///   3. `MacroNet2026 v4` fuses spatially aligned RGB + 10-ch 3D geometry/mound/dense maps + 25D physics profile
///      via a learned 4-way container gate and inverse-variance RGB-vs-LiDAR fusion, outputting
///      `(grams, calories, protein, carbs, fat, sigma)`.
actor PortionNeuralEstimator {
    static let shared = PortionNeuralEstimator()

    /// Real 192×192 dense per-pixel calorie-density (`kcal/g`), food probability, and physical bulk density
    /// (`g/cm³`) field predicted directly by CalorieMap2026 v3 (36,864 real neural cells).
    struct DenseCalorieField: Equatable, Sendable {
        let width: Int
        let height: Int
        let kcalPerGram: [Float]
        let foodProb: [Float]
        let saliency12: [Float]
        let modelName: String
        let rhoPerCm3: [Float]?

        init(
            width: Int,
            height: Int,
            kcalPerGram: [Float],
            foodProb: [Float],
            saliency12: [Float],
            modelName: String = "CalorieMap2026",
            rhoPerCm3: [Float]? = nil
        ) {
            self.width = width
            self.height = height
            self.kcalPerGram = kcalPerGram
            self.foodProb = foodProb
            self.saliency12 = saliency12
            self.modelName = modelName
            self.rhoPerCm3 = rhoPerCm3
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
    private static let vit3DModelName = "MacroNet3DViT"
    private static let denseModelName = "CalorieMap2026"
    private static let imageSize = 384

    private var cachedModel: MLModel?
    private var loadAttempted = false
    private var cachedViT3DModel: MLModel?
    private var vit3DLoadAttempted = false
    private var cachedDenseModel: MLModel?
    private var denseLoadAttempted = false
    private var cachedZeroGeo: MLMultiArray?
    private var cachedHasDepthFalse: MLMultiArray?
    private var cachedLiveGeo: MLMultiArray?
    private var cachedHasDepthTrue: MLMultiArray?
    private var cachedLiveRGB: MLMultiArray?
    private var liveRGBBytes = [UInt8](repeating: 0, count: 384 * 384 * 4)

    func warmUp() {
        _ = loadDenseModelIfAvailable()
        _ = loadModelIfAvailable()
        _ = loadViT3DModelIfAvailable()
    }

    func estimate(image: UIImage, sample: CameraSample?, parallaxImage: UIImage? = nil) -> CameraSample.NeuralPrior? {
        estimateWithTrace(image: image, sample: sample)?.prior
    }

    struct Estimate: Codable, Sendable {
        let prior: CameraSample.NeuralPrior
        let passes: [Pass]
        let cnn: InferenceOutput
        let transformer: InferenceOutput?
        let transformerUsed: Bool
        let denseFieldAvailable: Bool
        let cnnInputSize: Int
        let transformerInputSize: Int?
    }

    struct Pass: Codable, Sendable {
        let model: String
        let flipped: Bool
        let durationMS: Double
        let prediction: InferenceOutput?
    }

    func estimateWithTrace(image: UIImage, sample: CameraSample?, timeline: ScanTimeline? = nil) -> Estimate? {
        timeline?.mark("device.start")
        defer { timeline?.mark("device.end") }
        var passes: [Pass] = []
        guard let model = loadModelIfAvailable() else {
            timeline?.reject(passes, reason: "modelUnavailable")
            return nil
        }
        let mnSize = Self.macroNetInputSize(model: model)
        guard let rgbCHW = extractRGB01(from: image, size: mnSize) else {
            timeline?.reject(passes, reason: "rgbUnavailable")
            return nil
        }

        let geo = sample?.depth?.neuralGeometry(
            orientation: sample?.exifOrientation ?? 1,
            hiResWidth: sample?.hiResDepth?.width,
            hiResHeight: sample?.hiResDepth?.height,
            hiResDistancesMM: sample?.hiResDepth?.distancesMM
        )
        let hasDepth = geo != nil
        let hm64 = geo?.hm64 ?? [Float](repeating: 0, count: 64 * 64)
        let da64 = geo?.da64 ?? [Float](repeating: 25.0, count: 64 * 64)

        // Stage 1: Run CalorieMap-Loop v5 first (~15 ms on ANE) to obtain real foodProb, kcal/g, and rho (g/cm³).
        timeline?.mark("CalorieMap2026.start")
        let denseField = liveDenseCalorieField(from: image, liveGeo6: geo?.geo6)
        timeline?.mark("CalorieMap2026.end")
        if let denseField {
            timeline?.record("kcalPerGram_192x192", denseField.kcalPerGram)
            timeline?.record("foodProbability_192x192", denseField.foodProb)
            if let rho = denseField.rhoPerCm3 { timeline?.record("gramsPerCm3_192x192", rho) }
        }
        if let geo { timeline?.record("denseInput_6x64x64", geo.geo6) }
        let (fp64, kc64, rh64): ([Float], [Float], [Float])
        if let df = denseField, df.width == 192, df.height == 192 {
            fp64 = Self.downsample192To64(df.foodProb)
            kc64 = Self.downsample192To64(df.kcalPerGram)
            if let rho = df.rhoPerCm3, rho.count == 192 * 192 {
                rh64 = Self.downsample192To64(rho)
            } else {
                rh64 = [Float](repeating: 0.72, count: 64 * 64)
            }
        } else {
            fp64 = [Float](repeating: 0.5, count: 64 * 64)
            kc64 = [Float](repeating: 1.4, count: 64 * 64)
            rh64 = [Float](repeating: 0.72, count: 64 * 64)
        }

        timeline?.mark("physics.start")
        // Stage 2: Exact multi-plane + connected-3D-mound physics bundle (bit-identical to PyTorch v4/v5!)
        let phys1 = Self.computePhysicsBundle(
            hm64: hm64, da64: da64, fp64: fp64, kc64: kc64, rh64: rh64, hasDepth: hasDepth
        )
        #if targetEnvironment(simulator)
        let phys2: PhysicsBundle? = nil
        #else
        let phys2: PhysicsBundle? = Self.computePhysicsBundle(
            hm64: horizontalFlip(hm64, channels: 1, height: 64, width: 64),
            da64: horizontalFlip(da64, channels: 1, height: 64, width: 64),
            fp64: horizontalFlip(fp64, channels: 1, height: 64, width: 64),
            kc64: horizontalFlip(kc64, channels: 1, height: 64, width: 64),
            rh64: horizontalFlip(rh64, channels: 1, height: 64, width: 64),
            hasDepth: hasDepth
        )
        #endif

        if let timeline {
            for (side, bundle) in [("normal", phys1), ("flipped", phys2)] {
                guard let bundle else { continue }
                timeline.record(side + "_geo_10x64x64", bundle.geo10)
                timeline.record(side + "_physics_25", bundle.phys25)
                timeline.record(side + "_massAnchors_4", bundle.anchors4)
                timeline.record(side + "_validPhys_cmEd_2", [bundle.validPhys, bundle.cmEd])
            }
        }
        timeline?.mark("physics.end")

        // Stage 3A: MacroNet-CNN (ConvNeXt-Base-384) with 2-pass horizontal-flip TTA on real device
        guard let cnnOut = runModelWithTTA(name: Self.modelName, timeline: timeline, passes: &passes, model: model, rgb: rgbCHW, imgSize: mnSize, phys1: phys1, phys2: phys2, hasDepth: hasDepth) else {
            timeline?.reject(passes, reason: "cnnInference")
            return nil
        }

        // Stage 3B: MacroNet-3DViT (EVA-02-Base-448 v5.2 + Bounded Huginn + Internal 360° 3D Amodal Core)
        // Complements CNN local texture precision with 448×448 global attention + 3D amodal scene completion.
        let vitOut: InferenceOutput?
        var transformerInputSize: Int?
        if let vitModel = loadViT3DModelIfAvailable() {
            let vitSize = Self.macroNetInputSize(model: vitModel)
            transformerInputSize = vitSize
            if let rgbViT = (vitSize == mnSize) ? rgbCHW : extractRGB01(from: image, size: vitSize) {
                vitOut = runModelWithTTA(name: Self.vit3DModelName, timeline: timeline, passes: &passes, model: vitModel, rgb: rgbViT, imgSize: vitSize, phys1: phys1, phys2: phys2, hasDepth: hasDepth)
            } else {
                vitOut = nil
            }
        } else {
            vitOut = nil
        }

        // Stage 4: DEV-selected 0.50 CNN + 0.50 ViT3D geometric fusion + Bayesian epistemic disagreement uncertainty!
        let grams: Double
        let calories: Double
        let protein: Double
        let carbs: Double
        let fat: Double
        let sigmaGrams: Double
        let sigma: Double
        var usedTransformer = false
        if let v = vitOut,
           v.grams.isFinite, v.calories.isFinite, (4...5000).contains(v.grams), (4...8000).contains(v.calories) {
            usedTransformer = true
            grams = sqrt(max(1.0, cnnOut.grams * v.grams))
            calories = sqrt(max(1.0, cnnOut.calories * v.calories))
            protein = 0.5 * (cnnOut.protein + v.protein)
            carbs = 0.5 * (cnnOut.carbs + v.carbs)
            fat = 0.5 * (cnnOut.fat + v.fat)
            let dg = log(max(1.0, cnnOut.grams)) - log(max(1.0, v.grams))
            let dk = log(max(1.0, cnnOut.calories)) - log(max(1.0, v.calories))
            sigmaGrams = sqrt(max(0.0025, 0.5 * (cnnOut.sigmaGrams * cnnOut.sigmaGrams + v.sigmaGrams * v.sigmaGrams) + 0.25 * dg * dg))
            sigma = sqrt(max(0.0025, 0.5 * (cnnOut.sigma * cnnOut.sigma + v.sigma * v.sigma) + 0.25 * dk * dk))
        } else {
            grams = cnnOut.grams
            calories = cnnOut.calories
            protein = cnnOut.protein
            carbs = cnnOut.carbs
            fat = cnnOut.fat
            sigmaGrams = cnnOut.sigmaGrams
            sigma = cnnOut.sigma
        }

        guard grams.isFinite, calories.isFinite, sigma.isFinite,
              (4...5000).contains(grams), (4...8000).contains(calories), (0.05...2.5).contains(sigma) else {
            timeline?.reject(passes, reason: "massCaloriesOrUncertaintyOutOfRange")
            return nil
        }
        let ed = calories / grams
        guard (0.10...9.2).contains(ed) else {
            timeline?.reject(passes, reason: "energyDensityOutOfRange")
            return nil
        }

        let maskedVol = (hasDepth && phys1.vFoodLocal >= 3.0) ? Int(phys1.vFoodLocal.rounded()) : nil
        let prior = CameraSample.NeuralPrior(
            grams: (grams * 10).rounded() / 10,
            calories: (calories * 10).rounded() / 10,
            sigma: (sigma * 1000).rounded() / 1000,
            source: hasDepth ? "rgbd" : "rgb",
            sigmaGrams: sigmaGrams.isFinite && (0.03...1.5).contains(sigmaGrams) ? (sigmaGrams * 1000).rounded() / 1000 : nil,
            maskedFoodVolumeCM3: maskedVol,
            proteinGrams: protein.isFinite && protein >= 0 ? (protein * 10).rounded() / 10 : nil,
            carbsGrams: carbs.isFinite && carbs >= 0 ? (carbs * 10).rounded() / 10 : nil,
            fatGrams: fat.isFinite && fat >= 0 ? (fat * 10).rounded() / 10 : nil
        )
        return Estimate(prior: prior, passes: passes, cnn: cnnOut, transformer: vitOut, transformerUsed: usedTransformer,
                        denseFieldAvailable: denseField != nil, cnnInputSize: mnSize, transformerInputSize: transformerInputSize)
    }

    /// Runs a single fast natively multimodal RGB (+ optional 3D LiDAR `geo6`) pass (~12 ms on ANE)
    /// using preallocated CoreML tensors to extract CalorieMap2026 v3's real `192×192` dense calorie-density
    /// (`kcal/g`), food probability, and physical bulk density (`g/cm³`) field.
    func liveDenseCalorieField(from image: UIImage, liveGeo6: [Float]? = nil) -> DenseCalorieField? {
        guard let output = runLiveDensePass(from: image, liveGeo6: liveGeo6) else { return nil }
        guard let densArr = output.featureValue(for: "density192")?.multiArrayValue,
              let probArr = output.featureValue(for: "foodProb192")?.multiArrayValue,
              let kcal = Self.extractFloatArray(densArr, expectedCount: 192 * 192),
              let prob = Self.extractFloatArray(probArr, expectedCount: 192 * 192) else {
            return nil
        }
        let rho: [Float]?
        if let rhoArr = output.featureValue(for: "rho192")?.multiArrayValue {
            rho = Self.extractFloatArray(rhoArr, expectedCount: 192 * 192)
        } else {
            rho = nil
        }
        let sal12 = Self.downsampleTo12(kcal: kcal, prob: prob, width: 192, height: 192)
        return DenseCalorieField(
            width: 192,
            height: 192,
            kcalPerGram: kcal,
            foodProb: prob,
            saliency12: sal12,
            modelName: Self.denseModelName,
            rhoPerCm3: rho
        )
    }

    /// Backwards-compatible `12×12` spatial calorie-density map derived from CalorieMap2026 v3.
    func liveSaliencyMap(from image: UIImage) -> [Float]? {
        liveDenseCalorieField(from: image, liveGeo6: nil)?.saliency12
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

    // MARK: - Universal Multi-Plane + Connected-3D-Mound Physics Bundle (Bit-Identical to PyTorch v4)

    struct PhysicsBundle: Sendable {
        let geo10: [Float]     // 10 * 64 * 64
        let phys25: [Float]    // 25
        let anchors4: [Float]  // 4: [m_2ring, m_inner, m_0, m_mound]
        let validPhys: Float
        let cmEd: Float
        let vFoodLocal: Float
        let vMoundLocal: Float
        let baseHMM: Float
        let rimHMM: Float
    }

    nonisolated static func computePhysicsBundle(
        hm64: [Float],
        da64: [Float],
        fp64: [Float],
        kc64: [Float],
        rh64: [Float],
        hasDepth: Bool
    ) -> PhysicsBundle {
        let S = 64
        let N = S * S
        let hd: Float = hasDepth ? 1.0 : 0.0
        let cellScale: Float = 4800.0 / 4096.0

        var fgBin = [UInt8](repeating: 0, count: N)
        var fgCount = 0
        for i in 0..<N where fp64[i] > 0.45 {
            fgBin[i] = 1
            fgCount += 1
        }

        func dilate(_ src: [UInt8], radius: Int) -> [UInt8] {
            var tmp = [UInt8](repeating: 0, count: N)
            for y in 0..<S {
                let row = y * S
                for x in 0..<S where src[row + x] != 0 {
                    let x0 = max(0, x - radius), x1 = min(S - 1, x + radius)
                    for u in x0...x1 { tmp[row + u] = 1 }
                }
            }
            var out = [UInt8](repeating: 0, count: N)
            for y in 0..<S {
                let y0 = max(0, y - radius), y1 = min(S - 1, y + radius)
                let dstRow = y * S
                for v in y0...y1 {
                    let srcRow = v * S
                    for x in 0..<S where tmp[srcRow + x] != 0 {
                        out[dstRow + x] = 1
                    }
                }
            }
            return out
        }

        func quantile(_ arr: inout [Float], q: Float) -> Float {
            guard !arr.isEmpty else { return 0 }
            arr.sort()
            let pos = q * Float(arr.count - 1)
            let lo = Int(floor(pos))
            let hi = min(arr.count - 1, lo + 1)
            let frac = pos - Float(lo)
            return arr[lo] * (1 - frac) + arr[hi] * frac
        }

        let dilIn = dilate(fgBin, radius: 1)
        var hiVal: Float = 0.0
        var hiIqr: Float = 0.0
        var hoVal: Float = 0.0
        if hasDepth && fgCount > 0 {
            let dilMid = dilate(fgBin, radius: 4)
            let dilFar = dilate(fgBin, radius: 16)
            var innerVals = [Float]()
            var outerVals = [Float]()
            innerVals.reserveCapacity(512)
            outerVals.reserveCapacity(1024)
            for i in 0..<N {
                if dilMid[i] != 0 && dilIn[i] == 0 {
                    innerVals.append(hm64[i])
                } else if dilFar[i] != 0 && dilMid[i] == 0 {
                    outerVals.append(hm64[i])
                }
            }
            if innerVals.count >= 8 {
                hiVal = min(95.0, max(0.0, quantile(&innerVals, q: 0.35)))
                let p75 = quantile(&innerVals, q: 0.75)
                let p25 = quantile(&innerVals, q: 0.25)
                hiIqr = min(95.0, max(0.0, p75 - p25))
            }
            if outerVals.count >= 12 {
                hoVal = min(95.0, max(0.0, quantile(&outerVals, q: 0.25)))
            } else {
                hoVal = hiVal
            }
        }

        let base2Ring = min(hiVal, hoVal + 12.0)
        let rimH = min(90.0, max(0.0, hiVal - hoVal))

        // Connected 3D Object Mound (14 geodesic 3x3 dilations inside raised object above min(hi,ho)+4mm):
        // Recovers full 3D bread loaf inside a clear bag or deep curry bowl while rejecting separate clutter!
        var mound = [UInt8](repeating: 0, count: N)
        var moundCount = 0
        if hasDepth {
            let moundFloor = min(hiVal, hoVal) + 4.0
            var raised = [UInt8](repeating: 0, count: N)
            var seedCnt = 0
            for i in 0..<N {
                if hm64[i] > moundFloor && hm64[i] < 245.0 {
                    raised[i] = 1
                    if fgBin[i] != 0 {
                        mound[i] = 1
                        seedCnt += 1
                    }
                }
            }
            if seedCnt < 4 {
                for i in 0..<N where dilIn[i] != 0 && raised[i] != 0 {
                    mound[i] = 1
                }
            }
            for _ in 0..<14 {
                let d = dilate(mound, radius: 1)
                for i in 0..<N {
                    mound[i] = (d[i] != 0 && raised[i] != 0) ? 1 : 0
                }
            }
            for i in 0..<N where mound[i] != 0 { moundCount += 1 }
        }

        var h2Ring = [Float](repeating: 0, count: N)
        var vFood2Ring: Float = 0, vFoodInner: Float = 0, vFood0: Float = 0, vFood10: Float = 0
        var vMound2Ring: Float = 0, vMound0: Float = 0
        var mInt2Ring: Float = 0, mIntInner: Float = 0, mInt0: Float = 0
        var areaFood: Float = 0, areaMound: Float = 0
        var fpSum: Float = 0, fpH2Sum: Float = 0
        var wDenseSum: Float = 0, wEdSum: Float = 0, wRhoSum: Float = 0
        var hMax: Float = 0
        var hfMasked = [Float](repeating: 0, count: N)
        var h0Masked = [Float](repeating: 0, count: N)

        for i in 0..<N {
            let hm = hm64[i]
            let da = max(1.0, da64[i]) * cellScale
            let fp = fp64[i]
            let kc = kc64[i]
            let rh = rh64[i]
            let h2 = hasDepth ? min(250.0, max(0.0, hm - base2Ring)) : 0.0
            let hIn = hasDepth ? min(250.0, max(0.0, hm - hiVal)) : 0.0
            let hZero = hasDepth ? min(250.0, max(0.0, hm)) : 0.0
            let mSoft: Float = hasDepth ? max(fp, Float(mound[i])) : 0.0
            h2Ring[i] = h2
            if hasDepth {
                vFood2Ring += fp * h2 * da
                vFoodInner += fp * hIn * da
                vFood0 += fp * hZero * da
                vFood10 += fp * max(0.0, hm - 10.0) * da
                vMound2Ring += mSoft * h2 * da
                vMound0 += mSoft * hZero * da
                mInt2Ring += fp * h2 * da * rh
                mIntInner += fp * hIn * da * rh
                mInt0 += fp * hZero * da * rh
                areaFood += fp * da
                areaMound += mSoft * da
                if fgBin[i] != 0 {
                    hfMasked[i] = h2
                    h0Masked[i] = hZero
                    if h2 > hMax { hMax = h2 }
                }
            }
            fpSum += fp
            fpH2Sum += fp * h2
            let wd = fp * (0.25 + hd * min(4.0, max(0.0, h2 / 25.0)))
            wDenseSum += wd
            wEdSum += wd * kc
            wRhoSum += wd * rh
        }

        vFood2Ring /= 1000.0; vFoodInner /= 1000.0; vFood0 /= 1000.0; vFood10 /= 1000.0
        vMound2Ring /= 1000.0; vMound0 /= 1000.0
        mInt2Ring /= 1000.0; mIntInner /= 1000.0; mInt0 /= 1000.0
        areaFood /= 100.0; areaMound /= 100.0

        let hP90 = quantile(&hfMasked, q: 0.96)
        let h0P90 = quantile(&h0Masked, q: 0.96)
        let hMean = fpH2Sum / (fpSum + 1.0)
        let cmEd = wEdSum / (wDenseSum + 1e-3)
        let cmRho = wRhoSum / (wDenseSum + 1e-3)
        let rhoSafe = min(1.30, max(0.12, cmRho))
        let foodFrac = Float(fgCount) / Float(N)
        let moundFrac = Float(moundCount) / Float(N)
        let maskToMound = min(1.5, max(0.0, vFood2Ring / max(2.0, vMound2Ring))) * hd

        let a0 = max(1.5, mInt2Ring >= 1.5 ? mInt2Ring : vFood2Ring * rhoSafe)
        let a1 = max(1.5, mIntInner >= 1.5 ? mIntInner : vFoodInner * rhoSafe)
        let a2 = max(1.5, mInt0 >= 1.5 ? mInt0 : vFood0 * rhoSafe)
        let a3 = max(1.5, vMound2Ring * rhoSafe)
        let anchors4: [Float] = [a0, a1, a2, a3]
        let validPhys: Float = (hasDepth && max(vFood0, vMound2Ring) >= 2.0) ? 1.0 : 0.0

        // 10-channel spatial tensor: [h2Ring/100, log(da/25), nx, ny, nz, h2Ring>0.5, fp64, kc64/4.5, rh64/1.2, mound]
        var geo10 = [Float](repeating: 0, count: 10 * N)
        let scaleX: Float = 80.0 / 64.0
        let scaleY: Float = 60.0 / 64.0
        for y in 0..<S {
            let ym = max(0, y - 1), yp = min(S - 1, y + 1)
            for x in 0..<S {
                let xm = max(0, x - 1), xp = min(S - 1, x + 1)
                let idx = y * S + x
                if hasDepth {
                    let daVal = max(1.0, da64[idx])
                    let px = sqrt(daVal) * scaleX
                    let py = sqrt(daVal) * scaleY
                    let dx = min(4.0, max(-4.0, (hm64[y * S + xp] - hm64[y * S + xm]) / (2.0 * px + 1e-4)))
                    let dy = min(4.0, max(-4.0, (hm64[yp * S + x] - hm64[ym * S + x]) / (2.0 * py + 1e-4)))
                    let inv = 1.0 / sqrt(dx * dx + dy * dy + 1.0)
                    geo10[0 * N + idx] = min(2.5, max(0.0, h2Ring[idx] / 100.0))
                    geo10[1 * N + idx] = min(2.5, max(-2.5, log(daVal / 25.0)))
                    geo10[2 * N + idx] = -dx * inv
                    geo10[3 * N + idx] = -dy * inv
                    geo10[4 * N + idx] = inv
                    geo10[5 * N + idx] = h2Ring[idx] > 0.5 ? 1.0 : 0.0
                }
                geo10[6 * N + idx] = fp64[idx]
                geo10[7 * N + idx] = min(1.5, max(0.0, kc64[idx] / 4.5))
                geo10[8 * N + idx] = min(1.3, max(0.0, rh64[idx] / 1.2))
                geo10[9 * N + idx] = Float(mound[idx])
            }
        }

        let phys25: [Float] = [
            log1p(max(0.0, vFood2Ring)) * hd,
            log1p(max(0.0, vFoodInner)) * hd,
            log1p(max(0.0, vFood0)) * hd,
            log1p(max(0.0, vFood10)) * hd,
            log1p(max(0.0, vMound2Ring)) * hd,
            log1p(max(0.0, vMound0)) * hd,
            log1p(max(0.0, a0)) * hd,
            log1p(max(0.0, a1)) * hd,
            log1p(max(0.0, a2)) * hd,
            log1p(max(0.0, a3)) * hd,
            log1p(max(0.0, areaFood)) * hd,
            log1p(max(0.0, areaMound)) * hd,
            min(2.5, max(0.0, hMean / 100.0)) * hd,
            min(2.5, max(0.0, hP90 / 100.0)) * hd,
            min(2.5, max(0.0, h0P90 / 100.0)) * hd,
            min(3.0, max(0.0, hMax / 100.0)) * hd,
            min(0.95, max(0.0, hiVal / 100.0)) * hd,
            min(0.95, max(0.0, hoVal / 100.0)) * hd,
            min(0.95, max(0.0, hiIqr / 100.0)) * hd,
            min(0.90, max(0.0, rimH / 100.0)) * hd,
            maskToMound,
            min(1.5, max(0.0, cmEd / 4.5)),
            min(1.3, max(0.0, cmRho / 1.2)),
            foodFrac,
            moundFrac,
        ]

        return PhysicsBundle(
            geo10: geo10,
            phys25: phys25,
            anchors4: anchors4,
            validPhys: validPhys,
            cmEd: cmEd,
            vFoodLocal: vFood2Ring,
            vMoundLocal: vMound2Ring,
            baseHMM: base2Ring,
            rimHMM: rimH
        )
    }

    private static func downsample192To64(_ src: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: 64 * 64)
        for y in 0..<64 {
            let y0 = y * 3
            for x in 0..<64 {
                let x0 = x * 3
                var s: Float = 0
                for dy in 0..<3 {
                    let row = (y0 + dy) * 192
                    s += src[row + x0] + src[row + x0 + 1] + src[row + x0 + 2]
                }
                out[y * 64 + x] = s / 9.0
            }
        }
        return out
    }

    private func prepareLiveInputs(
        from image: UIImage,
        liveGeo6: [Float]?
    ) -> (rgb: MLMultiArray, geo: MLMultiArray, hasDepth: MLMultiArray)? {
        guard let cg = image.cgImage else { return nil }
        let sz = Self.imageSize
        if cachedZeroGeo == nil {
            cachedZeroGeo = try? makeMultiArray(shape: [1, 6, 64, 64], values: [Float](repeating: 0, count: 6 * 64 * 64))
            cachedHasDepthFalse = try? makeMultiArray(shape: [1], values: [0.0])
            cachedLiveGeo = try? MLMultiArray(shape: [1, 6, 64, 64], dataType: .float32)
            cachedHasDepthTrue = try? makeMultiArray(shape: [1], values: [1.0])
            cachedLiveRGB = try? MLMultiArray(shape: [1, 3, NSNumber(value: sz), NSNumber(value: sz)], dataType: .float32)
        }
        guard let rgbArr = cachedLiveRGB,
              let zeroGeoArr = cachedZeroGeo,
              let hdFalseArr = cachedHasDepthFalse else { return nil }

        let geoArr: MLMultiArray
        let hdArr: MLMultiArray
        if let liveGeo6, liveGeo6.count == 6 * 64 * 64,
           let liveGeoArr = cachedLiveGeo,
           let hdTrueArr = cachedHasDepthTrue {
            Self.writeCHW(liveGeoArr, values: liveGeo6, channels: 6, height: 64, width: 64)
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
        return (rgbArr, geoArr, hdArr)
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

    private static func writeCHW(_ arr: MLMultiArray, values: [Float], channels: Int, height: Int, width: Int) {
        let plane = height * width
        arr.withUnsafeMutableBytes { raw, strides in
            let dst = raw.bindMemory(to: Float.self)
            let sC = strides.count >= 4 ? strides[1] : plane
            let sY = strides.count >= 4 ? strides[2] : width
            let sX = strides.count >= 4 ? strides[3] : 1
            if sC == plane && sY == width && sX == 1 {
                for i in 0..<min(values.count, dst.count) {
                    dst[i] = values[i]
                }
            } else {
                for c in 0..<channels {
                    let cSrc = c &* plane
                    let cDst = c &* sC
                    for y in 0..<height {
                        let rSrc = cSrc &+ y &* width
                        let rDst = cDst &+ y &* sY
                        for x in 0..<width {
                            dst[rDst &+ x &* sX] = values[rSrc &+ x]
                        }
                    }
                }
            }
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

    private func loadViT3DModelIfAvailable() -> MLModel? {
        if let cachedViT3DModel { return cachedViT3DModel }
        guard !vit3DLoadAttempted else { return nil }
        vit3DLoadAttempted = true
        guard let url = Self.findModelURL(named: Self.vit3DModelName) else { return nil }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif
        if let model = try? MLModel(contentsOf: url, configuration: config) {
            cachedViT3DModel = model
            return model
        }
        return nil
    }

    private func runModelWithTTA(
        name: String, timeline: ScanTimeline?, passes: inout [Pass],
        model: MLModel,
        rgb: [Float],
        imgSize: Int,
        phys1: PhysicsBundle,
        phys2: PhysicsBundle?,
        hasDepth: Bool
    ) -> InferenceOutput? {
        func predict(_ pixels: [Float], _ bundle: PhysicsBundle, flipped: Bool) -> InferenceOutput? {
            let stage = name + (flipped ? ".flipped" : ".normal")
            timeline?.mark(stage + ".start")
            let start = DispatchTime.now().uptimeNanoseconds
            let result = runV4Inference(model: model, rgb: pixels, imgSize: imgSize, bundle: bundle, hasDepth: hasDepth)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            timeline?.mark(stage + ".end")
            passes.append(Pass(model: name, flipped: flipped, durationMS: ms, prediction: result))
            return result
        }
        guard let pass1 = predict(rgb, phys1, flipped: false) else { return nil }
        guard let phys2 else { return pass1 }
        let rgbFlip = horizontalFlip(rgb, channels: 3, height: imgSize, width: imgSize)
        guard let pass2 = predict(rgbFlip, phys2, flipped: true) else { return pass1 }
        return InferenceOutput(
            grams: sqrt(max(1.0, pass1.grams * pass2.grams)),
            calories: sqrt(max(1.0, pass1.calories * pass2.calories)),
            protein: 0.5 * (pass1.protein + pass2.protein),
            carbs: 0.5 * (pass1.carbs + pass2.carbs),
            fat: 0.5 * (pass1.fat + pass2.fat),
            sigmaGrams: sqrt(max(0.0025, pass1.sigmaGrams * pass2.sigmaGrams)),
            sigma: sqrt(max(0.0025, pass1.sigma * pass2.sigma))
        )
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

    struct InferenceOutput: Codable, Sendable {
        let grams: Double
        let calories: Double
        let protein: Double
        let carbs: Double
        let fat: Double
        let sigmaGrams: Double
        let sigma: Double
    }

    private static func macroNetInputSize(model: MLModel) -> Int {
        if let shape = model.modelDescription.inputDescriptionsByName["rgb01"]?.multiArrayConstraint?.shape,
           shape.count >= 4 {
            let sz = shape[2].intValue
            if sz >= 224 && sz <= 512 { return sz }
        }
        return Self.imageSize
    }

    private func runV4Inference(
        model: MLModel,
        rgb: [Float],
        imgSize: Int,
        bundle: PhysicsBundle,
        hasDepth: Bool
    ) -> InferenceOutput? {
        do {
            let rgbArr = try MLMultiArray(shape: [1, 3, NSNumber(value: imgSize), NSNumber(value: imgSize)], dataType: .float32)
            Self.writeCHW(rgbArr, values: rgb, channels: 3, height: imgSize, width: imgSize)
            let geoArr = try MLMultiArray(shape: [1, 10, 64, 64], dataType: .float32)
            Self.writeCHW(geoArr, values: bundle.geo10, channels: 10, height: 64, width: 64)
            let phArr = try makeMultiArray(shape: [1, 25], values: bundle.phys25)
            let ancArr = try makeMultiArray(shape: [1, 4], values: bundle.anchors4)
            let vpArr = try makeMultiArray(shape: [1], values: [bundle.validPhys])
            let edArr = try makeMultiArray(shape: [1], values: [bundle.cmEd])
            let hdArr = try makeMultiArray(shape: [1], values: [hasDepth ? 1.0 : 0.0])

            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "rgb01": MLFeatureValue(multiArray: rgbArr),
                "geo10": MLFeatureValue(multiArray: geoArr),
                "phys25": MLFeatureValue(multiArray: phArr),
                "anchors4": MLFeatureValue(multiArray: ancArr),
                "valid_phys": MLFeatureValue(multiArray: vpArr),
                "cm_ed": MLFeatureValue(multiArray: edArr),
                "has_depth": MLFeatureValue(multiArray: hdArr),
            ])
            let output = try model.prediction(from: provider)
            guard let pred = output.featureValue(for: "prediction")?.multiArrayValue, pred.count >= 7 else {
                return nil
            }
            return InferenceOutput(
                grams: pred[0].doubleValue,
                calories: pred[1].doubleValue,
                protein: pred[2].doubleValue,
                carbs: pred[3].doubleValue,
                fat: pred[4].doubleValue,
                sigmaGrams: pred[5].doubleValue, // sigma_g (log-mass uncertainty)
                sigma: pred[6].doubleValue // sigma_k (log-kcal uncertainty)
            )
        } catch {
            return nil
        }
    }

    private func makeMultiArray(shape: [Int], values: [Float]) throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        arr.withUnsafeMutableBytes { raw, _ in
            let dst = raw.bindMemory(to: Float.self)
            for i in 0..<min(values.count, dst.count) {
                dst[i] = values[i]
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
