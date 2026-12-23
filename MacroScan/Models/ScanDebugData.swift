import CoreGraphics
import Foundation
import UIKit

/// Perceptually clear thermal color scale for depth visualization:
/// Near = warm orange/gold -> Mid = emerald/teal -> Far = sapphire/indigo.
enum DepthColorMap {
    /// Maps normalized `t` in `0...1` (`0` = nearest, `1` = farthest) to RGB bytes.
    static func rgb(for normalized: Float) -> (r: UInt8, g: UInt8, b: UInt8) {
        let t = min(1, max(0, normalized))
        let stops: [(t: Float, r: Float, g: Float, b: Float)] = [
            (0.00, 255, 86, 34),    // Warm coral-orange (nearest)
            (0.22, 255, 179, 0),    // Golden amber
            (0.46, 34, 197, 94),    // Vibrant emerald
            (0.72, 14, 165, 233),   // Sky cyan
            (1.00, 49, 46, 129)     // Deep indigo (farthest)
        ]
        for idx in 0..<(stops.count - 1) {
            let a = stops[idx], b = stops[idx + 1]
            if t <= b.t {
                let f = (t - a.t) / max(0.0001, b.t - a.t)
                return (
                    UInt8((a.r + (b.r - a.r) * f).rounded()),
                    UInt8((a.g + (b.g - a.g) * f).rounded()),
                    UInt8((a.b + (b.b - a.b) * f).rounded())
                )
            }
        }
        return (49, 46, 129)
    }

    static func color(for normalized: Double) -> (r: Double, g: Double, b: Double) {
        let c = rgb(for: Float(normalized))
        return (Double(c.r) / 255.0, Double(c.g) / 255.0, Double(c.b) / 255.0)
    }
}

/// Ephemeral, memory-only upright depth map for TestFlight visual inspection.
/// Never persisted to disk or transmitted.
struct UprightDepthMap: Equatable, Sendable {
    let width: Int
    let height: Int
    let distancesMM: [Float]
    let validCount: Int
    let minMM: Float
    let p05MM: Float
    let medianMM: Float
    let p95MM: Float
    let maxMM: Float

    var totalCount: Int { width * height }
    var coveragePercent: Int {
        guard totalCount > 0 else { return 0 }
        return Int((Double(validCount) / Double(totalCount) * 100).rounded())
    }

    init?(width: Int, height: Int, distancesMM: [Float]) {
        guard width > 0, height > 0, distancesMM.count == width * height else { return nil }
        let valid = distancesMM.filter { $0.isFinite && (120...2800).contains($0) }.sorted()
        guard let first = valid.first, let last = valid.last else { return nil }
        self.width = width
        self.height = height
        self.distancesMM = distancesMM
        self.validCount = valid.count
        self.minMM = first
        self.p05MM = valid[valid.count * 5 / 100]
        self.medianMM = valid[valid.count / 2]
        self.p95MM = valid[min(valid.count - 1, valid.count * 95 / 100)]
        self.maxMM = last
    }

    func sample(normalizedX: CGFloat, normalizedY: CGFloat) -> (col: Int, row: Int, mm: Float?) {
        let col = min(width - 1, max(0, Int((normalizedX * CGFloat(width)).rounded(.down))))
        let row = min(height - 1, max(0, Int((normalizedY * CGFloat(height)).rounded(.down))))
        let z = distancesMM[row * width + col]
        let valid = z.isFinite && (120...2800).contains(z)
        return (col, row, valid ? z : nil)
    }

