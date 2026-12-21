import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import UIKit
import Vision

/// Depth estimation source available in TestFlight Scan Debug Mode.
/// All three sources produce metric distances in millimetres:
/// - `.lidar`: Hardware ground truth (`AVDepthData`)
/// - `.vision`: RGB-only Apple Vision `VNCoreMLRequest` + Depth Anything V2 Metric Indoor Small (zero LiDAR input)
/// - `.depthPro2`: RGB-only Apple Depth Pro 2 Small + photo EXIF focal length (zero LiDAR input)
enum DepthSourceKind: String, CaseIterable, Identifiable, Sendable {
    case lidar
    case vision
    case depthPro2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lidar: return "LiDAR"
        case .vision: return "Apple Vision"
        case .depthPro2: return "Depth Pro 2"
        }
    }

    var shortTitle: String {
        switch self {
        case .lidar: return "LiDAR"
        case .vision: return "Vision"
        case .depthPro2: return "Depth Pro 2"
        }
    }

    var symbolName: String {
        switch self {
        case .lidar: return "sensor.tag.radiowaves.forward"
        case .vision: return "eye"
        case .depthPro2: return "cube.transparent"
        }
    }
}

/// Ephemeral upright metric depth map (millimetres) produced by LiDAR, Apple Vision
/// (Depth Anything V2 Metric Indoor Small), or Apple Depth Pro 2.
/// Pixel-aligned 1:1 to the upright RGB photo. Never persisted or transmitted.
struct DepthComparisonMap: Equatable, Sendable {
    struct Sample: Equatable, Sendable {
        let col: Int
        let row: Int
        let mm: Float?
    }

    let source: DepthSourceKind
    let width: Int
    let height: Int
    /// Metric distances in millimetres (smaller = nearer, larger = farther; NaN = invalid).
    let distancesMM: [Float]
    let validCount: Int
    let minMM: Float
    let p05MM: Float
    let medianMM: Float
    let p95MM: Float
    let maxMM: Float
    let inferenceMS: Double?
    let subtitle: String
    let heatmapImage: UIImage?

    var totalCount: Int { width * height }
    var coveragePercent: Int {
        guard totalCount > 0 else { return 0 }
        return Int((Double(validCount) / Double(totalCount) * 100).rounded())
    }

    /// Valid metric distance range in millimetres.
    static func validRangeMM(for source: DepthSourceKind) -> ClosedRange<Float> {
        switch source {
        case .lidar: return 150...1200
        case .vision, .depthPro2: return 50...15000
        }
    }

    init?(
        source: DepthSourceKind,
        width: Int,
        height: Int,
        distancesMM: [Float],
        inferenceMS: Double?,
        subtitle: String
    ) {
        guard width > 0, height > 0, distancesMM.count == width * height else { return nil }
        let range = Self.validRangeMM(for: source)
        let valid = distancesMM.filter { $0.isFinite && range.contains($0) }.sorted()
        guard let first = valid.first, let last = valid.last else { return nil }

        self.source = source
        self.width = width
        self.height = height
        self.distancesMM = distancesMM
        self.validCount = valid.count
        self.minMM = first
        self.p05MM = valid[valid.count * 5 / 100]
        self.medianMM = valid[valid.count / 2]
        self.p95MM = valid[min(valid.count - 1, valid.count * 95 / 100)]
        self.maxMM = last
        self.inferenceMS = inferenceMS
        self.subtitle = subtitle
        self.heatmapImage = Self.renderHeatmap(
            source: source,
            width: width,
            height: height,
            distancesMM: distancesMM,
            lowMM: self.p05MM,
            highMM: self.p95MM
        )
    }

    /// Wraps an existing LiDAR `UprightDepthMap` as a `DepthComparisonMap`.
    static func fromLiDAR(_ map: UprightDepthMap, label: String) -> DepthComparisonMap? {
        DepthComparisonMap(
            source: .lidar,
            width: map.width,
            height: map.height,
            distancesMM: map.distancesMM,
            inferenceMS: nil,
            subtitle: label
        )
    }

