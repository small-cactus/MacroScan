import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import UIKit
import Vision

/// Depth estimation source available in TestFlight Scan Debug Mode.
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

    var isMetric: Bool {
        switch self {
        case .lidar, .depthPro2: return true
        case .vision: return false
        }
    }
}

/// Ephemeral upright depth map produced by LiDAR, Apple Vision (Depth Anything V2 Core ML),
/// or Apple Depth Pro 2. Pixel-aligned 1:1 to the upright RGB photo. Never persisted or transmitted.
struct DepthComparisonMap: Equatable, Sendable {
    struct Sample: Equatable, Sendable {
        let col: Int
        let row: Int
        /// Metric distance in millimetres (for LiDAR & Depth Pro 2, or LiDAR-calibrated fit for Vision).
        let metricMM: Float?
        /// True when `metricMM` is an affine least-squares fit to LiDAR rather than native metric output.
        let isCalibratedFit: Bool
        /// Relative nearness in 0...1 (1 = nearest, 0 = farthest) for relative sources like Vision.
        let relativeNearness: Float?
    }

    let source: DepthSourceKind
    let width: Int
    let height: Int
    /// For metric sources (`.lidar`, `.depthPro2`): distance in mm (smaller = nearer).
    /// For `.vision`: relative inverse depth / disparity (larger = nearer).
    let values: [Float]
    let isMetricMM: Bool
    let validCount: Int
    let minValue: Float
    let p05Value: Float
    let medianValue: Float
    let p95Value: Float
    let maxValue: Float
    /// Optional affine inverse-depth fit `1/Z_mm ≈ invScale * value + invBias` against LiDAR.
    let lidarFitInvScale: Double?
    let lidarFitInvBias: Double?
    let inferenceMS: Double?
    let subtitle: String
    let heatmapImage: UIImage?

    var totalCount: Int { width * height }
    var coveragePercent: Int {
        guard totalCount > 0 else { return 0 }
        return Int((Double(validCount) / Double(totalCount) * 100).rounded())
    }

    /// Valid metric distance range in millimetres.
    static func metricRange(for source: DepthSourceKind) -> ClosedRange<Float> {
        switch source {
        case .lidar: return 150...1200
        case .depthPro2: return 80...8000
        case .vision: return 0...1
        }
    }

    init?(
        source: DepthSourceKind,
        width: Int,
        height: Int,
        values: [Float],
        isMetricMM: Bool,
        inferenceMS: Double?,
        subtitle: String,
        lidarFitInvScale: Double? = nil,
        lidarFitInvBias: Double? = nil
    ) {
        guard width > 0, height > 0, values.count == width * height else { return nil }
        let valid: [Float]
        if isMetricMM {
            let range = Self.metricRange(for: source)
            valid = values.filter { $0.isFinite && range.contains($0) }.sorted()
        } else {
            valid = values.filter { $0.isFinite }.sorted()
        }
        guard let first = valid.first, let last = valid.last else { return nil }

        self.source = source
        self.width = width
        self.height = height
        self.values = values
        self.isMetricMM = isMetricMM
        self.validCount = valid.count
        self.minValue = first
        self.p05Value = valid[valid.count * 5 / 100]
        self.medianValue = valid[valid.count / 2]
        self.p95Value = valid[min(valid.count - 1, valid.count * 95 / 100)]
        self.maxValue = last
        self.lidarFitInvScale = lidarFitInvScale
        self.lidarFitInvBias = lidarFitInvBias
        self.inferenceMS = inferenceMS
        self.subtitle = subtitle
        self.heatmapImage = Self.renderHeatmap(
            source: source,
            width: width,
            height: height,
            values: values,
            isMetricMM: isMetricMM,
            low: self.p05Value,
            high: self.p95Value
        )
    }

    /// Wraps an existing LiDAR `UprightDepthMap` as a `DepthComparisonMap`.
    static func fromLiDAR(_ map: UprightDepthMap, label: String) -> DepthComparisonMap? {
        DepthComparisonMap(
            source: .lidar,
            width: map.width,
            height: map.height,
            values: map.distancesMM,
            isMetricMM: true,
            inferenceMS: nil,
            subtitle: label
        )
    }

