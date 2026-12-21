import Accelerate
import Foundation
#if os(iOS)
  import UIKit
#endif

// Calibrated on public Nutrition5k plates. Both the signed byte centers and
// the query stay on device. See service/benchmark/fit_camera.py.
struct CameraMassKernel: Sendable {
  static let bundled: CameraMassKernel? = {
    #if os(iOS)
      guard let asset = NSDataAsset(name: "CameraMass") else { return nil }
      return CameraMassKernel(data: asset.data)
    #else
      return nil
    #endif
  }()

  private static let depthCount = 52, visionCount = 768
  private static let width = depthCount + visionCount
  private let bias: Float
  private let mean, scale, weights, centers: [Float]

  init?(data: Data) {
    guard data.count >= 12, data.prefix(4) == Data("MSK1".utf8) else { return nil }
    let count = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
    let header = 12 + (2 * Self.width + count) * 4
    guard (1...4096).contains(count), data.count == header + count * Self.width else { return nil }
    let values = data.withUnsafeBytes { raw in
      stride(from: 8, to: header, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
    }
    guard values.allSatisfy(\.isFinite) else { return nil }
    bias = values[0]
    mean = Array(values[1...Self.width])
    scale = Array(values[(1 + Self.width)...(2 * Self.width)])
    weights = Array(values.suffix(count))
    centers = data.dropFirst(header).map { Float(Int8(bitPattern: $0)) }
  }

  struct RefinementDiagnostics: Sendable, Equatable {
    let grams: Int
    let applied: Bool
    let rawGrams: Double?
    let depthMatch: Float
    let visionMatch: Float
    let skipReason: String?
  }

  func refine(features: [Float], baseline: Int) -> Int {
    refineDetailed(features: features, baseline: baseline).grams
  }

  func refineDetailed(features: [Float], baseline: Int) -> RefinementDiagnostics {
    guard features.count == Self.width, features.allSatisfy(\.isFinite) else {
      return RefinementDiagnostics(grams: baseline, applied: false, rawGrams: nil,
                                   depthMatch: 0, visionMatch: 0, skipReason: "Invalid feature vector")
    }
    let query = features.indices.map { i -> Float in
      min(124, max(-124, ((features[i] - mean[i]) * scale[i]).rounded(.toNearestOrEven)))
    }
    // Give geometry and appearance separate bandwidths. A good visual match
    // alone says little about portion size, and vice versa.
    var root = Double(bias)
    var depthMatch: Float = 0, visionMatch: Float = 0
    centers.withUnsafeBufferPointer { centers in
      query.withUnsafeBufferPointer { query in
        for i in weights.indices {
          let row = centers.baseAddress! + i * Self.width
          func similarity(_ offset: Int, _ count: Int) -> Float {
            var squared: Float = 0
            vDSP_distancesq(row + offset, 1, query.baseAddress! + offset, 1, &squared, vDSP_Length(count))
            return expf(-squared / Float(2 * 31 * 31 * count))
          }
          let depth = similarity(0, Self.depthCount)
          let vision = similarity(Self.depthCount, Self.visionCount)
          depthMatch = max(depthMatch, depth)
          visionMatch = max(visionMatch, vision)
          root += Double(weights[i]) * Double(depth + vision + depth * vision)
        }
      }
    }
    let grams = root * root
    let skipReason: String? =
      depthMatch < 0.70 ? String(format: "Depth match %.2f < 0.70", depthMatch) :
      visionMatch < 0.50 ? String(format: "Vision match %.2f < 0.50", visionMatch) :
      !(root > 0 && (60...650).contains(grams)) ? String(format: "Refined %.0fg outside 60–650g", grams) :
      abs(grams - Double(baseline)) > max(60, Double(baseline) * 0.5) ? String(format: "Delta %.0fg exceeded cap", abs(grams - Double(baseline))) :
      nil
    if let skipReason {
      return RefinementDiagnostics(grams: baseline, applied: false, rawGrams: root > 0 ? grams : nil,
                                   depthMatch: depthMatch, visionMatch: visionMatch, skipReason: skipReason)
    }
    return RefinementDiagnostics(grams: Int((grams / 10).rounded()) * 10, applied: true, rawGrams: grams,
                                 depthMatch: depthMatch, visionMatch: visionMatch, skipReason: nil)
  }
}

// Millimetres on the camera Z axis. A short-lived 80 x 60 sample is enough
// for the surface profile. Never persist or transmit the raw depth image.
struct PortionMeter: Sendable {
  static let width = 80, height = 60
  let distances: [Float]
  // Width in pixels divided by horizontal focal length, independent of resolution.
  let horizontalSpan: Float
  var verticalSpan: Float? = nil

