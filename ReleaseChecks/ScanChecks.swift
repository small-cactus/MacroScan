import AVFoundation
import ImageIO
import UIKit
import XCTest

@testable import MacroScan

/// Real journal → URLSession → loopback fixture → journal. Never point at a user's installation.
@MainActor
final class ScanChecks: XCTestCase {
  private func setupJournal() throws -> (JournalStore, SubscriptionManager, UIImage) {
    try XCTSkipUnless(Bundle.main.bundleIdentifier?.hasPrefix("local.review.Checks-") == true)
    let journal = JournalStore()
    journal.clearJournal()
    journal.setAnalysisEnabled(true)
    journal.setPreviewBeforeLogging(true)
    journal.usage = nil
    journal.profile = nil
    return (journal, SubscriptionManager(), try XCTUnwrap(UIImage(named: "WelcomeBowl")))
  }

  // Multi-scan and mask tests explicitly simulate an active paid plan.
  private func setupUnlimitedJournal() async throws -> (JournalStore, SubscriptionManager, UIImage) {
    let (journal, plan, photo) = try setupJournal()
    try await waitUntil { plan.initialStoreCheckComplete }
    plan.activeProductID = SubscriptionManager.yearlyID
    return (journal, plan, photo)
  }

  private func waitUntil(
    _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(8))
    while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(condition(), file: file, line: line)
  }

  private func preview(_ journal: JournalStore) async throws -> MealEntry {
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertNil(journal.firstFailedJob?.message)
    return try XCTUnwrap(journal.activePreviewJob?.meal)
  }

  func testDisplayPhotoChoiceSurvivesLoggingAndNeverReplacesScanInput() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.enqueueMeal(ScanInput(image: photo, mode: .fast), subscription: plan)
    let entry = try await preview(journal)
    let original = try XCTUnwrap(entry.decodedImage(original: true))
    XCTAssertEqual(entry.artwork?.kind, .menu)
    XCTAssertEqual(entry.artwork?.selected, true)
    XCTAssertLessThan(try XCTUnwrap(entry.decodedImage()).size.width, original.size.width)
    XCTAssertEqual(entry.correctionInput(hint: "larger", preview: true).image?.size, original.size)
    journal.chooseArtwork(for: entry.scanId, selected: false)
    journal.commitPreview(jobId: entry.scanId)
    XCTAssertEqual(journal.entries.first?.decodedImage()?.size, original.size)
    journal.chooseArtwork(for: entry.scanId, selected: true)
    let saved = try XCTUnwrap(journal.entries.first)
    let copy = try JSONDecoder().decode(MealEntry.self, from: JSONEncoder().encode(saved))
    XCTAssertEqual(copy.decodedImage()?.size, entry.decodedImage()?.size)
    XCTAssertEqual(copy.imageUri, entry.imageUri)
    XCTAssertEqual(copy.nutrients, entry.nutrients)
    journal.removeMeal(saved)
    journal.chooseArtwork(for: entry.scanId, selected: false)
    XCTAssertTrue(journal.entries.isEmpty)
  }

  func testRetiredArtworkRestoresOriginalWithoutLosingJournal() throws {
    XCTAssertNil(Bundle.main.url(forResource: "FoodMask", withExtension: "mlmodelc"))
    let photo = try XCTUnwrap(UIImage(named: "WelcomeBowl"))
    let original = try XCTUnwrap(MacroScanAPI.prepareJPEG(from: photo, maxSide: 512))
    let meal = MealEntry(scanId: "existing", date: MealEntry.isoString(), productName: "Rice",
                         imageUri: original, nutrients: FoodNutrients())
    let encoded = try JSONEncoder().encode(meal)
    var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    for selected in [true, false] {
      legacy["artwork"] = ["kind": "cutout", "jpeg": original, "selected": selected] as [String: Any]
      let archive = try JSONSerialization.data(withJSONObject: [legacy, legacy])
      let entries = try JSONDecoder().decode([MealEntry].self, from: archive)
      XCTAssertEqual(entries, [meal, meal])
      XCTAssertNotNil(entries.first?.decodedImage())
      XCTAssertFalse(String(decoding: try JSONEncoder().encode(entries), as: UTF8.self).contains("cutout"))
    }
  }

  private func galleryFile(absolute: Bool? = nil, orientation: Int = 1, quality: String = "high",
                           format: String = "public.jpeg", size: CGSize = CGSize(width: 640, height: 480),
                           flat: Bool = false) throws -> Data {
    let bytes = NSMutableData()
    let dest = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, format as CFString, 1, nil))
    let options = UIGraphicsImageRendererFormat()
    options.scale = 1
    options.opaque = true
    let photo = UIGraphicsImageRenderer(size: size, format: options).image { _ in
      UIImage(named: "WelcomeBowl")?.draw(in: CGRect(origin: .zero, size: size))
    }
    let tags: [CFString: Any] = [
      kCGImagePropertyOrientation: orientation,
      kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifFocalLength: 6.86, kCGImagePropertyExifFNumber: 1.8,
        kCGImagePropertyExifBodySerialNumber: "FixtureSecret"
      ] as [CFString: Any],
      kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any]
    ]
    CGImageDestinationAddImage(dest, try XCTUnwrap(photo.cgImage), tags as CFDictionary)
    if let absolute {
      var aux = DepthFixture.auxiliary(absolute, orientation: orientation, quality: quality)
      if flat {
        aux[kCGImageAuxiliaryDataInfoData] = [Float](repeating: 2.5, count: 160 * 120).withUnsafeBytes { Data($0) }
      }
      if size == CGSize(width: 480, height: 640) {
        let rotated = try AVDepthData(fromDictionaryRepresentation: aux).applyingExifOrientation(.right)
        aux = try XCTUnwrap(rotated.dictionaryRepresentation(forAuxiliaryDataType: nil))
        var layout = try XCTUnwrap(aux[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any])
        layout["Orientation"] = orientation
        aux[kCGImageAuxiliaryDataInfoDataDescription] = layout
      }
      CGImageDestinationAddAuxiliaryDataInfo(dest,
        absolute ? kCGImageAuxiliaryDataTypeDepth : kCGImageAuxiliaryDataTypeDisparity, aux as CFDictionary)
    }
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return bytes as Data
  }

  func testSavedMetricAndRelativeMapsStayRegistered() async throws {
    for format in ["public.jpeg", "public.heic"] {
      for orientation in 1...8 {
        for absolute in [true, false] {
          let data = try galleryFile(absolute: absolute, orientation: orientation, format: format)
          let decoded = await MacroScanAPI.decodeMealPhoto(data)
          let photo = try XCTUnwrap(decoded)
          let aspect = photo.image.size.width / photo.image.size.height
          let sample = try XCTUnwrap(photo.measurement)
          let packet = sample.evidence(aspect: aspect)
          let nearFirst = [1, 4, 5, 6].contains(orientation)
          XCTAssertEqual(packet.optics.focalMM, 6.9)
          if absolute {
            let grid = try XCTUnwrap(packet.depth, "\(format) orientation \(orientation)")
            XCTAssertEqual(grid.columns, orientation >= 5 ? 12 : 16)
            XCTAssertEqual(grid.zMM.first, nearFirst ? 300 : 450)
            XCTAssertEqual(grid.zMM.last, nearFirst ? 450 : 300)
            XCTAssertNil(packet.layers)
            XCTAssertNil(sample.scanEvidence(aspect: aspect, detailed: false))
          } else {
            XCTAssertNil(sample.depth)
            XCTAssertNil(packet.depth)
            let rows = try XCTUnwrap(packet.layers, "\(format) orientation \(orientation)")
            let expected = orientation >= 5 ? ["NNNN", "NNNN", "FFFF", "FFFF"] : Array(repeating: "NNFF", count: 4)
            XCTAssertEqual(rows, nearFirst ? expected : expected.reversed().map { String($0.reversed()) })
          }
        }
      }
    }
  }

  func testSavedJPEGSpikeSuppressionPreservesHolesAndEdges() {
    var z = (0..<4800).map { Float($0 % 80 < 40 ? 300 : 450) }
    z[100] = 710
    z[1200] = .nan
    z[1300] = 0
    for i in 2010...2014 { z[i] = 0 }
    for i in 2090...2094 { z[i] = 0 }
    z[2092] = 230
    let result = PortionMeter(distances: z, horizontalSpan: 1.3, verticalSpan: 0.975).denoised()
    XCTAssertEqual(result.distances[100], 300)
    XCTAssertEqual(result.distances[839], 300)
    XCTAssertEqual(result.distances[840], 450)
    XCTAssertTrue(result.distances[1200].isNaN)
    XCTAssertEqual(result.distances[1300], 0)
    XCTAssertEqual(result.distances[2092], 230)
    XCTAssertEqual(result.verticalSpan, 0.975)
    XCTAssertTrue(PortionMeter(distances: [], horizontalSpan: 1).denoised().distances.isEmpty)
  }

  func testPortraitSensorStorage() async throws {
    for orientation in 1...8 {
      let data = try galleryFile(absolute: true, orientation: orientation, size: CGSize(width: 480, height: 640))
      let decoded = await MacroScanAPI.decodeMealPhoto(data)
      let photo = try XCTUnwrap(decoded)
      let grid = try XCTUnwrap(photo.measurement?.evidence(aspect: photo.image.size.width / photo.image.size.height).depth)
      let topFirst = [1, 2, 5, 8].contains(orientation)
      XCTAssertEqual(grid.columns, orientation >= 5 ? 16 : 12)
      XCTAssertEqual(grid.zMM.first, topFirst ? 300 : 450)
      XCTAssertEqual(grid.zMM.last, topFirst ? 450 : 300)
    }
  }

  func testImportedMeasurementsAreScopedToTheSameWholePhoto() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    for absolute: Bool? in [true, false, nil] {
      let data = try galleryFile(absolute: absolute, orientation: 6)
      let decoded = await MacroScanAPI.decodeMealPhoto(data)
      let photo = try XCTUnwrap(decoded)
      for mode in ScanMode.allCases {
        let input = photo.input(mode: mode, preview: true)
        XCTAssertEqual(input.source, .gallery)
        journal.enqueueMeal(input, subscription: plan)
        let meal = try await preview(journal)
        let title = absolute == false ? "Layers received" :
          mode == .fast ? "Salmon bowl" : absolute == true ? "Depth received" : "Optics received"
        XCTAssertEqual(meal.productName, title)
        let jpeg = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(meal.imageUri)))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertFalse(jpeg.contains(Data("FixtureSecret".utf8)))
        XCTAssertNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDepth))
        XCTAssertNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDisparity))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertNil(meal.correctionInput(hint: "half", preview: true).measurement)
        journal.discardPreview(jobId: meal.scanId)
        for selection in ["include", "exclude", "exclude+include"] {
          let mask = photo.input(mode: mode, preview: true, selection: selection, flattened: "masked")
          XCTAssertNil(mask.measurement)
          XCTAssertEqual(mask.base64JPEG, "masked")
          XCTAssertEqual(mask.source, .circle)
        }
        XCTAssertNil(photo.input(mode: mode, preview: true, barcode: "4006381333931").measurement)
      }
    }
  }

  func testMetricDisparityAndRelativeDepthUseAccuracyFlag() async throws {
    for absolute in [true, false] {
      let name = absolute ? "metric-disparity" : "relative-disparity"
      let file = try XCTUnwrap(Bundle(for: ScanChecks.self).url(forResource: name, withExtension: "jpg"))
      let decoded = await MacroScanAPI.decodeMealPhoto(try Data(contentsOf: file))
      let packet = try XCTUnwrap(decoded?.measurement?.evidence(aspect: 4.0 / 3.0))
      XCTAssertEqual(packet.depth != nil, absolute)
      XCTAssertEqual(packet.layers != nil, !absolute)
      if absolute {
        XCTAssertEqual(packet.depth?.zMM.first, 300)
        XCTAssertEqual(packet.depth?.zMM.last, 450)
      }
    }
  }

  func testGalleryFallbacks() async throws {
    for data in [try galleryFile(absolute: false, flat: true),
                 try galleryFile(absolute: true, quality: "low"),
                 try galleryFile(absolute: false, quality: "low"),
                 try galleryFile(absolute: true, size: CGSize(width: 480, height: 480)),
                 try galleryFile(absolute: false, size: CGSize(width: 640, height: 360)),
                 try galleryFile(), try XCTUnwrap(UIImage(named: "WelcomeBowl")?.pngData())] {
      let decoded = await MacroScanAPI.decodeMealPhoto(data)
      let photo = try XCTUnwrap(decoded)
      XCTAssertNil(photo.measurement?.depth)
      XCTAssertNil(photo.measurement?.evidence(aspect: 4.0/3.0).layers)
    }
    let apex = CameraSample(metadata: [kCGImagePropertyExifDictionary as String: [
      kCGImagePropertyExifApertureValue as String: 4, kCGImagePropertyExifShutterSpeedValue as String: 7,
      kCGImagePropertyExifISOSpeed as String: 200, kCGImagePropertyExifFlash as String: -1,
      kCGImagePropertyExifFocalLength as String: Double.infinity,
    ] as [String: Any]], depth: nil).evidence(aspect: 1).optics
    XCTAssertEqual(apex.aperture, 4)
    XCTAssertEqual(apex.exposureMS, 7.8)
    XCTAssertEqual(apex.iso, 200)
    XCTAssertNil(apex.flash)
    XCTAssertNil(apex.focalMM)
  }

  func testOpticsAndUprightGrid() throws {
    var z = [Float](repeating: 400, count: 4800)
    for y in 0..<5 {
      for x in 0..<5 { z[y * 80 + x] = 321 }
    }
    let depth = PortionMeter(distances: z, horizontalSpan: 1.33)
    let corners = [0, 15, 191, 176, 0, 11, 191, 180]
    for orientation in 1...8 {
      let capture = CameraSample(metadata: [
        kCGImagePropertyOrientation as String: orientation,
        kCGImagePropertyGPSDictionary as String: ["private": "location"],
        kCGImagePropertyExifDictionary as String: [
          kCGImagePropertyExifFocalLength as String: 6.863,
          kCGImagePropertyExifFocalLenIn35mmFilm as String: 24,
          kCGImagePropertyExifFNumber as String: 1.78,
          kCGImagePropertyExifISOSpeedRatings as String: [125],
          kCGImagePropertyExifExposureTime as String: 0.008,
          kCGImagePropertyExifFlash as String: 9,
          "SerialNumber": "private"
        ]
      ], depth: depth)
      let packet = capture.evidence(aspect: orientation >= 5 ? 0.75 : 4.0/3.0)
      XCTAssertEqual(packet.optics.focalMM, 6.9)
      XCTAssertEqual(packet.optics.equivalent35MM, 24)
      XCTAssertEqual(packet.optics.aperture, 1.8)
      XCTAssertEqual(packet.optics.exposureMS, 8)
      XCTAssertEqual(packet.optics.iso, 125)
      XCTAssertEqual(packet.optics.flash, true)
      let grid = try XCTUnwrap(packet.depth)
      XCTAssertEqual(grid.columns, orientation >= 5 ? 12 : 16)
      XCTAssertEqual(grid.zMM.count, 192)
      XCTAssertEqual(grid.zMM.firstIndex(of: 320), corners[orientation-1])
      XCTAssertNil(capture.evidence(aspect: 1).depth)
      let json = String(decoding: try JSONEncoder().encode(packet), as: UTF8.self)
      XCTAssertFalse(json.contains("private"))
      XCTAssertLessThan(json.utf8.count, 1500)
    }
    XCTAssertNil(CameraSample(metadata: [:], depth: depth).evidence(aspect: 4.0/3.0).depth)
    let missing = PortionMeter(distances: [Float](repeating: .nan, count: 4800), horizontalSpan: 1.33)
    XCTAssertNil(CameraSample(metadata: [kCGImagePropertyOrientation as String: 1], depth: missing)
      .evidence(aspect: 4.0/3.0).depth)
  }

  func testOpticsTravelOnlyOnPlainDetailedPhoto() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    let capture = CameraSample(metadata: [
      kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifFocalLength as String: 6.86]
    ], depth: nil)
    for mode in ScanMode.allCases {
      for mask in ["all", "include"] {
        journal.enqueueMeal(ScanInput(image: photo, selection: mask, mode: mode, measurement: capture), subscription: plan)
        let meal = try await preview(journal)
        XCTAssertEqual(meal.productName, mode != .fast && mask == "all" ? "Optics received" : "Salmon bowl")
        let saved = String(decoding: try JSONEncoder().encode(meal), as: UTF8.self)
        XCTAssertFalse(saved.contains("focalMM"))
        journal.discardPreview(jobId: meal.scanId)
      }
    }
  }

  func testBundledCameraCalibrationAndFallbacks() throws {
    let data = try XCTUnwrap(NSDataAsset(name: "CameraMass")?.data)
    let model = try XCTUnwrap(CameraMassKernel.bundled)
    XCTAssertNil(CameraMassKernel(data: Data()))
    XCTAssertNil(CameraMassKernel(data: data.dropLast()))
    XCTAssertNil(CameraMassKernel(data: Data(repeating: 0, count: data.count)))
    // At the training mean every normalized channel is zero. The rounded
    // reference prediction comes from the independent Python fit.
    let mean = data.withUnsafeBytes { raw in
      (0..<820).map { raw.loadUnaligned(fromByteOffset: 12 + 4 * $0, as: Float.self) }
    }
    XCTAssertEqual(model.refine(features: mean, baseline: 200), 230)
    XCTAssertEqual(model.refine(features: mean, baseline: 60), 60)
    XCTAssertEqual(model.refine(features: [], baseline: 200), 200)
    for bad in [Float.nan, .infinity, 1e6] {
      var features = mean
      for i in 0..<52 { features[i] = bad }
      XCTAssertEqual(model.refine(features: features, baseline: 200), 200)
      features = mean
      for i in 52..<820 { features[i] = bad }
      XCTAssertEqual(model.refine(features: features, baseline: 200), 200)
    }
  }

  func testDepthGateAndCalibration() throws {
    let flat = [Float](repeating: 360, count: 80 * 60)
    func meter(_ z: [Float], span: Float = 1.35) -> PortionMeter {
      PortionMeter(distances: z, horizontalSpan: span)
    }
    let mound = flat.indices.map { index -> Float in
      let distance = hypot(Float(index % 80 - 40), Float(index / 80 - 30))
      return 360 - max(0, 40 - distance*3)
    }
    let geometry = try XCTUnwrap(meter(mound).features())
    XCTAssertEqual(geometry.count, 52)
    let grams = try XCTUnwrap(PortionMeter.predict(geometry: geometry, appearance: MealMass.reference))
    XCTAssertTrue((60...650).contains(grams))
    XCTAssertTrue(grams.isMultiple(of: 10))
    XCTAssertNil(PortionMeter.from(nil))
    XCTAssertNil(meter([]).features())
    XCTAssertNil(meter(flat).features())
    XCTAssertNil(meter(mound, span: .nan).features())
    XCTAssertNil(meter(mound.map { $0 * 2 }).features())
    XCTAssertNil(meter(mound.indices.map { $0 % 2 == 0 ? .nan : mound[$0] }).features())
    XCTAssertNil(meter(mound.indices.map { mound[$0] + Float($0 % 80)*2 }).features())
    XCTAssertNil(PortionMeter.predict(geometry: geometry, appearance: []))
    XCTAssertNil(PortionMeter.predict(geometry: geometry, appearance: [1] + [Float](repeating: 0, count: 767)))
    XCTAssertNil(PortionMeter.predict(geometry: geometry, appearance: [Float](repeating: .nan, count: 768)))
    XCTAssertNil(meter(mound).estimate(jpeg: "broken"))
  }

  func testCameraDataToWorkerAndBack() async throws {
    let (journal, plan, photo) = try setupJournal()
    let bytes = NSMutableData()
    let writer = try XCTUnwrap(
      CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
    let tags: [CFString: Any] = [
      kCGImagePropertyOrientation: 6,
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N",
      ],
      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Fixture"],
    ]
    CGImageDestinationAddImage(writer, try XCTUnwrap(photo.cgImage), tags as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    let decoded = await MacroScanAPI.decodePhoto(bytes as Data)
    journal.enqueueMeal(
      ScanInput(image: try XCTUnwrap(decoded), hint: "contract"), subscription: plan)
    let meal = try await preview(journal)
    let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(meal.imageUri)))
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let properties = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
    XCTAssertFalse(data.contains(Data("Fixture".utf8)))
    XCTAssertEqual(meal.calories, 546)
    XCTAssertEqual(meal.nutrients.ingredients?.first?.presentation.name, "Grilled salmon")
    XCTAssertEqual(meal.nutrients.ingredients?.first?.presentation.grams, 135)
    XCTAssertEqual(meal.nutrients.details?.bestSummary, "Assumed a cup of cooked rice.")
  }

  func testProvisionalTitlePrecedesNutritionWithoutChangingJournal() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    for mode in ScanMode.allCases {
      journal.enqueueMeal(ScanInput(image: photo, hint: "title", mode: mode), subscription: plan)
      try await waitUntil { journal.pendingJobs.first?.provisionalTitle == "鮭ごはん" }
      XCTAssertTrue(journal.entries.isEmpty)
      XCTAssertNil(journal.activePreviewJob)
      let result = try await preview(journal)
      XCTAssertEqual(result.displayTitle, "Salmon bowl")
      journal.discardPreview(jobId: result.scanId)
    }
    journal.enqueueMeal(ScanInput(image: photo, hint: "title"), subscription: plan)
    try await waitUntil { journal.pendingJobs.first?.provisionalTitle != nil }
    journal.cancelAllJobs()
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertTrue(journal.jobs.isEmpty && journal.entries.isEmpty)
  }

  func testInternalDownloadAfterFreeLimit() async throws {
    let (journal, plan, photo) = try setupJournal()
    try await waitUntil { plan.initialStoreCheckComplete }
    plan.activeProductID = nil
    setenv("CHECK_INTERNAL_DOWNLOAD", "yes", 1)
    defer {
      unsetenv("CHECK_INTERNAL_DOWNLOAD")
      plan.setTestFlightUnlimited(false)
    }
    await plan.refreshEntitlements()
    plan.activeProductID = nil
    plan.setTestFlightUnlimited(true)
    journal.usage = UsageCounts(day: AppDateKey.utcDayString(), scans: 3)
    for mode in ScanMode.allCases {
      journal.enqueueMeal(ScanInput(image: photo, hint: "beta proof", selection: "include", mode: mode), subscription: plan)
      let meal = try await preview(journal)
      XCTAssertEqual(meal.modeEnum, mode)
      XCTAssertEqual(journal.usage?.scans, 3)
      XCTAssertFalse(plan.paywallPresented)
      journal.discardPreview(jobId: meal.scanId)
    }
    plan.setTestFlightUnlimited(false)
    XCTAssertFalse(journal.canCircle(plan))
    XCTAssertTrue(journal.exhausted(isUnlimited: plan.isUnlimited, isPlus: plan.isPlus))
    journal.enqueueMeal(ScanInput(image: photo, mode: .accurate), subscription: plan)
    XCTAssertTrue(plan.paywallPresented)
    XCTAssertTrue(journal.jobs.isEmpty)
  }

  func testPhotoAllModesMasksAndProgress() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    for mode in ScanMode.allCases {
      for mask in ["all", "include", "exclude", "exclude+include"] {
        journal.enqueueMeal(
          ScanInput(image: photo, selection: mask, mode: mode), subscription: plan)
        let meal = try await preview(journal)
        XCTAssertEqual(meal.modeEnum, mode)
        XCTAssertEqual(meal.scanMetadata?.selection, mask)
        XCTAssertEqual(meal.hasDrawing, mask != "all")
        XCTAssertEqual(meal.nutrients.details?.isTextDescription, false)
        let image = try XCTUnwrap(meal.decodedImage())
        XCTAssertLessThanOrEqual(
          max(image.size.width, image.size.height), mode == .fast ? 1024 : 1536)
        // The fixture returns a menu crop for the full Fast photo only.
        // Both thumbnail paths must drop the original before showing the crop.
        if mode == .fast && mask == "all" {
          XCTAssertEqual(meal.artwork?.kind, .menu)
          XCTAssertEqual(meal.artwork?.selected, true)
          XCTAssertNil(journal.thumbnail(for: meal.scanId))
          XCTAssertNil(journal.activePreviewJob?.job.thumbnail)
        } else {
          XCTAssertNil(meal.artwork)
          XCTAssertNotNil(journal.thumbnail(for: meal.scanId))
          XCTAssertNotNil(journal.activePreviewJob?.job.thumbnail)
        }
        XCTAssertEqual(
          journal.activePreviewJob?.job.trail,
          mode == .fast ? [.photo, .inspect] : [.photo, .analyze, .inspect, .usda, .web, .compare, .portions])
        XCTAssertTrue(meal.usedUSDA)
        XCTAssertEqual(meal.nutrients.ingredients?.compactMap { $0.grams }, [135, 160, 45])
        XCTAssertEqual(journal.todayTotals, MacroTotals())
        journal.discardPreview(jobId: meal.scanId)
        XCTAssertNil(journal.thumbnail(for: meal.scanId))
      }
    }
  }

  func testMaskedAndPackagePhotosAreNotMistakenForLeftovers() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    for input in [
      ScanInput(image: photo, hint: "eaten", barcode: "4006381333931"),
      ScanInput(image: photo, hint: "eaten", selection: "exclude"),
    ] {
      journal.enqueueMeal(input, subscription: plan)
      let meal = try await preview(journal)
      XCTAssertEqual(meal.looksEaten, false)
      XCTAssertTrue(journal.entries.isEmpty)
      journal.discardPreview(jobId: meal.scanId)
    }
  }

  func testPackagePhotoConfirmRepeatUndoAndReload() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.enqueueMeal(ScanInput(image: photo, barcode: "4006381333931"), subscription: plan)
    let meal = try await preview(journal)
    XCTAssertEqual(meal.hadBarcode, true)
    UserDefaults.standard.removeObject(forKey: "ms_first_meal_logged")
    XCTAssertNil(journal.firstMealOfferID)
    journal.commitPreview(jobId: meal.scanId)
    journal.commitPreview(jobId: meal.scanId)
    XCTAssertEqual(journal.entries.count, 1)
    XCTAssertEqual(journal.todayTotals.calories, 546)
    XCTAssertEqual(journal.firstMealOfferID, meal.scanId)
    try await waitUntil { JournalStore().entries.first?.scanId == meal.scanId }
    XCTAssertNotNil(JournalStore().entries.first?.decodedImage())
    journal.repeatMeal(meal)
    XCTAssertNil(journal.firstMealOfferID)
    XCTAssertNil(JournalStore().firstMealOfferID)
    XCTAssertEqual(journal.todayTotals.calories, 1092)
    journal.removeMeal(meal)
    XCTAssertEqual(journal.todayTotals.calories, 546)
    XCTAssertNotEqual(journal.entries.first?.scanId, meal.scanId)
    journal.clearJournal()
    try await waitUntil { JournalStore().entries.isEmpty }
  }

  func testPortionEditIsLocalReversibleAndPreservesTheOriginal() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.enqueueMeal(ScanInput(image: photo, mode: .fast), subscription: plan)
    let original = try await preview(journal)
    let id = original.scanId
    let usage = journal.usage?.scans
    journal.changePortion(of: original, previewID: id, scale: 0.5, label: "Half")
    let half = try await preview(journal)
    XCTAssertEqual(half.calories, 273)
    XCTAssertEqual(half.protein, 18)
    XCTAssertEqual(half.nutrients.fiber?.amount, 3.5)
    XCTAssertEqual(half.sodium, 183)
    XCTAssertEqual(half.nutrients.ingredients?.first?.grams, 67.5)
    XCTAssertEqual(half.fullServing, original)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.commitPreview(jobId: id)
    let saved = try XCTUnwrap(journal.entries.first)
    journal.changePortion(of: saved, previewID: nil, scale: 0.75, label: "Three quarters")
    try await waitUntil { JournalStore().entries.first?.calories == 410 }
    let updated = try XCTUnwrap(JournalStore().entries.first)
    XCTAssertEqual(updated.date, saved.date)
    XCTAssertEqual(updated.fullServing, saved.fullServing)
    journal.changePortion(of: updated, previewID: nil, scale: 1, label: "")
    XCTAssertEqual(journal.entries, [saved.fullServing])
    XCTAssertEqual(journal.usage?.scans, usage)
    XCTAssertTrue(journal.pendingJobs.isEmpty)
    journal.removeMeal(saved.fullServing)
    journal.changePortion(of: updated, previewID: nil, scale: 1, label: "")
    XCTAssertTrue(journal.entries.isEmpty)
  }

  func testRescanningUsesOriginalAndKeepsServingDayAndDefault() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.usePaidScanModes(true)
    journal.setScanMode(.ultraAccurate)
    journal.enqueueMeal(ScanInput(image: photo, mode: .fast), subscription: plan)
    let first = try await preview(journal)
    XCTAssertTrue(journal.changePortion(of: first, previewID: first.scanId, scale: 0.5, label: "Half"))
    let pending = try await preview(journal)
    let input = pending.rescanInput(mode: .accurate, preview: true)
    XCTAssertEqual(input.image?.size, first.decodedImage(original: true)?.size)
    XCTAssertNil(input.description)
    XCTAssertNil(input.hint)
    journal.enqueueMeal(input, subscription: plan, correctingPreviewID: pending.scanId)
    let second = try await preview(journal)
    XCTAssertEqual(second.calories,273)
    XCTAssertEqual(second.fullServing.calories,546)
    XCTAssertEqual(second.modeEnum,.accurate)
    XCTAssertEqual(journal.jobs.count,1)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.commitPreview(jobId: second.scanId)
    let yesterday = MealEntry.isoString(from: Date().addingTimeInterval(-90000))
    journal.entries[0].date = yesterday
    let saved = journal.entries[0]
    XCTAssertEqual(saved.correctionInput(hint: "No oil",preview: false).mode,.fast)
    journal.enqueueMeal(saved.rescanInput(mode: .ultraAccurate, preview: false),
                        subscription: plan, replacesId: saved.scanId, inlineEditID: "newScan")
    let failure = await journal.finishInlineEdit("newScan")
    XCTAssertNil(failure)
    XCTAssertEqual(journal.entries.count,1)
    XCTAssertEqual(journal.entries.first?.modeEnum,.ultraAccurate)
    XCTAssertEqual(journal.entries.first?.date,yesterday)
    XCTAssertEqual(journal.entries.first?.calories,273)
    XCTAssertEqual(journal.scanMode,.ultraAccurate)
    XCTAssertEqual(journal.todayTotals.calories,0)
    var typed = saved
    typed.imageUri = nil
    let text = typed.rescanInput(mode: .accurate, preview: false)
    XCTAssertNil(text.image)
    XCTAssertTrue(text.description?.contains(saved.productName) == true)
    XCTAssertFalse(text.description?.contains("Prior total") == true)
  }

  func testLockedRescanDoesNotReplaceMeal() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    let pending = try await preview(journal)
    for mode in [ScanMode.accurate,.ultraAccurate] {
      journal.enqueueMeal(pending.rescanInput(mode: mode, preview: true), subscription: plan,
                          correctingPreviewID: pending.scanId, inlineEditID: "locked")
      XCTAssertTrue(journal.pendingJobs.isEmpty)
      XCTAssertEqual(journal.activePreviewJob?.meal, pending)
    }
  }

  func testCorrectionKeepsPhotoPortionAndMaskUntilSuccess() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(
      ScanInput(image: photo, selection: "include", mode: .accurate), subscription: plan)
    let old = try await preview(journal)
    func correct(_ hint: String) {
      journal.enqueueMeal(
        old.correctionInput(hint: hint, preview: true),
        subscription: plan, correctingPreviewID: old.scanId)
    }
    XCTAssertEqual(old.rescanInput(mode: .fast, preview: true).selection, "include")
    correct("reject")
    try await waitUntil { journal.firstFailedJob != nil }
    XCTAssertNil(journal.activePreviewJob)
    journal.cancelJob(id: try XCTUnwrap(journal.firstFailedJob?.id))
    XCTAssertEqual(journal.activePreviewJob?.meal, old)
    correct("slow")
    correct("slow")
    XCTAssertEqual(journal.pendingJobs.count, 1)
    journal.commitPreview(jobId: old.scanId)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.cancelJob(id: try XCTUnwrap(journal.pendingJobs.first?.id))
    XCTAssertEqual(journal.activePreviewJob?.meal, old)
    correct("half portion")
    let half = try await preview(journal)
    XCTAssertEqual(half.calories, 273)
    XCTAssertEqual(half.scanMetadata?.selection, "include")
    XCTAssertEqual(half.modeEnum, .fast)
    XCTAssertNotNil(half.decodedImage())
    XCTAssertEqual(journal.jobs.count, 1)
    XCTAssertEqual(half.nutrients.ingredients?.first?.grams, 67.5)
    XCTAssertEqual(journal.todayTotals.calories, 0)
    correct("slow")
    XCTAssertTrue(journal.pendingJobs.isEmpty)
    journal.discardPreview(jobId: half.scanId)
  }

  func testOutOfOrderAndCancelWhileInspecting() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(ScanInput(image: photo, hint: "slow", mode: .accurate), subscription: plan)
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    try await waitUntil { journal.activePreviewJob != nil }
    let first = try XCTUnwrap(journal.activePreviewJob?.meal)
    XCTAssertEqual(first.modeEnum, .fast)
    let stillFirst = try await preview(journal)
    XCTAssertEqual(first.scanId, stillFirst.scanId)
    journal.discardPreview(jobId: first.scanId)
    XCTAssertEqual(journal.activePreviewJob?.meal.productName, "Late meal")
    journal.clearJournal()
    journal.enqueueMeal(
      ScanInput(image: photo, hint: "visible", mode: .ultraAccurate), subscription: plan)
    try await waitUntil { journal.pendingJobs.first?.trail.contains(.usda) == true }
    journal.setAnalysisEnabled(false)
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    XCTAssertNotNil(plan.alertMessage)
    try await Task.sleep(for: .milliseconds(800))
    XCTAssertTrue(journal.jobs.isEmpty && journal.entries.isEmpty)
    journal.setAnalysisEnabled(true)
  }

  func testEditorSharesPreparedQuestionsAndClearsOnRemoval() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(ScanInput(image: photo, mode: .fast), subscription: plan)
    let meal = try await preview(journal)
    XCTAssertEqual(meal.nutrients.details?.editClues, ["Rice under salmon: full cup vs half"])
    let prepared = try XCTUnwrap(journal.editQuestions.first)
    XCTAssertEqual(prepared.id, meal.scanId)
    let questions = await journal.questions(for: meal)
    XCTAssertEqual(questions.map(\.text), ["I skipped the avocado", "I had half the rice"])
    XCTAssertEqual(questions.map(\.calorieDelta), [-72, -104])
    XCTAssertEqual(questions.first?.calorieLabel(scale: 0.5), "-36 cal")
    let added = MealEditSuggestion(text: "I cooked it in butter", calorieDelta: 44)
    XCTAssertEqual(added.calorieLabel(scale: 1), "+44 cal")
    XCTAssertEqual(added.calorieLabel(scale: 0.25), "+11 cal")
    let small = MealEditSuggestion(text: "I used skim milk", calorieDelta: -1)
    XCTAssertEqual(small.calorieLabel(scale: 0.25), "-0.25 cal")
    journal.commitPreview(jobId: meal.scanId)
    let saved = try XCTUnwrap(journal.entries.first)
    let again = await journal.questions(for: saved)
    XCTAssertEqual(questions, again)
    XCTAssertEqual(journal.editQuestions.first?.task, prepared.task)
    journal.removeMeal(saved)
    XCTAssertTrue(journal.editQuestions.isEmpty)
    journal.enqueueMeal(ScanInput(image: photo, mode: .fast), subscription: plan)
    let next = try await preview(journal)
    let task = try XCTUnwrap(journal.editQuestions.first?.task)
    journal.setAnalysisEnabled(false)
    XCTAssertTrue(task.isCancelled)
    let disabled = await journal.questions(for: next)
    XCTAssertTrue(disabled.isEmpty)
    XCTAssertTrue(journal.editQuestions.isEmpty)
  }

  func testSavedPhotoCorrectionKeepsDayAndDeleteWins() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(ScanInput(image: photo, hint: "eaten"), subscription: plan)
    // A stale server's "eaten" flag cannot bypass review of the photographed amount.
    let pending = try await preview(journal)
    XCTAssertTrue(journal.entries.isEmpty)
    XCTAssertFalse(try XCTUnwrap(pending.looksEaten))
    journal.commitPreview(jobId: pending.scanId)
    XCTAssertEqual(journal.entries.count, 1)
    let yesterday = MealEntry.isoString(from: Date().addingTimeInterval(-90000))
    journal.entries[0].date = yesterday
    let original = journal.entries[0]
    journal.enqueueMeal(
      original.correctionInput(hint: "half portion", preview: false),
      subscription: plan, replacesId: original.scanId)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertEqual(journal.entries.count, 1)
    let half = journal.entries[0]
    XCTAssertEqual(half.date, yesterday)
    XCTAssertEqual(half.calories, 273)
    XCTAssertEqual(journal.todayTotals.calories, 0)
    let edit = half.correctionInput(hint: "slow", preview: false)
    journal.enqueueMeal(edit, subscription: plan, replacesId: half.scanId)
    try await Task.sleep(for: .milliseconds(150))
    journal.removeMeal(half)
    journal.enqueueMeal(edit, subscription: plan, replacesId: half.scanId)
    XCTAssertTrue(journal.jobs.isEmpty)
    try await Task.sleep(for: .milliseconds(900))
    XCTAssertTrue(journal.entries.isEmpty)
  }

  func testBadResponsesNeverReachCountdownAndRetryWorks() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    for bad in [
      "busy", "incomplete", "malformed", "nofood", "bad nutrients", "huge", "missing", "disconnect",
    ] {
      journal.enqueueMeal(ScanInput(image: photo, hint: bad, mode: .accurate), subscription: plan)
      try await waitUntil { journal.pendingJobs.isEmpty }
      let error = try XCTUnwrap(journal.firstFailedJob, bad)
      XCTAssertFalse(error.message.isEmpty)
      XCTAssertNil(journal.activePreviewJob)
      XCTAssertTrue(journal.entries.isEmpty)
      journal.cancelJob(id: error.id)
    }
    for good in ["legacy", "renew"] {
      journal.enqueueMeal(
        ScanInput(image: photo, hint: good, mode: .ultraAccurate), subscription: plan)
      let meal = try await preview(journal)
      XCTAssertEqual(meal.calories, 546)
      journal.discardPreview(jobId: meal.scanId)
    }
  }

  func testDetailedModesRequirePaymentEvenBeforeFirstScan() async throws {
    let (journal, plan, photo) = try setupJournal()
    try await waitUntil { plan.initialStoreCheckComplete }
    for mode in [ScanMode.accurate, .ultraAccurate] {
      journal.chooseMode(mode, subscription: plan)
      XCTAssertEqual(journal.scanMode, .fast)
      XCTAssertTrue(plan.paywallPresented)
      plan.dismissPaywall()
      for input in [ScanInput(image: photo, mode: mode), ScanInput(description: "apple", mode: mode),
                    ScanInput(image: photo, mode: mode, fromGallery: true)] {
        journal.enqueueMeal(input, subscription: plan)
        XCTAssertEqual(plan.paywallPlacement, "mode-limit")
        XCTAssertTrue(plan.hasPendingMeal)
        XCTAssertTrue(journal.jobs.isEmpty)
        XCTAssertNil(journal.usage)
        plan.dismissPaywall()
      }
    }
    journal.chooseMode(.ultraAccurate, subscription: plan)
    plan.activeProductID = SubscriptionManager.yearlyID
    plan.dismissPaywall(didPurchase: true)
    XCTAssertEqual(journal.scanMode, .ultraAccurate)
    plan.activeProductID = SubscriptionManager.plusID
    XCTAssertTrue(plan.canUse(.accurate))
    XCTAssertTrue(plan.canUse(.ultraAccurate))
    journal.enqueueMeal(ScanInput(image: photo, mode: .accurate), subscription: plan)
    let result = try await preview(journal)
    XCTAssertEqual(result.modeEnum, .accurate)
    journal.usePaidScanModes(false)
    XCTAssertEqual(journal.scanMode, .fast)
  }

  func testFeatureAndQuotaOffersDoNotStartScans() throws {
    let (journal, plan, photo) = try setupJournal()
    journal.usage = UsageCounts(day: AppDateKey.utcDayString(), scans: 1, accurate: 1)
    let circle = ScanInput(image: photo, selection: "include")
    journal.enqueueMeal(circle, subscription: plan)
    XCTAssertEqual(PaywallDesign(placement: plan.paywallPlacement), .feature)
    plan.dismissPaywall()
    journal.enqueueMeal(ScanInput(image: photo, mode: .accurate), subscription: plan)
    XCTAssertEqual(plan.paywallPlacement, "mode-limit")
    XCTAssertEqual(PaywallDesign(placement: plan.paywallPlacement), .introduction)
    plan.dismissPaywall()
    journal.usage?.scans = 3
    journal.enqueueMeal(circle, subscription: plan)
    XCTAssertEqual(PaywallDesign(placement: plan.paywallPlacement), .scanLimit)
    XCTAssertTrue(plan.hasPendingMeal)
    XCTAssertTrue(plan.offerImage === photo)
    XCTAssertTrue(journal.pendingJobs.isEmpty)
    plan.dismissPaywall()
    XCTAssertNil(plan.offerImage)
    XCTAssertFalse(plan.hasPendingMeal)
    XCTAssertTrue(journal.jobs.isEmpty)
    journal.enqueueMeal(circle, subscription: plan)
    plan.activeProductID = SubscriptionManager.yearlyID
    plan.dismissPaywall(didPurchase: true)
    plan.dismissPaywall(didPurchase: true)
    XCTAssertEqual(journal.pendingJobs.count, 1)
    journal.cancelAllJobs()
  }

  func testFourthScanRetainsPhotoForVerifiedUpgradeOnly() async throws {
    let (journal, plan, photo) = try setupJournal()
    try await waitUntil { plan.initialStoreCheckComplete }
    for action in ["close", "buy"] {
      journal.enqueueMeal(ScanInput(image: photo, description: "locked-photo-" + action), subscription: plan)
      XCTAssertFalse(plan.paywallPresented)
      XCTAssertEqual(journal.pendingJobs.count, 1)
      try await waitUntil { plan.paywallPresented }
      XCTAssertEqual(plan.paywallPlacement, "no-scans-fortune")
      XCTAssertEqual(journal.usage?.scans, 3)
      XCTAssertTrue(plan.hasPendingMeal)
      XCTAssertTrue(plan.offerImage === photo)
      XCTAssertTrue(journal.jobs.isEmpty)
      XCTAssertTrue(journal.entries.isEmpty)
      if action == "close" {
        plan.dismissPaywall()
        XCTAssertNil(plan.offerImage)
        XCTAssertTrue(journal.jobs.isEmpty)
      } else {
        plan.activeProductID = SubscriptionManager.yearlyID
        plan.dismissPaywall(didPurchase: true)
        plan.dismissPaywall(didPurchase: true)
        XCTAssertEqual(journal.pendingJobs.count, 1)
        let meal = try await preview(journal)
        XCTAssertEqual(meal.productName, "Salmon bowl")
        XCTAssertNotNil(meal.decodedImage())
        XCTAssertTrue(journal.entries.isEmpty)
      }
    }
  }

  func testStaleLimitAndCanceledLimitCheck() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.usage = UsageCounts(day: AppDateKey.utcDayString(), scans: 3)
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    journal.cancelAllJobs()
    XCTAssertTrue(journal.jobs.isEmpty)
    journal.enqueueMeal(ScanInput(image: photo, fromGallery: true), subscription: plan)
    let meal = try await preview(journal)
    XCTAssertEqual(meal.productName, "Salmon bowl")
    XCTAssertEqual(journal.usage?.scans, 1)
    XCTAssertFalse(plan.paywallPresented)
  }

  func testThreeScanConcurrencyAndBlockedEdit() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    let first = try await preview(journal)
    XCTAssertEqual(journal.usage?.scans, 1)
    XCTAssertFalse(plan.paywallPresented)
    journal.discardPreview(jobId: first.scanId)
    XCTAssertEqual(JournalStore().usage?.scans, 1)
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    let second = try await preview(journal)
    journal.discardPreview(jobId: second.scanId)
    XCTAssertFalse(plan.paywallPresented)
    XCTAssertEqual(JournalStore().usage?.scans, 2)
    for _ in 0..<5 { journal.enqueueMeal(ScanInput(image: photo), subscription: plan) }
    XCTAssertEqual(journal.pendingJobs.count, 1)
    let meal = try await preview(journal)
    XCTAssertEqual(journal.usage?.scans, 3)
    XCTAssertEqual(JournalStore().usage?.scans, 3)
    XCTAssertFalse(plan.paywallPresented)
    journal.enqueueMeal(
      meal.correctionInput(hint: "half portion", preview: true),
      subscription: plan, correctingPreviewID: meal.scanId)
    XCTAssertEqual(journal.activePreviewJob?.meal, meal)
    XCTAssertTrue(plan.paywallPresented)
    XCTAssertEqual(PaywallDesign(placement: plan.paywallPlacement), .scanLimit)
    XCTAssertTrue(journal.pendingJobs.isEmpty)
  }

  func testLocalResetClearsRelaunchAndCancelsPhotoWithoutRefillingScans() async throws {
    let (journal, plan, photo) = try setupJournal()
    let defaults = UserDefaults.standard
    journal.saveProfile(name: "Sample", appleLinked: true)
    journal.setAvatar(photo.jpegData(compressionQuality: 0.5))
    journal.saveGoals(.default)
    XCTAssertTrue(journal.logWeight(73, in: .kg, on: Date()))
    journal.injectDebugPreviewJob()
    journal.repeatMeal(try XCTUnwrap(journal.activePreviewJob?.meal))
    XCTAssertFalse(journal.entries.isEmpty)
    journal.setScanMode(.ultraAccurate)
    journal.usePaidScanModes(true)
    journal.setScanMode(.ultraAccurate)
    journal.setPreviewBeforeLogging(false)
    journal.setCircleToScan(true)
    defaults.set("Dark", forKey: AppAppearance.preferenceKey)
    defaults.set(5, forKey: "ms_scan_orb_opens")
    defaults.set("1.0", forKey: "ms_review_version")
    let legacy = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("com.smallcactus.MacroScan/RCTAsyncLocalStorage_V1")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: legacy.appendingPathComponent("manifest.json"))
    journal.enqueueMeal(ScanInput(image: photo, hint: "slow", preview: false), subscription: plan)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertFalse(journal.pendingJobs.isEmpty)
    let quota = UsageCounts(day: AppDateKey.utcDayString(), scans: 2)
    journal.usage = quota
    defaults.set(try JSONEncoder().encode(quota), forKey: "ms_quota")
    try journal.resetApp()
    XCTAssertEqual(journal.resetGeneration, 1)
    XCTAssertEqual(journal.scanMode, .accurate)
    XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    try await Task.sleep(for: .milliseconds(900))
    for key in [AppAppearance.preferenceKey, "ms_scan_orb_opens", "ms_review_version",
                "ms_paid_scan_mode", "ms_scan_mode", "ms_avatar", "ms_local_counts"] {
      XCTAssertNil(defaults.object(forKey: key), key)
    }
    let fresh = JournalStore()
    for store in [journal, fresh] {
      XCTAssertTrue(store.entries.isEmpty && store.jobs.isEmpty && store.weights.isEmpty)
      XCTAssertTrue(store.previewBeforeLogging)
      XCTAssertFalse(store.circleToScanEnabled || store.isOnboarded || store.hasEverScanned)
      XCTAssertNil(store.profile)
      XCTAssertNil(store.goals)
      XCTAssertNil(store.avatar)
      XCTAssertEqual(store.weightUnit, WeightUnit.preferred())
      XCTAssertEqual(store.usage, quota)
    }
    XCTAssertEqual(fresh.scanMode, .fast)
    fresh.saveProfile(name: "Guest")
    XCTAssertEqual(fresh.profile?.appleLinked, true)
    fresh.setAnalysisEnabled(false)
    try fresh.resetApp()
    XCTAssertFalse(JournalStore().analysisEnabled)
    defaults.removeObject(forKey: "ms_requires_apple")
    defaults.removeObject(forKey: "ms_quota")
    fresh.setAnalysisEnabled(true)
  }

  func testResetDuringPhotoUpload() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.saveProfile(name: "Test")
    journal.saveGoals(.default)
    XCTAssertTrue(journal.logWeight(70, in: .kg, on: Date()))
    XCTAssertFalse(journal.logWeight(75, in: .kg, on: Date().addingTimeInterval(90000)))
    journal.enqueueMeal(ScanInput(image: photo, hint: "slow", preview: false), subscription: plan)
    try await Task.sleep(for: .milliseconds(150))
    try await journal.deleteAccountAndReset()
    try await Task.sleep(for: .milliseconds(900))
    XCTAssertTrue(journal.entries.isEmpty && journal.jobs.isEmpty && journal.weights.isEmpty)
    XCTAssertNil(journal.profile)
    XCTAssertNil(journal.goals)
    XCTAssertNil(journal.usage)
    XCTAssertTrue(JournalStore().entries.isEmpty)
  }

  private func color(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) throws -> [Int] {
    let cg = try XCTUnwrap(image.cgImage)
    let rect = CGRect(
      x: floor(x * CGFloat(cg.width)), y: floor(y * CGFloat(cg.height)), width: 1, height: 1)
    let sample = try XCTUnwrap(cg.cropping(to: rect))
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(
        CGContext(
          data: bytes.baseAddress, width: 1, height: 1,
          bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel.prefix(3).map(Int.init)
  }

  private func chart(width: Int, height: Int) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let size = CGSize(width: width, height: height)
    return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
      for (i, color) in [UIColor.red, .green, .blue, .white].enumerated() {
        color.setFill()
        renderer.fill(
          CGRect(
            x: i % 2 * (width / 2), y: i / 2 * (height / 2),
            width: width / 2 + 1, height: height / 2 + 1))
      }
    }
  }

  func testAllCameraOrientationsAndGalleryDecoding() async throws {
    let source = chart(width: 2048, height: 1280)
    let pixels = try XCTUnwrap(source.cgImage)
    for orientation in [
      UIImage.Orientation.up, .down, .left, .right, .upMirrored, .downMirrored, .leftMirrored,
      .rightMirrored,
    ] {
      let raw = UIImage(cgImage: pixels, scale: 1, orientation: orientation)
      let jpeg = try XCTUnwrap(raw.jpegData(compressionQuality: 0.95))
      let result = await MacroScanAPI.decodePhoto(jpeg)
      let upright = try XCTUnwrap(result)
      XCTAssertEqual(upright.imageOrientation, .up)
      XCTAssertEqual(max(upright.size.width, upright.size.height), 1536)
      let rendered = try XCTUnwrap(MacroScanAPI.prepareJPEG(from: raw, maxSide: 1536))
      let expected = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: rendered))))
      XCTAssertEqual(upright.size, expected.size)
      for x in [0.2, 0.8] as [CGFloat] {
        for y in [0.2, 0.8] as [CGFloat] {
          let a = try color(upright, x, y)
          let b = try color(expected, x, y)
          XCTAssertTrue(
            zip(a, b).allSatisfy { abs($0 - $1) < 15 }, "EXIF \(orientation.rawValue) at \(x),\(y)")
        }
      }
    }
    let png = await MacroScanAPI.decodePhoto(try XCTUnwrap(source.pngData()))
    XCTAssertEqual(png?.size.width, 1536)
    for bad in [Data(), Data([255, 216, 255]), Data("invalid".utf8)] {
      let result = await MacroScanAPI.decodePhoto(bad)
      XCTAssertNil(result)
    }
  }

  func testOverlappingOppositeCirclesKeepIntersectionAndExclusionWins() throws {
    func box(_ left: CGFloat, _ right: CGFloat) -> [CGPoint] {
      [
        CGPoint(x: left, y: 0.1), CGPoint(x: right, y: 0.1), CGPoint(x: right, y: 0.9),
        CGPoint(x: left, y: 0.9),
      ]
    }
    let photo = chart(width: 641, height: 481)
    let left = NormalizedPolygon(kind: .include, points: box(0.1, 0.65))
    let right = NormalizedPolygon(kind: .include, points: box(0.35, 0.9).reversed())
    let exclude = NormalizedPolygon(kind: .exclude, points: box(0.55, 0.75))
    for includes in [[], [left], [left, right], [right, left]] {
      for excludes in [[], [exclude]] {
        let jpeg = try XCTUnwrap(
          CircleToScanView.renderFlattenedJPEG(image: photo, includes: includes, excludes: excludes)
        )
        let img = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: jpeg))))
        for x: CGFloat in [0.03, 0.2, 0.4, 0.6, 0.8, 0.97] {
          let visible =
            (includes.isEmpty || (x > 0.1 && x < (includes.count == 1 ? 0.65 : 0.9)))
            && (excludes.isEmpty || x < 0.55 || x > 0.75)
          let actual = try color(img, x, 0.33)
          XCTAssertEqual(actual.max()! > 180, visible, "position \(x)")
          if !visible { XCTAssertTrue(actual.allSatisfy { (16...30).contains($0) }) }
        }
      }
    }
  }

  func testOddSizedTileOrderAndOuterEdges() throws {
    let photo = chart(width: 641, height: 481)
    let jpeg = try XCTUnwrap(MacroScanAPI.prepareJPEG(from: photo, maxSide: 1536))
    let tiles = try XCTUnwrap(MacroScanAPI.quadrantTiles(from: jpeg))
    XCTAssertEqual(tiles.count, 4)
    for (i, tile) in tiles.enumerated() {
      let img = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: tile))))
      XCTAssertEqual(Int(img.size.width), 371 + i % 2)
      XCTAssertEqual(Int(img.size.height), 278 + i / 2)
      let actual = try color(img, 0.5, 0.5)
      XCTAssertEqual(actual.map { $0 > 180 }, (0...2).map { i == 3 || i == $0 })
    }
    XCTAssertNil(MacroScanAPI.quadrantTiles(from: jpeg, budget: jpeg.utf8.count))
    XCTAssertNil(MacroScanAPI.prepareJPEG(from: photo, maxSide: 1024, maxBase64Bytes: 8))
  }

  func testMealImpactFollowsTheDayAndDoesNotCountSavedMealTwice() throws {
    let (journal, _, _) = try setupJournal()
    journal.goals = .default
    func entry(_ name: String, _ calories: Double, _ age: Double = 0) -> MealEntry {
      MealEntry(
        scanId: name, date: MealEntry.isoString(from: Date().addingTimeInterval(-age)),
        productName: name,
        nutrients: FoodNutrients(calories: NutrientAmount(amount: calories)))
    }
    let lunch = entry("Lunch", 546)
    let breakfast = entry("Breakfast", 680)
    let yesterday = entry("Dinner", 820, 90000)
    journal.entries = [breakfast, yesterday]
    let projected = journal.impact(of: lunch, preview: true)
    XCTAssertEqual(projected.share, 0.273, accuracy: 0.00001)
    XCTAssertEqual(projected.start, 0.34, accuracy: 0.00001)
    XCTAssertEqual(projected.remaining, 774)
    journal.entries.insert(lunch, at: 0)
    XCTAssertEqual(journal.impact(of: lunch, preview: false), projected)
    journal.entries.insert(entry("Snack", 1050), at: 0)
    let saved = journal.impact(of: lunch, preview: false)
    XCTAssertEqual(saved.start, projected.start)
    XCTAssertEqual(saved.share, projected.share)
    XCTAssertEqual(saved.remaining, -276)
    XCTAssertEqual(journal.impact(of: yesterday, preview: false).remaining, 1180)
    let large = journal.impact(of: entry("Large", 2300), preview: true)
    XCTAssertGreaterThan(large.start, 1)
    XCTAssertEqual(large.share, 1.15, accuracy: 0.00001)
    for goal in [nil, DailyGoals(calories: 0, proteins: 0, carbohydrates: 0, fats: 0)] {
      journal.goals = goal
      let missing = journal.impact(of: lunch, preview: false)
      XCTAssertEqual(missing.share, 0)
      XCTAssertEqual(missing.total, 0)
    }
  }
}