    /// Renders a crisp RGBA heatmap image matching the upright photo orientation.
    /// Uses robust 5th–95th percentile clamping so outliers don't wash out plate relief.
    func renderHeatmapImage() -> UIImage? {
        let low = p05MM
        let span = max(25, p95MM - p05MM)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let z = distancesMM[i]
            let offset = i * 4
            if z.isFinite && (120...2800).contains(z) {
                let norm = (z - low) / span
                let (r, g, b) = DepthColorMap.rgb(for: norm)
                pixels[offset] = r
                pixels[offset + 1] = g
                pixels[offset + 2] = b
                pixels[offset + 3] = 255
            } else {
                // Checkerboard subtle dark slate for invalid/missing samples
                let x = i % width, y = i / width
                let shade: UInt8 = (x + y).isMultiple(of: 2) ? 34 : 52
                pixels[offset] = shade
                pixels[offset + 1] = shade
                pixels[offset + 2] = shade + 6
                pixels[offset + 3] = 175
            }
        }
        return Self.makeImage(rgba: pixels, width: width, height: height)
    }

    static func renderGridHeatmap(grid: CameraSample.Grid) -> UIImage? {
        let valid = grid.zMM.filter { $0 > 0 }.sorted()
        guard !valid.isEmpty else { return nil }
        let low = Float(valid[valid.count * 5 / 100])
        let high = Float(valid[min(valid.count - 1, valid.count * 95 / 100)])
        let span = max(25, high - low)
        var pixels = [UInt8](repeating: 0, count: grid.columns * grid.rows * 4)
        for i in 0..<(grid.columns * grid.rows) {
            let z = grid.zMM[i]
            let offset = i * 4
            if z > 0 {
                let (r, g, b) = DepthColorMap.rgb(for: (Float(z) - low) / span)
                pixels[offset] = r
                pixels[offset + 1] = g
                pixels[offset + 2] = b
                pixels[offset + 3] = 255
            } else {
                pixels[offset] = 36
                pixels[offset + 1] = 36
                pixels[offset + 2] = 44
                pixels[offset + 3] = 160
            }
        }
        return makeImage(rgba: pixels, width: grid.columns, height: grid.rows)
    }

    private static func makeImage(rgba: [UInt8], width: Int, height: Int) -> UIImage? {
        let data = Data(rgba)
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
}

/// Complete, in-memory snapshot of everything captured and sent for one scan prediction.
struct ScanDebugRecord: Identifiable, Equatable {
    struct Outcome: Equatable {
        enum State: Equatable {
            case scanning
            case succeeded
            case clarified(String)
            case failed(String, String?)
            case localOnly
        }
        var state: State
        var productName: String?
        var calories: Int?
        var protein: Int?
        var carbs: Int?
        var fat: Int?
        var ingredientGramsTotal: Double?
        var ingredientCount: Int = 0
        var modelUsed: String?
        var profile: String?
        var tools: [String] = []
        var processingTime: String?
        var reused: Bool = false
        var basis: String? = nil
        var confidenceCheck: MealConfidenceCheck? = nil
        var depthDebug: ScanAPIResponse.DepthModelDebug? = nil
    }

    let id: String
    let capturedAt: Date
    let mode: ScanMode
    let source: ScanSource
    let endpointHost: String
    let selection: String
    let language: String
    let region: String?

    // Photo & tiles sent
    let photoImage: UIImage?
    let photoWidth: Int?
    let photoHeight: Int?
    let photoJPEGBytes: Int?
    let photoBase64Bytes: Int?
    let maxSide: Int?
    let tileImages: [UIImage]
    let tilesTotalBase64Bytes: Int
    let includeEditClues: Bool

    // Text & context
    let descriptionText: String?
    let hintText: String?
    let barcode: String?
    let homeDefaults: [String]
    let canClarify: Bool
    let useSavedPortion: Bool
    let componentGrams: Double?
    let authSummary: String

    // Depth & camera telemetry
    let depthOrigin: CameraSample.CaptureOrigin
    let depthStatusNote: String
    let uprightDepth: UprightDepthMap?
    let depthHeatmapImage: UIImage?
    let hiResDepth: UprightDepthMap?
    let hiResHeatmapImage: UIImage?
    let serverGrid: CameraSample.Grid?
    let serverGridHeatmapImage: UIImage?
    let serverGridSent: Bool
    let serverGridNote: String?
    let relativeLayers: [String]?
    let relativeLayersSent: Bool
    let optics: CameraSample.Optics?
    let opticsSent: Bool
    let exifOrientation: Int?
    let aspectDriftPercent: Double?
    let principalOffsetXPercent: Double?
    let principalOffsetYPercent: Double?
    let surfaceStats: PortionMeter.SurfaceStats?
    let highResVolume: PortionMeter.HighResVolume?
    let neuralPrior: CameraSample.NeuralPrior?
    let usedParallax: Bool

    // Sanitized wire payload JSON
    let redactedPayloadJSON: String

    // Live prediction result
    var outcome: Outcome

    // Active on-device visual telemetry (computed lazily from MacroNet2026 & RealityPerceptionFrame)
    var saliency12: [Float]? = nil
    var denseCalorieField: PortionNeuralEstimator.DenseCalorieField? = nil
    var saliencyHeatmapImage: UIImage? = nil
    var realityOverlayImage: UIImage? = nil