  // JPEG depth compression can spread an invalid pixel into neighbouring
  // readings. Suppress isolated spikes before computing the mass features.
  // Never fill a missing sample or expand coverage.
  func denoised() -> Self {
    let w = Self.width, h = Self.height
    guard distances.count == w * h else { return self }
    var filtered = distances
    var window = [Float]()
    window.reserveCapacity(9)
    for y in 0..<h {
      for x in 0..<w {
        let i = y * w + x
        guard (150...1200).contains(distances[i]) else { continue }
        window.removeAll(keepingCapacity: true)
        for v in max(0, y - 1)...min(h - 1, y + 1) {
          for u in max(0, x - 1)...min(w - 1, x + 1) {
            let sample = distances[v * w + u]
            if (150...1200).contains(sample) { window.append(sample) }
          }
        }
        if window.count >= 5 {
          window.sort()
          filtered[i] = window[window.count / 2]
        }
      }
    }
    return Self(distances: filtered, horizontalSpan: horizontalSpan, verticalSpan: verticalSpan)
  }

  struct GeometryDiagnostics: Sendable, Equatable {
    let features: [Float]?
    let validCount: Int
    let totalCount: Int
    let minMM: Float?
    let medianMM: Float?
    let maxMM: Float?
    let pitchMM: Float?
    let tiltRatio: Float?
    let tiltDegrees: Double?
    let baseMM: Float?
    let reliefMM: Float?
    let rejectionReason: String?

    var coveragePercent: Int {
      guard totalCount > 0 else { return 0 }
      return Int((Double(validCount) / Double(totalCount) * 100).rounded())
    }
  }

  struct EstimateDiagnostics: Sendable, Equatable {
    let grams: Int?
    let geometry: GeometryDiagnostics
    let visionSimilarity: Float?
    let linearRawGrams: Double?
    let linearBaselineGrams: Int?
    let kernel: CameraMassKernel.RefinementDiagnostics?
    let rejectionReason: String?
  }

  func features() -> [Float]? {
    analyzeGeometry().features
  }

  func analyzeGeometry() -> GeometryDiagnostics {
    let w = Self.width
    let h = Self.height
    let total = w * h
    func fail(_ reason: String, validCount: Int = 0, minMM: Float? = nil, medianMM: Float? = nil, maxMM: Float? = nil,
              pitchMM: Float? = nil, tiltRatio: Float? = nil, tiltDegrees: Double? = nil,
              baseMM: Float? = nil, reliefMM: Float? = nil) -> GeometryDiagnostics {
      GeometryDiagnostics(features: nil, validCount: validCount, totalCount: total,
                          minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                          pitchMM: pitchMM, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees,
                          baseMM: baseMM, reliefMM: reliefMM, rejectionReason: reason)
    }
    guard distances.count == total, horizontalSpan.isFinite,
      (0.8...1.9).contains(horizontalSpan)
    else { return fail("Invalid depth frame or focal span") }
    var edge = [[Float]](repeating: [], count: 4)
    var valid = [Float]()
    for y in 0..<h {
      for x in 0..<w {
        let z = distances[y * w + x]
        guard z.isFinite, (150...750).contains(z) else { continue }
        valid.append(z)
        if x < 14 { edge[0].append(z) }
        if x >= w - 14 { edge[1].append(z) }
        if y < 8 { edge[2].append(z) }
        if y >= h - 8 { edge[3].append(z) }
      }
    }
    let sortedValid = valid.sorted()
    let minMM = sortedValid.first
    let medianMM = sortedValid.isEmpty ? nil : sortedValid[sortedValid.count / 2]
    let maxMM = sortedValid.last
    guard valid.count > total * 7 / 10 else {
      let pct = Int((Double(valid.count) / Double(total) * 100).rounded())
      return fail("Valid depth coverage \(pct)% (< 70%)", validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM)
    }
    guard edge.allSatisfy({ $0.count >= 150 }) else {
      return fail("Edge border depth incomplete", validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM)
    }
    // Fit tilt on the exposed support, away from the centre of the meal.
    let support = edge.map { $0.sorted()[$0.count * 9 / 10] }
    let dx = (support[1] - support[0]) / Float(w - 14)
    let dy = (support[3] - support[2]) / Float(h - 8)
    let pitch = sortedValid[sortedValid.count * 2 / 5] * horizontalSpan / Float(w)
    let tilt = hypot(dx, dy)
    let tiltRatio = pitch > 0 ? tilt / pitch : nil
    let tiltDegrees = tiltRatio.map { atan(Double($0)) * 180 / .pi }
    guard (5...8.5).contains(pitch) else {
      return fail(String(format: "Camera distance out of range (pitch %.1f mm/px)", pitch),
                  validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                  pitchMM: pitch, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees)
    }
    guard tilt < pitch * 0.16 else {
      return fail(String(format: "Camera tilted %.1f° (limit ~9.1°)", tiltDegrees ?? 0),
                  validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                  pitchMM: pitch, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees)
    }
    var zones = [[Float]](repeating: [], count: 3)
    var counts = [Int](repeating: 0, count: 3)
    for y in 0..<h {
      for x in 0..<w {
        let u = Float(x) - 39.5
        let v = Float(y) - 29.5
        let radius = hypot(u, v) * pitch
        guard radius <= 140 else { continue }
        let i = radius < 50 ? 0 : (radius < 95 ? 1 : 2)
        counts[i] += 1
        let z = distances[y * w + x]
        if z.isFinite, (150...750).contains(z) { zones[i].append(z - dx * u - dy * v) }
      }
    }
    guard zones.indices.allSatisfy({ zones[$0].count * 10 >= counts[$0] * 7 }) else {
      return fail("Center radial zones < 70% valid",
                  validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                  pitchMM: pitch, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees)
    }
    let all = zones.flatMap { $0 }.sorted()
    let plate = (zones[0] + zones[1]).sorted()
    let base = plate[plate.count * 95 / 100]
    let relief = base - all[all.count / 50]
    guard (12...125).contains(relief) else {
      return fail(String(format: "Food relief %.0f mm outside 12–125 mm", relief),
                  validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                  pitchMM: pitch, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees,
                  baseMM: base, reliefMM: relief)
    }
    guard base >= 250, base <= 540 else {
      return fail(String(format: "Support distance %.0f mm outside 250–540 mm", base),
                  validCount: valid.count, minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                  pitchMM: pitch, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees,
                  baseMM: base, reliefMM: relief)
    }
    var vector = [Float]()
    for zone in zones + [all] {
      let heights = zone.map { min(110, max(-10, base - $0)) }.sorted()
      let n = heights.count
      for q in [10, 25, 50, 75, 90, 95] { vector.append(heights[n * q / 100]) }
      for cutoff: Float in [5, 15, 25, 35, 45, 60] {
        vector.append(Float(heights.filter { $0 > cutoff }.count) / Float(n))
      }
      vector.append(heights.reduce(0, +) / Float(n))
    }
    return GeometryDiagnostics(features: vector, validCount: valid.count, totalCount: total,
                               minMM: minMM, medianMM: medianMM, maxMM: maxMM,
                               pitchMM: pitch, tiltRatio: tiltRatio, tiltDegrees: tiltDegrees,
                               baseMM: base, reliefMM: relief, rejectionReason: nil)
  }
}

extension PortionMeter {
  // Linear estimate of sqrt(grams) fitted on the public benchmark training split.
  // The model and the normalization are folded together, including the intercept.
  static func predict(geometry: [Float], appearance: [Float],
                      kernel: @autoclosure () -> CameraMassKernel? = .bundled) -> Int? {
    predictDetailed(geometry: geometry, appearance: appearance, kernel: kernel()).grams
  }

