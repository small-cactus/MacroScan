import CoreML
import CoreVideo
import Foundation
import Vision

let root = URL(
  fileURLWithPath: CommandLine.arguments.dropFirst().first
    ?? FileManager.default.currentDirectoryPath)
let config = MLModelConfiguration()
#if targetEnvironment(simulator)
  // Some simulator GPU paths return a flat map without throwing.
  config.computeUnits = .cpuOnly
#else
  config.computeUnits = .all
#endif
let model = try MLModel(
  contentsOf: root.appendingPathComponent("DepthAnythingV2SmallF16.mlmodelc"), configuration: config
)
let input = model.modelDescription.inputDescriptionsByName["image"]!.imageConstraint!
let out = root.appendingPathComponent("features")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let keys = try FileManager.default.contentsOfDirectory(
  atPath: root.appendingPathComponent("img").path
).filter {
  $0.hasSuffix(".jpg") && !$0.contains("-")
}.sorted()
for file in keys {
  try autoreleasepool {
    let photo = root.appendingPathComponent("img").appendingPathComponent(file)
    let base = out.appendingPathComponent(photo.deletingPathExtension().lastPathComponent)
    if FileManager.default.fileExists(atPath: base.appendingPathExtension("vision").path) { return }
    let start = CFAbsoluteTimeGetCurrent()
    let pixels = try MLFeatureValue(
      imageAt: photo, constraint: input,
      options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue])
    let pass = try MLDictionaryFeatureProvider(dictionary: ["image": pixels])
    let prediction = try model.prediction(from: pass)
    guard let depth = prediction.featureValue(for: "depth")?.imageBufferValue else { fatalError() }
    precondition(CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_OneComponent16Half)
    CVPixelBufferLockBaseAddress(depth, .readOnly)
    var map = Data()
    for row in 0..<CVPixelBufferGetHeight(depth) {
      let offset = row * CVPixelBufferGetBytesPerRow(depth)
      map.append(
        CVPixelBufferGetBaseAddress(depth)!.advanced(by: offset).assumingMemoryBound(
          to: UInt8.self), count: CVPixelBufferGetWidth(depth) * 2)
    }
    CVPixelBufferUnlockBaseAddress(depth, .readOnly)
    let mid = CFAbsoluteTimeGetCurrent()
    let usable = map.withUnsafeBytes { raw in
      let pixels = raw.bindMemory(to: Float16.self)
      return pixels.allSatisfy { $0.isFinite } && pixels.min() != pixels.max()
    }
    guard usable else { throw CocoaError(.fileReadCorruptFile) }
    try map.write(to: base.appendingPathExtension("depth"))
    let req = VNGenerateImageFeaturePrintRequest()
    req.revision = VNGenerateImageFeaturePrintRequestRevision2
    #if targetEnvironment(simulator)
      for (stage, devices) in try req.supportedComputeStageDevices {
        if let cpu = devices.first(where: {
          if case .cpu = $0 { return true }
          return false
        }) {
          req.setComputeDevice(cpu, for: stage)
        }
      }
    #endif
    req.imageCropAndScaleOption = .scaleFill
    let vision = CFAbsoluteTimeGetCurrent()
    try VNImageRequestHandler(url: photo, options: [:]).perform([req])
    guard let v = req.results?.first, v.elementType == .float else { fatalError() }
    let end = CFAbsoluteTimeGetCurrent()
    try v.data.write(to: base.appendingPathExtension("vision"))
    print(file, 1000 * (mid - start), 1000 * (end - vision), v.elementCount)
    fflush(stdout)
  }
}