    var activeDepthMap: UprightDepthMap? {
        hiResDepth ?? uprightDepth
    }

    var hasAnyDepthVisual: Bool {
        uprightDepth != nil || hiResDepth != nil || serverGrid != nil || saliency12 != nil || realityOverlayImage != nil
    }

    var shortDepthBadge: String {
        var parts: [String] = []
        if let hi = hiResDepth {
            parts.append(depthOrigin == .dualCameraStereo ? "Stereo \(hi.width)×\(hi.height)" : "LiDAR \(hi.width)×\(hi.height)")
        } else if uprightDepth != nil {
            parts.append(depthOrigin == .dualCameraStereo ? "Stereo 80×60" : "LiDAR 80×60")
        } else if serverGrid != nil {
            parts.append("Grid \(serverGrid!.columns)×\(serverGrid!.rows)")
        }
        if let np = neuralPrior {
            parts.append("MacroNet \(np.source.uppercased())")
        }
        return parts.isEmpty ? "RGB" : parts.joined(separator: " · ")
    }

    static func == (lhs: ScanDebugRecord, rhs: ScanDebugRecord) -> Bool {
        lhs.id == rhs.id &&
        lhs.outcome == rhs.outcome &&
        lhs.redactedPayloadJSON == rhs.redactedPayloadJSON &&
        lhs.saliency12 == rhs.saliency12 &&
        lhs.denseCalorieField == rhs.denseCalorieField &&
        (lhs.realityOverlayImage === rhs.realityOverlayImage)
    }
}

