import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import zlib

/// Complete, untouched original camera/library file + full-resolution LiDAR `AVDepthData`
/// retained only in the bounded, local replay cache.
struct DebugRawCapture: Sendable {
    let capturedAt: Date
    let originalFileData: Data
    let originalFileExtension: String
    var rawImagePropertiesJSON: Data? { Self.safeImageProperties(originalFileData) }
    let exifOrientation: Int?

    // Full native sensor-resolution LiDAR / AVDepthData fields
    let rawDepthWidth: Int?
    let rawDepthHeight: Int?
    let rawDepthMetersFloat32: Data?
    let uprightDepthWidth: Int?
    let uprightDepthHeight: Int?
    // Compute derived views only on demand. The scan path needs neither a
    // second copy of the full map nor a PNG encoder before starting inference.
    private var upright: (width: Int, height: Int, distancesMM: [Float])? {
        guard let w = rawDepthWidth, let h = rawDepthHeight, let bytes = rawDepthMetersFloat32 else { return nil }
        return Self.orientedDepth(bytes, width: w, height: h, orientation: exifOrientation ?? 1)
    }
    var uprightDepthMMFloat32: Data? { upright?.distancesMM.withUnsafeBytes { Data($0) } }
    var uprightDepth16BitPNG: Data? {
        guard let map = upright else { return nil }
        return Self.encode16BitDepthPNG(width: map.width, height: map.height, distancesMM: map.distancesMM)
    }

    static func orientedDepth(_ buffer: Data, width: Int, height: Int, orientation: Int)
        -> (width: Int, height: Int, distancesMM: [Float])? {
        guard width > 0, height > 0, buffer.count / 4 / width == height, buffer.count == width * height * 4 else { return nil }
        let mm = buffer.withUnsafeBytes { $0.bindMemory(to: Float.self).map { $0 > 0 && $0.isFinite ? $0 * 1000 : Float.nan } }
        return CameraSample.orientGrid(width: width, height: height, values: mm, orientation: orientation)
    }
    let auxiliaryDepthPlist: Data?
    let auxiliaryDataType: String?
    let calibrationJSON: Data?
    var confidence: Data? = nil

    var hasFullLiDAR: Bool {
        rawDepthMetersFloat32 != nil || auxiliaryDepthPlist != nil
    }

    var summaryBadge: String {
        if let w = rawDepthWidth, let h = rawDepthHeight, hasFullLiDAR {
            return "\(originalFileExtension.uppercased()) + LiDAR \(w)×\(h)"
        }
        return "\(originalFileExtension.uppercased()) Original"
    }