  static func predictDetailed(geometry: [Float], appearance: [Float],
                              geometryInfo: GeometryDiagnostics? = nil,
                              kernel: @autoclosure () -> CameraMassKernel? = .bundled) -> EstimateDiagnostics {
    let fallbackGeo = geometryInfo ?? GeometryDiagnostics(
      features: geometry, validCount: 0, totalCount: width * height,
      minMM: nil, medianMM: nil, maxMM: nil, pitchMM: nil,
      tiltRatio: nil, tiltDegrees: nil, baseMM: nil, reliefMM: nil, rejectionReason: nil
    )
    guard geometry.count == 52, appearance.count == 768,
      (0.98...1.02).contains(appearance.reduce(Float(0)) { $0 + $1 * $1 })
    else {
      return EstimateDiagnostics(grams: nil, geometry: fallbackGeo, visionSimilarity: nil,
                                 linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil,
                                 rejectionReason: "Invalid geometry or Vision feature vector")
    }
    // Unit length alone is insufficient. Unsupported Vision backends can
    // return the same unit vector for every picture (cosine ~0.33 here).
    // Avoid extrapolation outside the training distribution.
    let similarity = zip(appearance, MealMass.reference).reduce(Float(0)) { $0 + $1.0 * $1.1 }
    guard similarity >= 0.55 else {
      return EstimateDiagnostics(grams: nil, geometry: fallbackGeo, visionSimilarity: similarity,
                                 linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil,
                                 rejectionReason: String(format: "Vision similarity %.2f < 0.55", similarity))
    }
    let weights = MealMass.coefficients
    guard weights.count == 821 else {
      return EstimateDiagnostics(grams: nil, geometry: fallbackGeo, visionSimilarity: similarity,
                                 linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil,
                                 rejectionReason: "Missing mass coefficients")
    }
    let features = geometry + appearance
    let value = zip(weights.dropFirst(), features).reduce(weights[0]) {
      $0 + $1.0 * $1.1
    }
    let rawGrams = value.isFinite && value > 0 ? Double(value * value) : nil
    guard value.isFinite, value > 0, (60...650).contains(value * value) else {
      return EstimateDiagnostics(grams: nil, geometry: fallbackGeo, visionSimilarity: similarity,
                                 linearRawGrams: rawGrams, linearBaselineGrams: nil, kernel: nil,
                                 rejectionReason: rawGrams.map { String(format: "Predicted %.0fg outside 60–650g", $0) }
                                   ?? "Non-positive linear prediction")
    }
    let baseline = Int((value * value / 10).rounded()) * 10
    if let refined = kernel()?.refineDetailed(features: features, baseline: baseline) {
      return EstimateDiagnostics(grams: refined.grams, geometry: fallbackGeo, visionSimilarity: similarity,
                                 linearRawGrams: rawGrams, linearBaselineGrams: baseline, kernel: refined, rejectionReason: nil)
    }
    return EstimateDiagnostics(grams: baseline, geometry: fallbackGeo, visionSimilarity: similarity,
                               linearRawGrams: rawGrams, linearBaselineGrams: baseline, kernel: nil, rejectionReason: nil)
  }
}

#if os(iOS)
  import AVFoundation
  import Vision

