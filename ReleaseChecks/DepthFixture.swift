import AVFoundation
import Foundation
import ImageIO

enum DepthFixture {
  // Use the actual ImageIO container and AVDepthData reader, including the
  // auxiliary orientation and calibration tags. No camera or Photos permission.
  static func auxiliary(_ absolute: Bool, orientation: Int = 1, quality: String = "high") -> [AnyHashable: Any] {
    let width = 160, height = 120
    let xmp = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about="" xmlns:depthData="http://ns.apple.com/depthData/1.0/"
      depthData:IntrinsicMatrixReferenceWidth="640" depthData:IntrinsicMatrixReferenceHeight="480"
      depthData:Accuracy="\(absolute ? "absolute" : "relative")" depthData:Quality="\(quality)"
      depthData:DepthDataVersion="65541" depthData:Filtered="True" depthData:PixelSize="0.0019">
      <depthData:IntrinsicMatrix><rdf:Seq>\([465,0,0,0,465,0,320,240,1].map{"<rdf:li>\($0)</rdf:li>"}.joined())</rdf:Seq></depthData:IntrinsicMatrix>
      <depthData:ExtrinsicMatrix><rdf:Seq>\([1,0,0,0,1,0,0,0,1,0,0,0].map{"<rdf:li>\($0)</rdf:li>"}.joined())</rdf:Seq></depthData:ExtrinsicMatrix>
    </rdf:Description></rdf:RDF></x:xmpmeta>
    """
    let meta = CGImageMetadataCreateFromXMPData(Data(xmp.utf8) as CFData)!
    let z = (0..<(width * height)).map { i -> Float in
      let value: Float = i % width < width / 2 ? 0.30 : 0.45
      return absolute ? value : 1 / value
    }
    let aux: [AnyHashable: Any] = [
      kCGImageAuxiliaryDataInfoData: z.withUnsafeBytes { Data($0) },
      kCGImageAuxiliaryDataInfoDataDescription: [
        "PixelFormat": Int(absolute ? kCVPixelFormatType_DepthFloat32 : kCVPixelFormatType_DisparityFloat32),
        "Width": width, "Height": height, "BytesPerRow": width * 4, "Orientation": orientation
      ],
      kCGImageAuxiliaryDataInfoMetadata: meta
    ]
    return aux
  }
}

#if os(macOS)
// The iOS simulator accepts half-float disparity photos but its ImageIO
// writer can fail with -16994. Make both files in the disposable host.
@main
enum DisparityFixtures {
  static func main() {
    let width = 640, height = 480
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    for absolute in [true, false] {
      var aux = DepthFixture.auxiliary(absolute)
      let pixels = (0..<(160 * 120)).map { i -> Float16 in i % 160 < 80 ? 1 / 0.30 : 1 / 0.45 }
      aux[kCGImageAuxiliaryDataInfoData] = pixels.withUnsafeBytes { Data($0) }
      aux[kCGImageAuxiliaryDataInfoDataDescription] = [
        "PixelFormat": Int(kCVPixelFormatType_DisparityFloat16),
        "Width": 160, "Height": 120, "BytesPerRow": 320, "Orientation": 1
      ]
      let file = URL(fileURLWithPath: absolute ? "metric-disparity.jpg" : "relative-disparity.jpg")
      let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)!
      CGImageDestinationAddImage(dest, context.makeImage()!, [kCGImagePropertyOrientation: 1] as CFDictionary)
      CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeDisparity, aux as CFDictionary)
      precondition(CGImageDestinationFinalize(dest))
    }
  }
}
#endif