    /// Captures the exact untouched `AVCapturePhoto` file data and full native `AVDepthData`.
    static func fromAVCapturePhoto(fileData: Data, metadata: [String: Any], depthData: AVDepthData?) -> DebugRawCapture {
        let ext = Self.fileExtension(for: fileData)
        let imageProps = Self.extractImageProperties(from: fileData) ?? metadata
        let orientation = (imageProps[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
            ?? (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
        let depthBundle = depthData.map { Self.extractFullDepthBundle(from: $0, exifOrientation: orientation ?? 1) }

        return DebugRawCapture(
            capturedAt: Date(),
            originalFileData: fileData,
            originalFileExtension: ext,
            exifOrientation: orientation,
            rawDepthWidth: depthBundle?.rawWidth,
            rawDepthHeight: depthBundle?.rawHeight,
            rawDepthMetersFloat32: depthBundle?.rawMetersFloat32,
            uprightDepthWidth: depthBundle?.uprightWidth,
            uprightDepthHeight: depthBundle?.uprightHeight,
            auxiliaryDepthPlist: depthBundle?.auxiliaryPlist,
            auxiliaryDataType: depthBundle?.auxiliaryType,
            calibrationJSON: depthBundle?.calibrationJSON
        )
    }

    /// Captures the exact untouched file bytes and any embedded `AVDepthData` from a Photos library file.
    static func fromImageData(_ fileData: Data) -> DebugRawCapture {
        let ext = Self.fileExtension(for: fileData)
        var imageProps: [String: Any] = [:]
        var embeddedDepth: AVDepthData? = nil

        if let source = CGImageSourceCreateWithData(fileData as CFData, nil), CGImageSourceGetCount(source) > 0 {
            let index = CGImageSourceGetPrimaryImageIndex(source)
            if let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] {
                imageProps = props
            }
            for auxType in [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity] {
                if let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, auxType) as? [AnyHashable: Any],
                   let map = try? AVDepthData(fromDictionaryRepresentation: aux) {
                    embeddedDepth = map
                    break
                }
            }
        }

        let orientation = (imageProps[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
        let depthBundle = embeddedDepth.map { Self.extractFullDepthBundle(from: $0, exifOrientation: orientation ?? 1) }

        return DebugRawCapture(
            capturedAt: Date(),
            originalFileData: fileData,
            originalFileExtension: ext,
            exifOrientation: orientation,
            rawDepthWidth: depthBundle?.rawWidth,
            rawDepthHeight: depthBundle?.rawHeight,
            rawDepthMetersFloat32: depthBundle?.rawMetersFloat32,
            uprightDepthWidth: depthBundle?.uprightWidth,
            uprightDepthHeight: depthBundle?.uprightHeight,
            auxiliaryDepthPlist: depthBundle?.auxiliaryPlist,
            auxiliaryDataType: depthBundle?.auxiliaryType,
            calibrationJSON: depthBundle?.calibrationJSON
        )
    }

    // MARK: - Full Depth Extraction

    private struct FullDepthBundle {
        let rawWidth: Int
        let rawHeight: Int
        let rawMetersFloat32: Data?
        let uprightWidth: Int?
        let uprightHeight: Int?
        let auxiliaryPlist: Data?
        let auxiliaryType: String?
        let calibrationJSON: Data?
    }

    static func copyFloatDepth(_ buffer: CVPixelBuffer) -> Data? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32 else { return nil }
        return copyRows(buffer, pixelSize: MemoryLayout<Float>.size)
    }

    static func copyConfidence(_ buffer: CVPixelBuffer) -> Data? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8 else { return nil }
        return copyRows(buffer, pixelSize: 1)
    }

    private static func copyRows(_ buffer: CVPixelBuffer, pixelSize: Int) -> Data? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let bytes = CVPixelBufferGetWidth(buffer) * pixelSize
        let rows = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), stride >= bytes else { return nil }
        var data = Data(capacity: bytes * rows)
        for y in 0..<rows {
            data.append(base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), count: bytes)
        }
        return data
    }

    private static func extractFullDepthBundle(from depthData: AVDepthData, exifOrientation: Int) -> FullDepthBundle {
        // 1. Apple's lossless auxiliary dictionary representation (exact raw bytes + calibration + XMP metadata)
        var auxTypeNS: NSString? = nil
        let auxPlist: Data?
        if let rawDict = depthData.dictionaryRepresentation(forAuxiliaryDataType: &auxTypeNS) {
            var plistSafe: [String: Any] = [:]
            for (k, v) in rawDict {
                let key = String(describing: k)
                if CFGetTypeID(v as CFTypeRef) == CGImageMetadataGetTypeID() {
                    let meta = v as! CGImageMetadata
                    if let xmp = CGImageMetadataCreateXMPData(meta, nil) as Data? {
                        plistSafe[key + "XMP"] = xmp
                    }
                } else if PropertyListSerialization.propertyList(v, isValidFor: .binary) {
                    plistSafe[key] = v
                }
            }
            if let auxTypeNS {
                plistSafe["AuxiliaryDataType"] = auxTypeNS as String
            }
            auxPlist = try? PropertyListSerialization.data(fromPropertyList: plistSafe, format: .binary, options: 0)
        } else {
            auxPlist = nil
        }

        // 2. Full native resolution Float32 meters buffer (never downsampled)
        let depthFloat32: AVDepthData
        if depthData.depthDataType == kCVPixelFormatType_DepthFloat32 {
            depthFloat32 = depthData
        } else if depthData.availableDepthDataTypes.contains(kCVPixelFormatType_DepthFloat32) {
            depthFloat32 = depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        } else {
            depthFloat32 = depthData
        }

        let pb = depthFloat32.depthDataMap
        let rawW = CVPixelBufferGetWidth(pb)
        let rawH = CVPixelBufferGetHeight(pb)
        let rawMetersData = copyFloatDepth(pb)
        let swap = (5...8).contains(exifOrientation)
        let uprightW = rawMetersData == nil ? nil : (swap ? rawH : rawW)
        let uprightH = rawMetersData == nil ? nil : (swap ? rawW : rawH)

        // 4. Complete calibration & sensor JSON
        let calJSON = Self.encodeCalibrationJSON(
            depthData: depthData,
            rawWidth: rawW,
            rawHeight: rawH,
            uprightWidth: uprightW,
            uprightHeight: uprightH,
            exifOrientation: exifOrientation,
            auxiliaryType: auxTypeNS as String?
        )

        return FullDepthBundle(
            rawWidth: rawW,
            rawHeight: rawH,
            rawMetersFloat32: rawMetersData,
            uprightWidth: uprightW,
            uprightHeight: uprightH,
            auxiliaryPlist: auxPlist,
            auxiliaryType: auxTypeNS as String?,
            calibrationJSON: calJSON
        )
    }

    static func encode16BitDepthPNG(width: Int, height: Int, distancesMM: [Float]) -> Data? {
        guard width > 0, height > 0, distancesMM.count == width * height else { return nil }
        var pixels = [UInt16](repeating: 0, count: width * height)
        for i in 0..<distancesMM.count {
            let mm = distancesMM[i]
            if mm.isFinite, mm > 0 {
                let clamped = min(Double(UInt16.max), max(0, Double(mm).rounded()))
                pixels[i] = UInt16(clamped)
            }
        }
        let byteCount = width * height * 2
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 16,
                bitsPerPixel: 16,
                bytesPerRow: width * 2,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest), out.length == out.length && byteCount > 0 else { return nil }
        return out as Data
    }

    private static func encodeCalibrationJSON(
        depthData: AVDepthData,
        rawWidth: Int,
        rawHeight: Int,
        uprightWidth: Int?,
        uprightHeight: Int?,
        exifOrientation: Int,
        auxiliaryType: String?
    ) -> Data? {
        var root: [String: Any] = [
            "depthDataAccuracy": depthData.depthDataAccuracy == .absolute ? "absolute" : "relative",
            "depthDataQuality": depthData.depthDataQuality == .high ? "high" : "low",
            "isDepthDataFiltered": depthData.isDepthDataFiltered,
            "nativeDepthDataType": Self.fourCC(depthData.depthDataType),
            "nativeWidth": rawWidth,
            "nativeHeight": rawHeight,
            "exifOrientation": exifOrientation,
            "rawFloat32Format": "IEEE-754 little-endian Float32, row-major, meters",
            "uprightMMFloat32Format": "IEEE-754 little-endian Float32, row-major, upright millimetres (NaN = invalid)",
            "upright16BitPNGFormat": "16-bit grayscale PNG, pixel value = millimetres (0 = invalid)"
        ]
        if let uprightWidth, let uprightHeight {
            root["uprightWidth"] = uprightWidth
            root["uprightHeight"] = uprightHeight
        }
        if let auxiliaryType {
            root["auxiliaryDataType"] = auxiliaryType
        }
        if let cal = depthData.cameraCalibrationData {
            let k = cal.intrinsicMatrix
            let e = cal.extrinsicMatrix
            let ref = cal.intrinsicMatrixReferenceDimensions
            var calDict: [String: Any] = [
                "intrinsicMatrix": [
                    [Double(k.columns.0.x), Double(k.columns.1.x), Double(k.columns.2.x)],
                    [Double(k.columns.0.y), Double(k.columns.1.y), Double(k.columns.2.y)],
                    [Double(k.columns.0.z), Double(k.columns.1.z), Double(k.columns.2.z)]
                ],
                "extrinsicMatrix": [
                    [Double(e.columns.0.x), Double(e.columns.1.x), Double(e.columns.2.x), Double(e.columns.3.x)],
                    [Double(e.columns.0.y), Double(e.columns.1.y), Double(e.columns.2.y), Double(e.columns.3.y)],
                    [Double(e.columns.0.z), Double(e.columns.1.z), Double(e.columns.2.z), Double(e.columns.3.z)]
                ],
                "intrinsicMatrixReferenceDimensions": [
                    "width": Double(ref.width),
                    "height": Double(ref.height)
                ],
                "pixelSizeMM": Double(cal.pixelSize),
                "lensDistortionCenter": [
                    "x": Double(cal.lensDistortionCenter.x),
                    "y": Double(cal.lensDistortionCenter.y)
                ]
            ]
            if let lut = cal.lensDistortionLookupTable {
                calDict["lensDistortionLookupTable"] = Self.floatArray(from: lut)
            }
            if let invLut = cal.inverseLensDistortionLookupTable {
                calDict["inverseLensDistortionLookupTable"] = Self.floatArray(from: invLut)
            }
            root["cameraCalibrationData"] = calDict
        }
        return encodeJSONObject(root)
    }

    private static func floatArray(from data: Data) -> [Double] {
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Float.self)
            return (0..<count).map { Double(ptr[$0]) }
        }
    }

    private static func fourCC(_ code: OSType) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? String(code)
    }

    private static func fileExtension(for data: Data) -> String {
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let type = CGImageSourceGetType(src) as String? {
            if type.contains("heic") || type.contains("heif") { return "heic" }
            if type.contains("png") { return "png" }
            if type.contains("dng") || type.contains("raw") { return "dng" }
            if type.contains("jpeg") || type.contains("jpg") { return "jpg" }
        }
        return "jpg"
    }

    // Restrict shared metadata to optical measurements. Never share a
    // camera roll's GPS, author, device serial, captions or maker notes.
    static func safeImageProperties(_ bytes: Data) -> Data? {
        guard let props = extractImageProperties(from: bytes) else { return nil }
        var safe = props.filter { ["PixelWidth", "PixelHeight", "Orientation", "Depth"].contains($0.key) }
        if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            safe["optics"] = exif.filter {
                ["FocalLength", "FocalLenIn35mmFilm", "FNumber", "ExposureTime", "ISOSpeedRatings", "DigitalZoomRatio"].contains($0.key)
            }
        }
        return encodeJSONObject(safe)
    }

    static func shareableImage(_ bytes: Data, name: String) -> (String, Data)? {
        guard let src = CGImageSourceCreateWithData(bytes as CFData, nil), let type = CGImageSourceGetType(src) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(src)
        let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any]
        let orientation = props?[kCGImagePropertyOrientation as String] as? Int ?? 1
        let copy = NSMutableData()
        // Set orientation inside replacement metadata. ImageIO rejects passing
        // kCGImageDestinationOrientation and kCGImageDestinationMetadata together.
        let metadata = CGImageMetadataCreateMutable()
        CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyTIFFDictionary,
            kCGImagePropertyTIFFOrientation, NSNumber(value: orientation))
        // Lossless metadata rewrite for JPEG/HEIC. Other containers get a
        // single lossless frame with the same pixel dimensions.
        if [UTType.jpeg.identifier, UTType.heic.identifier].contains(type as String),
           let dest = CGImageDestinationCreateWithData(copy, type, 1, nil),
           CGImageDestinationCopyImageSource(dest, src, [
                kCGImageDestinationMetadata: metadata
           ] as CFDictionary, nil),
           let clean = extractImageProperties(from: copy as Data),
           clean[kCGImagePropertyGPSDictionary as String] == nil,
           (clean[kCGImagePropertyOrientation as String] as? Int ?? 1) == orientation {
            return (name, copy as Data)
        }
        let png = NSMutableData()
        guard let image = CGImageSourceCreateImageAtIndex(src, index, nil),
              let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return ("original_photo.png", png as Data)
    }

    private static func extractImageProperties(from data: Data) -> [String: Any]? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let idx = CGImageSourceGetPrimaryImageIndex(src)
        return CGImageSourceCopyPropertiesAtIndex(src, idx, nil) as? [String: Any]
    }

    static func encodeJSONObject(_ value: Any) -> Data? {
        let sanitized = sanitizeForJSON(value)
        guard JSONSerialization.isValidJSONObject(sanitized) else { return nil }
        return try? JSONSerialization.data(
            withJSONObject: sanitized,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func sanitizeForJSON(_ value: Any) -> Any {
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                out[String(describing: k)] = sanitizeForJSON(v)
            }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map(sanitizeForJSON)
        }
        if let num = value as? NSNumber {
            let d = num.doubleValue
            return d.isFinite ? num : "\(d)"
        }
        if let str = value as? String { return str }
        if let date = value as? Date { return ISO8601DateFormatter().string(from: date) }
        if let data = value as? Data { return "<Data \(data.count) bytes>" }
        return String(describing: value)
    }
}

