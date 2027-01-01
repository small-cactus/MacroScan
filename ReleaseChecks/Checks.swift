import Metal
import StoreKit
import StoreKitTest
import SwiftUI
import UIKit
import UserNotifications
import XCTest
import simd

@testable import MacroScan

@MainActor
final class Checks: XCTestCase {
  // Real Fast titles for one public breakfast photo across the shipped app languages.
  func testLocalizedMealTitleFit() {
    let titles = [
      "ar": "بيض مخفوق وفواكه",
      "bn": "ফলসহ ডিমভাজি",
      "ca": "Ous remenats amb fruita",
      "cs": "Míchaná vejce s ovocem",
      "da": "Røræg med frugt",
      "de": "Frühstücksteller",
      "el": "Αυγά με φρούτα",
      "en": "Breakfast scramble",
      "es": "Revuelto con fruta",
      "fi": "Aamiaislautanen",
      "fr": "Assiette brunch",
      "gu": "ફળવાળી નાસ્તાની થાળી",
      "he": "מקושקשת עם פירות",
      "hi": "फ्रूट स्क्रैम्बल",
      "hr": "Kajgana s voćem",
      "hu": "Gyümölcsös rántotta",
      "id": "Orak-arik telur",
      "it": "Uova strapazzate",
      "ja": "スクランブルエッグの朝食",
      "kn": "ಹಣ್ಣಿನ ಉಪಾಹಾರ",
      "ko": "과일 곁들인 스크램블",
      "ml": "പഴവും മുട്ടയും",
      "mr": "फळांसोबत अंड्याची भुर्जी",
      "ms": "Telur hancur dan buah",
      "nb": "Eggerøre med frukt",
      "nl": "Roerei met fruit",
      "or": "ଫଳ ସହ ଅଣ୍ଡା ଭୁଜି",
      "pa": "ਫਲ ਤੇ ਅੰਡੇ",
      "pl": "Jajecznica z owocami",
      "pt": "Ovos mexidos com frutas",
      "ro": "Ouă jumări cu fructe",
      "ru": "Скрэмбл с фруктами",
      "sk": "Praženica s ovocím",
      "sl": "Jajca s sadjem",
      "sv": "Äggröra med frukt",
      "ta": "பழங்களுடன் முட்டை",
      "te": "గుడ్డు ఫ్రూట్ ప్లేట్",
      "th": "ไข่คนกับผลไม้รวม",
      "tr": "Meyveli kahvaltı tabağı",
      "uk": "Скрембл із фруктами",
      "ur": "انڈے اور پھل",
      "vi": "Trứng kèm trái cây",
      "zh-Hans": "水果炒蛋拼盘",
      "zh-Hant": "鮮果炒蛋盤",
    ]
    XCTAssertEqual(titles.count, 44)
    for (language, title) in titles {
      for (size, width) in [(14.5, 138.0), (17.0, 156.0), (19.0, 162.0)] {
        let text = Text(verbatim: title)
          .font(.system(size: size, weight: .bold, design: .rounded))
          .environment(\.locale, Locale(identifier: language))
          .environment(\.layoutDirection, ["he", "ar", "ur"].contains(language) ? .rightToLeft : .leftToRight)
        let full = UIHostingController(rootView: text.fixedSize(horizontal: false, vertical: true))
        let compact = UIHostingController(rootView: text.lineLimit(2).minimumScaleFactor(0.85).allowsTightening(true))
        let maxSize = CGSize(width: width, height: 600)
        let expanded = full.sizeThatFits(in: CGSize(width: width / 0.85, height: 600))
        let visible = compact.sizeThatFits(in: maxSize)
        XCTAssertLessThanOrEqual(expanded.height * 0.85, visible.height + 2, language + " " + title)
        XCTAssertLessThanOrEqual(visible.width, width + 1, language + " " + title)
      }
    }
  }