    /// Renders a heatmap using an explicit shared mm range so multiple engines share identical colors.
    func renderHeatmap(sharedRangeMM: ClosedRange<Float>) -> UIImage? {
        Self.renderHeatmap(
            source: source,
            width: width,
            height: height,
            distancesMM: distancesMM,
            lowMM: sharedRangeMM.lowerBound,
            highMM: sharedRangeMM.upperBound
        )
    }

    func sample(normalizedX: CGFloat, normalizedY: CGFloat) -> Sample {
        let col = min(width - 1, max(0, Int((normalizedX * CGFloat(width)).rounded(.down))))
        let row = min(height - 1, max(0, Int((normalizedY * CGFloat(height)).rounded(.down))))
        let raw = distancesMM[row * width + col]
        let range = Self.validRangeMM(for: source)
        let ok = raw.isFinite && range.contains(raw)
        return Sample(col: col, row: row, mm: ok ? raw : nil)
    }

    private static func renderHeatmap(
        source: DepthSourceKind,
        width: Int,
        height: Int,
        distancesMM: [Float],
        lowMM: Float,
        highMM: Float
    ) -> UIImage? {
        let validRange = Self.validRangeMM(for: source)
        let span = max(25, highMM - lowMM)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        for i in 0..<(width * height) {
            let z = distancesMM[i]
            let offset = i * 4
            if z.isFinite && validRange.contains(z) {
                // DepthColorMap: 0 = nearest (coral-orange), 1 = farthest (deep indigo).
                let normFar = (z - lowMM) / span
                let (r, g, b) = DepthColorMap.rgb(for: normFar)
                pixels[offset] = r
                pixels[offset + 1] = g
                pixels[offset + 2] = b
                pixels[offset + 3] = 255
            } else {
                let x = i % width, y = i / width
                let shade: UInt8 = (x + y).isMultiple(of: 2) ? 34 : 52
                pixels[offset] = shade
                pixels[offset + 1] = shade
                pixels[offset + 2] = shade + 6
                pixels[offset + 3] = 175
            }
        }

        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func == (lhs: DepthComparisonMap, rhs: DepthComparisonMap) -> Bool {
        lhs.source == rhs.source &&
        lhs.width == rhs.width &&
        lhs.height == rhs.height &&
        lhs.validCount == rhs.validCount &&
        lhs.medianMM == rhs.medianMM &&
        lhs.inferenceMS == rhs.inferenceMS &&
        lhs.subtitle == rhs.subtitle
    }
}

/// Pairwise native metric agreement between two depth maps sampled on the exact same optical grid.
struct DepthPairMetrics: Identifiable, Equatable, Sendable {
    let reference: DepthSourceKind
    let candidate: DepthSourceKind
    let sampleCount: Int
    /// Pearson correlation in inverse-depth space (`1/mm`): +1.0 = identical 3D shape.
    let shapeCorrelation: Double?
    /// Native metric Mean Absolute Error in millimetres.
    let maeMM: Double
    /// Native metric Root Mean Square Error in millimetres.
    let rmseMM: Double
    /// Median signed bias (`candidate - reference`) in millimetres.
    let medianBiasMM: Double
    /// Standard AbsRel depth error percentage: `mean(|pred - ref| / ref) * 100`.
    let absRelPercent: Double