  extension PortionMeter {
    struct HighResFrame: Sendable {
      let width: Int
      let height: Int
      let distancesMM: [Float]
    }

    static func principalOffset(from depth: AVDepthData?) -> (dx: Double, dy: Double)? {
      guard let calibration = depth?.cameraCalibrationData else { return nil }
      let ref = calibration.intrinsicMatrixReferenceDimensions
      guard ref.width > 0, ref.height > 0 else { return nil }
      let p = calibration.intrinsicMatrix.columns.2
      return (Double(p.x) / ref.width - 0.5, Double(p.y) / ref.height - 0.5)
    }

    /// Captures a 3× higher-resolution (up to 240×180) center-aligned depth map from the same
    /// AVDepthData frame for TestFlight visual inspection. Never persisted or transmitted.
    static func highRes(from depth: AVDepthData?) -> HighResFrame? {
      guard let depth, depth.depthDataAccuracy == .absolute, depth.depthDataQuality == .high else { return nil }
      let frame: CVPixelBuffer
      if depth.depthDataType == kCVPixelFormatType_DepthFloat32 {
        frame = depth.depthDataMap
      } else {
        guard depth.availableDepthDataTypes.contains(kCVPixelFormatType_DepthFloat32) else { return nil }
        frame = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
      }
      let w = CVPixelBufferGetWidth(frame)
      let h = CVPixelBufferGetHeight(frame)
      guard w >= width, h >= height, abs(Float(w) / Float(h) - 4 / 3) < 0.05,
            CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_DepthFloat32,
            CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
      else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
      let stride = CVPixelBufferGetBytesPerRow(frame)
      let outW = min(w, 240)
      let outH = min(h, 180)
      var distances = [Float]()
      distances.reserveCapacity(outW * outH)
      for y in 0..<outH {
        let row = base.advanced(by: ((2 * y + 1) * h / (2 * outH)) * stride).assumingMemoryBound(to: Float.self)
        for x in 0..<outW {
          distances.append(row[(2 * x + 1) * w / (2 * outW)] * 1000)
        }
      }
      return HighResFrame(width: outW, height: outH, distancesMM: distances)
    }

    // The depth frame belongs to this exact still. Don't substitute whichever
    // preview frame happened to arrive most recently.
    static func from(_ depth: AVDepthData?) -> Self? {
      guard let depth, depth.depthDataAccuracy == .absolute, depth.depthDataQuality == .high,
        let calibration = depth.cameraCalibrationData
      else { return nil }
      let reference = calibration.intrinsicMatrixReferenceDimensions
      let focal = calibration.intrinsicMatrix.columns.0.x
      let span = Float(reference.width) / focal
      guard span.isFinite, (0.8...1.9).contains(span) else { return nil }
      let frame: CVPixelBuffer
      if depth.depthDataType == kCVPixelFormatType_DepthFloat32 {
        frame = depth.depthDataMap
      } else {
        guard depth.availableDepthDataTypes.contains(kCVPixelFormatType_DepthFloat32) else { return nil }
        frame = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
      }
      let w = CVPixelBufferGetWidth(frame)
      let h = CVPixelBufferGetHeight(frame)
      guard w >= width, h >= height, abs(Float(w) / Float(h) - 4 / 3) < 0.05,
        CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_DepthFloat32,
        CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
      else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
      let stride = CVPixelBufferGetBytesPerRow(frame)
      var distances = [Float]()
      distances.reserveCapacity(width * height)
      for y in 0..<height {
        let row = base.advanced(by: ((2 * y + 1) * h / (2 * height)) * stride).assumingMemoryBound(
          to: Float.self)
        for x in 0..<width {
          distances.append(row[(2 * x + 1) * w / (2 * width)] * 1000)
        }
      }
      return Self(distances: distances, horizontalSpan: span,
                  verticalSpan: Float(reference.height) / calibration.intrinsicMatrix.columns.1.y)
    }

    // Weight estimation runs off the UI and capture queues. Vision feature
    // prints stay on the phone.
    func estimate(jpeg: String) -> Int? {
      diagnose(jpeg: jpeg).grams
    }