  func testIngredientRowsAndLegacyDescriptions() throws {
    let old = try JSONDecoder().decode(MealIngredient.self, from: Data(#"{"name":"**Grilled salmon**","description":"Grilled salmon, 135g, cooked."}"#.utf8))
    XCTAssertEqual(old.presentation.name, "Grilled salmon")
    XCTAssertEqual(old.presentation.note, "")
    XCTAssertEqual(old.presentation.grams, 135)
    for note in ["Per 100 g", "2 × 50 g", "Less than 1 g", "About 25 g", "½ cup cooked"] {
      let row = MealIngredient(name: "rice", description: note).presentation
      XCTAssertEqual(row.name, "Rice")
      XCTAssertNil(row.grams)
      XCTAssertEqual(row.note, note)
    }
    for name in ["Café", "김치", "豆腐", "أرز", "2% milk", "Açaí", "🥕"] {
      let row = MealIngredient(name: name, description: "0.5 grams", grams: 0.5)
      XCTAssertEqual(try JSONDecoder().decode(MealIngredient.self, from: JSONEncoder().encode(row)), row)
      XCTAssertEqual(row.presentation.name, name)
      XCTAssertEqual(row.presentation.grams, 0.5)
      XCTAssertTrue(row.presentation.note.isEmpty)
    }
    XCTAssertEqual(MealDetails(summary:"Assumed 1 cup of rice.",summaryText:" ").bestSummary, "Assumed 1 cup of rice.")
    XCTAssertEqual(MealDetails(summary:"Estimated based on the provided photo. Two slices.").bestSummary,"Two slices.")
    XCTAssertTrue(MealDetails(summary:"N/A").bestSummary.isEmpty)
    let unnamed = MealSource(url:"https://fdc.nal.usda.gov/")
    XCTAssertEqual(unnamed.displayTitle,"fdc.nal.usda.gov")
    for url in ["file:///tmp/file", "tel:123", "javascript:alert(1)", "https://test@invalid.example/", "invalid"] {
      XCTAssertNil(MealSource(url:url).webURL)
    }
  }

  func testPaidModeDefaultsAndOverrides() {
    let prefs = UserDefaults.standard
    let keys = ["ms_scan_mode", "ms_paid_scan_mode"]
    let saved = keys.map { prefs.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { prefs.set(value, forKey: key) } }
    keys.forEach { prefs.removeObject(forKey: $0) }
    let journal = JournalStore()
    XCTAssertEqual(journal.scanMode, .fast)
    journal.setScanMode(.fast)
    journal.usePaidScanModes(true)
    XCTAssertEqual(journal.scanMode, .accurate)
    journal.setScanMode(.ultraAccurate)
    journal.usePaidScanModes(true)
    XCTAssertEqual(journal.scanMode, .ultraAccurate)
    journal.usePaidScanModes(false)
    XCTAssertEqual(journal.scanMode, .fast)
    journal.setScanMode(.accurate)
    XCTAssertEqual(journal.scanMode, .fast)
    prefs.set("search", forKey: "ms_scan_mode")
    let restored = JournalStore()
    XCTAssertEqual(restored.scanMode, .fast)
    restored.usePaidScanModes(true)
    XCTAssertEqual(restored.scanMode, .ultraAccurate)
    restored.setScanMode(.fast)
    restored.usePaidScanModes(false)
    XCTAssertEqual(restored.scanMode, .fast)
    restored.usePaidScanModes(true)
    XCTAssertEqual(restored.scanMode, .fast)
    prefs.set("unknown", forKey: "ms_paid_scan_mode")
    restored.usePaidScanModes(false)
    restored.usePaidScanModes(true)
    XCTAssertEqual(restored.scanMode, .accurate)
  }

  func testServingSuggestionsAndCorrections() throws {
    func choices(_ serving: String) -> [ServingChoice] {
      let meal = MealEntry(scanId: "fixture", date: MealEntry.isoString(), productName: "Lunch",
                           nutrients: FoodNutrients(details: MealDetails(servingSize: serving)))
      return ServingChoice.suggestions(for: meal)
    }
    XCTAssertEqual(choices("6 plates").map(\.label), ["1 plate", "2 plates", "3 plates"])
    var tray = MealEntry(scanId: "pan", date: MealEntry.isoString(), productName: "Paella",
                         nutrients: FoodNutrients(calories: NutrientAmount(amount: 3200)))
    for (count,labels,expected) in [(8, ["1 plate","2 plates","3 plates"], [400,800,1200]),
                                     (2, ["½杯","1杯","1½杯"], [800,1600,2400]),
                                     (3, ["1 bol","1½ bols","2 bols"], [1067,1600,2133])] {
      tray.nutrients.details = MealDetails(batch: .init(count: count, labels: labels))
      XCTAssertTrue(tray.correctionContext.contains("Batch yield: \(count) · Prior total 3200 kcal"))
      let options = ServingChoice.suggestions(for: tray)
      XCTAssertEqual(options.map(\.label), labels)
      XCTAssertEqual(options.map { tray.portioned(scale: $0.scale, label: $0.label).calories }, expected)
    }
    let tacos = choices("3 tacos (240 g)")
    XCTAssertEqual(tacos.map(\.label), ["1 taco", "1½ tacos", "2 tacos"])
    XCTAssertEqual(tacos[2].scale, 2.0 / 3, accuracy: 0.0001)
    XCTAssertEqual(choices("2 sandwiches").map(\.label), ["½ sandwich", "1 sandwich", "1½ sandwiches"])
    XCTAssertEqual(choices("8 nuggets").map(\.label), ["2 nuggets", "4 nuggets", "7 nuggets"])
    for count in 1...100 {
      let options = choices(count == 1 ? "1 taco" : "\(count) tacos")
      XCTAssertEqual(Set(options.map(\.label)).count, 3)
      XCTAssertTrue(options.allSatisfy { $0.scale > 0 && $0.scale < 1 })
      XCTAssertTrue(options[0].scale < options[1].scale && options[1].scale < options[2].scale)
    }
    for serving in ["", "1 Chipotle bowl (450 g)", "1 apple (180 g edible)", "1 slice", "340 g",
                    "1 bowl (340 g)", "0,5 L", "125 ml", "5 g", "1.5 kg", "0 g",
                    "per 100 g", "2 × 50 g", "2 cups", "١ كوب (٢٥٠ مل)", "1杯 (300克)", "1 plate (about 320 g edible)"] {
      let options = choices(serving)
      XCTAssertEqual(options.map(\.label), ["One quarter", "Half", "Three quarters"])
      XCTAssertEqual(options.map(\.scale), [0.25, 0.5, 0.75])
    }
    let request = MealCorrection(meal: MealEntry(scanId: "a", date: MealEntry.isoString(),
      productName: "Tacos", nutrients: FoodNutrients(calories: NutrientAmount(amount: 600))))
    XCTAssertEqual(request.hint(note: " No cheese ", choice: nil), "No cheese")
    XCTAssertEqual(request.hint(note: "I had two bowls", choice: nil), "I had two bowls")
    let edited = request.hint(note: " No cheese ", choice: tacos[2])
    XCTAssertTrue(edited.contains("2 tacos"))
    XCTAssertTrue(edited.hasSuffix("No cheese"))

    // Partially eaten meals adapt quick portion suggestions to include the full serving (scale > 1)
    let halfBowl = MealEntry(
      scanId: "half-bowl",
      date: MealEntry.isoString(),
      productName: "Chicken Burrito Bowl",
      nutrients: FoodNutrients(
        calories: NutrientAmount(amount: 350),
        proteins: NutrientAmount(amount: 25),
        details: MealDetails(remainingFraction: 0.5, servingSize: "½ bowl (220 g)")
      )
    )
    let halfOpts = ServingChoice.suggestions(for: halfBowl)
    XCTAssertEqual(halfOpts.map(\.label), ["Half left", "¾ bowl", "Full bowl"])
    XCTAssertEqual(halfOpts.map(\.scale), [0.5, 1.5, 2.0])
    let fullBowl = halfBowl.portioned(scale: halfOpts[2].scale, label: halfOpts[2].label)
    XCTAssertEqual(fullBowl.calories, 700)
    XCTAssertEqual(fullBowl.protein, 50)
    XCTAssertEqual(fullBowl.nutrients.details?.servingSize, "Full bowl")
    XCTAssertEqual(fullBowl.portioned(scale: 1.0, label: "").calories, 350)

    // Client-side fractional servingSize fallback without explicit remainingFraction
    let halfSandwich = MealEntry(
      scanId: "half-sub",
      date: MealEntry.isoString(),
      productName: "Turkey Club",
      nutrients: FoodNutrients(
        calories: NutrientAmount(amount: 310),
        details: MealDetails(servingSize: "1/2 sandwich (140 g)")
      )
    )
    XCTAssertEqual(ServingChoice.suggestions(for: halfSandwich).map(\.label), ["Half left", "¾ sandwich", "Full sandwich"])

    // Mostly eaten bowl (¼ left pictured) -> Half bowl (2×), ¾ bowl (3×), Full bowl (4×)
    let quarterLeft = MealEntry(
      scanId: "quarter-left",
      date: MealEntry.isoString(),
      productName: "Ramen Bowl",
      nutrients: FoodNutrients(
        calories: NutrientAmount(amount: 180),
        details: MealDetails(remainingFraction: 0.25, servingSize: "¼ bowl")
      )
    )
    let qOpts = ServingChoice.suggestions(for: quarterLeft)
    XCTAssertEqual(qOpts.map(\.label), ["½ bowl", "¾ bowl", "Full bowl"])
    XCTAssertEqual(qOpts.map(\.scale), [2.0, 3.0, 4.0])
    XCTAssertEqual(quarterLeft.portioned(scale: qOpts[2].scale, label: qOpts[2].label).calories, 720)

    // Quarter eaten (¾ left pictured) -> Full bowl (1.333×)
    let threeQuarterLeft = MealEntry(
      scanId: "three-quarter-left",
      date: MealEntry.isoString(),
      productName: "Acai Bowl",
      nutrients: FoodNutrients(
        calories: NutrientAmount(amount: 450),
        details: MealDetails(remainingFraction: 0.75, servingSize: "¾ bowl")
      )
    )
    let tqOpts = ServingChoice.suggestions(for: threeQuarterLeft)
    XCTAssertEqual(tqOpts.map(\.label), ["Half left", "¾ left", "Full bowl"])
    XCTAssertEqual(threeQuarterLeft.portioned(scale: tqOpts[2].scale, label: tqOpts[2].label).calories, 600)
  }

  func testInternalAccessRequiresDownloadAndPreservesRealPlan() async {
    let plan = SubscriptionManager()
    for _ in 0..<160 where !plan.initialStoreCheckComplete {
      try? await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(plan.initialStoreCheckComplete)
    let saved = UserDefaults.standard.object(forKey: "ms_testflight_unlimited")
    defer {
      unsetenv("CHECK_INTERNAL_DOWNLOAD")
      UserDefaults.standard.set(saved, forKey: "ms_testflight_unlimited")
    }
    plan.activeProductID = nil
    plan.setTestFlightUnlimited(true)
    XCTAssertNil(plan.betaScanProof)
    XCTAssertFalse(plan.isUnlimited)
    setenv("CHECK_INTERNAL_DOWNLOAD", "yes", 1)
    await plan.refreshEntitlements()
    XCTAssertNotNil(plan.testFlightDownload)
    XCTAssertNil(plan.betaScanProof)
    plan.activeProductID = nil
    plan.jwsToken = nil
    plan.setTestFlightUnlimited(true)
    XCTAssertEqual(plan.betaScanProof, "fixture-only")
    XCTAssertTrue(plan.isUnlimited)
    XCTAssertTrue(ScanMode.allCases.allSatisfy { plan.canUse($0) })
    XCTAssertTrue(JournalStore().canCircle(plan))
    plan.presentPaywall(placement: "mode-menu")
    XCTAssertFalse(plan.paywallPresented)
    XCTAssertNil(plan.activeProductID)
    XCTAssertNil(plan.jwsToken)
    await plan.refreshEntitlements()
    XCTAssertEqual(plan.betaScanProof, "fixture-only")
    plan.activeProductID = SubscriptionManager.plusID
    plan.jwsToken = "real-plan"
    XCTAssertFalse(plan.isPlus)
    plan.setTestFlightUnlimited(false)
    XCTAssertTrue(plan.isPlus)
    XCTAssertFalse(plan.isUnlimited)
    XCTAssertEqual(plan.jwsToken, "real-plan")
    plan.activeProductID = SubscriptionManager.yearlyID
    plan.setTestFlightUnlimited(true)
    plan.setTestFlightUnlimited(false)
    XCTAssertTrue(plan.isUnlimited)
    plan.setTestFlightUnlimited(true)
    unsetenv("CHECK_INTERNAL_DOWNLOAD")
    await plan.refreshEntitlements()
    XCTAssertNil(plan.betaScanProof)
    XCTAssertNil(plan.testFlightDownload)
    plan.resetPresentation()
    XCTAssertFalse(UserDefaults.standard.bool(forKey: "ms_testflight_unlimited"))
  }

  func testQuotas() {
    let today = AppDateKey.utcDayString()
    let defaults = UserDefaults.standard
    defaults.set(Date().addingTimeInterval(86400).timeIntervalSince1970 * 1000, forKey: "ms_intro_until")
    defaults.set(today, forKey: "ms_first_use_day")
    let journal = JournalStore()
    journal.usage = nil
    journal.scanMode = .fast
    let plan = SubscriptionManager()
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 3)
    XCTAssertFalse(journal.exhausted(isUnlimited: false, isPlus: false))
    journal.usage = UsageCounts(day: today, scans: 2)
    XCTAssertFalse(journal.exhausted(isUnlimited: false, isPlus: false))
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 1)
    journal.usage = UsageCounts(day: today, scans: 3)
    XCTAssertFalse(journal.canCircle(plan))
    plan.activeProductID = SubscriptionManager.plusID
    XCTAssertTrue(journal.canCircle(plan))
    plan.activeProductID = nil
    XCTAssertTrue(journal.exhausted(isUnlimited: false, isPlus: false))
    XCTAssertFalse(journal.exhausted(isUnlimited: true, isPlus: false))
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: true), 17)
    journal.usage = UsageCounts(day: "2001-01-01", scans: 3)
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 3)
    journal.usage = UsageCounts(day: today, scans: 1, accurate: 1)
    journal.scanMode = .accurate
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 0)
    journal.scanMode = .fast
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 2)
  }

  func testScanModesAndEvidence() throws {
    XCTAssertEqual(ScanMode.allCases.map(\.rawValue), ["fast", "accurate", "search"])
    XCTAssertEqual(try JSONDecoder().decode(ScanMode.self, from: Data(#""search""#.utf8)), .ultraAccurate)
    XCTAssertGreaterThan(ScanMode.ultraAccurate.requestTimeout, 205)
    XCTAssertGreaterThan(ScanMode.accurate.requestTimeout, 95)
    XCTAssertGreaterThan(ScanMode.fast.requestTimeout, 42)
    let journal = JournalStore()
    journal.usage = UsageCounts(day: AppDateKey.utcDayString(), scans: 1, accurate: 0, search: 1)
    journal.scanMode = .ultraAccurate
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 0)
    journal.scanMode = .accurate
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 0)

    let details = MealDetails(summary: "No leftovers eaten", servingSize: "225 g")
    var meal = MealEntry(scanId: "test", date: MealEntry.isoString(), productName: "Rice",
      nutrients: FoodNutrients(details: details), scanMetadata: ScanMetadata(scanMode: "search"))
    XCTAssertEqual(meal.modeEnum, .ultraAccurate)
    XCTAssertFalse(meal.usedUSDA)
    meal.scanMetadata?.scanMode = "fast"
    meal.nutrients.details?.sources = [MealSource(url: "https://fdc.nal.usda.gov/food-details/168878/nutrients")]
    XCTAssertTrue(meal.usedUSDA)
    XCTAssertTrue(meal.correctionContext.contains("225 g"))
    XCTAssertFalse(meal.correctionContext.contains("Prior total"))
    meal.nutrients.calories = NutrientAmount(amount: 390)
    XCTAssertTrue(meal.correctionContext.contains("Prior total 390 kcal"))
    XCTAssertFalse(meal.correctionContext.contains("Protein 0 g"))
    meal.productName = String(repeating: "🍙", count: 900)
    XCTAssertLessThanOrEqual(meal.correctionContext.utf16.count, 800)
    for (json, eaten) in [
      (#"{"food":{"details":{"summary":"leftover"}}}"#, false),
      (#"{"food":{"looksEaten":true}}"#, true),
      (#"{"looksEaten":false,"food":{"looksEaten":true}}"#, false),
      (#"{"looksEaten":true,"food":{}}"#, true)
    ] {
      let result = try JSONDecoder().decode(ScanAPIResponse.self, from: Data(json.utf8))
      XCTAssertEqual(result.alreadyEaten, eaten)
    }
  }

  func testScanTrailFollowsOnlyItsOwnRunningJob() {
    var first = ScanJob(id: "a", label: "meal", status: .scanning, mode: .ultraAccurate)
    var other = ScanJob(id: "b", label: "text", status: .scanning, mode: .accurate)
    var fast = ScanJob(id: "c", label: "quick", status: .scanning, mode: .fast)
    first.record(.photo)
    other.record(.text)
    for stage in [ScanStage.inspect, .usda, .web, .web, .compare] {
      first.record(stage)
      fast.record(stage)
    }
    XCTAssertEqual(first.trail, [.photo, .inspect, .usda, .web, .compare])
    XCTAssertEqual(other.trail, [.text])
    XCTAssertEqual(fast.trail, [.inspect])
    first.receive(.title("鮭ごはん"))
    XCTAssertEqual(first.provisionalTitle, "鮭ごはん")
    XCTAssertNil(other.provisionalTitle)
    first.status = .failed(message: "canceled", code: nil)
    other.status = .failed(message: "canceled", code: nil)
    other.receive(.title("Late"))
    XCTAssertNil(other.provisionalTitle)
    first.record(.portions)
    XCTAssertEqual(first.currentStage, .compare)
    XCTAssertNil(ScanStage(rawValue: "arbitrary text"))
  }

  func testDetailedImageBudget() throws {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let size = CGSize(width: 911, height: 729)
    let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      UIColor.systemGreen.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
    }
    let jpeg = try XCTUnwrap(MacroScanAPI.prepareJPEG(from: image, maxSide: 1024))
    let tiles = try XCTUnwrap(MacroScanAPI.quadrantTiles(from: jpeg))
    XCTAssertEqual(tiles.count, 4)
    XCTAssertLessThanOrEqual(tiles.reduce(jpeg.utf8.count) { $0 + $1.utf8.count }, 3_400_000)
    XCTAssertNil(MacroScanAPI.quadrantTiles(from: jpeg, budget: jpeg.utf8.count))
  }

  func testWeightTimelineUsesTheSelectedPace() {
    let loss = OnboardingPaceOption.lossOptions
    let gain = OnboardingPaceOption.gainOptions
    XCTAssertEqual(loss[2].estimatedDuration(from: 165, to: 162, unit: .lb), "2 weeks")
    XCTAssertEqual(loss[0].estimatedDuration(from: 165, to: 162, unit: .lb), "6 weeks")
    XCTAssertEqual(loss[1].estimatedDuration(from: 165, to: 164, unit: .lb), "1 week")
    XCTAssertEqual(loss[3].estimatedDuration(from: 165, to: 164, unit: .lb), "0.5 weeks")
    XCTAssertEqual(loss[1].estimatedDuration(from: 190, to: 164, unit: .lb), "26 weeks")
    XCTAssertEqual(gain[1].estimatedDuration(from: 75, to: 78, unit: .kg), "13 weeks")
    XCTAssertEqual(gain[3].estimatedDuration(from: 75, to: 78, unit: .kg), "7 weeks")
    XCTAssertNil(gain[1].estimatedDuration(from: 75, to: 75, unit: .kg))
    XCTAssertEqual(gain[1].chartMilestones(from: 165, to: 177, unit: .lb), ["6 weeks", "12 weeks", "24 weeks"])
    XCTAssertEqual(loss[1].chartMilestones(from: 165, to: 153, unit: .lb).last, "12 weeks")
    XCTAssertEqual(gain[1].chartMilestones(from: 75, to: 78, unit: .kg).last, "13 weeks")
    XCTAssertEqual(loss[1].chartMilestones(from: 165, to: 164, unit: .lb), ["0.25 weeks", "0.5 weeks", "1 week"])
    XCTAssertEqual(loss[3].chartMilestones(from: 165, to: 164, unit: .lb), ["0.12 weeks", "0.25 weeks", "0.5 weeks"])
    XCTAssertEqual(loss[1].chartMilestones(from: 190, to: 164, unit: .lb).last, "26 weeks")
    XCTAssertTrue(gain[1].chartMilestones(from: 75, to: 75, unit: .kg).isEmpty)
  }

  func testWeightTargetIsNotAWeighIn() throws {
    let prefs = UserDefaults.standard
    let key = "ms_target_weight_kg"
    let prior = prefs.object(forKey: key)
    defer { prefs.set(prior, forKey: key) }
    prefs.removeObject(forKey: key)
    let journal = JournalStore()
    XCTAssertNil(journal.targetWeightKg)
    let measurements = journal.weights
    let goals = journal.goals
    journal.setWeightTarget(WeightUnit.lb.kilograms(162))
    let reopened = JournalStore()
    let kg = try XCTUnwrap(reopened.targetWeightKg)
    XCTAssertEqual(WeightUnit.lb.display(kg), 162, accuracy: 0.001)
    XCTAssertEqual(kg, 73.48, accuracy: 0.01)
    for invalid in [-1.0, 0, .nan, .infinity, 1001] {
      reopened.setWeightTarget(invalid)
      XCTAssertEqual(reopened.targetWeightKg, kg)
    }
    reopened.setWeightTarget(71)
    XCTAssertEqual(JournalStore().targetWeightKg, 71)
    reopened.setWeightTarget(nil)
    XCTAssertNil(JournalStore().targetWeightKg)
    XCTAssertEqual(reopened.weights, measurements)
    XCTAssertEqual(reopened.goals, goals)
  }

  func testLocalWeightInput() {
    for text in ["70.25", "70,25", "٧٠٫٢٥", "۷۰٫۲۵", "７０.２５", "७०.२५", "৭০.২৫"] {
      XCTAssertEqual(WeightUnit.kg.parse(text), 70.25, text)
    }
    for text in ["", "-70", "0", "70.123", "৭০.২.৫", "1,2.3", "½", "1e2"] {
      XCTAssertNil(WeightUnit.kg.parse(text), text)
    }
  }

  func testPaywallButtonWhites() throws {
    if #available(iOS 26.0, *) {
      let environment = EnvironmentValues()
      let surface = PaywallButtonLight.surface.resolveHDR(in: environment)
      let highlight = PaywallButtonLight.highlight.resolveHDR(in: environment)
      XCTAssertGreaterThan(surface.linearRed, 1)
      XCTAssertGreaterThan(highlight.linearRed, surface.linearRed)
      for white in [surface, highlight] {
        XCTAssertEqual(white.linearRed, white.linearGreen, accuracy: 0.001)
        XCTAssertEqual(white.linearRed, white.linearBlue, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(white.headroom), white.linearRed, accuracy: 0.001)
      }
    } else {
      XCTAssertEqual(PaywallButtonLight.surface, .white)
      XCTAssertEqual(PaywallButtonLight.highlight, .white)
    }
  }

  func testPaywallResources() {
    XCTAssertNotNil(UIImage(named: "UnlimitedWordmark"))
    XCTAssertNotNil(UIImage(named: "PaywallFood"))
    for name in ["SharedPlate", "CarouselSteak", "CarouselPasta"] + (1...7).map({ "OfferMeal\($0)" }) {
      XCTAssertNotNil(UIImage(named: name), name)
    }
  }

  func testContextualPaywalls() {
    XCTAssertEqual(PaywallDesign(placement: "first-meal"), .firstMeal)
    XCTAssertEqual(PaywallDesign(placement: "feature-showcase"), .feature)
    for placement in ["last-scan", "no-scans-fortune"] {
      XCTAssertEqual(PaywallDesign(placement: placement), .scanLimit)
    }
    for placement in ["onboarding", "fortune", "testflight", "deeplink", "mode-limit", "mode-menu"] {
      XCTAssertEqual(PaywallDesign(placement: placement), .introduction)
    }
  }

  func testMacroChipsFollowTheCircledPortion() throws {
    let foods = (0...3).map { TacoSelection.preset($0) }
    let partial = try XCTUnwrap(TacoSelection.drawn([
      CGPoint(x: 72, y: 152), CGPoint(x: 122, y: 152),
      CGPoint(x: 122, y: 209), CGPoint(x: 72, y: 209)
    ]))
    let tiny = try XCTUnwrap(TacoSelection.drawn([
      CGPoint(x: 215, y: 305), CGPoint(x: 242, y: 305),
      CGPoint(x: 242, y: 327), CGPoint(x: 215, y: 327)
    ]))
    for food in foods + [partial, tiny] {
      let points = (0..<4).map(food.badgeCenter)
      for (i, p) in points.enumerated() {
        XCTAssertTrue((34...298).contains(p.x))
        XCTAssertTrue((33...309).contains(p.y))
        XCTAssertEqual(p.x < food.portionBounds.midX, i == 0 || i == 3)
        XCTAssertEqual(p.y < food.portionBounds.midY, i < 2)
        for other in points.prefix(i) {
          XCTAssertTrue(abs(p.x - other.x) >= 110 || abs(p.y - other.y) >= 60)
        }
      }
    }
    XCTAssertLessThan(foods[0].badgeCenter(1).x, foods[1].badgeCenter(1).x)
    XCTAssertLessThan(foods[1].badgeCenter(0).x, foods[2].badgeCenter(0).x)
    XCTAssertGreaterThan(foods[3].badgeCenter(0).y, foods[2].badgeCenter(0).y)
    XCTAssertNotEqual(partial.badgeCenter(1), foods[0].badgeCenter(1))
  }

  func testSharedPlateInteraction() throws {
    XCTAssertEqual(TacoSelection.example.item, 1)
    XCTAssertEqual(TacoSelection.example.amounts[0], 210, accuracy: 0.01)
    for (i, x) in TacoSelection.centers.enumerated() {
      let taco = try XCTUnwrap(TacoSelection.drawn([CGPoint(x: x, y: 190)]))
      XCTAssertEqual(taco.item, i)
      XCTAssertEqual(taco.name, "1 chicken taco")
      XCTAssertEqual(taco.amounts[0], 210, accuracy: 0.01)
    }
    let right = [CGPoint(x: 169, y: 80), CGPoint(x: 345, y: 82),
                 CGPoint(x: 350, y: 249), CGPoint(x: 169, y: 245)]
    let all = [CGPoint(x: 45, y: 60)] + right + [CGPoint(x: 40, y: 310)]
    for loop in [right, all, Array(all.reversed())] {
      let portion = try XCTUnwrap(TacoSelection.drawn(loop))
      XCTAssertGreaterThan(portion.amounts[0], 0)
      XCTAssertLessThanOrEqual(portion.amounts[0], 210)
      for (i, x) in TacoSelection.centers.enumerated() {
        XCTAssertEqual(portion.path.contains(CGPoint(x: x, y: 190)), i == portion.item)
      }
    }
    let lime = try XCTUnwrap(TacoSelection.drawn([CGPoint(x: 232, y: 314)]))
    XCTAssertEqual(lime.item, 3)
    XCTAssertEqual(lime.amounts[0], 4, accuracy: 0.01)
    let limeLoop = [CGPoint(x: 215, y: 305), CGPoint(x: 242, y: 305),
                    CGPoint(x: 242, y: 327), CGPoint(x: 215, y: 327)]
    XCTAssertEqual(TacoSelection.drawn(limeLoop)?.item, 3)
    XCTAssertNil(TacoSelection.drawn(limeLoop.map { CGPoint(x: $0.x, y: 402 - $0.y) }))
    let partial = TacoSelection.drawn([CGPoint(x: 72, y: 152), CGPoint(x: 122, y: 152),
                                       CGPoint(x: 122, y: 209), CGPoint(x: 72, y: 209)])
    XCTAssertEqual(partial?.item, 0)
    XCTAssertTrue((0.1..<210).contains(partial?.amounts[0] ?? 0))
    XCTAssertNil(TacoSelection.drawn([]))
    XCTAssertNil(TacoSelection.drawn([.zero]))
    XCTAssertNil(TacoSelection.drawn([.zero, CGPoint(x: 310, y: 310)]))
  }

  func testOnboardingEstimatesMatchPhotoComparison() throws {
    let photos = try XCTUnwrap(UIImage(named: "BenchmarkMeals")?.cgImage)
    XCTAssertEqual(photos.width, 8 * 168)
    XCTAssertEqual(photos.height, 6 * 112)
    let credits = try XCTUnwrap(Bundle.main.url(forResource: "Nutrition5k", withExtension: "txt"))
    let ids = try String(contentsOf: credits, encoding: .utf8)
      .split(whereSeparator: { $0.isWhitespace }).filter { $0.hasPrefix("dish_") }
    XCTAssertEqual(ids.count, PracticeBenchmark.differences.count)
    XCTAssertEqual(Set(ids).count, ids.count)
    let errors = PracticeBenchmark.differences
    XCTAssertEqual(errors.count, 48)
    XCTAssertEqual([50, 100, 150].map { PracticeBenchmark.count(within: $0) }, [19, 30, 39])
    XCTAssertEqual((errors.reduce(0, +) / 48).rounded(), 6)
    XCTAssertEqual((errors.map(abs).reduce(0, +) / 48).rounded(), 91)
    XCTAssertNotNil(UIImage(named: "PracticeBowl"))
  }

  func testNutritionExamplesFollowRegionIndependentlyOfLanguage() throws {
    for (language, region) in NutritionExample.storyRegions {
      let example = NutritionExample(region: region, language: language)
      XCTAssertTrue(example.usesCatalogStory, language)
      XCTAssertFalse(example.isUS, language)
      let panel = PackagePanel.panel(example)
      XCTAssertFalse(panel.name.isEmpty, language)
      XCTAssertTrue(panel.rows.count >= 5, language)
      XCTAssertTrue(panel.rows.allSatisfy { (2...3).contains($0.count) }, language)
    }
    let japanese = NutritionExample(region: "JP", language: "en")
    XCTAssertEqual(japanese.rule, .energyBand)
    XCTAssertTrue(japanese.explanation.contains("±20%"))
    let label = PackagePanel.panel(japanese)
    XCTAssertEqual(label.rows.map { $0[0] }, ["熱量", "たんぱく質", "脂質", "炭水化物", "食塩相当量"])
    XCTAssertEqual(label.rows.last?.last, "0.8g")
    XCTAssertTrue(NutritionExample(region: "US", language: "ja").isUS)
    XCTAssertEqual(NutritionExample(region: "FR", language: "fr").rule, .carbs)
    XCTAssertEqual(NutritionExample(region: "CA", language: "fr").rule, .canada)
    XCTAssertEqual(NutritionExample(region: "IN", language: "bn").rule, .proteinFloor)
    XCTAssertEqual(NutritionExample(region: "BD", language: "bn").rule, .sodiumStudy)
    XCTAssertEqual(NutritionExample(region: "BR", language: "pt").rule, .energyCeiling)
    XCTAssertEqual(NutritionExample(region: "PT", language: "pt").rule, .carbs)
    XCTAssertEqual(NutritionExample(region: "MX", language: "es").rule, .rounding)
    XCTAssertEqual(NutritionExample(region: "ES", language: "es").rule, .carbs)
    XCTAssertEqual(NutritionExample(region: "KR", language: "en").result, "299 kcal")
    XCTAssertEqual(NutritionExample(region: "CN", language: "en").result, "1260 kJ")
    XCTAssertEqual(NutritionExample(region: nil, language: "en").reference, "US · FDA")
    XCTAssertTrue(PackagePanel.panel(NutritionExample(region: "IL", language: "he")).rtl)
    XCTAssertFalse(PackagePanel.panel(NutritionExample(region: "JP", language: "ar")).rtl)
  }

  func testRegionalDefaultsAndWeekBoundaries() throws {
    XCTAssertEqual(WeightUnit.preferred(in: Locale(identifier: "ja_JP")), .kg)
    XCTAssertEqual(WeightUnit.preferred(in: Locale(identifier: "en_US")), .lb)
    var calendar = Calendar(identifier: .gregorian)
    let sunday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20)))
    for (first, expected) in [(1, 0), (2, 6), (7, 1)] {
      calendar.firstWeekday = first
      XCTAssertEqual(AppDateKey.indexInWeek(sunday, calendar: calendar), expected)
    }
  }

  func testLocalizedResources() throws {
    let bundle = Bundle.main
    let languages = Set("""
      ar bn ca cs da de el en es fi fr gu he hi hr hu id it ja kn ko ml mr ms nb nl or pa pl pt ro ru sk sl sv ta te th tr uk ur vi zh-Hans zh-Hant
      """.split(separator: " ").map(String.init))
    XCTAssertTrue(languages.isSubset(of: Set(bundle.localizations)))
    XCTAssertEqual(Set(NutritionExample.storyRegions.keys), languages)
    func strings(_ language: String, _ table: String) throws -> [String: String] {
      let path = bundle.bundleURL.appendingPathComponent("\(language).lproj/\(table).strings")
      let data = try Data(contentsOf: path)
      return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }
    let marker = try NSRegularExpression(pattern: #"%([0-9]+\$)?(lld|@|%)"#)
    func markers(_ text: String) -> [String] {
      marker.matches(in: text, range: NSRange(text.startIndex..., in: text))
        .map { (text as NSString).substring(with: $0.range) }.sorted()
    }
    for table in ["InfoPlist", "Localizable"] {
      let english = try strings("en", table)
      if table == "InfoPlist" {
        XCTAssertNotNil(english["NSCameraUsageDescription"])
      } else {
        XCTAssertEqual(english["Ultra Accurate"], "Ultra Accurate")
        XCTAssertNil(english["Deep Search"])
        for key in [
          "Nutrition Facts", "2 servings per container", "Serving size", "1 cup (170g)",
          "Amount per serving", "Calories", "% Daily Value*", "Total Fat", "Saturated Fat",
          "Cholesterol", "Sodium", "Total Carbohydrate", "Dietary Fiber", "Protein", "Up to",
          "%@ cal", "%@ g", "%@mg", "%lldg", "Unlimited", "Welcome", "Paywall",
          "MacroScan Diagnostics", "Plan", "On", "Off", "Support Request", "Privacy Inquiry"
        ] {
          XCTAssertNotNil(english[key], "Missing catalog entry for \(key)")
        }
        XCTAssertEqual(english["Trial"], "Trial")
        XCTAssertEqual(english["Continue for %@"], "Continue for %@")
      }
      for language in languages.subtracting(["en"]) {
        let translated = try strings(language, table)
        XCTAssertEqual(Set(english.keys), Set(translated.keys), language)
        if table == "Localizable" {
          for key in ["🌯 Chicken burrito bowl", "🍳 2 eggs & avocado toast", "☕️ Iced oat latte", "🥣 Greek yogurt & berries"] {
            let sample = try XCTUnwrap(translated[key])
            XCTAssertEqual(sample.split(separator: " ", maxSplits: 1).first?.count, 1, language)
            XCTAssertEqual(sample.split(separator: " ", maxSplits: 1).count, 2, language)
          }
          let story = try XCTUnwrap(translated["regional.label.example"])
          XCTAssertFalse(story.contains("FDA"), language)
          XCTAssertNotEqual(story, english["regional.label.example"], language)
          for key in ["Nutrition Facts", "2 servings per container", "Paywall", "Unlimited", "Support Request"] {
            XCTAssertNotEqual(translated[key], key, "\(language) falls back to English for \(key)")
          }
          XCTAssertTrue(translated["% Daily Value*"]?.contains("%") == true, language)
          let explanation = try XCTUnwrap(translated.first { $0.key.hasPrefix("The FDA allows") })
          let emphasis = try XCTUnwrap(translated["way"])
          XCTAssertTrue(explanation.value.contains(emphasis), language)
        }
        for (key, source) in english {
          let value = try XCTUnwrap(translated[key], "\(language) · \(key)")
          XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          XCTAssertEqual(markers(source), markers(value), "\(language) · \(key)")
        }
      }
    }
  }

  func testAppReviewLink() throws {
    let url = AppReview.writeReviewURL
    XCTAssertEqual(url.scheme, "https")
    XCTAssertEqual(url.host, "apps.apple.com")
    XCTAssertEqual(url.path, "/app/id6848914305")
    XCTAssertEqual(url.query, "action=write-review")
  }

  func testPostScanReviewTiming() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "macroscan.review.test.\(UUID().uuidString)"))
    ReviewTiming.reset(defaults: defaults)
    let one = [MealEntry(scanId: "1", date: MealEntry.isoString(), productName: "Apple", nutrients: FoodNutrients())]
    let two = one + [MealEntry(scanId: "2", date: MealEntry.isoString(), productName: "Eggs", nutrients: FoodNutrients())]
    XCTAssertFalse(ReviewTiming.eligibleForPostScan([], defaults: defaults))
    XCTAssertFalse(ReviewTiming.eligibleForPostScan(one, defaults: defaults))
    XCTAssertTrue(ReviewTiming.eligibleForPostScan(two, defaults: defaults))
    ReviewTiming.markRequested(defaults: defaults)
    XCTAssertFalse(ReviewTiming.eligibleForPostScan(two, defaults: defaults))
  }

  func testRatingAndPlanningCopy() throws {
    let english = try XCTUnwrap(Bundle.main.url(forResource: "en", withExtension: "lproj"))
    let resource = try XCTUnwrap(Bundle(url: english))
    for key in ["Sure, I’ll rate you", "Build my plan", "Your calorie needs change with age."] {
      XCTAssertEqual(resource.localizedString(forKey: key, value: "Missing", table: nil), key)
    }
  }

  func testEditCategoriesNeverKeepInputOrDraftText() {
    let cases: [(String, EditIntent)] = [
      ("I didn't eat the crust", .crust), ("Le puse salsa", .sauce), ("I used half the ranch", .sauce),
      ("I fried it in butter", .oil), ("I used oat milk", .milk), ("砂糖なし", .sweetener),
      ("I had two pieces", .count), ("Half", .portion), ("Das war gegrillt statt gebacken", .swap),
      ("Tofu instead of chicken", .swap), ("I skipped it", .remove), ("Meat was raw", .prep),
      ("I added avocado", .add), ("Restaurant brand", .brand), ("Shared chips", .side),
      ("private detail", .other)
    ]
    for (text, intent) in cases { XCTAssertEqual(EditIntent.classify(text), intent, text) }

    LocalMetrics.reset()
    defer { LocalMetrics.reset() }
    let note = "I added avocado. private detail"
    let measure = EditMeasurement(questions: ["I left the crust", "My drink was diet"],
                                  selected: ["My drink was diet"], note: note, adjustedPortion: true)
    LocalMetrics.suggestion(.shown, rank: 2, intent: .sweetener)
    LocalMetrics.suggestion(.selected, rank: 2, intent: .sweetener)
    LocalMetrics.edit(measure, applied: false)
    var values = UserDefaults.standard.dictionary(forKey: "ms_local_counts") as? [String: Int]
    XCTAssertNil(values?["note.applied.add"])
    XCTAssertNil(values?["suggestion.applied.2.sweetener"])
    LocalMetrics.edit(measure, applied: true)
    LocalMetrics.suggestion(.shown, rank: 5, intent: .crust)
    LocalMetrics.offer(.verified, placement: note, yearly: true)
    values = UserDefaults.standard.dictionary(forKey: "ms_local_counts") as? [String: Int]
    XCTAssertEqual(values, ["suggestion.shown.2.sweetener": 1, "suggestion.selected.2.sweetener": 1,
                            "suggestion.submitted.2.sweetener": 1, "suggestion.applied.2.sweetener": 1,
                            "edit.submitted.combined": 1, "edit.applied.combined": 1, "note.submitted.add": 1,
                            "note.applied.add": 1, "note.alongside.add": 1, "offer.other.verified.annual": 1])
  }

  func testScanAndPurchaseDimensions() {
    LocalMetrics.reset()
    defer { LocalMetrics.reset() }
    XCTAssertEqual(ScanInput(description: "example").source, .typed)
    XCTAssertEqual(ScanInput(hint: "changed").source, .edit)
    XCTAssertEqual(ScanInput(barcode: "example").source, .barcode)
    XCTAssertEqual(ScanInput(selection: "include").source, .circle)
    XCTAssertEqual(ScanInput(fromGallery: true).source, .gallery)
    LocalMetrics.offer(.started, placement: "first-meal", yearly: false)
    LocalMetrics.offer(.shown, placement: "testflight")
    LocalMetrics.scan(.succeeded, source: .camera, mode: .fast, elapsed: 3)
    LocalMetrics.scan(.failed, source: .gallery, mode: .accurate, elapsed: 42)
    XCTAssertEqual(UserDefaults.standard.dictionary(forKey: "ms_local_counts") as? [String: Int],
       ["offer.firstMeal.started.monthly": 1, "scan.camera.fast.succeeded": 1, "speed.fast.under6": 1,
        "scan.gallery.accurate.failed": 1])
  }

  func testUsageCountsStayLocalUntilSentOnce() async throws {
    // Drain any reminder scheduled by a preceding journal fixture before
    // measuring the exact events arriving during the asynchronous send.
    await MealReminders().update(lastMeal: nil).value
    LocalMetrics.reset()
    defer { LocalMetrics.reset() }
    let defaults = UserDefaults.standard
    let key = "ms_usage_outbox_v1"
    func saved() throws -> UsageOutbox {
      try JSONDecoder().decode(UsageOutbox.self, from: XCTUnwrap(defaults.data(forKey: key)))
    }
    LocalMetrics.record(.camera)
    LocalMetrics.record(.gallery)
    XCTAssertEqual(try saved().pending, ["gallery": 1, "camera": 1])
    XCTAssertNil(try saved().retry)
    let sent = await UsageSharing.send()
    XCTAssertTrue(sent)
    XCTAssertTrue(try saved().pending.isEmpty)
    XCTAssertNil(try saved().retry)
    LocalMetrics.record(.typed)
    XCTAssertEqual(try saved().pending, ["typed": 1])
    LocalMetrics.reset()
    XCTAssertNil(defaults.data(forKey: key))
  }

  func testUsageRetryNeverRecountsOrMixesBuilds() throws {
    var queue = UsageOutbox()
    func add(_ key: String) { queue.add(key, build: 24, channel: "beta", now: 100) }
    for _ in 0..<300 { add("camera") }
    let first = try XCTUnwrap(queue.take(at: 100))
    XCTAssertEqual(first.counts, ["camera":255])
    add("gallery")
    queue.finish(first, status: 503, at: 100)
    XCTAssertEqual(queue.take(at: 120), first)
    queue = try JSONDecoder().decode(UsageOutbox.self, from: JSONEncoder().encode(queue))
    XCTAssertEqual(queue.take(at: 180), first)
    queue.finish(first, status: 204, at: 181)
    let second = try XCTUnwrap(queue.take(at: 1400))
    XCTAssertNotEqual(first.batch, second.batch)
    XCTAssertEqual(second.counts, ["gallery":1])
    queue.finish(second, status: 429, at: 1401)
    XCTAssertNil(queue.take(at: 1600))
    queue.add("camera", build: 25, channel: "release", now: 1600)
    XCTAssertEqual(queue.take(at: 1600)?.counts, ["camera":1])
    XCTAssertNil(queue.take(at: 180000))
  }

  func testUsageTransportIsIsolated() async {
    let batch = UsageBatch(batch: UUID().uuidString.lowercased(), build: 24, channel: "beta", counts: ["note.applied.swap":1])
    let response = await MacroScanAPI.shared.submitUsage(batch)
    XCTAssertEqual(response, 204)
  }

  func testCounters() {
    LocalMetrics.reset()
    LocalMetrics.reach(.age)
    LocalMetrics.reach(.age)
    LocalMetrics.reach(.age, paused: true)
    LocalMetrics.record(.scanStarted)
    XCTAssertEqual(
      UserDefaults.standard.dictionary(forKey: "ms_local_counts") as? [String: Int],
      ["reached.age": 1, "paused.age": 1, "scanStarted": 1])
    LocalMetrics.reset()
    XCTAssertNil(UserDefaults.standard.dictionary(forKey: "ms_local_counts"))
  }

  func testMealReminderSchedule() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
    let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23)))
    let plan = MealReminders.schedule(lastMeal: evening, now: evening, calendar: calendar)
    XCTAssertEqual(plan.map(\.meal), [.breakfast, .lunch, .dinner])
    XCTAssertEqual(plan.map(\.date.day), [8, 9, 10])
    XCTAssertEqual(plan.map(\.date.hour), [8, 12, 18])
    XCTAssertEqual(plan.map(\.date.minute), [0, 30, 30])
    XCTAssertTrue(plan.allSatisfy { $0.date.timeZone == nil && $0.date.calendar == nil })
    let breakfast = try XCTUnwrap(plan.first.flatMap { calendar.date(from: $0.date) })
    XCTAssertEqual(breakfast.timeIntervalSince(evening), 8 * 3600) // Spring forward
    let relaunch = MealReminders.schedule(lastMeal: evening, now: breakfast, calendar: calendar)
    XCTAssertEqual(relaunch.map(\.date), plan.dropFirst().map(\.date))
    XCTAssertTrue(MealReminders.schedule(lastMeal: evening, now: evening.addingTimeInterval(4 * 86400), calendar: calendar).isEmpty)
    XCTAssertTrue(MealReminders.schedule(lastMeal: breakfast, now: evening, calendar: calendar).isEmpty)

    let fall = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23)))
    let fallPlan = MealReminders.schedule(lastMeal: fall, now: fall, calendar: calendar)
    let fallBreakfast = try XCTUnwrap(fallPlan.first.flatMap { calendar.date(from: $0.date) })
    XCTAssertEqual(fallBreakfast.timeIntervalSince(fall), 10 * 3600) // Fall back

    let recent = breakfast.addingTimeInterval(-15 * 60)
    let afterBreakfast = MealReminders.schedule(lastMeal: recent, now: recent, calendar: calendar)
    XCTAssertEqual(afterBreakfast.map(\.meal), [.lunch, .dinner, .breakfast])
    XCTAssertEqual(afterBreakfast.map(\.date.day), [8, 9, 10])

    // A meal logged at 11:30 Eastern suppresses lunch there, but is breakfast in California.
    let meal = breakfast.addingTimeInterval(3.5 * 3600)
    let east = MealReminders.schedule(lastMeal: meal, now: meal, calendar: calendar)
    XCTAssertEqual(east.map(\.meal), [.dinner, .breakfast, .lunch])
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
    let west = MealReminders.schedule(lastMeal: meal, now: meal, calendar: calendar)
    XCTAssertEqual(west.map(\.meal), [.lunch, .dinner, .breakfast])
  }

  func testReminders() async throws {
    let service = MealReminders()
    let center = UNUserNotificationCenter.current()
    let now = Date()
    service.update(lastMeal: now.addingTimeInterval(-3600))
    await service.update(lastMeal: now).value
    await service.update(lastMeal: now).value
    let pending = await center.pendingNotificationRequests()
    XCTAssertEqual(pending.count, 3)
    XCTAssertEqual(Set(pending.map(\.identifier)), ["meal.breakfast", "meal.lunch", "meal.dinner"])
    XCTAssertTrue(pending.allSatisfy {
      $0.content.sound == nil && $0.content.interruptionLevel == .passive
        && $0.trigger?.repeats == false && !$0.content.body.isEmpty
    })
    for slot in MealReminders.Meal.allCases {
      let request = pending.first { $0.identifier == slot.id }
      let trigger = request?.trigger as? UNCalendarNotificationTrigger
      XCTAssertEqual(trigger?.dateComponents.hour, slot.time.hour)
      XCTAssertEqual(trigger?.dateComponents.minute, slot.time.minute)
      XCTAssertEqual(request?.content.body, slot.message)
    }
    service.update(lastMeal: now)
    await service.update(lastMeal: nil).value
    let cleared = await center.pendingNotificationRequests()
    XCTAssertTrue(cleared.isEmpty)

    // A new journal can take over while the old journal is still scheduling.
    let stale = service.update(lastMeal: now)
    let reset = MealReminders().update(lastMeal: nil)
    XCTAssertTrue(stale.isCancelled)
    await stale.value
    await reset.value
    let afterReset = await center.pendingNotificationRequests()
    XCTAssertTrue(afterReset.isEmpty)
  }

  func testTrialReminderNeedsAnOptedInVerifiedTrial() async throws {
    let center = UNUserNotificationCenter.current()
    let id = SubscriptionManager.yearlyID
    let end = Date().addingTimeInterval(7 * 86400)
    defer { TrialReminder.cancel(); TrialReminder.setIntent(nil) }
    TrialReminder.setIntent(nil)
    XCTAssertNil(TrialReminder.deliverIfRequested(product: id, introductory: true, expiry: end))
    TrialReminder.setIntent(id)
    XCTAssertNil(TrialReminder.deliverIfRequested(product: id, introductory: false, expiry: end))
    TrialReminder.setIntent(id)
    XCTAssertNil(TrialReminder.deliverIfRequested(product: id, introductory: true, expiry: Date()))
    TrialReminder.setIntent(id)
    XCTAssertNil(TrialReminder.deliverIfRequested(product: SubscriptionManager.monthlyID, introductory: true, expiry: end))
    await TrialReminder.deliverIfRequested(product: id, introductory: true, expiry: end)?.value
    XCTAssertNil(TrialReminder.deliverIfRequested(product: id, introductory: true, expiry: end))
    let pending = await center.pendingNotificationRequests()
    let reminder = try XCTUnwrap(pending.first { $0.identifier == "ms.trial.reminder" })
    let trigger = try XCTUnwrap(reminder.trigger as? UNCalendarNotificationTrigger)
    XCTAssertFalse(trigger.repeats)
    let scheduled = try XCTUnwrap(trigger.nextTriggerDate())
    XCTAssertEqual(scheduled.timeIntervalSince(try XCTUnwrap(TrialReminder.date(before: end))), 0, accuracy: 1)
    TrialReminder.cancel()
    let cleared = await center.pendingNotificationRequests()
    XCTAssertFalse(cleared.contains { $0.identifier == reminder.identifier })
  }

  func testTrialDurationsUseTheSelectedLanguage() {
    let english = Locale(identifier: "en_US")
    let spanish = Locale(identifier: "es_ES")
    XCTAssertEqual(PlanOption.duration(for: .weekly, count: 1, locale: english), "1 week")
    XCTAssertEqual(PlanOption.duration(for: .weekly, count: 2, locale: spanish), "2 semanas")
    XCTAssertEqual(PlanOption.duration(for: .monthly, count: 2, locale: spanish), "2 meses")
    XCTAssertEqual(PlanOption.duration(for: .yearly, count: 1, locale: spanish), "1 año")
    XCTAssertEqual(PlanOption.duration(for: .everyThreeDays, count: 1, locale: english), "3 days")
  }

  func testOnboardingOfferRequiresAFreeUserAndAvailablePlansAndOnlyShowsOnce() async throws {
    guard Bundle.main.bundleIdentifier?.hasPrefix("local.review.Checks-") == true else {
      throw XCTSkip("Run through the isolated simulator test host")
    }
    let session = try SKTestSession(configurationFileNamed: "MacroScan")
    session.resetToDefaultState()
    session.clearTransactions()
    session.disableDialogs = true
    defer { session.clearTransactions() }
    let manager = SubscriptionManager()
    manager.presentPaywall(placement: "onboarding")
    XCTAssertFalse(manager.paywallPresented)
    for _ in 0..<100 {
      if manager.initialStoreCheckComplete { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(manager.initialStoreCheckComplete)
    let options = manager.options
    XCTAssertFalse(options.isEmpty)
    manager.options = []
    manager.presentPaywall(placement: "onboarding")
    XCTAssertFalse(manager.paywallPresented)
    manager.options = options
    for id in [SubscriptionManager.plusID, SubscriptionManager.monthlyID] {
      manager.activeProductID = id
      manager.presentPaywall(placement: "onboarding")
      XCTAssertFalse(manager.paywallPresented)
      manager.presentPaywall(placement: "first-meal")
      XCTAssertFalse(manager.paywallPresented)
    }
    #if INTERNAL_TESTFLIGHT
    manager.previewPaywall()
    XCTAssertTrue(manager.paywallPresented)
    XCTAssertEqual(manager.paywallPlacement, "testflight")
    XCTAssertTrue(manager.isUnlimited)
    manager.dismissPaywall()
    XCTAssertTrue(manager.isUnlimited)
    manager.activeProductID = nil
    manager.previewPaywall()
    XCTAssertTrue(manager.paywallPresented)
    manager.dismissPaywall()
    XCTAssertFalse(manager.isUnlimited)
    #endif
    manager.activeProductID = nil
    manager.isRestoring = true
    manager.presentPaywall(placement: "onboarding")
    XCTAssertFalse(manager.paywallPresented)
    manager.isRestoring = false
    manager.presentPaywall(placement: "onboarding")
    XCTAssertTrue(manager.paywallPresented)
    XCTAssertEqual(manager.paywallPlacement, "onboarding")
    manager.dismissPaywall()
    manager.presentPaywall(placement: "onboarding")
    XCTAssertFalse(manager.paywallPresented)
    manager.presentPaywall(placement: "last-scan")
    XCTAssertTrue(manager.paywallPresented)
    XCTAssertEqual(manager.paywallPlacement, "last-scan")
  }

  @MainActor
  func testLiveBarcodeRequiresOneCodeAndAnActiveReader() {
    let camera = CameraSessionController()
    let code: Set<String> = ["4006381333931"]
    camera.receiveBarcodes(code)
    XCTAssertNil(camera.detectedBarcode)
    camera.isBarcodeModeActive = true
    camera.acceptsLiveBarcodes = true
    camera.receiveBarcodes(["4006381333931", "96385074"])
    XCTAssertNil(camera.detectedBarcode)
    camera.receiveBarcodes(code)
    XCTAssertEqual(camera.detectedBarcode, code.first)
    camera.isCapturing = true
    camera.receiveBarcodes(["96385074"])
    XCTAssertEqual(camera.detectedBarcode, code.first)
    camera.isCapturing = false
    camera.acceptsLiveBarcodes = false
    camera.receiveBarcodes(code)
    XCTAssertNil(camera.detectedBarcode)
    camera.acceptsLiveBarcodes = true
    camera.receiveBarcodes(code)
    XCTAssertEqual(camera.detectedBarcode, code.first)
    camera.isBarcodeModeActive = false
    camera.receiveBarcodes(code)
    XCTAssertNil(camera.detectedBarcode)
  }

  func testCodes() async throws {
    for code in ["4006381333931", "036000291452", "96385074", "10012345000017"] {
      XCTAssertEqual(PackageBarcode.validated(code), code)
    }
    for code in ["4006381333932", "00000000", "A4006381333931", "１２３４５６７８", "", "96385075"] {
      XCTAssertNil(PackageBarcode.validated(code))
    }
    XCTAssertEqual(PackageBarcode.validated("04252614", compressed: true), "042100005264")
    let filter = CIFilter(
      name: "CICode128BarcodeGenerator",
      parameters: [
        "inputMessage": Data("4006381333931".utf8), "inputBarcodeHeight": 82, "inputQuietSpace": 15,
      ])!
    let img = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 5, y: 5))
    let raster = CIContext().createCGImage(img, from: img.extent)!
    let imgdata = UIImage(cgImage: raster).pngData()!
    let result = await PackageBarcode.readPhoto(imgdata)
    XCTAssertEqual(result, "4006381333931")
  }

  func testLocalStore() async throws {
    // The disposable test host is the only app allowed to use this test configuration.
    guard Bundle.main.bundleIdentifier?.hasPrefix("local.review.Checks-") == true else {
      throw XCTSkip("Run through the isolated simulator test host")
    }
    let session = try SKTestSession(configurationFileNamed: "MacroScan")
    session.resetToDefaultState()
    session.clearTransactions()
    session.disableDialogs = true
    defer { session.clearTransactions() }
    let manager = SubscriptionManager()
    try await Task.sleep(for: .seconds(1))
    await manager.loadOffers()
    let monthly = try XCTUnwrap(manager.options.first(where: { !$0.isYearly }))
    let yearly = try XCTUnwrap(manager.options.first(where: { $0.isYearly }))
    XCTAssertNil(monthly.trialDuration)
    XCTAssertNil(monthly.firstPayment(from: Date()))
    XCTAssertTrue(yearly.freeWeek)
    let calendar = Calendar(identifier: .gregorian)
    let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
    let payment = try XCTUnwrap(yearly.firstPayment(from: start, calendar: calendar))
    XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: payment),
                   DateComponents(year: 2027, month: 1, day: 4))
    XCTAssertEqual(yearly.zero, Decimal.zero.formatted(yearly.product.priceFormatStyle))
    XCTAssertEqual(yearly.monthlyPrice, (yearly.product.price / 12).formatted(yearly.product.priceFormatStyle))
    let fire = try XCTUnwrap(TrialReminder.date(before: payment, calendar: calendar))
    XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: fire), DateComponents(year: 2027, month: 1, day: 2))
    XCTAssertFalse(monthly.startsFreeMonthly)
    XCTAssertFalse(yearly.startsFreeMonthly)
    XCTAssertEqual(monthly.dailyEquivalent, monthly.product.price * 12 / 365)
    XCTAssertEqual(yearly.dailyEquivalent, yearly.product.price / 365)
    XCTAssertTrue(monthly.dailyPriceText.contains(monthly.dailyEquivalent.formatted(monthly.product.priceFormatStyle)))
    XCTAssertTrue(yearly.dailyPriceText.contains(yearly.dailyEquivalent.formatted(yearly.product.priceFormatStyle)))
    XCTAssertEqual(yearly.savingsPercent, 66)
    XCTAssertEqual(yearly.trialDuration, PlanOption.duration(for: .weekly, count: 1))
    manager.presentPaywall(placement: "last-scan")
    await manager.purchase(yearly)
    XCTAssertTrue(manager.isUnlimited)
    XCTAssertFalse(manager.paywallPresented)
    XCTAssertNotNil(manager.jwsToken)
    await manager.restore()
    XCTAssertEqual(manager.alertMessage, String(localized: "Your MacroScan subscription has been restored.", bundle: .main))
    XCTAssertTrue(manager.isUnlimited)
    try session.expireSubscription(productIdentifier: yearly.id)
    try await Task.sleep(for: .seconds(3))
    await manager.refreshEntitlements()
    XCTAssertFalse(manager.isUnlimited)
    await manager.loadOffers()
    XCTAssertTrue(manager.options.allSatisfy { !$0.isTrialEligible && !$0.startsFreeMonthly })
    XCTAssertTrue(manager.options.allSatisfy { $0.firstPayment(from: Date()) == nil })
    await manager.purchase(monthly)
    XCTAssertTrue(manager.isUnlimited)
    XCTAssertEqual(manager.activeProductID, monthly.id)
    let sub = try XCTUnwrap(
      session.allTransactions().last(where: { $0.productIdentifier == monthly.id }))
    try session.refundTransaction(identifier: UInt(sub.identifier))
    try await Task.sleep(for: .seconds(3))
    await manager.refreshEntitlements()
    XCTAssertFalse(manager.isUnlimited)
    session.clearTransactions()
    session.askToBuyEnabled = true
    manager.alertMessage = nil
    manager.presentPaywall(placement: "last-scan")
    await manager.purchase(monthly)
    XCTAssertFalse(manager.isUnlimited)
    XCTAssertEqual(manager.alertMessage, String(localized: "Purchase is pending approval.", bundle: .main))
    XCTAssertTrue(manager.paywallPresented)
    let pending = try XCTUnwrap(session.allTransactions().last)
    try session.approveAskToBuyTransaction(identifier: UInt(pending.identifier))
    try await Task.sleep(for: .seconds(3))
    XCTAssertTrue(manager.isUnlimited)
    XCTAssertFalse(manager.paywallPresented)
  }

  func testScanDebugModeRequiresTestFlightAndRedactsPayload() async throws {
    let plan = SubscriptionManager()
    for _ in 0..<160 where !plan.initialStoreCheckComplete {
      try? await Task.sleep(for: .milliseconds(50))
    }
    let saved = UserDefaults.standard.object(forKey: "ms_testflight_scan_debug")
    defer {
      unsetenv("CHECK_INTERNAL_DOWNLOAD")
      UserDefaults.standard.set(saved, forKey: "ms_testflight_scan_debug")
    }
    unsetenv("CHECK_INTERNAL_DOWNLOAD")
    await plan.refreshEntitlements()
    XCTAssertFalse(plan.isTestFlight)
    plan.setScanDebugMode(true)
    XCTAssertFalse(plan.scanDebugEnabled)

    setenv("CHECK_INTERNAL_DOWNLOAD", "yes", 1)
    await plan.refreshEntitlements()
    XCTAssertTrue(plan.isTestFlight)
    XCTAssertFalse(plan.scanDebugEnabled)
    plan.setScanDebugMode(true)
    XCTAssertTrue(plan.scanDebugEnabled)
    await plan.refreshEntitlements()
    XCTAssertTrue(plan.scanDebugEnabled)

    // Verify depth map orientation, heatmap rendering, sampling, and payload redaction
    var dist = [Float](repeating: 410, count: 80 * 60)
    for y in 0..<60 {
      for x in 0..<80 {
        let r = hypot(Float(x) - 39.5, Float(y) - 29.5)
        dist[y * 80 + x] = 410 - max(0, 1 - (r / 20) * (r / 20)) * 55
      }
    }
    let meter = PortionMeter(distances: dist, horizontalSpan: 1.28, verticalSpan: 0.96)
    let stats = meter.surfaceStats()
    XCTAssertEqual(stats.validCount, 80 * 60)
    XCTAssertGreaterThan(stats.reliefMM ?? 0, 20)
    let vol = try XCTUnwrap(meter.tabletopVolume())
    XCTAssertGreaterThan(vol.areaCM2, 50)
    XCTAssertGreaterThan(vol.volAbove10mmCM3, vol.volAbove15mmCM3)
    XCTAssertGreaterThan(vol.volAbove15mmCM3, 20)
    XCTAssertGreaterThan(vol.maxHeightMM, 45)
    let ng = try XCTUnwrap(meter.neuralGeometry(orientation: 6))
    XCTAssertEqual(ng.geo6.count, 6 * 64 * 64)
    XCTAssertEqual(ng.rawPhys9.count, 9)
    XCTAssertTrue(ng.geo6.allSatisfy(\.isFinite))
    XCTAssertTrue(ng.rawPhys9.allSatisfy(\.isFinite))
    XCTAssertGreaterThan(ng.rawPhys9[1], 1.5)

    // Flat surface reports zero food relief and nil tabletop volume
    let flat = PortionMeter(distances: [Float](repeating: 400, count: 80 * 60), horizontalSpan: 1.28, verticalSpan: 0.96)
    XCTAssertEqual(flat.surfaceStats().reliefMM ?? -1, 0, accuracy: 0.01)
    XCTAssertNil(flat.tabletopVolume())
    XCTAssertNil(flat.neuralGeometry(orientation: 1))

    let metaPortrait: [String: Any] = [kCGImagePropertyOrientation as String: 6]
    let samplePortrait = CameraSample(metadata: metaPortrait, depth: meter)
    let uprightPortrait = try XCTUnwrap(samplePortrait.uprightDepthMap())
    XCTAssertEqual(uprightPortrait.width, 60)
    XCTAssertEqual(uprightPortrait.height, 80)
    let depthMap = try XCTUnwrap(UprightDepthMap(width: uprightPortrait.width, height: uprightPortrait.height, distancesMM: uprightPortrait.distancesMM))
    let heat = try XCTUnwrap(depthMap.renderHeatmapImage())
    XCTAssertEqual(heat.cgImage?.width, 60)
    XCTAssertEqual(heat.cgImage?.height, 80)
    let centerSample = depthMap.sample(normalizedX: 0.5, normalizedY: 0.5)
    XCTAssertLessThan(centerSample.mm ?? 999, 370)

    let grid = try XCTUnwrap(samplePortrait.alignedGridDiagnostics(aspect: 0.75).grid)
    XCTAssertEqual(grid.columns, 12)
    XCTAssertEqual(grid.rows, 16)
    XCTAssertNotNil(UprightDepthMap.renderGridHeatmap(grid: grid))

    let secretJWS = "eyJhbGciOiJFUzI1NiJ9.super-secret-receipt.signature"
    let payload = MacroScanAPI.buildScanPayload(
      base64Image: String(repeating: "A", count: 4000),
      tiles: [String(repeating: "B", count: 500), String(repeating: "C", count: 500),
              String(repeating: "D", count: 500), String(repeating: "E", count: 500)],
      cameraEvidence: samplePortrait.evidence(aspect: 0.75),
      homeDefaults: ["noOil"],
      description: nil,
      hint: nil,
      barcode: nil,
      selection: "all",
      mode: .accurate,
      transactionJWS: secretJWS,
      betaProof: secretJWS
    )
    let formatted = ScanDebugPayloadFormatter.format(
      payload: payload, photoWidth: 1536, photoHeight: 1152, photoJPEGBytes: 180_000, tilesBase64Bytes: 2000
    )
    XCTAssertFalse(formatted.contains(secretJWS))
    XCTAssertFalse(formatted.contains("AAAAAAAAAAAA"))
    XCTAssertTrue(formatted.contains("redacted"))
    XCTAssertTrue(formatted.contains("1536×1152"))
    XCTAssertFalse(formatted.contains("portionGrams"))
    XCTAssertTrue(formatted.contains("\"noOil\""))

    plan.setScanDebugMode(false)
    XCTAssertFalse(plan.scanDebugEnabled)
    plan.setScanDebugMode(true)
    unsetenv("CHECK_INTERNAL_DOWNLOAD")
    await plan.refreshEntitlements()
    XCTAssertFalse(plan.isTestFlight)
    XCTAssertFalse(plan.scanDebugEnabled)
  }

  /// Proves mathematically that for EVERY EXIF orientation (1...8), the RGB photo decoded by
  /// `MacroScanAPI.decodePhoto`, the 80×60 `PortionMeter` upright depth map, the 240×180 high-res
  /// LiDAR map, and the 16×12/12×16 server grid map an asymmetric target to the exact same
  /// normalized (u, v) image coordinates with zero optical misalignment.
  func testOpticalAlignmentAcrossAllEightExifOrientations() async throws {
    let rawW = 640, rawH = 480
    // Place a bright white + near-depth target asymmetrically in raw sensor space at (25%, 20%).
    let targetX = rawW / 4, targetY = rawH / 5
    let ctx = try XCTUnwrap(CGContext(
      data: nil, width: rawW, height: rawH, bitsPerComponent: 8, bytesPerRow: rawW * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    ctx.setFillColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: rawW, height: rawH))
    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    // CoreGraphics origin is bottom-left; top-left y = targetY corresponds to cgY = rawH - targetY
    ctx.fill(CGRect(x: targetX - 24, y: rawH - targetY - 24, width: 48, height: 48))
    let rawCG = try XCTUnwrap(ctx.makeImage())

    var meterDist = [Float](repeating: 480, count: 80 * 60)
    for y in 0..<60 {
      for x in 0..<80 {
        let sx = (2 * x + 1) * rawW / 160
        let sy = (2 * y + 1) * rawH / 120
        if abs(sx - targetX) <= 24 && abs(sy - targetY) <= 24 {
          meterDist[y * 80 + x] = 240
        }
      }
    }
    var hiDist = [Float](repeating: 480, count: 240 * 180)
    for y in 0..<180 {
      for x in 0..<240 {
        let sx = (2 * x + 1) * rawW / 480
        let sy = (2 * y + 1) * rawH / 360
        if abs(sx - targetX) <= 24 && abs(sy - targetY) <= 24 {
          hiDist[y * 240 + x] = 240
        }
      }
    }
    let meter = PortionMeter(distances: meterDist, horizontalSpan: 1.28, verticalSpan: 0.96)
    let hiFrame = PortionMeter.HighResFrame(width: 240, height: 180, distancesMM: hiDist)

    for orientation in 1...8 {
      let jpegData = NSMutableData()
      let dest = try XCTUnwrap(CGImageDestinationCreateWithData(jpegData, "public.jpeg" as CFString, 1, nil))
      CGImageDestinationAddImage(dest, rawCG, [kCGImagePropertyOrientation: orientation] as CFDictionary)
      XCTAssertTrue(CGImageDestinationFinalize(dest))
      let decodedPhoto = await MacroScanAPI.decodePhoto(jpegData as Data)
      let uprightRGB = try XCTUnwrap(decodedPhoto)
      let rgbCG = try XCTUnwrap(uprightRGB.cgImage)
      let rgbW = rgbCG.width, rgbH = rgbCG.height

      // Locate bright white RGB target centroid in normalized upright (u, v)
      var rgbBytes = [UInt8](repeating: 0, count: rgbW * rgbH * 4)
      let readCtx = try XCTUnwrap(CGContext(
        data: &rgbBytes, width: rgbW, height: rgbH, bitsPerComponent: 8, bytesPerRow: rgbW * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      ))
      readCtx.draw(rgbCG, in: CGRect(x: 0, y: 0, width: rgbW, height: rgbH))
      var sumX = 0.0, sumY = 0.0, count = 0.0
      for y in stride(from: 0, to: rgbH, by: 4) {
        for x in stride(from: 0, to: rgbW, by: 4) {
          let i = (y * rgbW + x) * 4
          if rgbBytes[i] > 200 && rgbBytes[i + 1] > 200 && rgbBytes[i + 2] > 200 {
            sumX += Double(x) / Double(rgbW)
            sumY += Double(y) / Double(rgbH)
            count += 1
          }
        }
      }
      XCTAssertGreaterThan(count, 10, "Orientation \(orientation) missing RGB target")
      let rgbU = sumX / count, rgbV = sumY / count

      // Compare against upright 80×60 depth, 240×180 high-res depth, and 16×12/12×16 server grid
      var sample = CameraSample(metadata: [kCGImagePropertyOrientation as String: orientation], depth: meter)
      sample.hiResDepth = hiFrame
      let aspect = Double(rgbW) / Double(rgbH)

      let up80 = try XCTUnwrap(sample.uprightDepthMap())
      let map80 = try XCTUnwrap(UprightDepthMap(width: up80.width, height: up80.height, distancesMM: up80.distancesMM))
      XCTAssertEqual(Double(up80.width) / Double(up80.height), aspect, accuracy: 0.005, "80×60 aspect orient \(orientation)")
      let s80 = map80.sample(normalizedX: rgbU, normalizedY: rgbV)
      XCTAssertEqual(s80.mm ?? 999, 240, accuracy: 1, "80×60 misaligned at EXIF \(orientation)")

      let upHi = try XCTUnwrap(sample.uprightHiResDepthMap())
      let mapHi = try XCTUnwrap(UprightDepthMap(width: upHi.width, height: upHi.height, distancesMM: upHi.distancesMM))
      XCTAssertEqual(Double(upHi.width) / Double(upHi.height), aspect, accuracy: 0.005, "hiRes aspect orient \(orientation)")
      let sHi = mapHi.sample(normalizedX: rgbU, normalizedY: rgbV)
      XCTAssertEqual(sHi.mm ?? 999, 240, accuracy: 1, "hiRes misaligned at EXIF \(orientation)")

      let grid = try XCTUnwrap(sample.alignedGridDiagnostics(aspect: aspect).grid)
      XCTAssertEqual(Double(grid.columns) / Double(grid.rows), aspect, accuracy: 0.005, "grid aspect orient \(orientation)")
      let gx = min(grid.columns - 1, max(0, Int((rgbU * Double(grid.columns)).rounded(.down))))
      let gy = min(grid.rows - 1, max(0, Int((rgbV * Double(grid.rows)).rounded(.down))))
      XCTAssertEqual(grid.zMM[gy * grid.columns + gx], 240, "Server grid misaligned at EXIF \(orientation)")
    }
  }

  /// Verifies the active 2026 spatial telemetry pipeline: upright LiDAR heatmaps,
  /// MacroNet-2026 12×12 spatial calorie-density saliency rendering, RGB-guided still
  /// topographic contour projection, and local-only pipeline inspection records.
  func testActiveSpatialTelemetryAndOverlays() async throws {
    let photo = try XCTUnwrap(UIImage(named: "PracticeBowl") ?? UIImage(named: "WelcomeBowl"))

    var lidarVals = [Float](repeating: 500, count: 80 * 60)
    for y in 0..<60 {
      for x in 0..<80 {
        let r = hypot(Float(x) - 39.5, Float(y) - 29.5)
        lidarVals[y * 80 + x] = 500 - max(0, 1 - (r / 22) * (r / 22)) * 150
      }
    }
    let uprightLiDAR = try XCTUnwrap(UprightDepthMap(width: 80, height: 60, distancesMM: lidarVals))
    XCTAssertNotNil(uprightLiDAR.renderHeatmapImage())

    // 1. MacroNet-2026 12×12 fallback & real 192×192 multimodal kcal/g dense neural field overlay
    let fakeSal = (0..<144).map { i -> Float in
      let x = Float(i % 12) - 5.5, y = Float(i / 12) - 5.5
      return max(0, 1 - hypot(x, y) / 7.5)
    }
    let salOverlay = RealityPerceptionFrame.renderSaliencyOverlay(width: 180, height: 240, saliency12: fakeSal)
    XCTAssertNotNil(salOverlay)

    // Real on-device CoreML CalorieMap2026 192×192 multimodal RGB + 3D LiDAR kcal/g test
    let rgbDense = await PortionNeuralEstimator.shared.liveDenseCalorieField(from: photo)
    let dense = try XCTUnwrap(rgbDense, "CalorieMap2026.mlpackage must output real 192×192 density192 + foodProb192")
    XCTAssertEqual(dense.modelName, "CalorieMap2026", "Live 192×192 dense calorie heatmap must use dedicated CalorieMap2026")
    XCTAssertEqual(dense.width, 192)
    XCTAssertEqual(dense.height, 192)
    XCTAssertEqual(dense.kcalPerGram.count, 192 * 192)
    XCTAssertEqual(dense.foodProb.count, 192 * 192)
    XCTAssertGreaterThan(dense.kcalPerGram.max() ?? 0, 0.4, "Dense 192×192 kcal/g field must predict realistic food calorie density")
    XCTAssertGreaterThan(dense.foodProb.max() ?? 0, 0.5, "Dense 192×192 foodProb must detect food region")
    let heights = uprightLiDAR.distancesMM.map { max(Float(0), 500 - $0) }
    let geo6 = try XCTUnwrap(PortionNeuralEstimator.buildGeo6(
      uprightWidth: uprightLiDAR.width,
      uprightHeight: uprightLiDAR.height,
      heightsMM: heights,
      zMM: uprightLiDAR.distancesMM,
      tanHalfFOV: SIMD2<Float>(0.555, 0.74)
    ))
    let lidarDenseOpt = await PortionNeuralEstimator.shared.liveDenseCalorieField(from: photo, liveGeo6: geo6)
    let lidarDense = try XCTUnwrap(lidarDenseOpt)
    XCTAssertEqual(lidarDense.modelName, "CalorieMap2026")
    XCTAssertEqual(lidarDense.kcalPerGram.count, 192 * 192)
    let rho192 = try XCTUnwrap(lidarDense.rhoPerCm3, "CalorieMap2026 v3 must output physical bulk density rho192")
    XCTAssertEqual(rho192.count, 192 * 192)
    let lidarDelta = zip(dense.kcalPerGram, lidarDense.kcalPerGram).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(192 * 192)
    XCTAssertGreaterThan(lidarDelta, 0.0001, "CalorieMap2026 must fuse live 3D LiDAR geometry into its 192×192 kcal/g field")
    XCTAssertNotNil(RealityPerceptionFrame.renderDenseCalorieOverlay(field: lidarDense, aspectWidth: 3, aspectHeight: 4))

    // Verify 2-ring container-aware local-base subtraction across flat board, 42mm cutting board, 65mm bowl, & clutter!
    let S = 64, N = S * S
    var fp = [Float](repeating: 0, count: N)
    let kc = [Float](repeating: 1.5, count: N), rh = [Float](repeating: 0.9, count: N), da = [Float](repeating: 12.0, count: N)
    for y in 26..<38 { for x in 26..<38 { fp[y * S + x] = 1.0 } } // small central single item (e.g. 43g garlic!)
    // Case A: 42mm thick cutting board + 30mm tall item + 110mm paper-towel clutter in top-left corner
    var hmBoard = [Float](repeating: 42.0, count: N)
    for y in 26..<38 { for x in 26..<38 { hmBoard[y * S + x] = 72.0 } }
    for y in 0..<14 { for x in 0..<14 { hmBoard[y * S + x] = 110.0 } }
    let bBoard = PortionNeuralEstimator.computePhysicsBundle(hm64: hmBoard, da64: da, fp64: fp, kc64: kc, rh64: rh, hasDepth: true)
    XCTAssertEqual(bBoard.baseHMM, 42.0, accuracy: 2.0, "42mm cutting board must be subtracted cleanly while ignoring corner clutter")
    XCTAssertGreaterThan(bBoard.vFoodLocal, 40.0)
    XCTAssertLessThan(bBoard.vFoodLocal, 70.0)
    // Case B: 65mm deep ramen bowl on flat 0mm table (rim=65mm around food, table=0mm outside rim)
    var hmBowl = [Float](repeating: 0.0, count: N)
    for y in 22..<42 { for x in 22..<42 { hmBowl[y * S + x] = 65.0 } }
    for y in 26..<38 { for x in 26..<38 { hmBowl[y * S + x] = 58.0 } }
    let bBowl = PortionNeuralEstimator.computePhysicsBundle(hm64: hmBowl, da64: da, fp64: fp, kc64: kc, rh64: rh, hasDepth: true)
    XCTAssertLessThan(bBowl.baseHMM, 14.0, "Deep bowl must subtract ~12mm base, NEVER the 65mm rim")
    XCTAssertGreaterThan(bBowl.rimHMM, 45.0, "Deep bowl rim height must be detected geometrically")
    // Case C: Bread loaf in a clear plastic bag where CalorieMap masks only a 20% patch, plus separate 110mm clutter
    var hmLoaf = [Float](repeating: 0.0, count: N)
    var fpPartial = [Float](repeating: 0.0, count: N)
    for y in 20..<44 { for x in 18..<46 { hmLoaf[y * S + x] = 60.0 } } // full 256g loaf mound
    for y in 26..<34 { for x in 24..<34 { fpPartial[y * S + x] = 1.0 } } // only ~12% masked through plastic glare!
    for y in 0..<12 { for x in 0..<12 { hmLoaf[y * S + x] = 110.0 } }   // separate background clutter
    let bLoaf = PortionNeuralEstimator.computePhysicsBundle(hm64: hmLoaf, da64: da, fp64: fpPartial, kc64: kc, rh64: rh, hasDepth: true)
    XCTAssertGreaterThan(bLoaf.vMoundLocal, bLoaf.vFoodLocal * 4.0, "Connected 3D mound must recover full loaf when clear bag hides semantic mask")
    XCTAssertLessThan(bLoaf.vMoundLocal, 700.0, "Connected 3D mound must still exclude disconnected background clutter")

    // Verify MacroNet2026 v3.1 CoreML end-to-end inference (RGB + 3D LiDAR)
    let rgbPrior = await PortionNeuralEstimator.shared.estimate(image: photo, sample: nil)
    let pRGB = try XCTUnwrap(rgbPrior, "MacroNet2026 v3.1 must predict valid RGB-Only NeuralPrior")
    XCTAssertGreaterThan(pRGB.grams, 4.0)
    XCTAssertGreaterThan(pRGB.calories, 4.0)
    XCTAssertNotNil(pRGB.proteinGrams)

    // 2. RGB-guided 3D LiDAR topographic contour overlay on still meal photo
    let topoOverlay = RealityPerceptionFrame.renderStillTopoOverlay(
      photo: photo,
      uprightDepth: uprightLiDAR,
      saliency12: fakeSal
    )
    XCTAssertNotNil(topoOverlay)

    // 3. Local-only debug inspection record carries neural prior without uploading
    let prior = CameraSample.NeuralPrior(grams: 340, calories: 520, sigma: 0.16, source: "rgb")
    let localRec = ScanDebugPayloadFormatter.buildLocalPhotoComparisonRecord(
      photo: photo,
      measurement: nil,
      neuralPrior: prior,
      rawByteCount: 120_000
    )
    XCTAssertEqual(localRec.outcome.state, .localOnly)
    XCTAssertEqual(localRec.endpointHost, "Local only")
    XCTAssertEqual(localRec.neuralPrior, prior)
    XCTAssertFalse(localRec.serverGridSent)
  }

  /// Verifies Debug Mode raw camera/library capture archiving and ZIP export preserves
  /// the exact original image bytes, full native LiDAR float32 + 16-bit PNG + Apple plist
  /// + camera calibration JSON, and wipes cleanly when cleared.
  func testDebugRawCaptureAndZipExportArchive() throws {
    let fixtureURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "metric-disparity", withExtension: "jpg"))
    let fixtureData = try Data(contentsOf: fixtureURL)
    let raw = DebugRawCapture.fromImageData(fixtureData)
    XCTAssertEqual(raw.originalFileData, fixtureData)
    XCTAssertEqual(raw.originalFileExtension, "jpg")
    XCTAssertTrue(raw.hasFullLiDAR)
    XCTAssertNotNil(raw.rawDepthMetersFloat32)
    XCTAssertNotNil(raw.uprightDepthMMFloat32)
    XCTAssertNotNil(raw.uprightDepth16BitPNG)
    XCTAssertNotNil(raw.auxiliaryDepthPlist)
    XCTAssertNotNil(raw.calibrationJSON)
    XCTAssertNotNil(raw.rawImagePropertiesJSON)
    if let calData = raw.calibrationJSON,
       let cal = try JSONSerialization.jsonObject(with: calData) as? [String: Any] {
      XCTAssertEqual(cal["depthDataAccuracy"] as? String, "absolute")
      XCTAssertNotNil(cal["cameraCalibrationData"])
    } else {
      XCTFail("Expected valid calibration JSON")
    }

    let scanId = "export-test-\(UUID().uuidString)"
    defer { DebugCaptureStore.shared.removeCapture(for: scanId) }
    DebugCaptureStore.shared.save(raw, for: scanId)
    // Drain async save queue via synchronous read
    let storedFiles = DebugCaptureStore.shared.storedFiles(for: scanId)
    XCTAssertTrue(DebugCaptureStore.shared.hasRawCapture(for: scanId))
    let storedNames = Set(storedFiles.map(\.name))
    XCTAssertTrue(storedNames.contains("original_photo.jpg"))
    XCTAssertTrue(storedNames.contains("lidar_depth_raw_meters_float32.bin"))
    XCTAssertTrue(storedNames.contains("lidar_depth_upright_mm_float32.bin"))
    XCTAssertTrue(storedNames.contains("lidar_depth_upright_mm_16bit.png"))
    XCTAssertTrue(storedNames.contains("lidar_auxiliary_data.plist"))
    XCTAssertTrue(storedNames.contains("lidar_calibration.json"))
    XCTAssertTrue(storedNames.contains("camera_metadata.json"))

    let meal = MealEntry(
      scanId: scanId,
      date: MealEntry.isoString(),
      productName: "Salmon Bowl",
      nutrients: FoodNutrients(
        name: "Salmon Bowl",
        calories: .init(amount: 540),
        proteins: .init(amount: 38),
        carbohydrates: .init(amount: 55),
        fats: .init(amount: 18)
      )
    )
    let zipURL = try DebugScanExporter.buildExportZip(scanId: scanId, meal: meal, debugRecord: nil)
    defer { try? FileManager.default.removeItem(at: zipURL) }
    let zipBytes = try Data(contentsOf: zipURL)
    XCTAssertGreaterThan(zipBytes.count, fixtureData.count)
    // ZIP local file header magic: PK\x03\x04
    XCTAssertEqual(Array(zipBytes.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
    // Confirm key filenames exist inside central directory
    let zipLatin = String(data: zipBytes, encoding: .isoLatin1) ?? ""
    XCTAssertTrue(zipLatin.contains("original_photo.jpg"))
    XCTAssertTrue(zipLatin.contains("lidar_depth_raw_meters_float32.bin"))
    XCTAssertTrue(zipLatin.contains("lidar_calibration.json"))
    XCTAssertTrue(zipLatin.contains("scan_summary.json"))
    XCTAssertTrue(zipLatin.contains("README.txt"))

    // Verify cleanup removes capture cleanly
    DebugCaptureStore.shared.removeCapture(for: scanId)
    XCTAssertTrue(DebugCaptureStore.shared.storedFiles(for: scanId).isEmpty)
    XCTAssertFalse(DebugCaptureStore.shared.hasRawCapture(for: scanId))
  }

  func testGoalDirectionCalibrationAndLegacyDecoding() throws {
    // Legacy DailyGoals JSON without `direction` decodes cleanly and defaults to `.maintain`
    let legacyJSON = #"{"calories":2100,"proteins":160,"carbohydrates":230,"fats":60}"#
    let legacy = try JSONDecoder().decode(DailyGoals.self, from: Data(legacyJSON.utf8))
    XCTAssertNil(legacy.direction)
    XCTAssertEqual(legacy.resolvedDirection, .maintain)

    // Explicit direction round-trips through Codable
    let cut = DailyGoals(calories: 1800, proteins: 150, carbohydrates: 175, fats: 55, direction: .lose)
    let decodedCut = try JSONDecoder().decode(DailyGoals.self, from: JSONEncoder().encode(cut))
    XCTAssertEqual(decodedCut.resolvedDirection, .lose)

    // Proportional calibration preserves 4-4-9 macro integrity and summary/clues copy
    let baseFood = FoodNutrients(
      name: "Chicken Rice Bowl",
      calories: .init(amount: 600),
      proteins: .init(amount: 40),
      carbohydrates: .init(amount: 65),
      fats: .init(amount: 20),
      fiber: .init(amount: 6),
      sodium: .init(amount: 700),
      ingredients: [MealIngredient(name: "Grilled chicken", description: "grilled", grams: 160)],
      details: MealDetails(summary: "Balanced bowl", editClues: ["Sauce on side"])
    )
    let maintainFood = baseFood.calibrated(for: .maintain)
    XCTAssertEqual(maintainFood, baseFood)

    let loseFood = baseFood.calibrated(for: .lose)
    XCTAssertEqual(try XCTUnwrap(loseFood.calories?.amount), 618, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(loseFood.proteins?.amount), 41.2, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(loseFood.carbohydrates?.amount), 66.95, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(loseFood.fats?.amount), 20.6, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(loseFood.ingredients?.first?.grams), 164.8, accuracy: 0.01)
    XCTAssertEqual(loseFood.details?.summary, "Balanced bowl")
    XCTAssertEqual(loseFood.details?.editClues, ["Sauce on side"])

    // Tight sway (+2%) when MacroNet agrees closely with VLM, wider sway (+4.8%) when they disagree
    let loseAgree = baseFood.calibrated(for: .lose, neuralCalories: 600)
    XCTAssertEqual(try XCTUnwrap(loseAgree.calories?.amount), 612, accuracy: 0.01)
    let loseDisagree = baseFood.calibrated(for: .lose, neuralCalories: 720)
    XCTAssertEqual(try XCTUnwrap(loseDisagree.calories?.amount), 628.8, accuracy: 0.01)

    let gainFood = baseFood.calibrated(for: .gain)
    XCTAssertEqual(try XCTUnwrap(gainFood.calories?.amount), 582, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(gainFood.proteins?.amount), 38.8, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(gainFood.ingredients?.first?.grams), 155.2, accuracy: 0.01)
  }

  func testConfidenceCheckDecodingAndRealityPerceptionField() throws {
    // Worker confidenceCheck JSON decodes cleanly with default `.pending` status
    let json = """
    {
      "riskScore": 0.42,
      "headline": "Hidden ingredients could shift this total",
      "disclaimer": "Some ingredients can't be seen from a photo alone.",
      "question": "Is there mayo or creamy dressing in this dish?",
      "ingredient": "mayo or creamy dressing",
      "unit": "tbsp",
      "quickAmounts": ["1 tsp", "1 tbsp", "2 tbsp"],
      "noHint": "No mayo or creamy dressing",
      "yesHintTemplate": "Includes {amount} of mayo or creamy dressing",
      "isLikelyRestaurant": false
    }
    """
    let check = try JSONDecoder().decode(MealConfidenceCheck.self, from: Data(json.utf8))
    XCTAssertEqual(check.status, .pending)
    XCTAssertEqual(check.unit, "tbsp")
    XCTAssertEqual(check.quickAmounts.count, 3)

    var ingredient = check
    for (name, count) in [("cooking oil or butter", 3), ("oil, butter, or cream", 3),
                          ("mayo or creamy dressing", 2), ("extra cheese or sauce", 3),
                          ("hidden oil or sauce", 2), ("unknown", 0)] {
      ingredient.ingredient = name
      ingredient.status = .pending
      let edits = ingredient.quickEdits
      XCTAssertEqual(Set(edits).count, count)
      XCTAssertTrue(ingredient.conflicts(with: "Extra rice").isEmpty)
      if name == "cooking oil or butter" || name == "oil, butter, or cream" {
        XCTAssertEqual(ingredient.conflicts(with: edits[0]), Array(edits.dropFirst()))
        XCTAssertEqual(ingredient.conflicts(with: edits[1].uppercased()), [edits[0]])
        XCTAssertEqual(ingredient.conflicts(with: edits[2]), [edits[0]])
      } else if name == "extra cheese or sauce" {
        XCTAssertTrue(ingredient.conflicts(with: edits[0]).isEmpty)
        XCTAssertEqual(ingredient.conflicts(with: edits[1]), [edits[2]])
        XCTAssertEqual(ingredient.conflicts(with: edits[2]), [edits[1]])
      }
      XCTAssertFalse(edits.contains(where: { $0.isEmpty || $0.contains(where: \.isNumber) }))
      ingredient.isLikelyRestaurant.toggle()
      XCTAssertEqual(ingredient.quickEdits, edits)
      for status in [MealConfidenceCheck.Status.dismissed, .answered] {
        ingredient.status = status
        XCTAssertTrue(ingredient.quickEdits.isEmpty)
      }
    }

    // RealityPerceptionFrame renders transparent gradient-normalized 3D topographic projection
    var sal = [Float](repeating: 0.1, count: 144)
    for r in 4...7 {
      for c in 4...7 {
        sal[r * 12 + c] = 0.85
      }
    }
    var mask = [Float](repeating: 0, count: 90 * 120)
    var elev = [Float](repeating: 0, count: 90 * 120)
    for y in 25..<95 {
      for x in 20..<70 {
        let dx = Float(x - 45) / 25.0
        let dy = Float(y - 60) / 35.0
        let r2 = dx * dx + dy * dy
        if r2 < 1.0 {
          mask[y * 90 + x] = 1.0
          elev[y * 90 + x] = (1.0 - r2) * 48.0
        }
      }
    }
    let guide = mask.map { $0 > 0.5 ? Float(0.75) : Float(0.20) }
    let frame = RealityPerceptionFrame.renderOverlay(
      width: 90,
      height: 120,
      guideField: guide,
      visionMask: mask,
      elevationMM: elev,
      saliency12: sal,
      lockStrength: 1.0
    )
    XCTAssertTrue(frame.hasSignal)
    XCTAssertNotNil(frame.overlayImage)
    XCTAssertEqual(Int(frame.overlayImage?.size.width ?? 0), 90)
    XCTAssertEqual(Int(frame.overlayImage?.size.height ?? 0), 120)
  }

  func testLensKeepsOffsetThroughZoomAndDepthLoss() {
    let lens = MetalRealityRenderer.LensUniforms(fov: SIMD2(0.5, 0.75), zoom: 1, videoRotated: false,
                                                 bgra: true, depth: nil, strength: 1)
    XCTAssertGreaterThan(lens.eye.x, 0)
    XCTAssertLessThan(lens.eye.y, 0)
    XCTAssertGreaterThan(lens.eye.z, 0)
    XCTAssertEqual(lens.optics.w, 0)
    for zoom: Float in [1, 1.5, 2] {
      let moved = MetalRealityRenderer.LensUniforms(fov: SIMD2(0.6, 0.8), zoom: zoom,
        videoRotated: true, bgra: false, depth: nil, strength: 0)
      XCTAssertEqual(moved.eye, lens.eye)
      XCTAssertEqual(moved.optics.z, zoom)
    }
  }

  func testMetalRealityPipelineAndLiveDepthClusterer() throws {
    // 1. Verify Metal shader compilation, pipeline creation, and end-to-end 420f + DepthFloat16 GPU render
    let maybeRenderer: MetalRealityRenderer? = MTLCreateSystemDefaultDevice() != nil ? MetalRealityRenderer() : nil
    if MTLCreateSystemDefaultDevice() != nil {
      XCTAssertNotNil(maybeRenderer, "MetalRealityRenderer failed to compile MSL shaders or create pipelines")
    }

    // 2. Verify exact 90° CW upright -> landscape sensor UV mapping on all 4 corners
    let tl = LiveDepthClusterer.uprightToLandscapeCW(u: 0, v: 0)
    XCTAssertEqual(tl.srcU, 0, accuracy: 1e-5); XCTAssertEqual(tl.srcV, 1, accuracy: 1e-5)
    let tr = LiveDepthClusterer.uprightToLandscapeCW(u: 1, v: 0)
    XCTAssertEqual(tr.srcU, 0, accuracy: 1e-5); XCTAssertEqual(tr.srcV, 0, accuracy: 1e-5)
    let bl = LiveDepthClusterer.uprightToLandscapeCW(u: 0, v: 1)
    XCTAssertEqual(bl.srcU, 1, accuracy: 1e-5); XCTAssertEqual(bl.srcV, 1, accuracy: 1e-5)
    let br = LiveDepthClusterer.uprightToLandscapeCW(u: 1, v: 1)
    XCTAssertEqual(br.srcU, 1, accuracy: 1e-5); XCTAssertEqual(br.srcV, 0, accuracy: 1e-5)

    // 3. Verify resizeAspectFill UV mapping matches AVCaptureVideoPreviewLayer on iPhone Pro Max (1290×2796, 3:4 video)
    let viewAspect: Float = 1290.0 / 2796.0
    let videoAspect: Float = 0.75
    let centerUV = LiveDepthClusterer.aspectFillUV(screenU: 0.5, screenV: 0.5, viewAspect: viewAspect, videoAspect: videoAspect)
    XCTAssertEqual(centerUV.u, 0.5, accuracy: 1e-5)
    XCTAssertEqual(centerUV.v, 0.5, accuracy: 1e-5)
    let leftUV = LiveDepthClusterer.aspectFillUV(screenU: 0.0, screenV: 0.25, viewAspect: viewAspect, videoAspect: videoAspect)
    let expectedHalfSpan = 0.5 * (viewAspect / videoAspect)
    XCTAssertEqual(leftUV.u, 0.5 - expectedHalfSpan, accuracy: 1e-4)
    XCTAssertEqual(leftUV.v, 0.25, accuracy: 1e-5)

    // 4. Tabletop food bowl + background chair/monitor rejection on raw 320×240 landscape LiDAR depth
    let clusterer = LiveDepthClusterer()
    let srcW = 320, srcH = 240 // rotW = 240, rotH = 320
    var landscapeMM = [Float](repeating: 0, count: srcW * srcH)
    for ry in 0..<320 {
      let v = Float(ry) / 319.0
      for rx in 0..<240 {
        let u = Float(rx) / 239.0
        // Tilted tabletop plane: closer at bottom (460 mm), farther at top (580 mm)
        var z = 580.0 - 120.0 * v
        // Far background wall/chair in top band (v < 0.14): 1,450 mm
        if v < 0.14 {
          z = 1450.0
        }
        // Central food bowl rising 52 mm above table
        let dx = (u - 0.50) / 0.20
        let dy = (v - 0.54) / 0.15
        let r2 = dx * dx + dy * dy
        if r2 < 1.0 {
          z -= 52.0 * (1.0 - r2)
        }
        // Far background cup perched off to the top-right (880 mm) — should be rejected!
        if u > 0.78 && v > 0.14 && v < 0.24 {
          z = 880.0
        }
        let sx = ry
        let sy = srcH - 1 - rx
        landscapeMM[sy * srcW + sx] = z
      }
    }

    let analysis = clusterer.analyzeRaw(srcW: srcW, srcH: srcH, videoUprightAspect: 0.75) { sx, sy in
      landscapeMM[sy * srcW + sx]
    }
    XCTAssertTrue(analysis.hasSignal, "Central bowl on tilted table should lock cleanly")
    XCTAssertTrue(analysis.depthRotatedCW)
    let mw = LiveDepthAnalysis.maskWidth
    let mh = LiveDepthAnalysis.maskHeight
    // Center of bowl must be strongly active
    XCTAssertGreaterThan(clusterer.featheredMask[(mh / 2) * mw + (mw / 2)], 200)
    // Top background band and far side object must be strictly 0
    XCTAssertEqual(clusterer.featheredMask[1 * mw + (mw / 2)], 0)
    XCTAssertEqual(clusterer.featheredMask[(mh * 18 / 100) * mw + (mw * 85 / 100)], 0)

    // The model must see aligned height and range data from the very same AR frame.
    let pos = SIMD3<Float>(123, -73, 51)
    let geometry = try XCTUnwrap(clusterer.overlayGeometry(analysis, at: 123, cameraPositionMM: pos))
    XCTAssertEqual(geometry.geo6?.count, 6 * 64 * 64)
    XCTAssertNotNil(geometry.matched(to: 123, synchronized: true))
    XCTAssertNil(geometry.matched(to: 123.01, synchronized: true))
    XCTAssertNotNil(geometry.matched(to: 123.04, synchronized: false))
    XCTAssertNil(geometry.matched(to: 123.2, synchronized: false))
    XCTAssertNil(geometry.matched(to: 122.99, synchronized: false))
    let projection = try XCTUnwrap(geometry.projection)
    for uv in [SIMD2<Float>(0.5, 0.5), SIMD2(0.22, 0.77), SIMD2(0.89, 0.11)] {
      let xy = (uv * 2 - 1) * analysis.tanHalfFOV
      let ray = SIMD3(xy.x, xy.y, Float(1)) * 480
      let world = pos + SIMD3(simd_dot(analysis.basisR, ray), simd_dot(analysis.basisU, ray), simd_dot(analysis.basisF, ray))
      let q = projection * SIMD4(world, 1)
      XCTAssertEqual(q.z, 480, accuracy: 0.001)
      XCTAssertEqual(q.x / q.z + 0.5, uv.x, accuracy: 0.0001)
      XCTAssertEqual(q.y / q.z + 0.5, uv.y, accuracy: 0.0001)
    }

    // 5. Empty room (> 1.3 m everywhere) must produce zero overlay signal immediately
    let room = clusterer.analyzeRaw(srcW: srcW, srcH: srcH, videoUprightAspect: 0.75) { _, _ in 1650.0 }
    XCTAssertNil(clusterer.overlayGeometry(room, at: 124))
    XCTAssertFalse(room.hasSignal, "Empty far room must never trigger foreground overlay")
    XCTAssertTrue(clusterer.featheredMask.allSatisfy { $0 == 0 })

    // 6. Handheld food in mid-air against far room background (1,900 mm wall, 390 mm center burrito)
    clusterer.reset()
    let handheld = clusterer.analyzeRaw(srcW: srcW, srcH: srcH, videoUprightAspect: 0.75) { sx, sy in
      let rx = srcH - 1 - sy
      let ry = sx
      let u = Float(rx) / 239.0
      let v = Float(ry) / 319.0
      let dx = (u - 0.5) / 0.18
      let dy = (v - 0.52) / 0.20
      return (dx * dx + dy * dy < 1.0) ? (390.0 - 28.0 * (1.0 - (dx * dx + dy * dy))) : 1900.0
    }
    XCTAssertTrue(handheld.hasSignal, "Handheld food against distant room wall should get 3D relief")
    XCTAssertGreaterThan(clusterer.featheredMask[(mh / 2) * mw + (mw / 2)], 200)
    XCTAssertEqual(clusterer.featheredMask[0], 0)

    // 7. End-to-end zero-copy 420f video + DepthFloat32 + MacroNet2026 density Metal point-cloud GPU render test
    if let renderer = maybeRenderer {
      clusterer.reset()
      let tableAnalysis = clusterer.analyzeRaw(srcW: srcW, srcH: srcH, videoUprightAspect: 0.75) { sx, sy in
        landscapeMM[sy * srcW + sx]
      }
      var depthPB: CVPixelBuffer?
      CVPixelBufferCreate(
        kCFAllocatorDefault, srcW, srcH, kCVPixelFormatType_DepthFloat32,
        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &depthPB
      )
      var videoPB: CVPixelBuffer?
      CVPixelBufferCreate(
        kCFAllocatorDefault, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        [kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &videoPB
      )
      if let depthPB, let videoPB {
        CVPixelBufferLockBaseAddress(depthPB, [])
        if let base = CVPixelBufferGetBaseAddress(depthPB) {
          let strideF = CVPixelBufferGetBytesPerRow(depthPB) / MemoryLayout<Float>.size
          let dst = base.assumingMemoryBound(to: Float.self)
          for sy in 0..<srcH {
            for sx in 0..<srcW {
              dst[sy * strideF + sx] = landscapeMM[sy * srcW + sx] / 1000.0
            }
          }
        }
        CVPixelBufferUnlockBaseAddress(depthPB, [])

        CVPixelBufferLockBaseAddress(videoPB, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(videoPB, 0),
           let cBase = CVPixelBufferGetBaseAddressOfPlane(videoPB, 1) {
          let yBPR = CVPixelBufferGetBytesPerRowOfPlane(videoPB, 0)
          let cBPR = CVPixelBufferGetBytesPerRowOfPlane(videoPB, 1)
          let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
          let cPtr = cBase.assumingMemoryBound(to: UInt8.self)
          for y in 0..<480 {
            for x in 0..<640 {
              let cx = Float(x - 320) / 120.0, cy = Float(y - 240) / 96.0
              yPtr[y * yBPR + x] = (cx * cx + cy * cy < 1.0) ? 210 : 75
            }
          }
          for y in 0..<240 {
            for x in 0..<320 {
              cPtr[y * cBPR + x * 2] = 110
              cPtr[y * cBPR + x * 2 + 1] = 165
            }
          }
        }
        CVPixelBufferUnlockBaseAddress(videoPB, [])

        let t0 = CACurrentMediaTime()
        renderer.updateLiveDepth(
          pixelBuffer: depthPB,
          pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: tableAnalysis,
          clusterMask: clusterer.featheredMask,
          timestamp: t0
        )
        // Feed synthetic MacroNet2026 12×12 calorie-density map (hot calorie-dense peak in center)
        var sal12 = [Float](repeating: 0.15, count: 144)
        for y in 4...8 {
          for x in 4...7 { sal12[y * 12 + x] = 0.92 }
        }
        renderer.updateLiveSaliency(sal12, timestamp: t0)

        let bgra = renderer.renderOffscreenForTesting(videoPixelBuffer: videoPB, outWidth: 780, outHeight: 1688, displayScale: 2.0, now: t0)
        XCTAssertNotNil(bgra, "End-to-end Metal 420f + LiDAR + MacroNet2026 density point-cloud render must succeed")
        if let bgra {
          // Center of food bowl must have luminous dense micro-dots with warm high-density amber/coral tint
          var brightPoints = 0
          var warmPoints = 0
          for y in 760..<1040 {
            for x in 280..<500 {
              let off = (y * 780 + x) * 4
              let b = bgra[off], r = bgra[off + 2], a = bgra[off + 3]
              if a > 120 {
                brightPoints += 1
                if r > b { warmPoints += 1 }
              }
            }
          }
          XCTAssertGreaterThan(brightPoints, 250, "Foreground food bowl must render crisp dense Retina point-cloud micro-dots")
          XCTAssertGreaterThan(warmPoints, 200, "High MacroNet2026 calorie-density center must shift point cloud to warm amber/coral")
          // Top background band (y < 80) must remain completely transparent (zero background lock!)
          var topLit = 0
          for y in 0..<80 {
            for x in 0..<780 {
              if bgra[(y * 780 + x) * 4 + 3] > 4 { topLit += 1 }
            }
          }
          XCTAssertEqual(topLit, 0, "Background top band must be strictly transparent (zero background lock)")
        }

        // 8. Verify uniform 3D dot color encoding (low density = cool cyan B>R, high density = warm amber R>B)
        var splitSal = [Float](repeating: 0.08, count: 144)
        for y in 0..<12 {
          for x in 6..<12 { splitSal[y * 12 + x] = 0.96 }
        }
        renderer.resetState(clearDrawable: false)
        renderer.updateLiveDepth(
          pixelBuffer: depthPB,
          pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: tableAnalysis,
          clusterMask: clusterer.featheredMask,
          timestamp: t0 + 0.1
        )
        renderer.updateLiveSaliency(splitSal, timestamp: t0 + 0.1)
        if let splitBGRA = renderer.renderOffscreenForTesting(videoPixelBuffer: videoPB, outWidth: 780, outHeight: 1688, displayScale: 2.0, now: t0 + 0.1) {
          var coolSideBlue = 0, coolSideRed = 0, coolCnt = 0
          var warmSideBlue = 0, warmSideRed = 0, warmCnt = 0
          for y in 800..<1020 {
            for x in 270..<380 {
              let off = (y * 780 + x) * 4
              if splitBGRA[off + 3] > 95 {
                coolSideBlue += Int(splitBGRA[off]); coolSideRed += Int(splitBGRA[off + 2]); coolCnt += 1
              }
            }
            for x in 400..<510 {
              let off = (y * 780 + x) * 4
              if splitBGRA[off + 3] > 95 {
                warmSideBlue += Int(splitBGRA[off]); warmSideRed += Int(splitBGRA[off + 2]); warmCnt += 1
              }
            }
          }
          XCTAssertGreaterThan(coolCnt, 80, "Low-density side must render crisp uniform 3D micro-dots")
          XCTAssertGreaterThan(warmCnt, 80, "High-density side must render crisp uniform 3D micro-dots")
          XCTAssertGreaterThan(coolSideBlue, coolSideRed, "Low calorie-density dots must stay cool cyan")
          XCTAssertGreaterThan(warmSideRed, warmSideBlue, "High calorie-density dots must shift warm amber/coral")
        }

        // Exercise the same pose-aware Metal path as the live preview. Move the
        // view 120 mm towards the target. Its rays now hit a different surface.
        renderer.resetState(clearDrawable: false)
        let t1 = CACurrentMediaTime()
        renderer.updateLiveDepth(pixelBuffer: depthPB, pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: tableAnalysis, clusterMask: clusterer.featheredMask, timestamp: t1)
        let snapshot = try XCTUnwrap(clusterer.overlayGeometry(tableAnalysis, at: t1, cameraPositionMM: .zero))
        let dense = PortionNeuralEstimator.DenseCalorieField(
          width: 192, height: 192, kcalPerGram: Array(repeating: 4.5, count: 192 * 192),
          foodProb: Array(repeating: 1, count: 192 * 192), saliency12: [])
        renderer.updateLiveDenseCalorieField(dense, timestamp: t1, geometry: snapshot)
        func colorCount(_ camera: SIMD3<Float>) throws -> Int {
          let pixels = try XCTUnwrap(renderer.renderOffscreenForTesting(
            videoPixelBuffer: videoPB, outWidth: 390, outHeight: 844, now: t1, cameraPosWorld: camera))
          var n = 0
          for i in stride(from: 0, to: pixels.count, by: 4) {
            if Int(pixels[i+2]) - Int(pixels[i]) > 12 { n += 1 }
          }
          return n
        }
        let colored = try colorCount(.zero)
        XCTAssertGreaterThan(colored, 100)
        let forward = SIMD3(tableAnalysis.basisR.z, tableAnalysis.basisU.z, tableAnalysis.basisF.z)
        XCTAssertLessThan(try colorCount(forward * 120), colored / 10)
        // Same range, completely different appearance. No old hot spots should survive.
        let black = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
          UIColor.black.setFill()
          ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        renderer.updateLiveDenseCalorieField(dense, reference: try XCTUnwrap(black.cgImage),
          timestamp: t1, geometry: snapshot)
        XCTAssertLessThan(try colorCount(.zero), colored / 10)
        XCTAssertTrue(renderer.inspectionReady.value, "A full-frame estimate must not hide the scene")
        var probability = [Float](repeating: 0, count: 192 * 192)
        for y in 68..<124 {
          for x in 66..<126 { probability[y * 192 + x] = 1 }
        }
        let bounded = PortionNeuralEstimator.DenseCalorieField(
          width: 192, height: 192, kcalPerGram: dense.kcalPerGram, foodProb: probability, saliency12: [])
        let time = CACurrentMediaTime()
        renderer.updateLiveDenseCalorieField(bounded, reference: black.cgImage, timestamp: time)
        XCTAssertFalse(renderer.beginInspection(), "RGB alone must not open the depth lens")
        let paired = try XCTUnwrap(clusterer.overlayGeometry(tableAnalysis, at: time - 1.0 / 30, cameraPositionMM: .zero))
        renderer.updateLiveDenseCalorieField(bounded, reference: black.cgImage,
          timestamp: time, geometry: paired)
        XCTAssertFalse(renderer.beginInspection(), "A prior depth frame cannot trigger automatic inspection")
        let currentTime = CACurrentMediaTime()
        let current = try XCTUnwrap(clusterer.overlayGeometry(tableAnalysis, at: currentTime, cameraPositionMM: .zero))
        renderer.updateLiveDenseCalorieField(bounded, timestamp: currentTime, geometry: current)
        XCTAssertTrue(renderer.beginInspection(), "Opening requires a current detection, not a stored photograph")
        XCTAssertFalse(renderer.beginInspection(), "Do not auto-open twice")
        renderer.finishInspection()
        renderer.updateLiveDenseCalorieField(bounded, timestamp: currentTime, geometry: current)
        XCTAssertFalse(renderer.inspectionReady.value, "Do not repeatedly expand while food moves")
        renderer.resetState(clearDrawable: false)
        renderer.updateLiveDenseCalorieField(dense, timestamp: t1, geometry: snapshot)
        renderer.updateLiveDepth(pixelBuffer: depthPB, pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: tableAnalysis, clusterMask: clusterer.featheredMask, timestamp: t1)
        XCTAssertEqual(try colorCount(.zero), 0, "A result from the previous session must be ignored")

        // 8b. Verify 3-DoF worldBasis invariance under 25° yaw rotation + 6-DoF odometry translation recovery
        let yawAngle: Float = 25.0 * .pi / 180.0
        let qPitch = simd_quatf(angle: .pi / 4.0, axis: SIMD3<Float>(1, 0, 0))
        let qYaw = simd_quatf(angle: yawAngle, axis: SIMD3<Float>(0, 0, 1))
        let q0 = qPitch
        let q1 = qYaw * qPitch
        let gDev0 = q0.inverse.act(SIMD3<Float>(0, 0, -1))
        let gDev1 = q1.inverse.act(SIMD3<Float>(0, 0, -1))
        let b0 = LiveDepthClusterer.worldBasis(attitudeQuat: q0, gravityDev: gDev0)
        let b1 = LiveDepthClusterer.worldBasis(attitudeQuat: q1, gravityDev: gDev1)
        // Static world point P_w = (120, 40, 480) viewed from both yaw poses must reconstruct to identical P_world!
        let pStaticWorld = SIMD3<Float>(120, 40, 480)
        // Project world point into each camera frame: pCam_k = (dot(P_w, colX_k), dot(P_w, colY_k), dot(P_w, colZ_k))
        let pCam0 = SIMD3<Float>(
          pStaticWorld.x * b0.r.x + pStaticWorld.y * b0.u.x + pStaticWorld.z * b0.f.x,
          pStaticWorld.x * b0.r.y + pStaticWorld.y * b0.u.y + pStaticWorld.z * b0.f.y,
          pStaticWorld.x * b0.r.z + pStaticWorld.y * b0.u.z + pStaticWorld.z * b0.f.z
        )
        let pCam1 = SIMD3<Float>(
          pStaticWorld.x * b1.r.x + pStaticWorld.y * b1.u.x + pStaticWorld.z * b1.f.x,
          pStaticWorld.x * b1.r.y + pStaticWorld.y * b1.u.y + pStaticWorld.z * b1.f.y,
          pStaticWorld.x * b1.r.z + pStaticWorld.y * b1.u.z + pStaticWorld.z * b1.f.z
        )
        let recon0 = SIMD3<Float>(simd_dot(pCam0, b0.r), simd_dot(pCam0, b0.u), simd_dot(pCam0, b0.f))
        let recon1 = SIMD3<Float>(simd_dot(pCam1, b1.r), simd_dot(pCam1, b1.u), simd_dot(pCam1, b1.f))
        XCTAssertLessThan(simd_length(recon0 - recon1), 0.2, "3-DoF attitude worldBasis must keep static objects locked under yaw rotation")

        // Verify 6-DoF visual-inertial-LiDAR odometry recovers pure camera translation (2.0 px left shift = camera moved right)
        let odom = VisualInertialOdometry()
        let oW = VisualInertialOdometry.w, oH = VisualInertialOdometry.h
        let idBasis = (r: SIMD3<Float>(1, 0, 0), u: SIMD3<Float>(0, -1, 0), f: SIMD3<Float>(0, 0, 1))
        let oFov = SIMD2<Float>(0.55, 0.74)
        let constDepth = [Float](repeating: 460.0, count: oW * oH)
        func makeTexturedLuma(shiftX: Float) -> [Float] {
          var out = [Float](repeating: 0, count: oW * oH)
          for y in 0..<oH {
            for x in 0..<oW {
              let fx = Float(x) - shiftX
              let fy = Float(y)
              out[y * oW + x] = 128.0 + 70.0 * sin(fx * 0.45) * cos(fy * 0.35) + 35.0 * cos(fx * 0.22 + fy * 0.28)
            }
          }
          return out
        }
        _ = odom.updateSynthetic(luma: makeTexturedLuma(shiftX: 0.0), depthMM: constDepth, worldBasis: idBasis, tanHalfFOV: oFov)
        let posAfterSlide = odom.updateSynthetic(luma: makeTexturedLuma(shiftX: -2.0), depthMM: constDepth, worldBasis: idBasis, tanHalfFOV: oFov)
        let expectedMoveX: Float = (2.0 / Float(oW)) * 2.0 * oFov.x * 460.0 // ~21.1 mm right
        XCTAssertEqual(posAfterSlide.x, expectedMoveX, accuracy: 3.5, "6-DoF odometry must recover metric camera translation to lock 3D dots")
      }
    }

    // 9. Exact 45° Water-Bottle-on-Desk-Against-Wall scenario:
    //    Vertical wall behind desk AND flat wooden desk at bottom must BOTH be strictly 0; ONLY the 3D bottle locks!
    clusterer.reset()
    let camUp45 = SIMD3<Float>(0, -0.70710678, -0.70710678)
    let basis45 = LiveDepthClusterer.gravityBasis(cameraUp: camUp45)
    let tanX45: Float = 0.555
    let tanY45: Float = 0.74
    let tableY: Float = -400.0
    let wallWZ: Float = 620.0
    let bottleCenterWX: Float = 0.0
    let bottleCenterWZ: Float = 470.0
    let bottleRadius: Float = 42.0
    let bottleHeight: Float = 175.0

    var bottleSceneMM = [Float](repeating: 0, count: srcW * srcH)
    for ry in 0..<320 {
      let v = (Float(ry) + 0.5) / 320.0
      let dy = (2.0 * v - 1.0) * tanY45
      for rx in 0..<240 {
        let u = (Float(rx) + 0.5) / 240.0
        let dx = (2.0 * u - 1.0) * tanX45
        let dirCam = SIMD3<Float>(dx, dy, 1.0) // z = t
        let dirW = SIMD3<Float>(simd_dot(dirCam, basis45.r), simd_dot(dirCam, basis45.u), simd_dot(dirCam, basis45.f))
        var bestT: Float = 2500.0
        // Intersect horizontal desk (wy = tableY)
        if dirW.y < -1e-4 {
          let tDesk = tableY / dirW.y
          if tDesk > 120 && tDesk < bestT { bestT = tDesk }
        }
        // Intersect vertical wall behind desk (wz = wallWZ)
        if dirW.z > 1e-4 {
          let tWall = wallWZ / dirW.z
          if tWall > 120 && tWall < bestT { bestT = tWall }
        }
        // Intersect 3D cylindrical water bottle standing vertically on desk (wx, wz circle, wy in [tableY, tableY + bottleHeight])
        let qa = dirW.x * dirW.x + dirW.z * dirW.z
        let qb = -2.0 * (dirW.x * bottleCenterWX + dirW.z * bottleCenterWZ)
        let qc = bottleCenterWX * bottleCenterWX + bottleCenterWZ * bottleCenterWZ - bottleRadius * bottleRadius
        let disc = qb * qb - 4.0 * qa * qc
        if disc >= 0 && qa > 1e-6 {
          let tCyl = (-qb - sqrt(disc)) / (2.0 * qa)
          if tCyl > 120 && tCyl < bestT {
            let hitY = tCyl * dirW.y
            if hitY >= tableY && hitY <= tableY + bottleHeight { bestT = tCyl }
          }
        }
        let sx = ry
        let sy = srcH - 1 - rx
        bottleSceneMM[sy * srcW + sx] = bestT
      }
    }

    let bottleAnalysis = clusterer.analyzeRaw(
      srcW: srcW, srcH: srcH, videoUprightAspect: 0.75,
      cameraUp: camUp45, tanHalfFOV: SIMD2<Float>(tanX45, tanY45)
    ) { sx, sy in bottleSceneMM[sy * srcW + sx] }
    XCTAssertTrue(bottleAnalysis.hasSignal, "3D bottle sitting on desk against wall must lock cleanly")
    XCTAssertTrue(bottleAnalysis.gravityPlaneActive, "Gravity-leveled horizontal desk detector must activate")
    XCTAssertEqual(bottleAnalysis.tableYMM, tableY, accuracy: 14.0, "Desk elevation must ignore vertical wall")
    // Bare wooden desk near bottom of frame (y = 88%) must be strictly 0 (no cyan carpet on desk!)
    XCTAssertEqual(clusterer.featheredMask[(mh * 88 / 100) * mw + (mw / 2)], 0, "Bare wooden desk must not light up")
    // White wall near top of frame (y = 12%) must be strictly 0
    XCTAssertEqual(clusterer.featheredMask[(mh * 12 / 100) * mw + (mw / 2)], 0, "Vertical wall must not light up")
    // 3D bottle in center must be strongly active
    var bottleLitCells = 0
    for gy in (mh * 30 / 100)..<(mh * 75 / 100) {
      for gx in (mw * 35 / 100)..<(mw * 65 / 100) {
        if clusterer.featheredMask[gy * mw + gx] > 180 { bottleLitCells += 1 }
      }
    }
    XCTAssertGreaterThan(bottleLitCells, 20, "3D water bottle on desk must be strongly segmented")

    // 10. End-to-end Style B 3D Gaussian Splat HUD + Lined Tabletop Reference Grid Metal GPU verification
    if let renderer = maybeRenderer {
      var bottleDepthPB: CVPixelBuffer?
      CVPixelBufferCreate(
        kCFAllocatorDefault, srcW, srcH, kCVPixelFormatType_DepthFloat32,
        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &bottleDepthPB
      )
      var bottleVideoPB: CVPixelBuffer?
      CVPixelBufferCreate(
        kCFAllocatorDefault, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        [kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &bottleVideoPB
      )
      if let bottleDepthPB, let bottleVideoPB {
        CVPixelBufferLockBaseAddress(bottleDepthPB, [])
        if let base = CVPixelBufferGetBaseAddress(bottleDepthPB) {
          let strideF = CVPixelBufferGetBytesPerRow(bottleDepthPB) / MemoryLayout<Float>.size
          let dst = base.assumingMemoryBound(to: Float.self)
          for sy in 0..<srcH {
            for sx in 0..<srcW {
              dst[sy * strideF + sx] = bottleSceneMM[sy * srcW + sx] / 1000.0
            }
          }
        }
        CVPixelBufferUnlockBaseAddress(bottleDepthPB, [])

        CVPixelBufferLockBaseAddress(bottleVideoPB, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(bottleVideoPB, 0),
           let cBase = CVPixelBufferGetBaseAddressOfPlane(bottleVideoPB, 1) {
          let yBPR = CVPixelBufferGetBytesPerRowOfPlane(bottleVideoPB, 0)
          let cBPR = CVPixelBufferGetBytesPerRowOfPlane(bottleVideoPB, 1)
          let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
          let cPtr = cBase.assumingMemoryBound(to: UInt8.self)
          for y in 0..<480 {
            for x in 0..<640 { yPtr[y * yBPR + x] = 185 }
          }
          for y in 0..<240 {
            for x in 0..<320 {
              cPtr[y * cBPR + x * 2] = 95      // warm golden food Cb
              cPtr[y * cBPR + x * 2 + 1] = 172 // warm golden food Cr
            }
          }
        }
        CVPixelBufferUnlockBaseAddress(bottleVideoPB, [])

        let lensTime = CACurrentMediaTime() + 0.5
        renderer.resetState(clearDrawable: false)
        renderer.updateLiveDepth(
          pixelBuffer: bottleDepthPB,
          pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: bottleAnalysis,
          clusterMask: clusterer.featheredMask,
          timestamp: lensTime
        )

        // Verify tabletop lined reference grid lights up horizontal desk at bottom while vertical wall at top stays strictly 0!
        if let deskBGRA = renderer.renderOffscreenForTesting(videoPixelBuffer: bottleVideoPB, outWidth: 780, outHeight: 1688, displayScale: 2.0, now: lensTime) {
          var wallLit = 0
          for y in 60..<220 {
            for x in 100..<680 {
              if deskBGRA[(y * 780 + x) * 4 + 3] > 6 { wallLit += 1 }
            }
          }
          XCTAssertEqual(wallLit, 0, "Vertical wall behind desk must never show tabletop grid lines")

          var deskLinePx = 0
          for y in 1320..<1580 {
            for x in 120..<660 {
              let off = (y * 780 + x) * 4
              // Crisp lined tabletop reference grid pixels have cool cyan/white alpha > 60
              if deskBGRA[off + 3] > 60 && deskBGRA[off] >= deskBGRA[off + 2] { deskLinePx += 1 }
            }
          }
          XCTAssertGreaterThan(deskLinePx, 300, "Horizontal tabletop must render world-locked lined reference grid")
        }

        // Even an empty mask and missing depth must retain live color across
        // the entire lens. The camera layer clips the square target to glass.
        let scene = try XCTUnwrap(renderer.renderLensOffscreenForTesting(
          videoPixelBuffer: bottleVideoPB, now: lensTime))
        renderer.updateLiveDepth(pixelBuffer: bottleDepthPB, pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: bottleAnalysis, clusterMask: clusterer.featheredMask.map { _ in 0 }, timestamp: lensTime)
        let empty = try XCTUnwrap(renderer.renderLensOffscreenForTesting(
          videoPixelBuffer: bottleVideoPB, now: lensTime))
        XCTAssertTrue(scene == empty, "The lens must be independent of the foreground mask")
        let fallback = try XCTUnwrap(renderer.renderLensOffscreenForTesting(
          videoPixelBuffer: bottleVideoPB, now: lensTime + 4))
        for pixels in [scene, fallback] {
          XCTAssertTrue(stride(from: 0, to: pixels.count, by: 4).allSatisfy {
            pixels[$0 + 3] == 255 && pixels[$0 + 2] > pixels[$0]
          }, "A flat warm live image must fill the lens without gaps")
        }

        // 11. Verify Apple ARKit 6-DoF VIO SLAM coordinate conversion (`arKitWorldBasis`) keeps static world points
        //     locked to 0.000 mm across arbitrary camera translation + yaw rotation!
        let arYaw: Float = 0.52 // ~30 deg
        let cy = cos(arYaw), sy = sin(arYaw)
        // Portrait-held iPhone rotated by arYaw around world +Y, translated to (180 mm, 420 mm, -310 mm)
        let col0 = SIMD4<Float>(0, -1, 0, 0)              // landscape +X = portrait down (-Y_world)
        let col1 = SIMD4<Float>(cy, 0, -sy, 0)            // landscape +Y = portrait right
        let col2 = SIMD4<Float>(sy, 0, cy, 0)             // landscape +Z = backward out screen
        let col3 = SIMD4<Float>(0.18, 0.42, -0.31, 1.0)   // camera position in meters
        let arTransform = simd_float4x4(columns: (col0, col1, col2, col3))
        let (arBasis, arCamPosMM) = LiveDepthClusterer.arKitWorldBasis(cameraTransform: arTransform)
        // World point P_w = (240, 20, -760) mm: transform into ARKit camera space, then portrait camera space, then reconstruct
        let pWorldTarget = SIMD3<Float>(240, 20, -760)
        let dW = pWorldTarget - arCamPosMM
        let arCamX = simd_dot(dW, SIMD3<Float>(col0.x, col0.y, col0.z)) // portrait down
        let arCamY = simd_dot(dW, SIMD3<Float>(col1.x, col1.y, col1.z)) // portrait right
        let arCamZ = simd_dot(dW, SIMD3<Float>(col2.x, col2.y, col2.z)) // backward
        let pPortraitCam = SIMD3<Float>(arCamY, arCamX, -arCamZ)
        let pRecon = arCamPosMM + SIMD3<Float>(
          simd_dot(pPortraitCam, arBasis.r),
          simd_dot(pPortraitCam, arBasis.u),
          simd_dot(pPortraitCam, arBasis.f)
        )
        XCTAssertLessThan(simd_length(pRecon - pWorldTarget), 0.01, "ARKit 6-DoF VIO SLAM transform must reconstruct world coordinates to sub-mm precision")

        // 12. Anti-mirroring check: in ARKit's right-handed Y-up world, a bright red object on the RIGHT half
        //     of the camera (u > 0.5) MUST project onto the RIGHT half (x > size/2) of the top-left 3D Splat HUD!
        let arPitch45: Float = .pi / 4.0
        let cp45 = cos(arPitch45), sp45 = sin(arPitch45)
        // Portrait iPhone tilted down 45° facing -Z_world: col0=down(0,-cp,+sp), col1=right(+1,0,0), col2=back(0,+sp,+cp)
        let t45 = simd_float4x4(columns: (
          SIMD4<Float>(0, -cp45, sp45, 0),
          SIMD4<Float>(1, 0, 0, 0),
          SIMD4<Float>(0, sp45, cp45, 0),
          SIMD4<Float>(0, 0.4, 0, 1)
        ))
        let (arBasis45, _) = LiveDepthClusterer.arKitWorldBasis(cameraTransform: t45)
        // Verify right-handedness (colRight × colDown == colFwd)
        let arColR = SIMD3<Float>(arBasis45.r.x, arBasis45.u.x, arBasis45.f.x)
        let arColD = SIMD3<Float>(arBasis45.r.y, arBasis45.u.y, arBasis45.f.y)
        let arColF = SIMD3<Float>(arBasis45.r.z, arBasis45.u.z, arBasis45.f.z)
        XCTAssertGreaterThan(simd_dot(simd_cross(arColR, arColD), arColF), 0.99, "ARKit basis must be strictly right-handed")

        // Two objects on horizontal desk: bright BLUE on LEFT (u < 0.5), bright RED on RIGHT (u > 0.5)
        var lrDepth = [Float](repeating: 0, count: srcW * srcH)
        for ry in 0..<320 {
          let v = (Float(ry) + 0.5) / 320.0
          let dy = (2.0 * v - 1.0) * tanY45
          for rx in 0..<240 {
            let u = (Float(rx) + 0.5) / 240.0
            let dx = (2.0 * u - 1.0) * tanX45
            let dirCam = SIMD3<Float>(dx, dy, 1.0)
            let dirW = SIMD3<Float>(simd_dot(dirCam, arBasis45.r), simd_dot(dirCam, arBasis45.u), simd_dot(dirCam, arBasis45.f))
            var bestT: Float = 2400.0
            if dirW.y < -1e-4 {
              let tDesk = tableY / dirW.y
              if tDesk > 120 && tDesk < bestT { bestT = tDesk }
            }
            // Wide horizontal dish bar spanning left (-105 mm) to right (+105 mm) centered at z = -470 mm
            let dz = dirW.z
            let tMid = abs(dz) > 1e-4 ? (-470.0 / dz) : 2400.0
            if tMid > 120 && tMid < bestT {
              let hx = tMid * dirW.x, hy = tMid * dirW.y
              if abs(hx) <= 115.0 && hy >= tableY && hy <= tableY + 90.0 {
                bestT = tMid - 35.0
              }
            }
            lrDepth[(srcH - 1 - rx) * srcW + ry] = bestT
          }
        }
        clusterer.reset()
        let lrAnalysis = clusterer.analyzeRaw(
          srcW: srcW, srcH: srcH, videoUprightAspect: 0.75,
          worldBasis: arBasis45, tanHalfFOV: SIMD2<Float>(tanX45, tanY45)
        ) { sx, sy in lrDepth[sy * srcW + sx] }
        XCTAssertTrue(lrAnalysis.hasSignal)

        CVPixelBufferLockBaseAddress(bottleDepthPB, [])
        if let base = CVPixelBufferGetBaseAddress(bottleDepthPB) {
          let strideF = CVPixelBufferGetBytesPerRow(bottleDepthPB) / MemoryLayout<Float>.size
          let dst = base.assumingMemoryBound(to: Float.self)
          for sy in 0..<srcH {
            for sx in 0..<srcW { dst[sy * strideF + sx] = lrDepth[sy * srcW + sx] / 1000.0 }
          }
        }
        CVPixelBufferUnlockBaseAddress(bottleDepthPB, [])

        // Color LEFT half (upright u < 0.5 -> landscape rawY > 240) vivid BLUE, RIGHT half (u > 0.5 -> rawY < 240) vivid RED!
        CVPixelBufferLockBaseAddress(bottleVideoPB, [])
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(bottleVideoPB, 0),
           let cBase = CVPixelBufferGetBaseAddressOfPlane(bottleVideoPB, 1) {
          let yBPR = CVPixelBufferGetBytesPerRowOfPlane(bottleVideoPB, 0)
          let cBPR = CVPixelBufferGetBytesPerRowOfPlane(bottleVideoPB, 1)
          let yPtr = yBase.assumingMemoryBound(to: UInt8.self)
          let cPtr = cBase.assumingMemoryBound(to: UInt8.self)
          for y in 0..<480 {
            for x in 0..<640 { yPtr[y * yBPR + x] = 140 }
          }
          for y in 0..<240 {
            // Upright u = 1 - rawY/480 -> top half of landscape (y < 120) is RIGHT side of portrait (RED: Cb=60, Cr=235)
            let isRightHalf = y < 120
            let cb: UInt8 = isRightHalf ? 60 : 235
            let cr: UInt8 = isRightHalf ? 235 : 60
            for x in 0..<320 {
              cPtr[y * cBPR + x * 2] = cb
              cPtr[y * cBPR + x * 2 + 1] = cr
            }
          }
        }
        CVPixelBufferUnlockBaseAddress(bottleVideoPB, [])

        let tLR = CACurrentMediaTime() + 1.0
        renderer.resetState(clearDrawable: false)
        renderer.updateLiveDepth(
          pixelBuffer: bottleDepthPB,
          pixelFormat: kCVPixelFormatType_DepthFloat32,
          analysis: lrAnalysis,
          clusterMask: clusterer.featheredMask,
          timestamp: tLR
        )
        if let lrHUD = renderer.renderLensOffscreenForTesting(
          videoPixelBuffer: bottleVideoPB, size: 224, now: tLR
        ) {
          let flat = try XCTUnwrap(renderer.renderLensOffscreenForTesting(
            videoPixelBuffer: bottleVideoPB, now: tLR + 2))
          XCTAssertTrue(flat != lrHUD, "Measured depth must contribute parallax")
          XCTAssertTrue(flat != fallback, "New video must replace the previous image during depth loss")
          var leftRed = 0, leftBlue = 0, rightRed = 0, rightBlue = 0
          for y in 0..<224 {
            for x in 0..<224 {
              let off = (y * 224 + x) * 4
              let b = Int(lrHUD[off]), r = Int(lrHUD[off + 2]), a = Int(lrHUD[off + 3])
              guard a > 120 else { continue }
              if x < 112 {
                if r > b + 40 { leftRed += 1 }
                if b > r + 40 { leftBlue += 1 }
              } else {
                if r > b + 40 { rightRed += 1 }
                if b > r + 40 { rightBlue += 1 }
              }
            }
          }
          XCTAssertGreaterThan(rightRed, 150, "Red object on right of camera must appear on RIGHT of top-left 3D HUD (not mirrored!)")
          XCTAssertGreaterThan(leftBlue, 150, "Blue object on left of camera must appear on LEFT of top-left 3D HUD (not mirrored!)")
          XCTAssertGreaterThan(rightRed, leftRed * 3, "Right half of 3D HUD must stay red (zero horizontal mirroring)")
          XCTAssertGreaterThan(leftBlue, rightBlue * 3, "Left half of 3D HUD must stay blue (zero horizontal mirroring)")
        } else {
          XCTFail("Anti-mirroring ARKit 3D HUD render must succeed")
        }
      }
    }
  }
}