// ARKit returns pixel buffers rather than a camera file. Preserve the full
// image and native depth rows (including invalid pixels), never a UI preview.
struct ARScanFrame: @unchecked Sendable {
    let image: CGImage
    let depth, confidence: Data?
    let width, height, orientation: Int
    let calibration: Data?
    let capturedAt = Date()

    func archive() -> DebugRawCapture? {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return DebugRawCapture(capturedAt: capturedAt, originalFileData: bytes as Data, originalFileExtension: "png",
            exifOrientation: orientation,
            rawDepthWidth: depth == nil ? nil : width, rawDepthHeight: depth == nil ? nil : height,
            rawDepthMetersFloat32: depth,
            uprightDepthWidth: depth == nil ? nil : (orientation == 6 ? height : width),
            uprightDepthHeight: depth == nil ? nil : (orientation == 6 ? width : height),
            auxiliaryDepthPlist: nil,
            auxiliaryDataType: nil, calibrationJSON: calibration, confidence: confidence)
    }
}

// One per attempt. Parallel work shares a monotonic origin; marks are elapsed
// milliseconds, not additive durations. No receipt, token or request body.
final class ScanTimeline: @unchecked Sendable {
    struct Mark: Codable {
        let stage: String
        let offsetMS: Double
    }
    private let lock = NSLock()
    private let origin = DispatchTime.now().uptimeNanoseconds
    let startedAtMS = Date().timeIntervalSince1970 * 1000
    private var marks = [Mark]()
    private var maps = [String: Data]()
    private var rejected: [PortionNeuralEstimator.Pass]?
    func reject(_ passes: [PortionNeuralEstimator.Pass], reason: String) {
        lock.withLock { rejected = passes }
        mark("device.rejected." + reason)
    }
    var rejectedPasses: [PortionNeuralEstimator.Pass]? { lock.withLock { rejected } }