    var id: String { "\(reference.rawValue)-\(candidate.rawValue)" }
}

enum DepthComparisonMetrics {
    /// Computes native metric accuracy & 3D shape agreement between any two metric depth maps.
    static func compare(reference: DepthComparisonMap, candidate: DepthComparisonMap) -> DepthPairMetrics? {
        let gridN = 64
        var refMMs: [Double] = []
        var candMMs: [Double] = []
        refMMs.reserveCapacity(gridN * gridN)
        candMMs.reserveCapacity(gridN * gridN)

        for r in 0..<gridN {
            let ny = CGFloat(r) + 0.5
            let v = ny / CGFloat(gridN)
            for c in 0..<gridN {
                let nx = CGFloat(c) + 0.5
                let u = nx / CGFloat(gridN)
                if let rm = reference.sample(normalizedX: u, normalizedY: v).mm,
                   let cm = candidate.sample(normalizedX: u, normalizedY: v).mm,
                   rm > 0, cm > 0 {
                    refMMs.append(Double(rm))
                    candMMs.append(Double(cm))
                }
            }
        }
        guard refMMs.count >= 64 else { return nil }

        // Inverse-depth Pearson shape correlation (scale-invariant 3D geometry check)
        let n = Double(refMMs.count)
        let refInv = refMMs.map { 1.0 / $0 }
        let candInv = candMMs.map { 1.0 / $0 }
        let meanR = refInv.reduce(0, +) / n
        let meanC = candInv.reduce(0, +) / n
        var num = 0.0, denR = 0.0, denC = 0.0
        for i in 0..<refMMs.count {
            let dr = refInv[i] - meanR
            let dc = candInv[i] - meanC
            num += dr * dc
            denR += dr * dr
            denC += dc * dc
        }
        let rCorr: Double? = (denR > 1e-12 && denC > 1e-12) ? (num / sqrt(denR * denC)) : nil

        // Native metric error stats in millimetres
        var sumAbs = 0.0, sumSq = 0.0, sumRel = 0.0
        var diffs: [Double] = []
        diffs.reserveCapacity(refMMs.count)
        for i in 0..<refMMs.count {
            let d = candMMs[i] - refMMs[i]
            diffs.append(d)
            sumAbs += abs(d)
            sumSq += d * d
            sumRel += abs(d) / refMMs[i]
        }
        diffs.sort()

        return DepthPairMetrics(
            reference: reference.source,
            candidate: candidate.source,
            sampleCount: refMMs.count,
            shapeCorrelation: rCorr,
            maeMM: sumAbs / n,
            rmseMM: sqrt(sumSq / n),
            medianBiasMM: diffs[diffs.count / 2],
            absRelPercent: (sumRel / n) * 100.0
        )
    }

    /// Computes a shared robust mm color scale across 2 or 3 metric maps for apples-to-apples comparison.
    static func sharedRangeMM(_ maps: [DepthComparisonMap]) -> ClosedRange<Float>? {
        guard !maps.isEmpty else { return nil }
        guard let low = maps.map(\.p05MM).min(),
              let high = maps.map(\.p95MM).max(),
              low.isFinite, high.isFinite else { return nil }
        return low...max(low + 25, high)
    }
}

/// On-device RGB-only Core ML / Vision runner for Scan Debug Mode depth comparisons.
/// Neither model ever receives LiDAR depth or LiDAR calibration inputs.
actor DebugDepthEngine {
    static let shared = DebugDepthEngine()

    enum EngineError: LocalizedError {
        case unsupportedOS(String)
        case missingModel(String)
        case invalidPhoto
        case inferenceFailed(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedOS(let msg): return msg
            case .missingModel(let name): return "Bundled model \(name) not found"
            case .invalidPhoto: return "Could not decode upright photo pixels"
            case .inferenceFailed(let msg): return msg
            }
        }
    }

    private var cachedVisionModel: VNCoreMLModel?
    private var cachedDepthPro2Model: MLModel?
    private var cachedDepthPro2Size: (width: Int, height: Int)?

    /// Unloads cached Core ML models to immediately reclaim memory when Debug Mode is turned off.
    func releaseModels() {
        cachedVisionModel = nil
        cachedDepthPro2Model = nil
        cachedDepthPro2Size = nil
    }

    // MARK: - 1. Apple Vision + Depth Anything V2 Metric Indoor Small (Pure RGB → mm)

    func runVisionDepth(photo: UIImage) throws -> DepthComparisonMap {
        guard #available(iOS 17.0, *) else {
            throw EngineError.unsupportedOS("Apple Vision Depth Anything V2 Metric requires iOS 17+")
        }
        guard let cgImage = Self.uprightCGImage(from: photo) else {
            throw EngineError.invalidPhoto
        }

        let vnModel = try loadVisionModel()
        let request = VNCoreMLRequest(model: vnModel)
        request.imageCropAndScaleOption = .scaleFill
        #if targetEnvironment(simulator)
        request.usesCPUOnly = true
        #endif

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        let t0 = CFAbsoluteTimeGetCurrent()
        try handler.perform([request])
        let elapsedMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard let obs = request.results?.first as? VNPixelBufferObservation else {
            throw EngineError.inferenceFailed("Vision returned no metric depth pixel buffer")
        }

