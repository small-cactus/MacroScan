import Foundation
import Vision

// Run in a private fixture directory with the app's Swift sources, off device.
// The input contains public dish IDs only. Truth is joined after inference.
@main
enum CameraStudy {
  static func main() throws {
    let fitting = CommandLine.arguments.dropFirst().first == "--features"
    let kernel: CameraMassKernel?
    if fitting {
      kernel = nil
      try FileManager.default.createDirectory(atPath: "features", withIntermediateDirectories: true)
    } else {
      let bytes = try Data(contentsOf: URL(fileURLWithPath: "CameraMass.bin"))
      guard let loaded = CameraMassKernel(data: bytes) else { throw CocoaError(.fileReadCorruptFile) }
      kernel = loaded
    }
    while let id = readLine() {
      guard id.range(of: #"^dish_[0-9]{10}$"#, options: .regularExpression) != nil else {
        throw CocoaError(.fileReadInvalidFileName)
      }
      try autoreleasepool {
        let base = URL(fileURLWithPath: "features/" + id)
        let printURL = base.appendingPathExtension("vision")
        if fitting {
          let request = VNGenerateImageFeaturePrintRequest()
          request.revision = VNGenerateImageFeaturePrintRequestRevision2
          request.imageCropAndScaleOption = .scaleFill
          let photo = URL(fileURLWithPath: "img/" + id + ".jpg")
          try VNImageRequestHandler(url: photo).perform([request])
          guard let result = request.results?.first, result.elementType == .float,
            result.elementCount == 768 else { throw CocoaError(.fileReadCorruptFile) }
          try result.data.write(to: printURL)
          return
        }
        func floats(_ url: URL) throws -> [Float] {
          try Data(contentsOf: url).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let vision = try floats(printURL)
        let meter = PortionMeter(distances: try floats(base.appendingPathExtension("raw")),
                                 horizontalSpan: 640 / 465)
        guard let features = meter.features(),
          let baseline = PortionMeter.predict(geometry: features, appearance: vision, kernel: nil),
          let candidate = PortionMeter.predict(geometry: features, appearance: vision, kernel: kernel)
        else {
          print(id + ",,")
          return
        }
        print(id, baseline, candidate, separator: ",")
      }
    }
  }
}
