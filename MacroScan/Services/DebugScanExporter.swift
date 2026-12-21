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
/// captured exclusively when TestFlight Scan Debug Mode is enabled.
struct DebugRawCapture: Sendable {
    let capturedAt: Date
    let originalFileData: Data
    let originalFileExtension: String
    let rawImagePropertiesJSON: Data?
    let exifOrientation: Int?

    // Full native sensor-resolution LiDAR / AVDepthData fields
    let rawDepthWidth: Int?
    let rawDepthHeight: Int?
    let rawDepthMetersFloat32: Data?
    let uprightDepthWidth: Int?
    let uprightDepthHeight: Int?
    let uprightDepthMMFloat32: Data?
    let uprightDepth16BitPNG: Data?
    let auxiliaryDepthPlist: Data?
    let auxiliaryDataType: String?
    let calibrationJSON: Data?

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
        let propsJSON = Self.encodeJSONObject(imageProps)
        let depthBundle = depthData.map { Self.extractFullDepthBundle(from: $0, exifOrientation: orientation ?? 1) }

        return DebugRawCapture(
            capturedAt: Date(),
            originalFileData: fileData,
            originalFileExtension: ext,
            rawImagePropertiesJSON: propsJSON,
            exifOrientation: orientation,
            rawDepthWidth: depthBundle?.rawWidth,
            rawDepthHeight: depthBundle?.rawHeight,
            rawDepthMetersFloat32: depthBundle?.rawMetersFloat32,
            uprightDepthWidth: depthBundle?.uprightWidth,
            uprightDepthHeight: depthBundle?.uprightHeight,
            uprightDepthMMFloat32: depthBundle?.uprightMMFloat32,
            uprightDepth16BitPNG: depthBundle?.upright16BitPNG,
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
        let propsJSON = Self.encodeJSONObject(imageProps)
        let depthBundle = embeddedDepth.map { Self.extractFullDepthBundle(from: $0, exifOrientation: orientation ?? 1) }

        return DebugRawCapture(
            capturedAt: Date(),
            originalFileData: fileData,
            originalFileExtension: ext,
            rawImagePropertiesJSON: propsJSON,
            exifOrientation: orientation,
            rawDepthWidth: depthBundle?.rawWidth,
            rawDepthHeight: depthBundle?.rawHeight,
            rawDepthMetersFloat32: depthBundle?.rawMetersFloat32,
            uprightDepthWidth: depthBundle?.uprightWidth,
            uprightDepthHeight: depthBundle?.uprightHeight,
            uprightDepthMMFloat32: depthBundle?.uprightMMFloat32,
            uprightDepth16BitPNG: depthBundle?.upright16BitPNG,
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
        let uprightMMFloat32: Data?
        let upright16BitPNG: Data?
        let auxiliaryPlist: Data?
        let auxiliaryType: String?
        let calibrationJSON: Data?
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
        let fmt = CVPixelBufferGetPixelFormatType(pb)

        var rawMeters: [Float] = []
        if fmt == kCVPixelFormatType_DepthFloat32,
           CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess {
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let stride = CVPixelBufferGetBytesPerRow(pb)
                rawMeters.reserveCapacity(rawW * rawH)
                for y in 0..<rawH {
                    let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
                    for x in 0..<rawW {
                        rawMeters.append(row[x])
                    }
                }
            }
        }

        let rawMetersData: Data? = rawMeters.isEmpty ? nil : rawMeters.withUnsafeBufferPointer { buf in
            Data(buffer: buf)
        }

        // 3. Upright EXIF-oriented millimetres Float32 + lossless 16-bit grayscale PNG
        var uprightW: Int? = nil
        var uprightH: Int? = nil
        var uprightMMData: Data? = nil
        var uprightPNG: Data? = nil

        if !rawMeters.isEmpty {
            let mmValues = rawMeters.map { $0.isFinite && $0 > 0 ? $0 * 1000.0 : Float.nan }
            if let oriented = CameraSample.orientGrid(width: rawW, height: rawH, values: mmValues, orientation: exifOrientation) {
                uprightW = oriented.width
                uprightH = oriented.height
                uprightMMData = oriented.distancesMM.withUnsafeBufferPointer { Data(buffer: $0) }
                uprightPNG = Self.encode16BitDepthPNG(width: oriented.width, height: oriented.height, distancesMM: oriented.distancesMM)
            }
        }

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
            uprightMMFloat32: uprightMMData,
            upright16BitPNG: uprightPNG,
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

/// Manages local-only Debug Mode raw capture archives in `Application Support/MacroScan/DebugCaptures/`.
/// Only populated when Scan Debug Mode is ON; completely wiped when Debug Mode is turned OFF or account is deleted.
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

    private var rootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacroScan", isDirectory: true)
            .appendingPathComponent("DebugCaptures", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func folderURL(for scanId: String) -> URL {
        let safe = scanId.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return rootURL.appendingPathComponent(safe, isDirectory: true)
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
        queue.async { [weak self] in
            guard let self else { return }
            let dir = self.folderURL(for: scanId)
            try? FileManager.default.removeItem(at: dir)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let origName = "original_photo.\(capture.originalFileExtension)"
                try capture.originalFileData.write(to: dir.appendingPathComponent(origName), options: .atomic)

                if let meta = capture.rawImagePropertiesJSON {
                    try meta.write(to: dir.appendingPathComponent("camera_metadata.json"), options: .atomic)
                }
                if let rawDepth = capture.rawDepthMetersFloat32 {
                    try rawDepth.write(to: dir.appendingPathComponent("lidar_depth_raw_meters_float32.bin"), options: .atomic)
                }
                if let upDepth = capture.uprightDepthMMFloat32 {
                    try upDepth.write(to: dir.appendingPathComponent("lidar_depth_upright_mm_float32.bin"), options: .atomic)
                }
                if let upPNG = capture.uprightDepth16BitPNG {
                    try upPNG.write(to: dir.appendingPathComponent("lidar_depth_upright_mm_16bit.png"), options: .atomic)
                }
                if let auxPlist = capture.auxiliaryDepthPlist {
                    try auxPlist.write(to: dir.appendingPathComponent("lidar_auxiliary_data.plist"), options: .atomic)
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
                self.pruneOldCapturesLocked()
            } catch {
                // Best-effort debug archive; never impact normal scan flow.
            }
        }
    }

    /// Saves or refreshes the scan summary metadata (server grid, depthDebug, redacted payload) beside the raw capture.
    func saveScanMetadataJSON(_ json: Data, for scanId: String) {
        queue.async { [weak self] in
            guard let self else { return }
            let dir = self.folderURL(for: scanId)
            guard FileManager.default.fileExists(atPath: dir.path) else { return }
            try? json.write(to: dir.appendingPathComponent("scan_debug_metadata.json"), options: .atomic)
        }
    }

    /// Copies an existing raw capture when a meal is edited/corrected under a new `scanId`.
    func cloneCapture(from oldScanId: String, to newScanId: String) {
        queue.async { [weak self] in
            guard let self else { return }
            let src = self.folderURL(for: oldScanId)
            let dst = self.folderURL(for: newScanId)
            guard FileManager.default.fileExists(atPath: src.path), oldScanId != newScanId else { return }
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.copyItem(at: src, to: dst)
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
        }
    }

    func removeCapture(for scanId: String) {
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.folderURL(for: scanId))
        }
    }

