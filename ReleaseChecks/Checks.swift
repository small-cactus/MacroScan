import StoreKit
import StoreKitTest
import UIKit
import UserNotifications
import XCTest

@testable import MacroScan

@MainActor
final class Checks: XCTestCase {
  func testQuotas() {
    let journal = JournalStore()
    let today = AppDateKey.utcDayString()
    journal.usage = UsageCounts(day: today, scans: 3)
    journal.introUntilMs = Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000
    XCTAssertFalse(journal.exhausted(isUnlimited: false, isPlus: false))
    let plan = SubscriptionManager()
    XCTAssertTrue(journal.canCircle(plan))
    journal.introUntilMs = 1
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

  func testReview() {
    func qualifies(_ meals: Int = 5, _ days: Int = 3, _ v: String? = nil, _ interval: Double = 120)
      -> Bool
    {
      ReviewTiming.qualifies(
        mealCount: meals, days: days, version: "2", previous: v, lastRequest: 100000,
        now: 100000 + 86400 * interval)
    }
    XCTAssertTrue(qualifies())
    XCTAssertFalse(qualifies(4))
    XCTAssertFalse(qualifies(5, 2))
    XCTAssertFalse(qualifies(5, 3, "2", 400))
    XCTAssertFalse(qualifies(6, 4, "1", 119))
    XCTAssertTrue(qualifies(6, 4, "1", 121))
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

  func testReminders() async throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23))!
    let dates = MealReminders.schedule(from: now, calendar: calendar)
    XCTAssertEqual(dates.map(\.day), [8, 10])
    XCTAssertEqual(dates.map(\.hour), [19, 19])
    let service = MealReminders()
    service.update(enabled: true)
    service.update(enabled: true)
    try await Task.sleep(for: .seconds(2))
    let center = UNUserNotificationCenter.current()
    let pending = await center.pendingNotificationRequests()
    XCTAssertEqual(Set(pending.map(\.identifier)), ["meal.tomorrow", "meal.return"])
    XCTAssertTrue(
      pending.allSatisfy {
        $0.content.sound == nil && $0.content.interruptionLevel == .passive
          && $0.trigger?.repeats == false
      })
    service.update(enabled: false)
    try await Task.sleep(for: .milliseconds(500))
    let cleared = await center.pendingNotificationRequests()
    XCTAssertTrue(cleared.isEmpty)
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
    XCTAssertEqual(monthly.trialDuration, "1 week")
    XCTAssertEqual(yearly.savingsPercent, 44)
    XCTAssertNil(yearly.trialDuration)
    manager.presentPaywall(placement: "last-scan")
    await manager.purchase(monthly)
    XCTAssertTrue(manager.isUnlimited)
    XCTAssertFalse(manager.paywallPresented)
    XCTAssertNotNil(manager.jwsToken)
    await manager.restore()
    XCTAssertEqual(manager.alertMessage, "Your MacroScan subscription has been restored.")
    XCTAssertTrue(manager.isUnlimited)
    try session.expireSubscription(productIdentifier: monthly.id)
    try await Task.sleep(for: .seconds(3))
    await manager.refreshEntitlements()
    XCTAssertFalse(manager.isUnlimited)
    await manager.loadOffers()
    XCTAssertTrue(manager.options.allSatisfy { !$0.isTrialEligible })
    await manager.purchase(yearly)
    XCTAssertTrue(manager.isUnlimited)
    XCTAssertEqual(manager.activeProductID, yearly.id)
    let annual = try XCTUnwrap(
      session.allTransactions().last(where: { $0.productIdentifier == yearly.id }))
    try session.refundTransaction(identifier: UInt(annual.identifier))
    try await Task.sleep(for: .seconds(3))
    await manager.refreshEntitlements()
    XCTAssertFalse(manager.isUnlimited)
    session.clearTransactions()
    session.askToBuyEnabled = true
    manager.alertMessage = nil
    manager.presentPaywall(placement: "last-scan")
    await manager.purchase(monthly)
    XCTAssertFalse(manager.isUnlimited)
    XCTAssertEqual(manager.alertMessage, "Purchase is pending approval.")
    XCTAssertTrue(manager.paywallPresented)
    let pending = try XCTUnwrap(session.allTransactions().last)
    try session.approveAskToBuyTransaction(identifier: UInt(pending.identifier))
    try await Task.sleep(for: .seconds(3))
    XCTAssertTrue(manager.isUnlimited)
    XCTAssertFalse(manager.paywallPresented)
  }
}
