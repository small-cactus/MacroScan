import UIKit
import Foundation

// Millimetres on the camera Z axis. A short-lived 80 x 60 sample is enough
// for the surface profile. Never persist or transmit the raw depth image.
struct PortionMeter: Sendable {
  static let width = 80, height = 60
  let distances: [Float]
  // Width in pixels divided by horizontal focal length, independent of resolution.
  let horizontalSpan: Float
  var verticalSpan: Float? = nil

  func features() -> [Float]? {
    let w = Self.width
    let h = Self.height
    guard distances.count == w * h, horizontalSpan.isFinite,
      (0.8...1.9).contains(horizontalSpan)
    else { return nil }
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
    guard valid.count > w * h * 7 / 10, edge.allSatisfy({ $0.count >= 150 }) else { return nil }
    // Fit tilt on the exposed support, away from the centre of the meal.
    let support = edge.map { $0.sorted()[$0.count * 9 / 10] }
    let dx = (support[1] - support[0]) / Float(w - 14)
    let dy = (support[3] - support[2]) / Float(h - 8)
    let pitch = valid.sorted()[valid.count * 2 / 5] * horizontalSpan / Float(w)
    guard (5...8.5).contains(pitch), hypot(dx, dy) < pitch * 0.16 else { return nil }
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
    guard zones.indices.allSatisfy({ zones[$0].count * 10 >= counts[$0] * 7 }) else { return nil }
    let all = zones.flatMap { $0 }.sorted()
    let plate = (zones[0] + zones[1]).sorted()
    let base = plate[plate.count * 95 / 100]
    let relief = base - all[all.count / 50]
    guard (12...125).contains(relief), base >= 250, base <= 540 else { return nil }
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
    return vector
  }
}

extension PortionMeter {
  // Linear estimate of sqrt(grams) fitted on the public benchmark training split.
  // The model and the normalization are folded together, including the intercept.
  static func predict(geometry: [Float], appearance: [Float]) -> Int? {
    guard geometry.count == 52, appearance.count == 768,
      (0.98...1.02).contains(appearance.reduce(Float(0)) { $0 + $1 * $1 })
    else { return nil }
    // Unit length alone is insufficient. Unsupported Vision backends can
    // return the same unit vector for every picture (cosine ~0.33 here).
    // Avoid extrapolation outside the training distribution.
    let similarity = zip(appearance, MealMass.reference).reduce(Float(0)) { $0 + $1.0 * $1.1 }
    guard similarity >= 0.55 else { return nil }
    let weights = MealMass.coefficients
    guard weights.count == 821 else { return nil }
    let value = zip(weights.dropFirst(), geometry + appearance).reduce(weights[0]) {
      $0 + $1.0 * $1.1
    }
    guard value.isFinite, value > 0, (60...650).contains(value * value) else { return nil }
    return Int((value * value / 10).rounded()) * 10
  }
}

#if os(iOS)
  import AVFoundation
  import Vision

  extension PortionMeter {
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
      guard #available(iOS 17, *), let geometry = features(),
        let data = Data(base64Encoded: jpeg)
      else { return nil }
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
      } catch { return nil }
      guard let obs = request.results?.first, obs.elementType == .float,
        obs.elementCount == 768, obs.data.count == 768 * MemoryLayout<Float>.size
      else { return nil }
      let values = obs.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
      return PortionMeter.predict(geometry: geometry, appearance: values)
    }
  }
#endif

// Keep only rounded optical measurements from the same capture. No EXIF
// dictionaries, device information or GPS are stored on the scan job.
import ImageIO

struct CameraSample: Sendable {
  struct Optics: Encodable, Sendable {
    var focalMM: Double?
    var equivalent35MM: Int?
    var aperture: Double?
    var exposureMS: Double?
    var iso: Int?
    var flash: Bool?
  }

  struct Grid: Encodable, Sendable {
    let columns: Int
    let rows: Int
    // Effective focal lengths in grid cells on the upright photo.
    let fx: Double
    let fy: Double
    // Median optical-axis depth, quantized to 5 mm. Zero means missing.
    let zMM: [Int]
  }

  struct Evidence: Encodable, Sendable {
    let optics: Optics
    let depth: Grid?
  }

  let depth: PortionMeter?
  private let orientation: Int?
  private let optics: Optics

  init(metadata: [String: Any], depth: PortionMeter?) {
    self.depth = depth
    orientation = (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
    let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    func rounded(_ raw: Any?, _ range: ClosedRange<Double>, multiplier: Double = 1) -> Double? {
      guard let number = raw as? NSNumber else { return nil }
      let value = number.doubleValue * multiplier
      guard value.isFinite, range.contains(value) else { return nil }
      return (value * 10).rounded() / 10
    }
    let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first
    let flash = exif[kCGImagePropertyExifFlash as String] as? NSNumber
    optics = Optics(
      focalMM: rounded(exif[kCGImagePropertyExifFocalLength as String], 0.5...100),
      equivalent35MM: rounded(exif[kCGImagePropertyExifFocalLenIn35mmFilm as String], 8...600).map { Int($0.rounded()) },
      aperture: rounded(exif[kCGImagePropertyExifFNumber as String], 0.5...32),
      exposureMS: rounded(exif[kCGImagePropertyExifExposureTime as String], 0.1...2000, multiplier: 1000),
      iso: rounded(iso, 10...51200).map { Int($0.rounded()) },
      flash: flash.map { $0.intValue & 1 != 0 }
    )
  }

  func evidence(aspect: Double) -> Evidence {
    Evidence(optics: optics, depth: alignedGrid(aspect: aspect))
  }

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


// Transient, local rendering of the capture's registered depth. Keep invalid
// samples transparent so the underlying photograph shows through holes.
extension CameraSample {
  func scanRelief(aspect: Double) -> UIImage? {
    guard let depth, let orientation, alignedGrid(aspect: aspect) != nil else { return nil }
    let valid = depth.distances.filter { $0.isFinite && (150...1200).contains($0) }.sorted()
    guard !valid.isEmpty else { return nil }
    let near = valid[valid.count / 20], far = valid[valid.count * 19 / 20]
    guard far - near >= 15 else { return nil }
    var rgba = [UInt8]()
    rgba.reserveCapacity(depth.distances.count * 4)
    for z in depth.distances {
      guard z.isFinite, (150...1200).contains(z) else {
        rgba.append(contentsOf: [0, 0, 0, 0])
        continue
      }
      let t = min(1, max(0, (far - z) / (far - near)))
      rgba.append(contentsOf: [UInt8(12 + 213 * t * t), UInt8(29 + 222 * t), UInt8(66 + 189 * t), 255])
    }
    let w = PortionMeter.width, h = PortionMeter.height
    guard let provider = CGDataProvider(data: Data(rgba) as CFData),
          let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return nil }
    let exif: [UIImage.Orientation] = [.up, .upMirrored, .down, .downMirrored, .leftMirrored, .right, .rightMirrored, .left]
    return UIImage(cgImage: cg, scale: 1, orientation: exif[orientation - 1])
  }
}