    func mark(_ stage: String) {
        lock.withLock {
            let delta = DispatchTime.now().uptimeNanoseconds - origin
            marks.append(Mark(stage: stage, offsetMS: Double(delta) / 1e6))
        }
    }
    var events: [Mark] { lock.withLock { marks } }

    func record(_ name: String, _ values: [Float]) {
        lock.withLock { maps[name] = values.withUnsafeBytes { Data($0) } }
    }

    func drainMaps() -> [String: Data] {
        lock.withLock {
            defer { maps.removeAll() }
            return maps
        }
    }
}

// Local only. Do not serialize ScanInput or the HTTP request: either can
// contain unrelated history, authentication or unbounded image bytes.
struct ScanCalculation: Encodable {
    let version = 1
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    let startedAtMS: Double
    let timeline: [ScanTimeline.Mark]
    let resumed: Bool
    let mode: ScanMode
    let source: ScanSource
    let selection: String
    let description, correction, barcode: String?
    let homeDefaults: [String]
    let inputPixels: [Int]?
    let depthOrigin, depthNote: String?
    let server: ScanValue?
    let metadata: ScanMetadata?
    let serverFood: FoodNutrients?
    let reference: MealReference?
    let editScale: Double
    let goalFactor: Double
    let portionScale: Double?
    let displayedFood: FoodNutrients
}

struct PortionChange: Encodable {
    let changedAtMS: Double
    let scale: Double
    let label: String
    let before, after: FoodNutrients
}

struct IncompleteScanAttempt: Encodable {
    let startedAtMS: Double
    let timeline: [ScanTimeline.Mark]
    let mode: ScanMode
    let source: ScanSource
    let selection: String
    let description, correction, barcode: String?
    let outcome, question: String?
    let server: ScanValue?
    let serverFood: FoodNutrients?
}

struct ScanDeviceInput: Encodable {
    let startedAtMS: Double
    let timeline: [ScanTimeline.Mark]
    let inputPixels: [Int]?
    let depthOrigin, depthNote: String?
    let camera: CameraSample.Evidence?
    let deviceModels: PortionNeuralEstimator.Estimate?
    let rejectedPasses: [PortionNeuralEstimator.Pass]?
    let recentMatch: RecentScanContext?
}

/// Raw captures rotate independently of the small, per-meal calculation files.
final class DebugCaptureStore: @unchecked Sendable {
    static let shared = DebugCaptureStore()

    struct StoredManifest: Codable, Equatable, Sendable {
        let scanId: String
        let capturedAt: Date
        let originalFileName: String
        let hasFullLiDAR: Bool
        let rawDepthWidth: Int?
        let rawDepthHeight: Int?
        let uprightDepthWidth: Int?
        let uprightDepthHeight: Int?
        let exifOrientation: Int?
    }

    private let queue = DispatchQueue(label: "macroscan.debug.capture.store", qos: .utility)
    private let maxStoredCaptures = 24
    private let byteBudget: Int
    private let baseURL: URL

    init(baseURL: URL? = nil, byteBudget: Int = 96 * 1024 * 1024) {
        self.baseURL = baseURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacroScan", isDirectory: true)
        self.byteBudget = byteBudget
    }

    private func directory(_ name: String) -> URL {
        var url = baseURL.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try? url.setResourceValues(flags)
        return url
    }

    private var records: URL { directory("ScanCalculations") }

    private var rootURL: URL { directory("DebugCaptures") }

    private func safeID(_ id: String) -> String {
        guard !id.isEmpty, id != ".", id != ".." else { return "_invalid" }
        return id.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
    }

    private func folderURL(for scanId: String) -> URL {
        rootURL.appendingPathComponent(safeID(scanId), isDirectory: true)
    }

    private func calculationURL(_ id: String) -> URL {
        records.appendingPathComponent(safeID(id), isDirectory: true)
    }