    func diagnose(jpeg: String) -> EstimateDiagnostics {
      let geometryInfo = analyzeGeometry()
      guard #available(iOS 17, *) else {
        return EstimateDiagnostics(grams: nil, geometry: geometryInfo, visionSimilarity: nil,
                                   linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil, rejectionReason: "Requires iOS 17+")
      }
      guard let geometry = geometryInfo.features else {
        return EstimateDiagnostics(grams: nil, geometry: geometryInfo, visionSimilarity: nil,
                                   linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil,
                                   rejectionReason: geometryInfo.rejectionReason ?? "Geometry gate failed")
      }
      guard let data = Data(base64Encoded: jpeg) else {
        return EstimateDiagnostics(grams: nil, geometry: geometryInfo, visionSimilarity: nil,
                                   linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil, rejectionReason: "Could not decode JPEG")
      }
      let request = VNGenerateImageFeaturePrintRequest()
      request.revision = VNGenerateImageFeaturePrintRequestRevision2
      request.imageCropAndScaleOption = .scaleFill
      #if targetEnvironment(simulator)
        if let stages = try? request.supportedComputeStageDevices {
          for (stage, devices) in stages {
            if let cpu = devices.first(where: {
              if case .cpu = $0 { return true }
              return false
            }) {
              request.setComputeDevice(cpu, for: stage)
            }
          }
        }
      #endif
      do {
        try VNImageRequestHandler(data: data, options: [:]).perform([request])
      } catch {
        return EstimateDiagnostics(grams: nil, geometry: geometryInfo, visionSimilarity: nil,
                                   linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil, rejectionReason: "Vision feature print failed")
      }
      guard let obs = request.results?.first, obs.elementType == .float,
        obs.elementCount == 768, obs.data.count == 768 * MemoryLayout<Float>.size
      else {
        return EstimateDiagnostics(grams: nil, geometry: geometryInfo, visionSimilarity: nil,
                                   linearRawGrams: nil, linearBaselineGrams: nil, kernel: nil, rejectionReason: "Unexpected Vision output")
      }
      let values = obs.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
      return PortionMeter.predictDetailed(geometry: geometry, appearance: values, geometryInfo: geometryInfo)
    }
  }
#endif

// Keep only rounded optical measurements from the same capture. No EXIF
// dictionaries, device information or GPS are stored on the scan job.
import ImageIO

struct CameraSample: Sendable {
  struct Optics: Encodable, Equatable, Sendable {
    var focalMM: Double?
    var equivalent35MM: Int?
    var aperture: Double?
    var exposureMS: Double?
    var iso: Int?
    var flash: Bool?

    var hasAnyValue: Bool {
      focalMM != nil || equivalent35MM != nil || aperture != nil || exposureMS != nil || iso != nil || flash != nil
    }
  }

  struct Grid: Encodable, Equatable, Sendable {
    let columns: Int
    let rows: Int
    // Effective focal lengths in grid cells on the upright photo.
    let fx: Double
    let fy: Double
    // Median optical-axis depth, quantized to 5 mm. Zero means missing.
    let zMM: [Int]

    var validCellCount: Int { zMM.filter { $0 > 0 }.count }

    var fovDegreesXY: (x: Int, y: Int) {
      let fovX = Int(((360 * atan(Double(columns) / (2 * fx))) / .pi).rounded())
      let fovY = Int(((360 * atan(Double(rows) / (2 * fy))) / .pi).rounded())
      return (fovX, fovY)
    }
  }

  struct Evidence: Encodable, Equatable, Sendable {
    let optics: Optics
    let depth: Grid?
    let layers: [String]?
  }

  enum CaptureOrigin: String, Sendable, Equatable {
    case lidarCamera
    case galleryAbsolute
    case galleryRelative
    case none
  }

  let depth: PortionMeter?
  private var layers: [String]?
  private let orientation: Int?
  private let optics: Optics
  var captureOrigin: CaptureOrigin = .none
  var depthDiagnosticNote: String? = nil
  #if os(iOS)
  var hiResDepth: PortionMeter.HighResFrame? = nil
  #endif
  var principalPointOffset: (dx: Double, dy: Double)? = nil

  var rawOptics: Optics { optics }
  var rawLayers: [String]? { layers }
  var exifOrientation: Int? { orientation }