    /// Returns a copy with an affine inverse-depth calibration fit against a LiDAR reference map.
    func calibrated(against lidar: DepthComparisonMap?) -> DepthComparisonMap {
        guard !isMetricMM, let lidar, lidar.isMetricMM else { return self }
        guard let fit = DepthComparisonMetrics.fitInverseDepthToMetricMM(relative: self, metric: lidar) else {
            return self
        }
        return DepthComparisonMap(
            source: source,
            width: width,
            height: height,
            values: values,
            isMetricMM: false,
            inferenceMS: inferenceMS,
            subtitle: subtitle,
            lidarFitInvScale: fit.scale,
            lidarFitInvBias: fit.bias
        ) ?? self
    }

    /// Renders a heatmap using an explicit shared mm range (e.g., comparing LiDAR vs Depth Pro 2 on identical colors).
    func renderHeatmap(sharedRangeMM: ClosedRange<Float>) -> UIImage? {
        guard isMetricMM else { return heatmapImage }
        return Self.renderHeatmap(
            source: source,
            width: width,
            height: height,
            values: values,
            isMetricMM: true,
            low: sharedRangeMM.lowerBound,
            high: sharedRangeMM.upperBound
        )
    }

    func sample(normalizedX: CGFloat, normalizedY: CGFloat) -> Sample {
        let col = min(width - 1, max(0, Int((normalizedX * CGFloat(width)).rounded(.down))))
        let row = min(height - 1, max(0, Int((normalizedY * CGFloat(height)).rounded(.down))))
        let raw = values[row * width + col]

        if isMetricMM {
            let range = Self.metricRange(for: source)
            let ok = raw.isFinite && range.contains(raw)
            return Sample(col: col, row: row, metricMM: ok ? raw : nil, isCalibratedFit: false, relativeNearness: nil)
        } else {
            guard raw.isFinite else {
                return Sample(col: col, row: row, metricMM: nil, isCalibratedFit: false, relativeNearness: nil)
            }
            let span = max(0.0001, p95Value - p05Value)
            let nearness = min(1, max(0, (raw - p05Value) / span))
            var fitMM: Float? = nil
            if let s = lidarFitInvScale, let b = lidarFitInvBias {
                let invMM = s * Double(raw) + b
                if invMM > 1.0 / 5000.0 {
                    let candidate = Float(1.0 / invMM)
                    if (80...5000).contains(candidate) {
                        fitMM = candidate
                    }
                }
            }
            return Sample(col: col, row: row, metricMM: fitMM, isCalibratedFit: fitMM != nil, relativeNearness: nearness)
        }
    }

    /// Returns inverse-depth (`1 / mm`) for metric sources or raw disparity for relative sources.
    /// Higher always means NEARER, allowing mathematically uniform shape correlation across all pairs.
    func nearnessSignal(normalizedX: Double, normalizedY: Double) -> Double? {
        let col = min(width - 1, max(0, Int((normalizedX * Double(width)).rounded(.down))))
        let row = min(height - 1, max(0, Int((normalizedY * Double(height)).rounded(.down))))
        let raw = values[row * width + col]
        guard raw.isFinite else { return nil }
        if isMetricMM {
            let range = Self.metricRange(for: source)
            guard range.contains(raw), raw > 0 else { return nil }
            return 1.0 / Double(raw)
        }
        return Double(raw)
    }