        let pb = obs.pixelBuffer
        let srcW = CVPixelBufferGetWidth(pb)
        let srcH = CVPixelBufferGetHeight(pb)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        guard srcW > 0, srcH > 0, CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else {
            throw EngineError.inferenceFailed("Could not lock Vision depth pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            throw EngineError.inferenceFailed("Empty Vision depth pixel buffer")
        }
        let stride = CVPixelBufferGetBytesPerRow(pb)

        let photoW = Double(cgImage.width)
        let photoH = Double(cgImage.height)
        let maxOut = 320.0
        let scale = min(maxOut / max(photoW, photoH), 1.0)
        let outW = max(32, Int((photoW * scale).rounded()))
        let outH = max(32, Int((photoH * scale).rounded()))

        var distancesMM = [Float](repeating: .nan, count: outW * outH)
        let isFloat16 = fmt == kCVPixelFormatType_OneComponent16Half
            || fmt == kCVPixelFormatType_DepthFloat16
            || fmt == kCVPixelFormatType_DisparityFloat16
        let isFloat32 = fmt == kCVPixelFormatType_OneComponent32Float
            || fmt == kCVPixelFormatType_DepthFloat32
            || fmt == kCVPixelFormatType_DisparityFloat32

        guard isFloat16 || isFloat32 else {
            throw EngineError.inferenceFailed("Unsupported Vision depth buffer format (\(fmt))")
        }

        for y in 0..<outH {
            let sy = min(srcH - 1, (2 * y + 1) * srcH / (2 * outH))
            let rowPtr = base.advanced(by: sy * stride)
            for x in 0..<outW {
                let sx = min(srcW - 1, (2 * x + 1) * srcW / (2 * outW))
                let meters: Float = isFloat16
                    ? Float(rowPtr.assumingMemoryBound(to: Float16.self)[sx])
                    : rowPtr.assumingMemoryBound(to: Float.self)[sx]
                if meters.isFinite && meters > 0 {
                    distancesMM[y * outW + x] = meters * 1000.0
                }
            }
        }

        guard let map = DepthComparisonMap(
            source: .vision,
            width: outW,
            height: outH,
            distancesMM: distancesMM,
            inferenceMS: elapsedMS,
            subtitle: "Vision · Depth Anything V2 Metric Indoor (\(outW)×\(outH), RGB only)"
        ) else {
            throw EngineError.inferenceFailed("Vision metric depth output contained no valid values")
        }
        return map
    }

    private func loadVisionModel() throws -> VNCoreMLModel {
        if let cached = cachedVisionModel { return cached }
        guard let url = Self.findModelURL(named: "DepthAnythingV2MetricIndoorSmall") else {
            throw EngineError.missingModel("DepthAnythingV2MetricIndoorSmall")
        }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif
        let mlModel = try MLModel(contentsOf: url, configuration: config)
        let vnModel = try VNCoreMLModel(for: mlModel)
        cachedVisionModel = vnModel
        return vnModel
    }

    // MARK: - 2. Apple Depth Pro 2 (Pure RGB + EXIF Focal Length → mm, Zero LiDAR)

    func runDepthPro2(
        photo: UIImage,
        optics: CameraSample.Optics?
    ) throws -> DepthComparisonMap {
        guard #available(iOS 18.0, *) else {
            throw EngineError.unsupportedOS("Apple Depth Pro 2 requires iOS 18+")
        }
        guard let cgImage = Self.uprightCGImage(from: photo) else {
            throw EngineError.invalidPhoto
        }

        let (model, modelSize) = try loadDepthPro2Model()
        let modelW = modelSize.width
        let modelH = modelSize.height
        let photoW = cgImage.width
        let photoH = cgImage.height

        let fitScale = min(Double(modelW) / Double(photoW), Double(modelH) / Double(photoH))
        let scaledW = max(16, min(modelW, Int((Double(photoW) * fitScale).rounded())))
        let scaledH = max(16, min(modelH, Int((Double(photoH) * fitScale).rounded())))
        let padX = (modelW - scaledW) / 2
        let padY = (modelH - scaledH) / 2