  init(metadata: [String: Any], depth: PortionMeter?,
       captureOrigin: CaptureOrigin = .none, depthDiagnosticNote: String? = nil,
       principalPointOffset: (dx: Double, dy: Double)? = nil) {
    self.depth = depth
    self.captureOrigin = captureOrigin == .none && depth != nil ? .lidarCamera : captureOrigin
    self.depthDiagnosticNote = depthDiagnosticNote
    self.principalPointOffset = principalPointOffset
    orientation = (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
    let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    func rounded(_ raw: Any?, _ range: ClosedRange<Double>, multiplier: Double = 1) -> Double? {
      guard let number = raw as? NSNumber else { return nil }
      let value = number.doubleValue * multiplier
      guard value.isFinite, range.contains(value) else { return nil }
      return (value * 10).rounded() / 10
    }
    let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first
    let flash = (exif[kCGImagePropertyExifFlash as String] as? NSNumber)?.intValue
    // Some cameras store APEX values instead of FNumber and ExposureTime.
    func apex(_ key: CFString, scale: Double) -> NSNumber? {
      guard let v = exif[key as String] as? NSNumber, (-32...32).contains(v.doubleValue) else { return nil }
      return NSNumber(value: exp2(v.doubleValue * scale))
    }
    optics = Optics(
      focalMM: rounded(exif[kCGImagePropertyExifFocalLength as String], 0.5...100),
      equivalent35MM: rounded(exif[kCGImagePropertyExifFocalLenIn35mmFilm as String], 8...600).map { Int($0.rounded()) },
      aperture: rounded(exif[kCGImagePropertyExifFNumber as String], 0.5...32)
        ?? rounded(apex(kCGImagePropertyExifApertureValue, scale: 0.5), 0.5...32),
      exposureMS: rounded(exif[kCGImagePropertyExifExposureTime as String], 0.1...2000, multiplier: 1000)
        ?? rounded(apex(kCGImagePropertyExifShutterSpeedValue, scale: -1), 0.1...2000, multiplier: 1000),
      iso: rounded(iso ?? exif[kCGImagePropertyExifISOSpeed as String], 10...51200).map { Int($0.rounded()) },
      flash: flash.flatMap { (0...127).contains($0) ? ($0 & 1 != 0) : nil }
    )
  }

  func scanEvidence(aspect: Double, detailed: Bool) -> Evidence? {
    if detailed { return evidence(aspect: aspect) }
    guard let layers else { return nil }
    return Evidence(optics: Optics(), depth: nil, layers: layers)
  }

  func evidence(aspect: Double) -> Evidence {
    return Evidence(optics: optics, depth: alignedGrid(aspect: aspect), layers: layers)
  }

  func alignedGridDiagnostics(aspect: Double) -> (grid: Grid?, reason: String?) {
    guard let depth else { return (nil, depthDiagnosticNote ?? "No absolute depth frame") }
    guard let orientation, (1...8).contains(orientation) else {
      return (nil, "Missing or invalid EXIF orientation")
    }
    guard depth.distances.count == 80 * 60, (0.8...1.9).contains(depth.horizontalSpan) else {
      return (nil, "Depth frame dimensions or focal span invalid")
    }
    let swapped = orientation >= 5
    let w = swapped ? 12 : 16, h = swapped ? 16 : 12
    guard abs(aspect - Double(w) / Double(h)) < 0.01 else {
      return (nil, String(format: "Aspect mismatch (photo %.2f vs grid %.2f)", aspect, Double(w) / Double(h)))
    }
    let rawX = 16 / Double(depth.horizontalSpan)
    let rawY = depth.verticalSpan.map { 12 / Double($0) } ?? rawX
    guard (8...21).contains(rawX), (8...21).contains(rawY), abs(rawX - rawY) < 1 else {
      return (nil, String(format: "Focal length out of bounds (fx=%.1f, fy=%.1f)", rawX, rawY))
    }
    if let grid = alignedGrid(aspect: aspect) {
      return (grid, nil)
    }
    return (nil, "Fewer than 135 of 192 grid cells had valid depth")
  }

  /// Applies the exact TIFF/EXIF orientation transform (`1...8`) to any row-major
  /// sensor-space grid so every cell aligns pixel-for-pixel with `kCGImageSourceCreateThumbnailWithTransform`.
  static func orientGrid(width inW: Int, height inH: Int, values: [Float], orientation: Int) -> (width: Int, height: Int, distancesMM: [Float])? {
    guard inW > 0, inH > 0, values.count == inW * inH else { return nil }
    let orient = (1...8).contains(orientation) ? orientation : 1
    let swapped = orient >= 5
    let outW = swapped ? inH : inW
    let outH = swapped ? inW : inH
    var output = [Float](repeating: 0, count: outW * outH)
    for y in 0..<inH {
      for x in 0..<inW {
        let cell: (Int, Int)
        switch orient {
        case 2: cell = (inW - 1 - x, y)
        case 3: cell = (inW - 1 - x, inH - 1 - y)
        case 4: cell = (x, inH - 1 - y)
        case 5: cell = (y, x)
        case 6: cell = (inH - 1 - y, x)
        case 7: cell = (inH - 1 - y, inW - 1 - x)
        case 8: cell = (y, inW - 1 - x)
        default: cell = (x, y)
        }
        output[cell.1 * outW + cell.0] = values[y * inW + x]
      }
    }
    return (outW, outH, output)
  }

  /// Upright 80×60 (or 60×80 when portrait-oriented) depth buffer in millimetres,
  /// aligned identically to the decoded photo and `alignedGrid(aspect:)`.
  func uprightDepthMap() -> (width: Int, height: Int, distancesMM: [Float])? {
    guard let depth, depth.distances.count == 80 * 60 else { return nil }
    return Self.orientGrid(width: 80, height: 60, values: depth.distances, orientation: orientation ?? 1)
  }

  #if os(iOS)
  /// Upright high-resolution LiDAR depth buffer (up to 240×180 or 180×240) when captured for TestFlight debug.
  func uprightHiResDepthMap() -> (width: Int, height: Int, distancesMM: [Float])? {
    guard let hi = hiResDepth else { return nil }
    return Self.orientGrid(width: hi.width, height: hi.height, values: hi.distancesMM, orientation: orientation ?? 1)
  }
  #endif

  private func alignedGrid(aspect: Double) -> Grid? {
    guard let depth, let orientation, (1...8).contains(orientation),
      depth.distances.count == 80 * 60,
      (0.8...1.9).contains(depth.horizontalSpan)
    else { return nil }
    let swapped = orientation >= 5
    let w = swapped ? 12 : 16, h = swapped ? 16 : 12
    // ImageIO applies the orientation tag to the JPEG thumbnail. Apply
    // the same transform to the native sensor grid or discard it.
    guard abs(aspect - Double(w) / Double(h)) < 0.01 else { return nil }
    let rawX = 16 / Double(depth.horizontalSpan)
    let rawY = depth.verticalSpan.map { 12 / Double($0) } ?? rawX
    guard (8...21).contains(rawX), (8...21).contains(rawY), abs(rawX - rawY) < 1 else { return nil }
    var values = [Int](repeating: 0, count: w * h)
    for y in 0..<12 {
      for x in 0..<16 {
        var readings = [Float]()
        for v in 0..<5 {
          let start = (5 * y + v) * 80 + 5 * x
          for z in depth.distances[start..<(start + 5)] where z.isFinite && (150...1200).contains(z) {
            readings.append(z)
          }
        }
        guard readings.count >= 15 else { continue }
        let cell: (Int, Int)
        switch orientation {
        case 2: cell = (15 - x, y)
        case 3: cell = (15 - x, 11 - y)
        case 4: cell = (x, 11 - y)
        case 5: cell = (y, x)
        case 6: cell = (11 - y, x)
        case 7: cell = (11 - y, 15 - x)
        case 8: cell = (y, 15 - x)
        default: cell = (x, y)
        }
        let median = readings.sorted()[readings.count / 2]
        values[cell.1 * w + cell.0] = Int((median / 5).rounded()) * 5
      }
    }
    guard values.filter({ $0 > 0 }).count >= 135 else { return nil }
    let fx = ((swapped ? rawY : rawX) * 100).rounded() / 100
    let fy = ((swapped ? rawX : rawY) * 100).rounded() / 100
    return Grid(columns: w, rows: h, fx: fx, fy: fy, zMM: values)
  }
}

#if os(iOS)
extension CameraSample {
  // Always inspect the exact representation Photos supplied. Fetching an older
  // original separately can pair an edited crop with a different depth map.
  static func imported(source: CGImageSource, index: Int, aspect: Double) -> CameraSample? {
    guard let tags = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] else { return nil }
    let opticsOnly = CameraSample(metadata: tags, depth: nil)
    guard let orientation = opticsOnly.orientation, (1...8).contains(orientation),
          let width = tags[kCGImagePropertyPixelWidth as String] as? Int,
          let height = tags[kCGImagePropertyPixelHeight as String] as? Int,
          width > 0, height > 0 else { return opticsOnly }
    let rawAspect = Double(width) / Double(height)
    guard abs(aspect - (orientation >= 5 ? 1 / rawAspect : rawAspect)) < 0.01 else { return opticsOnly }