    func clearAll() {
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.rootURL)
        }
    }

    func storedFiles(for scanId: String) -> [(name: String, data: Data)] {
        queue.sync {
            let dir = folderURL(for: scanId)
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey]
            ) else { return [] }
            return items.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
                guard url.lastPathComponent != "manifest.json",
                      let data = try? Data(contentsOf: url) else { return nil }
                return (url.lastPathComponent, data)
            }
        }
    }

    private func pruneOldCapturesLocked() {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: [.contentModificationDateKey]
        ), dirs.count > maxStoredCaptures else { return }
        let sorted = dirs.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for old in sorted.dropFirst(maxStoredCaptures) {
            try? FileManager.default.removeItem(at: old)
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
        debugRecord: ScanDebugRecord?
    ) throws -> URL {
        var entries: [ExportEntry] = []
        var existingPaths = Set<String>()

        func add(_ path: String, _ data: Data?) {
            guard let data, !data.isEmpty, !existingPaths.contains(path) else { return }
            existingPaths.insert(path)
            entries.append(ExportEntry(path: path, data: data))
        }

        // 1. Persisted raw camera file + full native LiDAR files (highest fidelity)
        let manifest = DebugCaptureStore.shared.manifest(for: scanId)
        for file in DebugCaptureStore.shared.storedFiles(for: scanId) {
            add(file.name, file.data)
        }

        // 2. Fallback photo if this history scan predates raw capture archiving
        if !existingPaths.contains(where: { $0.hasPrefix("original_photo.") }) {
            if let recordPhoto = debugRecord?.photoImage, let jpg = recordPhoto.jpegData(compressionQuality: 0.96) {
                add("scan_photo.jpg", jpg)
            } else if let uri = meal?.imageUri, let decoded = Data(base64Encoded: uri) {
                add("scan_photo.jpg", decoded)
            }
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
            if let vision = rec.visionDepth {
                add("depth_maps/vision_\(vision.width)x\(vision.height)_mm_float32.bin",
                    vision.distancesMM.withUnsafeBufferPointer { Data(buffer: $0) })
                add("depth_maps/vision_mm_16bit.png",
                    DebugRawCapture.encode16BitDepthPNG(width: vision.width, height: vision.height, distancesMM: vision.distancesMM))
                add("depth_maps/vision_heatmap.png", vision.heatmapImage?.pngData())
            }
            if let dp2 = rec.depthPro2Depth {
                add("depth_maps/depthpro2_\(dp2.width)x\(dp2.height)_mm_float32.bin",
                    dp2.distancesMM.withUnsafeBufferPointer { Data(buffer: $0) })
                add("depth_maps/depthpro2_mm_16bit.png",
                    DebugRawCapture.encode16BitDepthPNG(width: dp2.width, height: dp2.height, distancesMM: dp2.distancesMM))
                add("depth_maps/depthpro2_heatmap.png", dp2.heatmapImage?.pngData())
            }
            add("scan_payload_redacted.json", Data(rec.redactedPayloadJSON.utf8))
        }

        // 4. Meal & scan summary JSON
        var summary: [String: Any] = [
            "scanId": scanId,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "hasOriginalCameraCapture": manifest != nil,
            "hasFullLiDAR": manifest?.hasFullLiDAR ?? false
        ]
        if let manifest {
            summary["originalFileName"] = manifest.originalFileName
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
            if let vision = rec.visionDepth {
                summary["appleVisionDepth"] = [
                    "width": vision.width,
                    "height": vision.height,
                    "medianMM": vision.medianMM,
                    "p05MM": vision.p05MM,
                    "p95MM": vision.p95MM,
                    "inferenceMS": vision.inferenceMS as Any,
                    "subtitle": vision.subtitle
                ]
            }
            if let dp2 = rec.depthPro2Depth {
                summary["depthPro2"] = [
                    "width": dp2.width,
                    "height": dp2.height,
                    "medianMM": dp2.medianMM,
                    "p05MM": dp2.p05MM,
                    "p95MM": dp2.p95MM,
                    "inferenceMS": dp2.inferenceMS as Any,
                    "subtitle": dp2.subtitle
                ]
            }
        }
        add("scan_summary.json", DebugRawCapture.encodeJSONObject(summary))

        // 5. Human & Python-friendly README manifest
        let readme = buildReadme(scanId: scanId, manifest: manifest, files: entries.map(\.path))
        add("README.txt", Data(readme.utf8))

        // 6. Write standard ZIP archive to temporary directory for Share Sheet
        let titleSlug = Self.safeSlug(meal?.displayTitle ?? debugRecord?.outcome.productName ?? "scan")
        let stamp = Self.filenameStamp(meal?.parsedDate ?? debugRecord?.capturedAt ?? Date())
        let zipName = "MacroScan_\(titleSlug)_\(stamp).zip"
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(zipName)
        let zipData = ZipArchiveBuilder.build(entries: entries)
        try zipData.write(to: outURL, options: .atomic)
        return outURL
    }

    private static func buildReadme(scanId: String, manifest: DebugCaptureStore.StoredManifest?, files: [String]) -> String {
        var lines: [String] = [
            "MacroScan Debug Export Archive",
            "Scan ID: \(scanId)",
            ""
        ]
        if let m = manifest {
            lines.append("Original Photo: \(m.originalFileName) (untouched camera/library file, includes full EXIF & embedded depth when captured on LiDAR)")
            if let rw = m.rawDepthWidth, let rh = m.rawDepthHeight {
                lines.append("Raw LiDAR Depth: \(rw)x\(rh) Float32 little-endian meters (lidar_depth_raw_meters_float32.bin)")
            }
            if let uw = m.uprightDepthWidth, let uh = m.uprightDepthHeight {
                lines.append("Upright LiDAR Depth: \(uw)x\(uh) Float32 little-endian mm (lidar_depth_upright_mm_float32.bin) & 16-bit PNG (lidar_depth_upright_mm_16bit.png)")
            }
            lines.append("Calibration & Intrinsics: lidar_calibration.json + lossless Apple plist lidar_auxiliary_data.plist")
        } else {
            lines.append("Note: This history entry was logged before Debug Mode raw capture was active, so only the stored meal photo and metadata are included.")
        }
        lines.append("")
        lines.append("Included files:")
        for f in files.sorted() {
            lines.append("  - \(f)")
        }
        lines.append("")
        lines.append("Python quick load:")
        lines.append("  import json, numpy as np")
        lines.append("  cal = json.load(open('lidar_calibration.json'))")
        lines.append("  depth_m = np.fromfile('lidar_depth_raw_meters_float32.bin', dtype='<f4').reshape(cal['nativeHeight'], cal['nativeWidth'])")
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
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