enum ScanDebugPayloadFormatter {
    /// Produces a clean, redacted JSON string from the exact payload dictionary built for `/scan`.
    /// Never leaks Apple JWS tokens or raw multi-hundred-KB base64 blobs.
    static func format(
        payload: [String: Any],
        photoWidth: Int?,
        photoHeight: Int?,
        photoJPEGBytes: Int?,
        tilesBase64Bytes: Int
    ) -> String {
        var sanitized = payload
        if let b64 = sanitized["image"] as? String {
            let dims = photoWidth.flatMap { w in photoHeight.map { "\(w)×\($0)" } } ?? "unknown size"
            let kb = photoJPEGBytes.map { String(format: "%.1f KB JPEG", Double($0) / 1024.0) } ?? "JPEG"
            let b64KB = String(format: "%.1f KB b64", Double(b64.utf8.count) / 1024.0)
            sanitized["image"] = "<base64 \(dims), \(kb) / \(b64KB)>"
        }
        if let tiles = sanitized["tiles"] as? [String] {
            let totalKB = String(format: "%.1f KB b64 total", Double(tilesBase64Bytes) / 1024.0)
            sanitized["tiles"] = tiles.enumerated().map { idx, tile in
                let kb = String(format: "%.1f KB", Double(tile.utf8.count) / 1024.0)
                return "<tile \(idx + 1)/\(tiles.count): \(kb) b64>"
            } + ["<\(totalKB)>"]
        }
        if let tx = sanitized["transaction"] as? String {
            sanitized["transaction"] = "<redacted App Store JWS (\(tx.count) chars)>"
        }
        if let beta = sanitized["testFlightAppTransaction"] as? String {
            sanitized["testFlightAppTransaction"] = "<redacted TestFlight AppTransaction JWS (\(beta.count) chars)>"
        }
        // Replace long zMM array with compact row-by-row summary strings for readability
        if var evidence = sanitized["cameraEvidence"] as? [String: Any],
           var depth = evidence["depth"] as? [String: Any],
           let cols = depth["columns"] as? Int,
           let rows = depth["rows"] as? Int,
           let zMM = depth["zMM"] as? [Int],
           cols > 0, rows > 0, zMM.count == cols * rows {
            var matrix: [String] = []
            for r in 0..<rows {
                let rowSlice = zMM[(r * cols)..<((r + 1) * cols)]
                matrix.append(rowSlice.map { $0 == 0 ? "  · " : String(format: "%4d", $0) }.joined(separator: " "))
            }
            depth["zMM"] = matrix
            evidence["depth"] = depth
            sanitized["cameraEvidence"] = evidence
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: sanitized,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
        let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    static func buildRecord(
        id: String,
        input: ScanInput,
        preparedBase64: String?,
        tiles: [String]?,
        cameraEvidence: CameraSample.Evidence?,
        recentScan: RecentScanContext? = nil,
        homeDefaults: [String],
        transactionJWS: String?,
        betaProof: String?,
        endpointHost: String
    ) -> ScanDebugRecord {
        let detailed = input.mode != .fast
        let repeating = input.reference != nil
        let payload = MacroScanAPI.buildScanPayload(
            base64Image: repeating ? nil : preparedBase64,
            tiles: tiles,
            cameraEvidence: cameraEvidence,
            recentScan: recentScan,
            reference: input.reference,
            homeDefaults: homeDefaults,
            description: repeating ? nil : input.description,
            hint: repeating ? nil : input.hint,
            barcode: repeating ? nil : input.barcode,
            selection: repeating ? "all" : input.selection,
            mode: input.mode,
            transactionJWS: transactionJWS,
            betaProof: betaProof
        )

        var photoImage: UIImage?
        var photoW: Int?
        var photoH: Int?
        var photoJPEGBytes: Int?
        let photoB64Bytes = (repeating ? nil : preparedBase64)?.utf8.count
        if !repeating, let b64 = preparedBase64, let data = Data(base64Encoded: b64) {
            photoJPEGBytes = data.count
            if let img = UIImage(data: data) {
                photoImage = img
                if let cg = img.cgImage {
                    photoW = cg.width
                    photoH = cg.height
                } else {
                    photoW = Int(img.size.width * img.scale)
                    photoH = Int(img.size.height * img.scale)
                }
            }
        }

        let tileImages: [UIImage] = (tiles ?? []).compactMap { b64 in
            Data(base64Encoded: b64).flatMap(UIImage.init(data:))
        }
        let tilesBytes = (tiles ?? []).reduce(0) { $0 + $1.utf8.count }

        let measurement = input.measurement
        let uprightRaw = measurement?.uprightDepthMap()
        let uprightDepth = uprightRaw.flatMap {
            UprightDepthMap(width: $0.width, height: $0.height, distancesMM: $0.distancesMM)
        }
        let depthHeatmap = uprightDepth?.renderHeatmapImage()

        let hiResRaw = measurement?.uprightHiResDepthMap()
        let hiResDepth = hiResRaw.flatMap {
            UprightDepthMap(width: $0.width, height: $0.height, distancesMM: $0.distancesMM)
        }
        let hiResHeatmap = hiResDepth?.renderHeatmapImage()

        let aspect: Double? = {
            if let w = photoW, let h = photoH, h > 0 { return Double(w) / Double(h) }
            if let img = input.image, img.size.height > 0 { return Double(img.size.width / img.size.height) }
            return nil
        }()
        let gridDiag = aspect.flatMap { measurement?.alignedGridDiagnostics(aspect: $0) }
        let serverGrid = cameraEvidence?.depth ?? gridDiag?.grid
        let serverGridHeatmap = serverGrid.flatMap(UprightDepthMap.renderGridHeatmap)
        let aspectDriftPercent: Double? = {
            guard let photoAspect = aspect, photoAspect > 0 else { return nil }
            let refAspect: Double? = serverGrid.map { Double($0.columns) / Double($0.rows) }
                ?? uprightDepth.map { Double($0.width) / Double($0.height) }
            guard let refAspect else { return nil }
            return abs(photoAspect - refAspect) / photoAspect * 100.0
        }()
        let principalX = measurement?.principalPointOffset.map { $0.dx * 100.0 }
        let principalY = measurement?.principalPointOffset.map { $0.dy * 100.0 }
        let serverGridSent = (payload["cameraEvidence"] as? [String: Any])?["depth"] != nil
        let serverGridNote: String? = {
            if serverGridSent { return nil }
            if serverGrid != nil && input.mode == .fast { return "Computed locally; omitted in Fast mode" }
            if input.selection != "all" { return "Disabled for Circle to Scan masks" }
            if input.barcode != nil { return "Disabled for barcode scans" }
            if input.hint != nil || input.description != nil { return "Disabled for text / edit scans" }
            return gridDiag?.reason ?? measurement?.depthDiagnosticNote
        }()

        let relativeLayers = cameraEvidence?.layers ?? measurement?.rawLayers
        let relativeLayersSent = (payload["cameraEvidence"] as? [String: Any])?["layers"] != nil

        let optics = measurement?.rawOptics.hasAnyValue == true ? measurement?.rawOptics : nil
        let opticsSent = ((payload["cameraEvidence"] as? [String: Any])?["optics"] as? [String: Any])?.isEmpty == false
        let surfaceStats = measurement?.depth?.surfaceStats()

        let depthStatusNote: String = {
            if let note = measurement?.depthDiagnosticNote, !note.isEmpty { return note }
            if uprightDepth != nil { return "Absolute depth map captured (80×60)" }
            if relativeLayers != nil { return "Relative portrait disparity (4×4 layers)" }
            switch input.source {
            case .typed: return "Text description (no camera capture)"
            case .edit: return "Meal correction (no new depth capture)"
            case .barcode: return "Barcode scan (LiDAR disabled)"
            case .circle: return "Circle to Scan (depth disabled for masked crops)"
            case .gallery: return "Gallery photo without embedded depth"
            case .camera, .photo: return "Camera photo without depth data"
            }
        }()

        let authSummary: String = {
            if payload["testFlightAppTransaction"] != nil { return "TestFlight Unlimited (Apple-signed)" }
            if payload["transaction"] != nil { return "App Store Subscription (signed JWS)" }
            return "Guest / Free daily allowance"
        }()

        let json = format(
            payload: payload,
            photoWidth: photoW,
            photoHeight: photoH,
            photoJPEGBytes: photoJPEGBytes,
            tilesBase64Bytes: tilesBytes
        )

        return ScanDebugRecord(
            id: id,
            capturedAt: Date(),
            mode: input.mode,
            source: input.source,
            endpointHost: endpointHost,
            selection: payload["selection"] as? String ?? input.selection,
            language: payload["language"] as? String ?? (Bundle.main.preferredLocalizations.first ?? "en"),
            region: payload["region"] as? String,
            photoImage: photoImage,
            photoWidth: photoW,
            photoHeight: photoH,
            photoJPEGBytes: photoJPEGBytes,
            photoBase64Bytes: photoB64Bytes,
            maxSide: photoImage != nil ? (detailed ? 1536 : 1024) : nil,
            tileImages: tileImages,
            tilesTotalBase64Bytes: tilesBytes,
            includeEditClues: payload["includeEditClues"] as? Bool ?? false,
            descriptionText: payload["description"] as? String,
            hintText: payload["hint"] as? String,
            barcode: payload["barcode"] as? String,
            homeDefaults: payload["homeDefaults"] as? [String] ?? [],
            canClarify: payload["canClarify"] as? Bool ?? false,
            useSavedPortion: payload["useSavedPortion"] as? Bool ?? false,
            componentGrams: payload["componentGrams"] as? Double,
            authSummary: authSummary,
            depthOrigin: measurement?.captureOrigin ?? .none,
            depthStatusNote: depthStatusNote,
            uprightDepth: uprightDepth,
            depthHeatmapImage: depthHeatmap,
            hiResDepth: hiResDepth,
            hiResHeatmapImage: hiResHeatmap,
            serverGrid: serverGrid,
            serverGridHeatmapImage: serverGridHeatmap,
            serverGridSent: serverGridSent,
            serverGridNote: serverGridNote,
            relativeLayers: relativeLayers,
            relativeLayersSent: relativeLayersSent,
            optics: optics,
            opticsSent: opticsSent,
            exifOrientation: measurement?.exifOrientation,
            aspectDriftPercent: aspectDriftPercent,
            principalOffsetXPercent: principalX,
            principalOffsetYPercent: principalY,
            surfaceStats: surfaceStats,
            highResVolume: cameraEvidence?.highResVolume ?? measurement?.depth?.tabletopVolume(),
            neuralPrior: cameraEvidence?.neuralPrior,
            usedParallax: input.parallaxImage != nil,
            redactedPayloadJSON: json,
            outcome: ScanDebugRecord.Outcome(state: .scanning)
        )
    }

    /// Builds an ephemeral, local-only debug record from an already-taken photo (no server call),
    /// running our real active pipeline (LiDAR 3D tabletop geometry + MacroNet-2026 CoreML).
    static func buildLocalPhotoComparisonRecord(
        id: String = "local-inspect-\(UUID().uuidString.prefix(8))",
        photo: UIImage,
        measurement: CameraSample?,
        neuralPrior: CameraSample.NeuralPrior? = nil,
        rawByteCount: Int? = nil
    ) -> ScanDebugRecord {
        let photoW: Int
        let photoH: Int
        if let cg = photo.cgImage {
            photoW = cg.width
            photoH = cg.height
        } else {
            photoW = max(1, Int((photo.size.width * photo.scale).rounded()))
            photoH = max(1, Int((photo.size.height * photo.scale).rounded()))
        }

        let uprightRaw = measurement?.uprightDepthMap()
        let uprightDepth = uprightRaw.flatMap {
            UprightDepthMap(width: $0.width, height: $0.height, distancesMM: $0.distancesMM)
        }
        let depthHeatmap = uprightDepth?.renderHeatmapImage()

        let hiResRaw = measurement?.uprightHiResDepthMap()
        let hiResDepth = hiResRaw.flatMap {
            UprightDepthMap(width: $0.width, height: $0.height, distancesMM: $0.distancesMM)
        }
        let hiResHeatmap = hiResDepth?.renderHeatmapImage()

        let aspect = Double(photoW) / Double(max(1, photoH))
        let gridDiag = measurement?.alignedGridDiagnostics(aspect: aspect)
        let serverGrid = gridDiag?.grid
        let serverGridHeatmap = serverGrid.flatMap(UprightDepthMap.renderGridHeatmap)
        let aspectDriftPercent: Double? = {
            let refAspect: Double? = serverGrid.map { Double($0.columns) / Double($0.rows) }
                ?? uprightDepth.map { Double($0.width) / Double($0.height) }
            guard let refAspect else { return nil }
            return abs(aspect - refAspect) / aspect * 100.0
        }()

        let relativeLayers = measurement?.rawLayers
        let optics = measurement?.rawOptics.hasAnyValue == true ? measurement?.rawOptics : nil
        let surfaceStats = measurement?.depth?.surfaceStats()

        let depthStatusNote: String = {
            if let note = measurement?.depthDiagnosticNote, !note.isEmpty { return note }
            if uprightDepth != nil { return "Embedded absolute depth map extracted" }
            if relativeLayers != nil { return "Embedded relative Portrait disparity (4×4 layers)" }
            return "No embedded LiDAR depth — running MacroNet-2026 RGB + Vision silhouette"
        }()

        return ScanDebugRecord(
            id: id,
            capturedAt: Date(),
            mode: .accurate,
            source: .gallery,
            endpointHost: "Local only",
            selection: "all",
            language: Bundle.main.preferredLocalizations.first ?? "en",
            region: nil,
            photoImage: photo,
            photoWidth: photoW,
            photoHeight: photoH,
            photoJPEGBytes: rawByteCount,
            photoBase64Bytes: nil,
            maxSide: max(photoW, photoH),
            tileImages: [],
            tilesTotalBase64Bytes: 0,
            includeEditClues: false,
            descriptionText: nil,
            hintText: nil,
            barcode: nil,
            homeDefaults: [],
            canClarify: false,
            useSavedPortion: false,
            componentGrams: nil,
            authSummary: "Local pipeline inspection (not uploaded)",
            depthOrigin: measurement?.captureOrigin ?? .none,
            depthStatusNote: depthStatusNote,
            uprightDepth: uprightDepth,
            depthHeatmapImage: depthHeatmap,
            hiResDepth: hiResDepth,
            hiResHeatmapImage: hiResHeatmap,
            serverGrid: serverGrid,
            serverGridHeatmapImage: serverGridHeatmap,
            serverGridSent: false,
            serverGridNote: gridDiag?.reason ?? "Local photo inspection (not uploaded)",
            relativeLayers: relativeLayers,
            relativeLayersSent: false,
            optics: optics,
            opticsSent: false,
            exifOrientation: measurement?.exifOrientation,
            aspectDriftPercent: aspectDriftPercent,
            principalOffsetXPercent: measurement?.principalPointOffset.map { $0.dx * 100.0 },
            principalOffsetYPercent: measurement?.principalPointOffset.map { $0.dy * 100.0 },
            surfaceStats: surfaceStats,
            highResVolume: measurement?.depth?.tabletopVolume(),
            neuralPrior: neuralPrior,
            usedParallax: false,
            redactedPayloadJSON: "{\n  \"mode\": \"local_inspection\",\n  \"uploaded\": false\n}",
            outcome: ScanDebugRecord.Outcome(state: .localOnly, productName: "Local Pipeline Check")
        )
    }
}