    var fallback = opticsOnly
    fallback.depthDiagnosticNote = "No embedded depth data in photo"
    var foundAux = false
    for type in [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity] {
      guard let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [AnyHashable: Any] else { continue }
      foundAux = true
      guard let layout = aux[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
            let w = layout["Width"] as? Int, let h = layout["Height"] as? Int,
            (64...8192).contains(w), (64...8192).contains(h), w * h <= 16_777_216,
            abs(Double(w) / Double(h) - rawAspect) < 0.01,
            let format = layout["PixelFormat"] as? UInt32,
            let sampleSize = bytesPerSample(format),
            let stride = layout["BytesPerRow"] as? Int, (w * sampleSize...65536).contains(stride),
            let bytes = aux[kCGImageAuxiliaryDataInfoData] as? Data, bytes.count == stride * h,
            (layout["Orientation"] as? Int ?? orientation) == orientation,
            let map = try? AVDepthData(fromDictionaryRepresentation: aux),
            map.depthDataQuality == .high else {
        fallback.depthDiagnosticNote = "Embedded depth map rejected (quality or geometry mismatch)"
        continue
      }
      if map.depthDataAccuracy == .absolute {
        guard let calibration = map.cameraCalibrationData else {
          fallback.depthDiagnosticNote = "Absolute depth missing camera calibration"
          continue
        }
        let reference = calibration.intrinsicMatrixReferenceDimensions
        let principal = calibration.intrinsicMatrix.columns.2
        guard abs(reference.width / reference.height - rawAspect) < 0.01,
              abs(Double(principal.x) / reference.width - 0.5) <= 0.05,
              abs(Double(principal.y) / reference.height - 0.5) <= 0.05 else {
          fallback.depthDiagnosticNote = "Absolute depth calibration off-center or cropped"
          continue
        }
        // Some editors bake a portrait rotation into both sets of pixels.
        // Transpose into the meter's landscape sensor coordinates. Composing
        // the inverse transpose with EXIF swaps 1…4 with 5…8 respectively.
        var aligned = tags
        let portrait = h > w
        if portrait {
          aligned[kCGImagePropertyOrientation as String] = orientation > 4 ? orientation - 4 : orientation + 4
        }
        let orientedMap = portrait ? map.applyingExifOrientation(.leftMirrored) : map
        guard let meter = PortionMeter.from(orientedMap)
        else {
          fallback.depthDiagnosticNote = "Absolute depth map could not be converted"
          continue
        }
        // JPEG depth has stronger compression artefacts than HEIC. On the
        // paired benchmark smoothing HEIC made no consistent improvement.
        let jpeg = CGImageSourceGetType(source) as String? == "public.jpeg"
        var sample = CameraSample(
          metadata: aligned,
          depth: jpeg ? meter.denoised() : meter,
          captureOrigin: .galleryAbsolute,
          depthDiagnosticNote: jpeg ? "Embedded calibrated depth (JPEG denoised)" : "Embedded calibrated depth (HEIC)",
          principalPointOffset: PortionMeter.principalOffset(from: orientedMap)
        )
        sample.hiResDepth = PortionMeter.highRes(from: orientedMap)
        // Require alignment and sufficient valid cells even for Fast, where
        // only the local mass estimate is used.
        if sample.alignedGrid(aspect: aspect) != nil { return sample }
        fallback.depthDiagnosticNote = "Embedded depth had fewer than 135/192 valid grid cells"
      } else if map.depthDataAccuracy == .relative,
                let exif = CGImagePropertyOrientation(rawValue: UInt32(orientation)) {
        if let rows = relativeLayers(map.applyingExifOrientation(exif)) {
          fallback.layers = rows
          fallback.captureOrigin = .galleryRelative
          fallback.depthDiagnosticNote = "Relative portrait disparity (4×4 depth layers only)"
        } else {
          fallback.depthDiagnosticNote = "Relative disparity too flat or sparse"
        }
      }
    }
    if !foundAux && fallback.depthDiagnosticNote == nil {
      fallback.depthDiagnosticNote = "No embedded depth data in photo"
    }
    return fallback
  }