    private static func renderHeatmap(
        source: DepthSourceKind,
        width: Int,
        height: Int,
        values: [Float],
        isMetricMM: Bool,
        low: Float,
        high: Float
    ) -> UIImage? {
        let metricRange = Self.metricRange(for: source)
        let span = isMetricMM ? max(25, high - low) : max(0.0001, high - low)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        for i in 0..<(width * height) {
            let v = values[i]
            let offset = i * 4
            let valid = isMetricMM ? (v.isFinite && metricRange.contains(v)) : v.isFinite
            if valid {
                // DepthColorMap: 0 = nearest (coral-orange), 1 = farthest (deep indigo).
                // Metric distances increase with farness; Vision disparity increases with nearness.
                let normFar: Float = isMetricMM
                    ? (v - low) / span
                    : (high - v) / span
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
        lhs.medianValue == rhs.medianValue &&
        lhs.inferenceMS == rhs.inferenceMS &&
        lhs.subtitle == rhs.subtitle &&
        lhs.lidarFitInvScale == rhs.lidarFitInvScale
    }
}

/// Pairwise quantitative agreement between two depth maps sampled on the same optical grid.
struct DepthPairMetrics: Identifiable, Equatable, Sendable {
    let reference: DepthSourceKind
    let candidate: DepthSourceKind
    let sampleCount: Int
    /// Pearson correlation in inverse-depth space (higher = closer): +1.0 is identical 3D shape.
    let shapeCorrelation: Double?
    /// Mean absolute error in millimetres (native for metric pairs, or affine-calibrated for Vision vs LiDAR).
    let maeMM: Double?
    let rmseMM: Double?
    /// Median signed bias (`candidate - reference`) in millimetres.
    let medianBiasMM: Double?
    /// Standard AbsRel depth error percentage: `mean(|pred - ref| / ref) * 100`.
    let absRelPercent: Double?
    let isCalibratedFit: Bool

    var id: String { "\(reference.rawValue)-\(candidate.rawValue)" }
}

enum DepthComparisonMetrics {
    /// Fits `1 / Z_mm ≈ scale * disparity + bias` via ordinary least squares on an evenly spaced grid.
    static func fitInverseDepthToMetricMM(
        relative: DepthComparisonMap,
        metric: DepthComparisonMap
    ) -> (scale: Double, bias: Double)? {
        guard !relative.isMetricMM, metric.isMetricMM else { return nil }
        var xs: [Double] = []
        var ys: [Double] = []
        let gridN = 48
        xs.reserveCapacity(gridN * gridN)
        ys.reserveCapacity(gridN * gridN)
        for r in 0..<gridN {
            let ny = (Double(r) + 0.5) / Double(gridN)
            for c in 0..<gridN {
                let nx = (Double(c) + 0.5) / Double(gridN)
                if let x = relative.nearnessSignal(normalizedX: nx, normalizedY: ny),
                   let y = metric.nearnessSignal(normalizedX: nx, normalizedY: ny) {
                    xs.append(x)
                    ys.append(y)
                }
            }
        }
        guard xs.count >= 64 else { return nil }
        let n = Double(xs.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var cov = 0.0, varX = 0.0
        for i in 0..<xs.count {
            let dx = xs[i] - meanX
            cov += dx * (ys[i] - meanY)
            varX += dx * dx
        }
        guard varX > 1e-10 else { return nil }
        let scale = cov / varX
        guard scale.isFinite, scale > 0 else { return nil }
        let bias = meanY - scale * meanX
        guard bias.isFinite else { return nil }
        return (scale, bias)
    }

    /// Computes shape correlation and (where applicable) metric accuracy between two depth maps.
    static func compare(reference: DepthComparisonMap, candidate: DepthComparisonMap) -> DepthPairMetrics? {
        let gridN = 64
        var refSignals: [Double] = []
        var candSignals: [Double] = []
        var refMMs: [Double] = []
        var candMMs: [Double] = []
        refSignals.reserveCapacity(gridN * gridN)
        candSignals.reserveCapacity(gridN * gridN)

        let useCalibratedCandidate = reference.isMetricMM && !candidate.isMetricMM
        let calibratedCandidate = useCalibratedCandidate ? candidate.calibrated(against: reference) : candidate

        for r in 0..<gridN {
            let ny = (Double(r) + 0.5) / Double(gridN)
            for c in 0..<gridN {
                let nx = (Double(c) + 0.5) / Double(gridN)
                guard let rs = reference.nearnessSignal(normalizedX: nx, normalizedY: ny),
                      let cs = calibratedCandidate.nearnessSignal(normalizedX: nx, normalizedY: ny)
                else { continue }
                refSignals.append(rs)
                candSignals.append(cs)

                if reference.isMetricMM {
                    let refS = reference.sample(normalizedX: nx, normalizedY: ny)
                    let candS = calibratedCandidate.sample(normalizedX: nx, normalizedY: ny)
                    if let rm = refS.metricMM, let cm = candS.metricMM, rm > 0, cm > 0 {
                        refMMs.append(Double(rm))
                        candMMs.append(Double(cm))
                    }
                }
            }
        }
        guard refSignals.count >= 64 else { return nil }

        // Pearson correlation in inverse-depth space
        let n = Double(refSignals.count)
        let meanR = refSignals.reduce(0, +) / n
        let meanC = candSignals.reduce(0, +) / n
        var num = 0.0, denR = 0.0, denC = 0.0
        for i in 0..<refSignals.count {
            let dr = refSignals[i] - meanR
            let dc = candSignals[i] - meanC
            num += dr * dc
            denR += dr * dr
            denC += dc * dc
        }
        let rCorr: Double? = (denR > 1e-12 && denC > 1e-12) ? (num / sqrt(denR * denC)) : nil

        var mae: Double? = nil
        var rmse: Double? = nil
        var bias: Double? = nil
        var absRel: Double? = nil
        if refMMs.count >= 64 {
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
            let m = Double(refMMs.count)
            mae = sumAbs / m
            rmse = sqrt(sumSq / m)
            absRel = (sumRel / m) * 100.0
            diffs.sort()
            bias = diffs[diffs.count / 2]
        }

        return DepthPairMetrics(
            reference: reference.source,
            candidate: candidate.source,
            sampleCount: refSignals.count,
            shapeCorrelation: rCorr,
            maeMM: mae,
            rmseMM: rmse,
            medianBiasMM: bias,
            absRelPercent: absRel,
            isCalibratedFit: useCalibratedCandidate
        )
    }

    /// Computes a shared robust mm range across two metric maps for apples-to-apples heatmap comparison.
    static func sharedRangeMM(_ a: DepthComparisonMap, _ b: DepthComparisonMap) -> ClosedRange<Float>? {
        guard a.isMetricMM, b.isMetricMM else { return nil }
        let low = min(a.p05Value, b.p05Value)
        let high = max(a.p95Value, b.p95Value)
        guard low.isFinite, high.isFinite, high > low else { return nil }
        return low...max(low + 25, high)
    }
}

/// On-device Core ML / Vision runner for Scan Debug Mode depth comparisons.
/// Lazily loads bundled `.mlmodelc` packages on demand and releases them when Debug Mode is turned off.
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

    // MARK: - 1. Apple Vision + Depth Anything V2 Small (Core ML)

    func runVisionDepth(photo: UIImage, lidarReference: DepthComparisonMap? = nil) throws -> DepthComparisonMap {
        guard #available(iOS 17.0, *) else {
            throw EngineError.unsupportedOS("Apple Vision Depth Anything V2 requires iOS 17+")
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
            throw EngineError.inferenceFailed("Vision returned no depth pixel buffer")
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

        // Resample to photo's exact aspect ratio (max side 320) so pixels are square and 1:1 aligned.
        let photoW = Double(cgImage.width)
        let photoH = Double(cgImage.height)
        let maxOut = 320.0
        let scale = min(maxOut / max(photoW, photoH), 1.0)
        let outW = max(32, Int((photoW * scale).rounded()))
        let outH = max(32, Int((photoH * scale).rounded()))

        var values = [Float](repeating: .nan, count: outW * outH)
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
                let val: Float = isFloat16
                    ? Float(rowPtr.assumingMemoryBound(to: Float16.self)[sx])
                    : rowPtr.assumingMemoryBound(to: Float.self)[sx]
                values[y * outW + x] = val
            }
        }

        guard let map = DepthComparisonMap(
            source: .vision,
            width: outW,
            height: outH,
            values: values,
            isMetricMM: false,
            inferenceMS: elapsedMS,
            subtitle: "Vision VNCoreMLRequest · Depth Anything V2 Small (\(outW)×\(outH), relative)"
        ) else {
            throw EngineError.inferenceFailed("Vision depth output contained no valid values")
        }
        return map.calibrated(against: lidarReference)
    }