        var rgba = [UInt8](repeating: 0, count: modelW * modelH * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: modelW,
            height: modelH,
            bitsPerComponent: 8,
            bytesPerRow: modelW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw EngineError.invalidPhoto
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: padX, y: modelH - padY - scaledH, width: scaledW, height: scaledH))

        Self.replicateLetterboxEdges(
            rgba: &rgba,
            width: modelW,
            height: modelH,
            padX: padX,
            padY: padY,
            activeW: scaledW,
            activeH: scaledH
        )

        let frameArray = try MLMultiArray(
            shape: [1, 3, NSNumber(value: modelH), NSNumber(value: modelW)],
            dataType: .float16
        )
        let inPtr = frameArray.dataPointer.assumingMemoryBound(to: Float16.self)
        let sC = frameArray.strides[1].intValue
        let sY = frameArray.strides[2].intValue
        let sX = frameArray.strides[3].intValue
        let inv255: Float = 1.0 / 255.0

        for y in 0..<modelH {
            let rowBase = y * modelW * 4
            let dstY = y * sY
            for x in 0..<modelW {
                let src = rowBase + x * 4
                let dst = dstY + x * sX
                inPtr[dst] = Float16(Float(rgba[src]) * inv255)
                inPtr[sC + dst] = Float16(Float(rgba[src + 1]) * inv255)
                inPtr[2 * sC + dst] = Float16(Float(rgba[src + 2]) * inv255)
            }
        }

        let state = model.makeState()
        let input = try MLDictionaryFeatureProvider(dictionary: ["frame": MLFeatureValue(multiArray: frameArray)])
        let t0 = CFAbsoluteTimeGetCurrent()
        let output = try model.prediction(from: input, using: state)
        let elapsedMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard let invDepth = output.featureValue(for: "inverse_depth")?.multiArrayValue else {
            throw EngineError.inferenceFailed("Depth Pro 2 returned no inverse_depth tensor")
        }

        let (photoFx, focalNote) = Self.resolveExifFocalPixels(
            photoW: photoW,
            photoH: photoH,
            optics: optics
        )
        let focalModelPx = photoFx * fitScale
        let metricScaleMM = (focalModelPx / Double(modelW)) * 1000.0

        let outYStride = invDepth.strides[1].intValue
        let outXStride = invDepth.strides[2].intValue
        let isFloat16 = invDepth.dataType == .float16
        let outPtr16 = isFloat16 ? invDepth.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        let outPtr32 = !isFloat16 ? invDepth.dataPointer.assumingMemoryBound(to: Float.self) : nil

        var distancesMM = [Float](repeating: .nan, count: scaledW * scaledH)
        let validRange = DepthComparisonMap.validRangeMM(for: .depthPro2)
        for y in 0..<scaledH {
            let my = padY + y
            let rowOffset = my * outYStride
            for x in 0..<scaledW {
                let mx = padX + x
                let rawInv: Double
                if let p16 = outPtr16 {
                    rawInv = Double(p16[rowOffset + mx * outXStride])
                } else if let p32 = outPtr32 {
                    rawInv = Double(p32[rowOffset + mx * outXStride])
                } else {
                    rawInv = invDepth[rowOffset + mx * outXStride].doubleValue
                }
                if rawInv.isFinite, rawInv > 1e-5 {
                    let mm = Float(metricScaleMM / rawInv)
                    if mm.isFinite, validRange.contains(mm) {
                        distancesMM[y * scaledW + x] = mm
                    }
                }
            }
        }

        guard let map = DepthComparisonMap(
            source: .depthPro2,
            width: scaledW,
            height: scaledH,
            distancesMM: distancesMM,
            inferenceMS: elapsedMS,
            subtitle: "Depth Pro 2 S · \(scaledW)×\(scaledH) (RGB only · \(focalNote))"
        ) else {
            throw EngineError.inferenceFailed("Depth Pro 2 output had no valid depth samples")
        }
        return map
    }

    @available(iOS 18.0, *)
    private func loadDepthPro2Model() throws -> (MLModel, (width: Int, height: Int)) {
        if let cached = cachedDepthPro2Model, let size = cachedDepthPro2Size {
            return (cached, size)
        }
        guard let url = Self.findModelURL(named: "DepthPro2SmallW4") else {
            throw EngineError.missingModel("DepthPro2SmallW4")
        }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .cpuAndGPU
        #endif
        config.functionName = "res_640x360"
        let model: MLModel
        do {
            model = try MLModel(contentsOf: url, configuration: config)
        } catch {
            config.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: url, configuration: config)
        }
        let shape = model.modelDescription.inputDescriptionsByName["frame"]?.multiArrayConstraint?.shape
        let h = shape?.count == 4 ? shape![2].intValue : 360
        let w = shape?.count == 4 ? shape![3].intValue : 640
        cachedDepthPro2Model = model
        cachedDepthPro2Size = (w, h)
        return (model, (w, h))
    }

    // MARK: - Helpers

    /// Resolves focal length strictly from standard photo EXIF (never from LiDAR calibration).
    static func resolveExifFocalPixels(
        photoW: Int,
        photoH: Int,
        optics: CameraSample.Optics?
    ) -> (focalPx: Double, sourceNote: String) {
        let longSide = Double(max(photoW, photoH))
        if let eq35 = optics?.equivalent35MM, (8...600).contains(eq35) {
            return (longSide * (Double(eq35) / 36.0), "EXIF \(eq35)mm eq")
        }
        return (longSide * (26.0 / 36.0), "Est. 26mm eq")
    }

    /// Replicates outermost edge pixels into letterbox borders so transformer models see continuous edges.
    static func replicateLetterboxEdges(
        rgba: inout [UInt8],
        width: Int,
        height: Int,
        padX: Int,
        padY: Int,
        activeW: Int,
        activeH: Int
    ) {
        guard activeW > 0, activeH > 0, width > 0, height > 0 else { return }
        let leftX = padX
        let rightX = min(width - 1, padX + activeW - 1)
        let topY = padY
        let bottomY = min(height - 1, padY + activeH - 1)

        if leftX > 0 || rightX < width - 1 {
            for y in topY...bottomY {
                let rowStart = y * width * 4
                let lOff = rowStart + leftX * 4
                let rOff = rowStart + rightX * 4
                for x in 0..<leftX {
                    let dst = rowStart + x * 4
                    rgba[dst] = rgba[lOff]
                    rgba[dst + 1] = rgba[lOff + 1]
                    rgba[dst + 2] = rgba[lOff + 2]
                    rgba[dst + 3] = 255
                }
                if rightX + 1 < width {
                    for x in (rightX + 1)..<width {
                        let dst = rowStart + x * 4
                        rgba[dst] = rgba[rOff]
                        rgba[dst + 1] = rgba[rOff + 1]
                        rgba[dst + 2] = rgba[rOff + 2]
                        rgba[dst + 3] = 255
                    }
                }
            }
        }
        let rowBytes = width * 4
        if topY > 0 {
            let srcStart = topY * rowBytes
            for y in 0..<topY {
                let dstStart = y * rowBytes
                rgba.replaceSubrange(dstStart..<(dstStart + rowBytes), with: rgba[srcStart..<(srcStart + rowBytes)])
            }
        }
        if bottomY + 1 < height {
            let srcStart = bottomY * rowBytes
            for y in (bottomY + 1)..<height {
                let dstStart = y * rowBytes
                rgba.replaceSubrange(dstStart..<(dstStart + rowBytes), with: rgba[srcStart..<(srcStart + rowBytes)])
            }
        }
    }

    static func uprightCGImage(from image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(
            width: max(1, (image.size.width * image.scale).rounded()),
            height: max(1, (image.size.height * image.scale).rounded())
        )
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.cgImage
    }

    private static func findModelURL(named name: String) -> URL? {
        let bundles = [Bundle.main, Bundle(for: BundleAnchor.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "mlmodelc") {
                return url
            }
            if let url = bundle.url(forResource: name, withExtension: "mlpackage") {
                return url
            }
        }
        return nil
    }

    private final class BundleAnchor {}
}