    // JSON compresses particularly well for the aligned millimetre grid.
    // No lossy precision conversion. Keep invalid model outputs diagnosable.
    func saveCalculation<T: Encodable>(_ value: T, name: String, for id: String) {
        queue.async {
            let encoder = JSONEncoder()
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
            guard let data = try? encoder.encode(value) else { return }
            let url = self.calculationURL(id)
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try Self.writeCompressed(data, to: url.appendingPathComponent(self.safeID(name)))
            } catch { /* Never block logging a meal on a diagnostic write. */ }
        }
    }

    private static func writeCompressed(_ data: Data, to url: URL) throws {
        let compressed = try (data as NSData).compressed(using: .lzfse) as Data
        try compressed.write(to: url.appendingPathExtension("lzfse"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func calculations(for id: String) -> [(name: String, data: Data)] {
        queue.sync { decodedFiles(in: calculationURL(id)) }
    }

    func saveTensors(_ buffers: [String: Data], for id: String) {
        guard !buffers.isEmpty else { return }
        queue.async {
            let dir = self.folderURL(for: id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, bytes) in buffers {
                try? Self.writeCompressed(bytes, to: dir.appendingPathComponent(self.safeID(name) + ".f32"))
            }
            self.pruneOldCapturesLocked(keeping: dir)
        }
    }

    func saveFrame(_ frame: ARScanFrame, for id: String) {
        queue.async {
            autoreleasepool {
                if let capture = frame.archive() { self.writeCapture(capture, for: id) }
            }
        }
    }

    func hasRawCapture(for scanId: String) -> Bool {
        let manifest = folderURL(for: scanId).appendingPathComponent("manifest.json")
        return FileManager.default.fileExists(atPath: manifest.path)
    }

    func manifest(for scanId: String) -> StoredManifest? {
        let url = folderURL(for: scanId).appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StoredManifest.self, from: data)
    }

    func save(_ capture: DebugRawCapture, for scanId: String) {
        queue.async { self.writeCapture(capture, for: scanId) }
    }

    private func writeCapture(_ capture: DebugRawCapture, for scanId: String) {
        let dir = folderURL(for: scanId)
        guard capture.originalFileData.count <= byteBudget else { return }
        try? FileManager.default.removeItem(at: dir)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let origName = "original_photo.\(capture.originalFileExtension)"
            try capture.originalFileData.write(to: dir.appendingPathComponent(origName), options: .atomic)

            // A single native depth buffer is sufficient. Derive upright
            // maps and preview PNGs only on export, never keep duplicate grids.
            if let raw = capture.rawDepthMetersFloat32 {
                try Self.writeCompressed(raw, to: dir.appendingPathComponent("lidar_depth_raw_meters_float32.bin"))
            }
            if let confidence = capture.confidence {
                try Self.writeCompressed(confidence, to: dir.appendingPathComponent("lidar_confidence_uint8.bin"))
            }
            if let aux = capture.auxiliaryDepthPlist {
                try Self.writeCompressed(aux, to: dir.appendingPathComponent("lidar_auxiliary_data.plist"))
            }
            if let cal = capture.calibrationJSON {
                try cal.write(to: dir.appendingPathComponent("lidar_calibration.json"), options: .atomic)
            }

            let manifest = StoredManifest(
                scanId: scanId,
                capturedAt: capture.capturedAt,
                originalFileName: origName,
                hasFullLiDAR: capture.hasFullLiDAR,
                rawDepthWidth: capture.rawDepthWidth,
                rawDepthHeight: capture.rawDepthHeight,
                uprightDepthWidth: capture.uprightDepthWidth,
                uprightDepthHeight: capture.uprightDepthHeight,
                exifOrientation: capture.exifOrientation
            )
            let encoded = try JSONEncoder().encode(manifest)
            try encoded.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
            self.pruneOldCapturesLocked(keeping: dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func carryAttempts(from oldID: String, to id: String) {
        queue.async {
            let from = self.calculationURL(oldID), to = self.calculationURL(id)
            let files = (try? FileManager.default.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? []
            try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            for file in files where file.lastPathComponent.hasPrefix("attempt_") {
                try? FileManager.default.copyItem(at: file, to: to.appendingPathComponent(file.lastPathComponent))
            }
        }
    }

    /// Copies an existing raw capture when a meal is edited/corrected under a new `scanId`.
    func cloneCapture(from oldScanId: String, to newScanId: String, previousJPEG: String? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            let src = self.folderURL(for: oldScanId)
            let dst = self.folderURL(for: newScanId)
            guard oldScanId != newScanId else { return }
            // Copy each compressed record once. Revision files are flat,
            // never recursive snapshots of the whole preceding archive.
            let from = self.calculationURL(oldScanId), to = self.calculationURL(newScanId)
            try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            let files = (try? FileManager.default.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? []
            let edited = files.contains { $0.lastPathComponent == "original_calculation.json.lzfse" }
            let prefix = edited ? "revision_" + self.safeID(oldScanId) + "_" : "original_"
            for file in files where file.pathExtension == "lzfse" {
                let name = file.lastPathComponent
                let current = name == "calculation.json.lzfse" || name == "input.json.lzfse"
                try? FileManager.default.copyItem(at: file, to: to.appendingPathComponent(current ? prefix + name : name))
            }
            if FileManager.default.fileExists(atPath: src.path) {
                try? FileManager.default.removeItem(at: dst)
                try? FileManager.default.copyItem(at: src, to: dst)
            }
            // The journal retains only the latest JPEG. Keep the exact previous
            // input when the app re-encodes a correction or a rescan.
            if let previousJPEG, let data = Data(base64Encoded: previousJPEG), data.starts(with: [0xff, 0xd8]) {
                try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
                try? data.write(to: dst.appendingPathComponent(prefix + "scan_photo.jpg"), options: .atomic)
            }
            if var manifest = self.manifest(for: newScanId) {
                manifest = StoredManifest(
                    scanId: newScanId,
                    capturedAt: manifest.capturedAt,
                    originalFileName: manifest.originalFileName,
                    hasFullLiDAR: manifest.hasFullLiDAR,
                    rawDepthWidth: manifest.rawDepthWidth,
                    rawDepthHeight: manifest.rawDepthHeight,
                    uprightDepthWidth: manifest.uprightDepthWidth,
                    uprightDepthHeight: manifest.uprightDepthHeight,
                    exifOrientation: manifest.exifOrientation
                )
                if let encoded = try? JSONEncoder().encode(manifest) {
                    try? encoded.write(to: dst.appendingPathComponent("manifest.json"), options: .atomic)
                }
            }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dst.path)
            self.pruneOldCapturesLocked(keeping: dst)
        }
    }

    func removeCapture(for scanId: String) {
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.folderURL(for: scanId))
            try? FileManager.default.removeItem(at: self.calculationURL(scanId))
        }
    }

    func clearAll() {
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.rootURL)
            try? FileManager.default.removeItem(at: self.records)
        }
    }

    private func decodedFiles(in dir: URL) -> [(name: String, data: Data)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            guard url.lastPathComponent != "manifest.json", let data = try? Data(contentsOf: url) else { return nil }
            if url.pathExtension == "lzfse" {
                guard let original = try? (data as NSData).decompressed(using: .lzfse) else { return nil }
                return (url.deletingPathExtension().lastPathComponent, original as Data)
            }
            return (url.lastPathComponent, data)
        }
    }

    func storedFiles(for scanId: String) -> [(name: String, data: Data)] {
        queue.sync {
            var files = decodedFiles(in: folderURL(for: scanId))
            guard let m = manifest(for: scanId) else { return files }
            let dimensions = files.first { $0.name == m.originalFileName }.flatMap {
                DebugRawCapture.safeImageProperties($0.data)
            }
            files.removeAll { $0.name == "camera_metadata.json" }
            if let dimensions { files.append(("camera_metadata.json", dimensions)) }
            if let w = m.rawDepthWidth, let h = m.rawDepthHeight,
               let buffer = files.first(where: { $0.name == "lidar_depth_raw_meters_float32.bin" })?.data,
               !files.contains(where: { $0.name == "lidar_depth_upright_mm_float32.bin" }) {
                if let map = DebugRawCapture.orientedDepth(buffer, width: w, height: h, orientation: m.exifOrientation ?? 1) {
                    files.append(("lidar_depth_upright_mm_float32.bin", map.distancesMM.withUnsafeBytes { Data($0) }))
                    if let png = DebugRawCapture.encode16BitDepthPNG(width: map.width, height: map.height, distancesMM: map.distancesMM) {
                        files.append(("lidar_depth_upright_mm_16bit.png", png))
                    }
                }
            }
            return files
        }
    }

    private func byteCount(_ directory: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func storedBytes(for id: String) -> Int {
        queue.sync { byteCount(folderURL(for: id)) + byteCount(calculationURL(id)) }
    }

    private func pruneOldCapturesLocked(keeping newest: URL) {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = dirs.sorted { a, b in
            if a.lastPathComponent == newest.lastPathComponent { return b.lastPathComponent != newest.lastPathComponent }
            if b.lastPathComponent == newest.lastPathComponent { return false }
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        var available = byteBudget
        for (index, dir) in sorted.enumerated() {
            let bytes = byteCount(dir)
            if index >= maxStoredCaptures || bytes > available {
                try? FileManager.default.removeItem(at: dir)
            } else {
                available -= bytes
            }
        }
    }
}

/// Builds a self-contained `.zip` archive of a scan (original camera photo, full LiDAR float32 + 16-bit PNG
/// + Apple AVDepthData plist + calibration JSON, Vision/Depth Pro 2 maps if available, and meal/scan JSON).
enum DebugScanExporter {
    struct ExportEntry {
        let path: String
        let data: Data
    }

    static func buildExportZip(
        scanId: String,
        meal: MealEntry?,
        debugRecord: ScanDebugRecord?,
        pendingJPEG: String? = nil
    ) throws -> URL {
        var entries: [ExportEntry] = []
        var existingPaths = Set<String>()

        func add(_ path: String, _ data: Data?) {
            guard let data, !data.isEmpty, !existingPaths.contains(path) else { return }
            existingPaths.insert(path)
            entries.append(ExportEntry(path: path, data: data))
        }

        // 1. Persisted raw camera file + full native LiDAR files (highest fidelity)
        let store = DebugCaptureStore.shared
        for file in store.calculations(for: scanId) { add(file.name, file.data) }
        for file in store.storedFiles(for: scanId) {
            if file.name.hasPrefix("original_photo.") {
                if let (path, bytes) = DebugRawCapture.shareableImage(file.data, name: file.name) {
                    add(path, bytes)
                }
            } else {
                add(file.name, file.data)
            }
        }
        let manifest = store.manifest(for: scanId)

        // Keep the exact request JPEG even when the native capture is available.
        if let uri = meal?.imageUri ?? pendingJPEG, let decoded = Data(base64Encoded: uri) {
            add("scan_photo.jpg", decoded)
        } else if let recordPhoto = debugRecord?.photoImage, let jpg = recordPhoto.jpegData(compressionQuality: 0.96) {
            add("preview.jpg", jpg)
        }

        // 3. In-memory LiDAR / Vision / Depth Pro 2 comparison maps & heatmaps
        if let rec = debugRecord {
            if let hi = rec.hiResDepth {
                add("depth_maps/lidar_hires_\(hi.width)x\(hi.height)_mm_float32.bin",
                    hi.distancesMM.withUnsafeBufferPointer { Data(buffer: $0) })
                if !existingPaths.contains("lidar_depth_upright_mm_16bit.png") {
                    add("depth_maps/lidar_hires_mm_16bit.png",
                        DebugRawCapture.encode16BitDepthPNG(width: hi.width, height: hi.height, distancesMM: hi.distancesMM))
                }
            } else if let raw = rec.uprightDepth {
                add("depth_maps/lidar_80x60_\(raw.width)x\(raw.height)_mm_float32.bin",
                    raw.distancesMM.withUnsafeBufferPointer { Data(buffer: $0) })
            }
            if let heat = (rec.hiResHeatmapImage ?? rec.depthHeatmapImage)?.pngData() {
                add("depth_maps/lidar_heatmap.png", heat)
            }
            if let grid = rec.serverGrid,
               let gridData = try? JSONEncoder().encode(grid) {
                add("depth_maps/server_grid_\(grid.columns)x\(grid.rows).json", gridData)
            }
            if let salImg = rec.saliencyHeatmapImage?.pngData() {
                add("depth_maps/macronet_saliency_12x12.png", salImg)
            }
            if let topoImg = rec.realityOverlayImage?.pngData() {
                add("depth_maps/reality_topo_overlay.png", topoImg)
            }
            add("scan_payload_redacted.json", Data(rec.redactedPayloadJSON.utf8))
        }

        // 4. Meal & scan summary JSON
        var summary: [String: Any] = [
            "scanId": scanId,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "hasOriginalCameraCapture": existingPaths.contains { $0.hasPrefix("original_photo.") },
            "hasFullLiDAR": manifest?.hasFullLiDAR ?? false
        ]
        if let manifest {
            summary["capturedAtMS"] = manifest.capturedAt.timeIntervalSince1970 * 1000
            summary["originalFileName"] = existingPaths.first { $0.hasPrefix("original_photo.") }
            summary["capturedAt"] = ISO8601DateFormatter().string(from: manifest.capturedAt)
            if let rw = manifest.rawDepthWidth, let rh = manifest.rawDepthHeight {
                summary["rawLiDARResolution"] = "\(rw)x\(rh)"
            }
            if let uw = manifest.uprightDepthWidth, let uh = manifest.uprightDepthHeight {
                summary["uprightLiDARResolution"] = "\(uw)x\(uh)"
            }
            if let orient = manifest.exifOrientation {
                summary["exifOrientation"] = orient
            }
        }
        if let meal {
            var mealDict: [String: Any] = [
                "productName": meal.displayTitle,
                "date": meal.date,
                "calories": meal.calories,
                "protein": meal.protein,
                "carbs": meal.carbs,
                "fat": meal.fat,
                "fiber": meal.fiber,
                "sodium": meal.sodium
            ]
            if let model = meal.modelUsed { mealDict["modelUsed"] = model }
            if let ingredients = meal.nutrients.ingredients {
                mealDict["ingredients"] = ingredients.map { ing -> [String: Any] in
                    var d: [String: Any] = ["name": ing.name]
                    if let g = ing.grams { d["grams"] = g }
                    if let desc = ing.description { d["description"] = desc }
                    return d
                }
            }
            summary["meal"] = mealDict
        }
        if let rec = debugRecord {
            summary["mode"] = rec.mode.rawValue
            summary["source"] = rec.source.rawValue
            summary["depthOrigin"] = rec.depthOrigin.rawValue
            summary["depthStatusNote"] = rec.depthStatusNote
            if let stats = rec.surfaceStats {
                summary["surfaceStats"] = [
                    "validCount": stats.validCount,
                    "totalCount": stats.totalCount,
                    "minMM": stats.minMM as Any,
                    "medianMM": stats.medianMM as Any,
                    "maxMM": stats.maxMM as Any,
                    "pitchMM": stats.pitchMM as Any,
                    "tiltDegrees": stats.tiltDegrees as Any,
                    "baseMM": stats.baseMM as Any,
                    "reliefMM": stats.reliefMM as Any
                ]
            }
            if let np = rec.neuralPrior {
                summary["macroNet2026"] = [
                    "grams": np.grams,
                    "calories": np.calories,
                    "sigma": np.sigma,
                    "source": np.source,
                    "usedParallax": rec.usedParallax
                ]
            }
            if let vol = rec.highResVolume {
                summary["highResVolume"] = [
                    "areaCM2": vol.areaCM2,
                    "volAbove10mmCM3": vol.volAbove10mmCM3,
                    "volAbove15mmCM3": vol.volAbove15mmCM3,
                    "maxHeightMM": vol.maxHeightMM
                ]
            }
        }
        if let meal { add("final_nutrients.json", try? JSONEncoder().encode(meal.nutrients)) }
        add("scan_summary.json", DebugRawCapture.encodeJSONObject(summary))

        // 5. Human & Python-friendly README manifest
        let readme = buildReadme(scanId: scanId, manifest: manifest, files: entries.map(\.path))
        add("README.txt", Data(readme.utf8))

        // 6. Write standard ZIP archive to temporary directory for Share Sheet
        let titleSlug = Self.safeSlug(meal?.displayTitle ?? debugRecord?.outcome.productName ?? "scan")
        let stamp = Self.filenameStamp(meal?.parsedDate ?? debugRecord?.capturedAt ?? Date())
        let zipName = "MacroScan_\(titleSlug)_\(stamp)_\(UUID().uuidString.prefix(8)).zip"
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(zipName)
        let zipData = ZipArchiveBuilder.build(entries: entries)
        try zipData.write(to: outURL, options: [.atomic, .completeFileProtection])
        return outURL
    }

    private static func buildReadme(scanId: String, manifest: DebugCaptureStore.StoredManifest?, files: [String]) -> String {
        var lines: [String] = [
            "MacroScan Debug Export Archive",
            "Scan ID: \(scanId)",
            ""
        ]
        if let name = files.first(where: { $0.hasPrefix("original_photo.") }) {
            lines.append("Native resolution capture: " + name + " (personal EXIF removed)")
        } else { lines.append("Native capture unavailable or rotated out of local storage.") }
        if files.contains("scan_photo.jpg") { lines.append("Journal JPEG: scan_photo.jpg") }
        if files.contains(where: { $0.hasPrefix("portion_") }) { lines.append("portion_ files show manual serving changes with before and after values.") }
        if files.contains("final_nutrients.json") { lines.append("final_nutrients.json reflects the entry at export, including any later portion changes.") }
        if files.contains("calculation.json") {
            lines.append("calculation.json: model stages, server result, goal/portion adjustment and displayed nutrients.")
            lines.append("input.json: device predictions and the camera evidence used for this scan, when available.")
            lines.append("original_ and revision_ files preserve earlier estimates. Sort by startedAtMS (Unix milliseconds).")
            if files.contains(where: { $0.hasPrefix("attempt_") }) {
                lines.append("attempt_ files contain earlier requests, interruptions and clarifying questions.")
            }
        }
        if let w = manifest?.rawDepthWidth, let h = manifest?.rawDepthHeight,
           files.contains("lidar_depth_raw_meters_float32.bin") {
            lines.append("Sensor depth: \(w)×\(h), row-major Float32. Check lidar_calibration.json for relative vs absolute depth.")
            lines.append("import numpy as np")
            lines.append("depth = np.fromfile('lidar_depth_raw_meters_float32.bin', dtype='<f4').reshape(\(h), \(w))")
        }
        if files.contains("lidar_confidence_uint8.bin") {
            lines.append("ARKit confidence uses the same sensor rows as depth. UInt8 levels 0 low, 1 medium, 2 high.")
        }
        lines.append("Timeline offsets are monotonic milliseconds since each attempt started. Worker times are milliseconds on its own clock.")
        lines.append("calls[].outputs contains the returned model text and tool arguments before parsing. No private reasoning or authentication data.")
        lines.append("Tensor files are little-endian Float32, rows contiguous, channels first. Each filename specifies its shape.")
        lines.append("Included files:")
        lines.append(contentsOf: files.sorted())
        return lines.joined(separator: "\n") + "\n"
    }

    private static func safeSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let words = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(words)
            .split(separator: "-")
            .prefix(4)
            .joined(separator: "-")
            .lowercased()
        return collapsed.isEmpty ? "scan" : String(collapsed.prefix(32))
    }

    private static func filenameStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }
}