    private func loadVisionModel() throws -> VNCoreMLModel {
        if let cached = cachedVisionModel { return cached }
        guard let url = Self.findModelURL(named: "DepthAnythingV2SmallF16INT8") else {
            throw EngineError.missingModel("DepthAnythingV2SmallF16INT8")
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

    // MARK: - 2. Apple Depth Pro 2 (Core ML Metric Depth)

    func runDepthPro2(
        photo: UIImage,
        optics: CameraSample.Optics?,
        serverGrid: CameraSample.Grid?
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

        // Aspect-fit into the model's 16:9 frame while preserving square pixels and upright gravity.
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
        // CoreGraphics origin is bottom-left; top-left padY maps to cgY = modelH - padY - scaledH.
        ctx.draw(cgImage, in: CGRect(x: padX, y: modelH - padY - scaledH, width: scaledW, height: scaledH))

        // Edge-replicate outermost photo pixels into letterbox margins to avoid artificial border cliffs.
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

        // Fresh state per photo so temporal window w4 never leaks across unrelated scans.
        let state = model.makeState()
        let input = try MLDictionaryFeatureProvider(dictionary: ["frame": MLFeatureValue(multiArray: frameArray)])
        let t0 = CFAbsoluteTimeGetCurrent()
        let output = try model.prediction(from: input, using: state)
        let elapsedMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        guard let invDepth = output.featureValue(for: "inverse_depth")?.multiArrayValue else {
            throw EngineError.inferenceFailed("Depth Pro 2 returned no inverse_depth tensor")
        }

        let (photoFx, focalNote) = Self.resolvePhotoFocalPixels(
            photoW: photoW,
            photoH: photoH,
            optics: optics,
            serverGrid: serverGrid
        )
        let focalModelPx = photoFx * fitScale
        let metricScaleMM = (focalModelPx / Double(modelW)) * 1000.0

        let outYStride = invDepth.strides[1].intValue
        let outXStride = invDepth.strides[2].intValue
        let isFloat16 = invDepth.dataType == .float16
        let outPtr16 = isFloat16 ? invDepth.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        let outPtr32 = !isFloat16 ? invDepth.dataPointer.assumingMemoryBound(to: Float.self) : nil

        // Crop strictly to the active photo rectangle so the resulting map aligns 1:1 with the upright photo.
        var distancesMM = [Float](repeating: .nan, count: scaledW * scaledH)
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
                    let mm = metricScaleMM / rawInv
                    if mm.isFinite, (80...8000).contains(mm) {
                        distancesMM[y * scaledW + x] = Float(mm)
                    }
                }
            }
        }