  private static func bytesPerSample(_ format: UInt32) -> Int? {
    switch format {
    case kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DisparityFloat16: return 2
    case kCVPixelFormatType_DepthFloat32, kCVPixelFormatType_DisparityFloat32: return 4
    default: return nil
    }
  }

  // Relative disparity has no physical scale. Keep only robust near/middle/far
  // ordering in 16 upright regions. It never enters PortionMeter or measure_region.
  private static func relativeLayers(_ map: AVDepthData) -> [String]? {
    let format = kCVPixelFormatType_DisparityFloat32
    guard map.depthDataType == format || map.availableDepthDataTypes.contains(format) else { return nil }
    let buffer = map.converting(toDepthDataType: format).depthDataMap
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    guard CVPixelBufferGetPixelFormatType(buffer) == format,
          CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    var cells = [[Float]](repeating: [], count: 16)
    for y in 0..<64 {
      let row = base.advanced(by: ((2 * y + 1) * h / 128) * stride).assumingMemoryBound(to: Float.self)
      for x in 0..<64 {
        let z = row[(2 * x + 1) * w / 128]
        if z.isFinite && z > 0 { cells[y / 16 * 4 + x / 16].append(z) }
      }
    }
    let medians: [Float?] = cells.map { $0.count >= 180 ? $0.sorted()[$0.count / 2] : nil }
    let valid = medians.compactMap { $0 }.sorted()
    guard valid.count >= 12 else { return nil }
    let low = valid[1], high = valid[valid.count - 2]
    guard high > low * 1.12 else { return nil }
    let symbols = medians.map { value -> String in
      guard let value else { return "?" }
      let position = (value - low) / (high - low)
      return position < 0.33 ? "F" : position > 0.67 ? "N" : "M"
    }
    return (0..<4).map { symbols[($0 * 4)..<($0 * 4 + 4)].joined() }
  }
}
#endif