/// Zero-dependency standard ZIP archive builder (Store method 0 + zlib CRC32).
enum ZipArchiveBuilder {
    static func build(entries: [DebugScanExporter.ExportEntry]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var entryCount: UInt16 = 0

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            guard nameData.count <= Int(UInt16.max),
                  entry.data.count <= Int(UInt32.max),
                  archive.count <= Int(UInt32.max) else { continue }

            let crc = crc32Value(entry.data)
            let size = UInt32(entry.data.count)
            let nameLen = UInt16(nameData.count)
            let localOffset = UInt32(archive.count)

            // Local file header
            archive.appendLE(UInt32(0x04034B50))
            archive.appendLE(UInt16(20))       // version needed
            archive.appendLE(UInt16(0x0800))   // UTF-8 filename flag
            archive.appendLE(UInt16(0))        // method: store
            archive.appendLE(UInt16(0))        // mod time
            archive.appendLE(UInt16(0))        // mod date
            archive.appendLE(crc)
            archive.appendLE(size)
            archive.appendLE(size)
            archive.appendLE(nameLen)
            archive.appendLE(UInt16(0))        // extra len
            archive.append(nameData)
            archive.append(entry.data)

            // Central directory header
            centralDirectory.appendLE(UInt32(0x02014B50))
            centralDirectory.appendLE(UInt16(20))     // version made by
            centralDirectory.appendLE(UInt16(20))     // version needed
            centralDirectory.appendLE(UInt16(0x0800)) // UTF-8 flag
            centralDirectory.appendLE(UInt16(0))      // method: store
            centralDirectory.appendLE(UInt16(0))      // mod time
            centralDirectory.appendLE(UInt16(0))      // mod date
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(size)
            centralDirectory.appendLE(size)
            centralDirectory.appendLE(nameLen)
            centralDirectory.appendLE(UInt16(0))      // extra len
            centralDirectory.appendLE(UInt16(0))      // comment len
            centralDirectory.appendLE(UInt16(0))      // disk number
            centralDirectory.appendLE(UInt16(0))      // internal attrs
            centralDirectory.appendLE(UInt32(0))      // external attrs
            centralDirectory.appendLE(localOffset)
            centralDirectory.append(nameData)

            entryCount &+= 1
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory record
        archive.appendLE(UInt32(0x06054B50))
        archive.appendLE(UInt16(0)) // disk number
        archive.appendLE(UInt16(0)) // start disk
        archive.appendLE(entryCount)
        archive.appendLE(entryCount)
        archive.appendLE(cdSize)
        archive.appendLE(cdOffset)
        archive.appendLE(UInt16(0)) // comment len

        return archive
    }

    private static func crc32Value(_ data: Data) -> UInt32 {
        var crc = zlib.crc32(0, nil, 0)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
            var remaining = data.count
            var offset = 0
            while remaining > 0 {
                let chunk = min(remaining, Int(uInt.max))
                crc = zlib.crc32(crc, ptr.advanced(by: offset), uInt(chunk))
                offset += chunk
                remaining -= chunk
            }
        }
        return UInt32(crc)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

/// Native iOS Share Sheet wrapper for exporting debug scan ZIP archives.
struct DebugShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let archives = items.compactMap { $0 as? URL }.filter { $0.isFileURL && $0.pathExtension == "zip" }
        sheet.completionWithItemsHandler = { _, _, _, _ in
            for url in archives { try? FileManager.default.removeItem(at: url) }
        }
        return sheet
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