        guard let map = DepthComparisonMap(
            source: .depthPro2,
            width: scaledW,
            height: scaledH,
            values: distancesMM,
            isMetricMM: true,
            inferenceMS: elapsedMS,
            subtitle: "Depth Pro 2 S · \(scaledW)×\(scaledH) (\(focalNote))"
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
            // Fallback to CPU-only if GPU compilation fails on an older simulator/host.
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

    /// Resolves horizontal focal length in upright photo pixels from best available camera metadata.
    static func resolvePhotoFocalPixels(
        photoW: Int,
        photoH: Int,
        optics: CameraSample.Optics?,
        serverGrid: CameraSample.Grid?
    ) -> (focalPx: Double, sourceNote: String) {
        if let grid = serverGrid, grid.columns > 0, grid.fx > 0 {
            let fx = Double(photoW) * (grid.fx / Double(grid.columns))
            if fx.isFinite, fx > 10 {
                return (fx, "LiDAR intrinsics")
            }
        }
        if let eq35 = optics?.equivalent35MM, (8...600).contains(eq35) {
            let longSide = Double(max(photoW, photoH))
            let fx = longSide * (Double(eq35) / 36.0)
            return (fx, "EXIF \(eq35)mm eq")
        }
        let longSide = Double(max(photoW, photoH))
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

        // Horizontal fill for active rows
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
        // Vertical fill for top/bottom margins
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

    /// Produces an upright `CGImage` matching how `UIImage` renders on screen.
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
