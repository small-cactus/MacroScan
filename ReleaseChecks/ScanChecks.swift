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


  private func bowl(_ id: String = "a", name: String = "Salmon bowl", days: Int = 0) -> MealEntry {
    let date = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
    return MealEntry(scanId: id, date: ISO8601DateFormatter().string(from: date), productName: name,
      nutrients: FoodNutrients(name: name, calories: .init(amount: 546), proteins: .init(amount: 36),
        carbohydrates: .init(amount: 59), fats: .init(amount: 19), fiber: .init(amount: 7), sodium: .init(amount: 366),
        ingredients: [.init(name: "Grilled salmon", grams: 135), .init(name: "White rice", grams: 160),
                      .init(name: "Avocado", grams: 45)], details: MealDetails(servingSize: "1 bowl (340 g)")))
  }

  func testFirstGuidedScanKeepsThreeWithoutEditing() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.hasEverScanned = false
    journal.usage = UsageCounts(day: AppDateKey.utcDayString(), scans: 2)
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan, guided: true)
    let meal = try await preview(journal)
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 3)
    journal.commitPreview(jobId: meal.scanId)
    XCTAssertEqual(journal.scanIntroduction?.gifted, true)
    XCTAssertEqual(journal.scanIntroduction?.typed, false)
    XCTAssertEqual(journal.entries.count, 1)
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 3)
    journal.enqueueMeal(ScanInput(description: "one apple"), subscription: plan)
    _ = try await preview(journal)
    XCTAssertEqual(journal.remainingFreeScans(isUnlimited: false, isPlus: false), 2)
    journal.clearJournal()
    XCTAssertNil(journal.scanIntroduction)
  }

  func testExplanationDoesNotRequireAGiftOrEdit() {
    var job = ScanJob(id: "first", label: "Lunch", status: .queued, mode: .fast)
    XCTAssertNil(ScanIntroduction(job))
    job.guided = true
    XCTAssertEqual(ScanIntroduction(job)?.gifted, false)
    job.edited = true
    job.source = .typed
    XCTAssertEqual(ScanIntroduction(job)?.typed, true)
  }

  func testGuidedReviewPersistsExactMealAndEditWithoutLogging() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.hasEverScanned = false
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan, guided: true)
    let original = try await preview(journal)
    XCTAssertTrue(journal.activePreviewJob?.job.gifted == true)
    XCTAssertEqual(journal.usage?.scans ?? 0, 0)
    XCTAssertTrue(journal.changePortion(of: original, previewID: original.scanId, scale: 0.5, label: "Half"))
    journal.chooseArtwork(for: original.scanId, selected: false)
    let edited = try XCTUnwrap(journal.activePreviewJob?.meal)
    let fresh = JournalStore()
    XCTAssertTrue(fresh.entries.isEmpty)
    XCTAssertTrue(fresh.pendingJobs.isEmpty)
    let review = try XCTUnwrap(fresh.activePreviewJob)
    XCTAssertEqual(review.meal, edited)
    XCTAssertNotNil(review.meal.decodedImage(original: true))
    XCTAssertTrue(review.job.edited && review.job.guided && review.job.gifted)
    XCTAssertNil(fresh.scanIntroduction)
    XCTAssertEqual(fresh.todayTotals, MacroTotals())
    fresh.discardPreview(jobId: review.job.id)
    XCTAssertEqual(fresh.scanIntroduction?.gifted, true)
    XCTAssertEqual(fresh.remainingFreeScans(isUnlimited: false, isPlus: false), 3)
    XCTAssertTrue(JournalStore().jobs.isEmpty)
  }

  func testInterruptedPhotoResumesWithSameIdentityAndBytes() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.enqueueMeal(ScanInput(image: photo, hint: "slow"), subscription: plan)
    try await waitUntil { journal.jobs.first?.recoveryInput?.prepared == true }
    let first = try XCTUnwrap(journal.pendingJobs.first)
    let fresh = JournalStore()
    let copy = try XCTUnwrap(fresh.pendingJobs.first)
    XCTAssertEqual(first.requestID, copy.requestID)
    XCTAssertEqual(first.recoveryInput?.base64JPEG, copy.recoveryInput?.base64JPEG)
    journal.cancelAllJobs()
    fresh.resumePendingMeals(subscription: plan)
    fresh.resumePendingMeals(subscription: plan)
    let restored = try await preview(fresh)
    XCTAssertEqual(restored.scanId, first.id)
    XCTAssertEqual(restored.imageUri, first.recoveryInput?.base64JPEG)
    XCTAssertTrue(fresh.entries.isEmpty)
    fresh.commitPreview(jobId: first.id)
    fresh.commitPreview(jobId: first.id)
    let saved = JournalStore()
    XCTAssertTrue(saved.jobs.isEmpty)
    XCTAssertEqual(saved.entries.map(\.scanId), [first.id])
    saved.clearJournal()
  }

  func testTypedPastTenseWaitsAndClarificationSurvivesRelaunch() async throws {
    let (journal, plan, _) = try setupJournal()
    journal.enqueueMeal(ScanInput(description: "eaten"), subscription: plan)
    let typed = try await preview(journal)
    XCTAssertTrue(typed.isTyped)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.discardPreview(jobId: typed.scanId)
    journal.enqueueMeal(ScanInput(description: "Mystery dish"), subscription: plan, guided: true)
    try await waitUntil { journal.pendingQuestion != nil }
    let fresh = JournalStore()
    let question = try XCTUnwrap(fresh.pendingQuestion)
    XCTAssertEqual(question.followUp?.description, "Mystery dish")
    fresh.answerQuestion(question.id, answer: "salmon", subscription: plan)
    let meal = try await preview(fresh)
    XCTAssertTrue(meal.isTyped)
    XCTAssertTrue(fresh.activePreviewJob?.job.guided == true)
    let trace = DebugCaptureStore.shared.calculations(for: meal.scanId)
    XCTAssertTrue(trace.contains { $0.name.hasPrefix("attempt_") && String(decoding: $0.data, as: UTF8.self).contains("Mystery dish") })
    XCTAssertTrue(DebugCaptureStore.shared.calculations(for: question.id).isEmpty)
    fresh.setAnalysisEnabled(false)
    XCTAssertTrue(JournalStore().jobs.isEmpty)
    fresh.setAnalysisEnabled(true)
  }

  func testBackgroundProtectsAnUnfinishedMealEvenWithInstantLoggingEnabled() async throws {
    let (journal, plan, photo) = try setupJournal()
    journal.setPreviewBeforeLogging(false)
    defer { journal.setPreviewBeforeLogging(true) }
    journal.enqueueMeal(ScanInput(image: photo, hint: "slow", preview: false), subscription: plan)
    journal.enteredBackground()
    let pending = try await preview(journal)
    journal.resumePendingMeals(subscription: plan)
    XCTAssertTrue(journal.entries.isEmpty)
    XCTAssertEqual(journal.activePreviewJob?.job.id, pending.scanId)
    journal.discardPreview(jobId: pending.scanId)
    XCTAssertTrue(JournalStore().jobs.isEmpty)
  }

  func testMultipleReviewsKeepTheirOrderAndDiscardDoesNotResurrectTheFirst() async throws {
    let (journal, plan, _) = try setupJournal()
    journal.enqueueMeal(ScanInput(description: "salmon"), subscription: plan)
    let original = try await preview(journal)
    journal.enqueueMeal(ScanInput(description: "eggs"), subscription: plan)
    _ = try await preview(journal)
    let ids = journal.jobs.map(\.id)
    XCTAssertEqual(ids.count, 2)
    XCTAssertEqual(ids.first, original.scanId)
    let restored = JournalStore()
    XCTAssertEqual(restored.jobs.map(\.id), ids)
    restored.discardPreview(jobId: original.scanId)
    XCTAssertEqual(JournalStore().activePreviewJob?.job.id, ids.last)
    restored.cancelAllJobs()
    XCTAssertTrue(JournalStore().jobs.isEmpty)
  }

  func testRecentRepeatSurvivesJournalDateRounding() throws {
    let now = Date(timeIntervalSince1970: 1_760_083_199.9998)
    var meal = bowl()
    meal.nutrients.ingredients?[1].name = "пюре"
    for date in [ISO8601DateFormatter().string(from: now), MealEntry.isoString(from: now)] {
      meal.date = date
      XCTAssertEqual(MealIntent.resolve("ще одну порцію пюре", entries: [meal], now: now).match?.grams, 160)
      XCTAssertEqual(MealIntent.resolve("I had seconds", entries: [meal], now: now).match?.sourceID, meal.scanId)
    }
    for date in ["invalid", MealEntry.isoString(from: now.addingTimeInterval(1)),
                 MealEntry.isoString(from: now.addingTimeInterval(-21_601))] {
      meal.date = date
      XCTAssertTrue(MealIntent.resolve("ще одну порцію пюре", entries: [meal], now: now).needsAnswer)
      XCTAssertTrue(MealIntent.resolve("I had seconds", entries: [meal], now: now).needsAnswer)
    }
  }

  func testRepeatIntentUsesTheNamedSideOrTheWholeDish() throws {
    let entry = bowl()
    for (phrase, grams) in [("I got one more servicing of rice",160), ("Another serving of rice",160),
                             ("I had one more helping of the rice.",160), ("one more rice",160),
                             ("I got another bowl of rice",160), ("Add another half portion of rice",80),
                             ("add two more servings of the rice",320), ("extra serving of rice",160),
                             ("ANOTHER SERVING OF WHITE RICE!",160), ("another serving of rice to my meal",160),
                             ("I had an extra serving of white rice",160), ("I had a second helping of rice",160),
                             ("I got some more rice",160), ("another side of rice",160), ("more of the rice",160)] {
      let match = try XCTUnwrap(MealIntent.resolve(phrase, entries: [entry]).match, phrase)
      XCTAssertEqual(match.name, "White rice", phrase)
      XCTAssertEqual(match.grams, Double(grams), phrase)
      XCTAssertNil(match.known)
      XCTAssertEqual(MealIntent.resolve(phrase, entries: [], editing: entry).match, match, phrase)
    }
    for text in ["Same as last time", "I had seconds", "Another salmon bowl", "Same salmon bowl again"] {
      let m = try XCTUnwrap(MealIntent.resolve(text, entries: [entry]).match, text)
      XCTAssertNil(m.index, text)
      XCTAssertEqual(m.known?.calories?.amount, 546, text)
    }
    let old = bowl("old", days: -1)
    XCTAssertEqual(MealIntent.resolve("same as yesterday", entries: [entry,old]).match?.sourceID, "old")
    XCTAssertTrue(MealIntent.resolve("another rice", entries: [old]).needsAnswer)
    XCTAssertEqual(MealIntent.resolve("same rice as yesterday", entries: [entry,old]).match?.sourceID, "old")
    XCTAssertEqual(MealIntent.resolve("my usual", entries: [entry, bowl("b"), bowl("c")]).match?.sourceID, "a")
    XCTAssertTrue(MealIntent.resolve("my usual", entries: [entry]).needsAnswer)
    let scale = entry.portioned(scale: 0.5, label: "Half")
    XCTAssertEqual(MealIntent.resolve("one more serving of rice", entries: [scale]).match?.grams, 80)
    var batch = entry
    batch.nutrients.details?.batch = .init(count: 4, labels: [])
    XCTAssertEqual(MealIntent.resolve("another serving of rice", entries: [batch]).match?.grams, 40)
    XCTAssertEqual(MealIntent.resolve("one more serving", entries: [batch]).match?.known?.calories?.amount, 136.5)
    var tacos = bowl("t", name: "Fish tacos")
    tacos.nutrients.details?.servingSize = "3 tacos (340 g)"
    XCTAssertEqual(MealIntent.resolve("another taco", entries: [tacos]).match?.known?.calories?.amount, 182)
  }

  func testConversationalRequestsKeepTheSavedServing() throws {
    let meal = bowl()
    for (input, grams) in [("I went back for a second helping of rice", 160),
                           ("I ended up having another serving of rice", 160),
                           ("Could you please log one more serving of rice for me?", 160),
                           ("Can you add the same portion of rice as before?", 160),
                           ("I actually got another 2 servings of white rice", 320),
                           ("I just went back for three more portions of rice", 480),
                           ("I also had another half portion of rice", 80)] {
      let side = try XCTUnwrap(MealIntent.resolve(input, entries: [meal]).match, input)
      XCTAssertEqual(side.name, "White rice", input)
      XCTAssertEqual(side.grams, Double(grams), input)
      XCTAssertFalse(side.removing, input)
      XCTAssertEqual(MealIntent.resolve(input, entries: [], editing: meal).match, side, input)
    }
    for input in ["I had half a serving of that rice", "half as much rice as last time"] {
      XCTAssertEqual(MealIntent.resolve(input, entries: [meal]).match?.grams, 80, input)
      // In the editor the same words may mean a reduction, never an extra serving.
      XCTAssertNotEqual(MealIntent.resolve(input, entries: [], editing: meal).match?.removing, false, input)
    }
  }

  func testConversationalRequestsLeaveOtherQuantitiesAndDinersAlone() {
    let meal = bowl()
    for input in ["Can you log another serving of rice and a coffee?",
                  "I went back for another 2 cups of rice", "I had half a cup of that rice",
                  "I ended up getting a smaller serving of rice", "I did not have another serving of rice",
                  "My friend went back for another serving of rice", "I ordered another serving of rice for my friend",
                  "I got another 2 servings of rice to share", "Could you add another serving of rice without oil?"] {
      XCTAssertNil(MealIntent.resolve(input, entries: [meal]).match, input)
      XCTAssertNil(MealIntent.resolve(input, entries: [], editing: meal).match, input)
    }
    for input in ["again", "a little more", "that thing", "the one from before", "what I usually eat"] {
      XCTAssertTrue(MealIntent.resolve(input, entries: [meal]).needsAnswer, input)
    }
    XCTAssertTrue(MealIntent.resolve("I went back for another serving of rice",
                                     entries: [bowl("stale", days: -1)]).needsAnswer)
  }

  func testLatestAndUsualUseDifferentEvidence() throws {
    let a = bowl("recent", name: "Salmon bowl")
    let b = bowl("usual", name: "Salmon bowl").portioned(scale: 0.5, label: "Half")
    let c = bowl("third", name: "Salmon bowl").portioned(scale: 0.5, label: "Half")
    let history = [a, b, c]
    XCTAssertEqual(MealIntent.resolve("my usual salmon bowl", entries: history).match?.grams, 170)
    XCTAssertEqual(MealIntent.resolve("my usual rice", entries: history).match?.grams, 80)
    XCTAssertEqual(MealIntent.resolve("one more serving of rice", entries: history).match?.grams, 160)
    XCTAssertEqual(MealIntent.resolve("same salmon bowl as last time", entries: history).match?.grams, 340)
    XCTAssertTrue(MealIntent.resolve("my usual rice", entries: [a]).needsAnswer)
    let mixed = [a, bowl("other",name: "Lunch tray"), bowl("later",name: "Pasta")]
    XCTAssertTrue(MealIntent.resolve("my usual", entries: mixed).needsAnswer)
    XCTAssertTrue(CookingHabit.signals(in: "I never use oil except when I fry eggs").isEmpty)
    XCTAssertTrue(CookingHabit.signals(in: "I sometimes cook without oil").isEmpty)
    XCTAssertNil(CookingHabit.standalone("I don't use oil in this curry"))
    XCTAssertNil(CookingHabit.standalone("I never use olive oil"))
    XCTAssertTrue(CookingHabit.signals(in: "I never use oil when I make eggs").isEmpty)
    XCTAssertTrue(CookingHabit.standalone("Forget my no oil rule")?.first?.revoked == true)
    XCTAssertEqual(CookingHabit.standalone("When I cook I never use oil")?.first?.habit, .noOil)
  }

  func testLocalMatchesDuringTypingWithLongHistory() {
    var history = (0..<40).map { index in
      var entry = bowl(String(index))
      entry.nutrients.ingredients = (0..<10).map { MealIngredient(name: "Vegetable side "+String($0), grams: 90) }
      return entry
    }
    history[39] = bowl("target")
    let text = "I got one more servicing of rice"
    var times: [Double] = []
    for _ in 1...3 {
      for n in 1...text.count {
        let started = CFAbsoluteTimeGetCurrent()
        let intent = MealIntent.resolve(String(text.prefix(n)), entries: history)
        times.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
        if n == text.count { XCTAssertEqual(intent.match?.grams, 160) }
      }
    }
    times.sort()
    print(String(format: "Local meal intent, 40 entries, 96 keys. Median %.2f ms, p95 %.2f ms",
                 times[times.count / 2], times[times.count * 95 / 100]))
  }

  func testUnknownSliceDoesNotRepeatAPizzaAndOneExtraNuggetIsOnePiece() throws {
    var pizza = bowl("pizza", name: "Pizza")
    pizza.nutrients.details?.servingSize = "1 pizza (340 g)"
    XCTAssertNil(MealIntent.resolve("another slice of pizza", entries: [pizza]).match)
    pizza.nutrients.details?.servingSize = "4 slices (340 g)"
    XCTAssertEqual(MealIntent.resolve("another slice of pizza", entries: [pizza]).match?.grams, 85)
    var pack = bowl("pack", name: "Chicken nuggets")
    pack.nutrients.ingredients = [.init(name: "Chicken nuggets", grams: 108)]
    pack.nutrients.details?.servingSize = "6 nuggets (108 g)"
    for (phrase, grams) in [("another serving of chicken nuggets", 108), ("another serving", 108),
                            ("one more chicken nugget", 18), ("another nugget", 18),
                            ("another 2 ounces of chicken nuggets", 0), ("same chicken nuggets again", 108)] {
      XCTAssertEqual(MealIntent.resolve(phrase, entries: [pack]).match?.grams ?? 0, Double(grams), phrase)
    }
    var combo = bowl("combo", name: "Lunch combo")
    combo.nutrients.ingredients?[0] = .init(name: "Chicken nuggets", description: "6 pieces", grams: 108)
    let part = try XCTUnwrap(MealIntent.resolve("two more nuggets", entries: [combo]).match)
    XCTAssertEqual(part.grams, 36)
    XCTAssertEqual(MealIntent.resolve("another serving of nuggets", entries: [combo]).match?.grams, 108)
    let extra = FoodNutrients(name: "Chicken nuggets", calories: .init(amount: 92),
                             proteins: .init(amount: 6), carbohydrates: .init(amount: 4), fats: .init(amount: 6),
                             ingredients: [.init(name: "Chicken nuggets", grams: 36)])
    combo.nutrients = try XCTUnwrap(combo.nutrients.adding(extra, reference: part))
    XCTAssertEqual(combo.nutrients.ingredients?.first?.grams, 144)
    let next = try XCTUnwrap(MealIntent.resolve("another nugget", entries: [combo]).match)
    XCTAssertEqual(next.grams, 18)
    XCTAssertEqual(next.known?.calories?.amount, 46)
    XCTAssertEqual(MealIntent.resolve("another serving of nuggets", entries: [combo]).match?.grams, 108)
  }

  func testUnexpectedWholeMealNeverPassesForAnExtraServing() async throws {
    let (journal, plan, _) = try setupJournal()
    var plate = bowl()
    plate.nutrients.ingredients?[1].grams = 122
    journal.entries = [plate]
    journal.enqueueMeal(ScanInput(hint: "another serving of rice"), subscription: plan, replacesId: plate.scanId)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertEqual(journal.firstFailedJob?.code, "analysis_failed")
    XCTAssertEqual(journal.entries, [plate])
    XCTAssertNil(journal.activePreviewJob)
    journal.cancelAllJobs()
  }

  func testUnderspecifiedFoodAndCorrectionsStayUncommitted() {
    var plate = bowl()
    plate.nutrients.ingredients?.append(MealIngredient(name: "Brown rice", grams: 75))
    guard case let .clarify(items) = MealIntent.resolve("one more serving of rice", entries: [plate]) else {
      return XCTFail("Conflicting sides must ask")
    }
    XCTAssertEqual(items.map(\.grams), [160,75])
    for text in ["one more", "it", "that", "my usual", "same as last time", "food", "i ate", "42"] {
      XCTAssertTrue(MealIntent.resolve(text, entries: []).needsAnswer, text)
    }
    XCTAssertTrue(MealIntent.resolve("one more", entries: [plate]).needsAnswer)
    XCTAssertTrue(MealIntent.resolve("fix it", entries: [], editing: plate).needsAnswer)
    XCTAssertEqual(MealIntent.resolve("one more serving of rice", entries: []), .estimate)
    for input in ["rice", "I only ate the rice","add 120g rice","one more cup of rice",
                  "another rice and avocado","another bowl with no rice","no oil today",
                  "I had two eggs", "another taco without sauce", "another 200 g of salmon"] {
      XCTAssertEqual(MealIntent.resolve(input, entries: [plate]), .estimate, input)
    }
    for label in ["Rice noodles","Rice cakes","Rice milk","Cauliflower rice","Rice pudding","Rice flour",
                  "Rice and beans","Chicken over rice","Rice & chicken","Rice with curry", "Rice bowl"] {
      plate.nutrients.ingredients = [.init(name: label, grams: 150)]
      plate.productName = label
      XCTAssertNil(MealIntent.resolve("one more serving of rice", entries: [plate]).match, label)
    }
    for (label, phrase) in [("Orange juice", "another orange"), ("Coffee cake", "more coffee"),
                            ("Peanut butter", "another peanut"), ("Salmon with potato", "more salmon")] {
      plate.nutrients.ingredients = [.init(name: label, grams: 150)]
      plate.productName = label
      XCTAssertNil(MealIntent.resolve(phrase, entries: [plate]).match, label)
    }
    var unknown = bowl()
    unknown.nutrients.ingredients?[1].grams = nil
    XCTAssertNil(MealIntent.resolve("one more serving of rice", entries: [unknown]).match)
    XCTAssertNil(MealIntent.resolve("one more serving of rice", entries: [plate], editing: unknown).match)
  }

  func testFirstRepeatCanUseAnExactIngredientWithNoSecondEstimate() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    let description = "160 g rice white long grain cooked, 70 g avocado raw all"
    journal.enqueueMeal(ScanInput(description: description, preview: false), subscription: plan)
    try await waitUntil { journal.pendingJobs.isEmpty }
    let meal = try XCTUnwrap(journal.entries.first)
    let saved = try JSONDecoder().decode(MealEntry.self, from: JSONEncoder().encode(meal))
    journal.entries = [saved]
    let text = "I got one more serving of rice"
    let extra = try XCTUnwrap(MealIntent.resolve(text, entries: [saved]).match)
    XCTAssertEqual(extra.grams, 160)
    XCTAssertEqual(extra.known?.calories?.amount, 208)
    XCTAssertEqual(extra.known?.ingredients?.count, 1)
    XCTAssertTrue(extra.matches(saved))
    let half = try XCTUnwrap(MealIntent.resolve("I shared the rice with my partner",
                                                entries: [], editing: saved).match)
    XCTAssertEqual(half.known?.calories?.amount, 104)
    XCTAssertTrue(half.removing)
    journal.enqueueMeal(ScanInput(description: text, preview: false), subscription: plan)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertNil(journal.firstFailedJob)
    XCTAssertEqual(journal.entries.count, 2)
    XCTAssertEqual(journal.entries.first?.calories, 208)
    XCTAssertEqual(journal.entries.last?.calories, meal.calories)
  }

  func testPortionedSidesKeepTheirNutritionAfterRelaunchAndReediting() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    let description = "160 g rice white long grain cooked, 70 g avocado raw all"
    journal.enqueueMeal(ScanInput(description: description, preview: false), subscription: plan)
    try await waitUntil { journal.pendingJobs.isEmpty }
    let meal = try XCTUnwrap(journal.entries.first)
    let request = "I got one more servicing of rice"
    var last = meal
    for scale in [0.25, 0.75, 0.5] {
      let part = last.portioned(scale: scale, label: "Smaller portion")
      let restored = try JSONDecoder().decode(MealEntry.self, from: JSONEncoder().encode(part))
      let next = try XCTUnwrap(MealIntent.resolve(request, entries: [restored]).match)
      XCTAssertEqual(next.grams, 160 * scale)
      XCTAssertEqual(next.known?.calories?.amount, 208 * scale)
      XCTAssertEqual(next.known?.ingredients?.first?.grams, 160 * scale)
      XCTAssertNil(CalorieDraft.Component(next))
      XCTAssertTrue(next.matches(restored))
      XCTAssertFalse(next.matches(last))
      let split = try XCTUnwrap(MealIntent.resolve("I split the rice with a friend", entries: [], editing: restored).match)
      XCTAssertEqual(split.grams, 80 * scale)
      XCTAssertEqual(split.known?.calories?.amount, 104 * scale)
      let reduced = try XCTUnwrap(restored.nutrients.adding(try XCTUnwrap(split.known), reference: split))
      XCTAssertEqual(reduced.ingredients?.first?.grams, 80 * scale)
      XCTAssertEqual(reduced.ingredients?.last?.grams, 70 * scale)
      for changed in ["name", "mass"] {
        var stale = restored
        if changed == "name" { stale.nutrients.ingredients?[0].name = "Fried rice" }
        else { stale.nutrients.ingredients?[0].grams = 155 }
        XCTAssertNil(MealReference.side(stale, index: 0)?.known)
        XCTAssertFalse(next.matches(stale))
      }
      last = restored
    }
    journal.entries = [last]
    journal.enqueueMeal(ScanInput(description: request, preview: false), subscription: plan)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertNil(journal.firstFailedJob)
    XCTAssertEqual(journal.entries.first?.calories, 104)
    XCTAssertEqual(journal.entries.last?.calories, last.calories)
  }

  func testPartsOfCompoundNamesAreNotIndependentPortions() throws {
    for (combined, requested) in [
      ("Whole milk yogurt", "milk"), ("Avocado toast", "avocado"),
      ("Black bean soup", "black beans"), ("Turkey sandwich", "turkey"),
      ("Orange juice", "orange"), ("Chicken salad", "chicken"),
      ("Rice noodles", "rice"), ("Peanut butter", "peanut"),
      ("Banana bread", "banana"), ("Salmon bowl", "salmon"),
      ("Chicken fried rice", "chicken"), ("Mango parfait", "mango"),
      ("Beef lasagna", "beef"), ("Blue cheese dressing", "blue cheese"),
      ("Peanut butter", "butter"), ("Apple butter", "butter"), ("Butter chicken", "butter"),
      ("Butter lettuce", "butter"), ("Potato chips", "potatoes"), ("Milk chocolate", "milk"),
      ("Chicken on rice", "rice"), ("Salmon in chili oil", "oil"), ("Egg rolls", "eggs"),
      ("Onion powder", "onion"), ("Sweet potato fries", "potato"), ("Rice vinegar", "rice")
    ] {
      var entry = bowl(name: combined)
      entry.nutrients.ingredients = [.init(name: combined, grams: 187), .init(name: "Grapes", grams: 114)]
      XCTAssertNil(MealIntent.resolve("another serving of " + requested, entries: [entry]).match, combined)
      XCTAssertNil(MealIntent.resolve("I left out the " + requested, entries: [], editing: entry).match, combined)
      XCTAssertEqual(MealIntent.resolve("another serving of " + combined, entries: [entry]).match?.known?.calories?.amount, 546, combined)
    }
    var meal = bowl(name: "Breakfast")
    meal.nutrients.ingredients = [.init(name: "Whole milk yogurt", grams: 115),
                                  .init(name: "Peaches", grams: 48)]
    XCTAssertEqual(MealIntent.resolve("I got another serving of the yogurt", entries: [meal]).match?.grams, 115)
    XCTAssertEqual(MealIntent.resolve("one more serving of peach", entries: [meal]).match?.grams, 48)
  }

  func testNamedSideInflectionsAndSeparateButters() throws {
    var meal = bowl(name: "Toast and fruit")
    meal.nutrients.ingredients = [.init(name: "Crunchy peanut butter", grams: 35),
                                  .init(name: "Melted unsalted butter", grams: 8),
                                  .init(name: "Tomato", grams: 77)]
    XCTAssertEqual(MealIntent.resolve("No butter", entries: [], editing: meal).match?.grams, 8)
    XCTAssertEqual(MealIntent.resolve("I shared the peanut butter with a friend", entries: [], editing: meal).match?.grams, 17.5)
    XCTAssertEqual(MealIntent.resolve("I got one more servicing of tomatoes", entries: [meal]).match?.grams, 77)
    meal.nutrients.ingredients?.remove(at: 1)
    XCTAssertNil(MealIntent.resolve("No butter", entries: [], editing: meal).match)
    for (label, request) in [("Grape tomatoes","tomato"), ("Baked potato","potatoes"),
                             ("Mangoes","mango"), ("Basil leaves","leaf"), ("Cherries","cherry"),
                             ("Small loaves","loaf"), ("French fries","fries"), ("Chickpea patties","patty")] {
      meal.nutrients.ingredients = [.init(name: label, grams: 110), .init(name: "Beans", grams: 50)]
      XCTAssertEqual(MealIntent.resolve("Another serving of " + request, entries: [meal]).match?.grams, 110, label)
      XCTAssertEqual(MealIntent.resolve("I had half the " + request, entries: [], editing: meal).match?.grams, 55, label)
    }
  }

  func testSingleSideReductionsRequireAnExplicitUnambiguousCorrection() throws {
    let original = bowl()
    for (hint, grams) in [("Half the rice",80), ("I split the rice evenly with a friend",80),
                          ("I shared my white rice with my sister",80),("I ate a quarter of the rice",120),
                          ("I left a quarter of my rice behind",40),("I had 75% of the rice",40),
                          ("I skipped the rice",160),("Everything except the rice",160),("No rice",160)] {
      let ref = try XCTUnwrap(MealIntent.resolve(hint, entries: [], editing: original).match, hint)
      XCTAssertTrue(ref.removing)
      XCTAssertTrue(ref.matches(original))
      XCTAssertEqual(ref.grams, Double(grams))
      XCTAssertFalse(ref.matches(original.portioned(scale: 0.5, label: "Half")))
      XCTAssertNil(MealIntent.resolve(hint, entries: [original]).match)
    }
    for hint in ["I only ate the rice","I only ate half the rice","No rice, add avocado",
                 "I left half the rice and some salmon", "I had 25 rice", "I shared my dinner with a friend",
                 "Half the bowl", "Half the rice with soy sauce", "No salt", "No dressing", "Everything but the rice and avocado"] {
      XCTAssertNil(MealIntent.resolve(hint, entries: [], editing: original).match, hint)
    }
    var ambiguous = original
    ambiguous.nutrients.ingredients?.append(.init(name: "Brown rice", grams: 70))
    XCTAssertTrue(MealIntent.resolve("No rice", entries: [], editing: ambiguous).needsAnswer)
    ambiguous.nutrients.ingredients = [.init(name: "White rice", grams: 70)]
    XCTAssertNil(MealIntent.resolve("No rice", entries: [], editing: ambiguous).match)
    for hint in ["Another whole serving of the rice, keep everything else the same",
                 "Please add another portion of rice, same size"] {
      let ref = try XCTUnwrap(MealIntent.resolve(hint, entries: [], editing: original).match, hint)
      XCTAssertFalse(ref.removing)
      XCTAssertEqual(ref.grams, 160)
    }
  }

  func testSplitSideCannotIntroduceOtherFoodsOrModifyThePhoto() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    var fruit = bowl("fruit",name:"Apple & grapes",days:-1)
    fruit.imageUri = photo.jpegData(compressionQuality: 0.5)?.base64EncodedString()
    fruit.nutrients = FoodNutrients(name:"Apple & grapes",calories:.init(amount:152),
      proteins:.init(amount:2),carbohydrates:.init(amount:40),fats:.init(amount:1),
      ingredients:[.init(name:"Apple",grams:142),.init(name:"Grapes",grams:96),
                   .init(name:"Cherry tomatoes",grams:56),.init(name:"Spinach",grams:8)])
    journal.entries = [fruit]
    let message = "I split the grapes evenly with a friend"
    let match = try XCTUnwrap(MealIntent.resolve(message, entries: [], editing: fruit).match)
    let draft = CalorieDraft(note: message,scale: 1,selected: [],suggestions: [],component:.init(match))
    let prediction = await MacroScanAPI.shared.editPreview(meal: fruit, draft: draft,
      image: fruit.imageUri, requiresApple: false)
    XCTAssertEqual(prediction,119)
    journal.enqueueMeal(fruit.correctionInput(hint: message,preview: false),subscription:plan,replacesId:fruit.scanId)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertNil(journal.firstFailedJob?.message)
    let updated = try XCTUnwrap(journal.entries.first)
    XCTAssertEqual(journal.entries.count,1)
    XCTAssertEqual(updated.date,fruit.date)
    XCTAssertEqual(updated.imageUri,fruit.imageUri)
    XCTAssertEqual(updated.calories,119)
    XCTAssertEqual(updated.nutrients.ingredients?.map(\.name), fruit.nutrients.ingredients?.map(\.name))
    XCTAssertEqual(updated.nutrients.ingredients?.map(\.grams),[142,48,56,8])
    let next = try XCTUnwrap(MealIntent.resolve("Another serving of grapes", entries: [], editing: updated).match)
    XCTAssertEqual(next.grams,48)
    XCTAssertEqual(next.known?.calories?.amount,33)
    let restored = try XCTUnwrap(updated.nutrients.adding(try XCTUnwrap(next.known),reference: next))
    XCTAssertEqual(restored.ingredients?.map(\.grams),[142,96,56,8])
    XCTAssertEqual(restored.calories?.amount,152)
  }

  func testRemoveAnIngredientLeavesOtherAmountsAndDailyTotalIntact() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    var plate = bowl("eggs",name:"Scrambled eggs & Brussels sprouts")
    plate.nutrients.name = plate.productName
    plate.nutrients.calories?.amount = 604
    plate.nutrients.ingredients = [.init(name:"Scrambled eggs",grams:134),
      .init(name:"Brussels sprouts",grams:93.5), .init(name:"Hash browns",grams:73),
      .init(name:"Bacon",grams:22), .init(name:"Olive oil",grams:0.9)]
    let earlier = bowl("earlier",days:-1)
    journal.entries = [plate,earlier]
    journal.enqueueMeal(plate.correctionInput(hint:"Everything but the scrambled eggs",preview:false),
                        subscription:plan,replacesId:plate.scanId)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertNil(journal.firstFailedJob?.message)
    let updated = try XCTUnwrap(journal.entries.first)
    XCTAssertEqual(journal.entries.count,2)
    XCTAssertEqual(journal.entries.last, earlier)
    XCTAssertEqual(updated.date,plate.date)
    XCTAssertFalse(updated.productName.localizedCaseInsensitiveContains("egg"))
    XCTAssertEqual(updated.calories,404)
    XCTAssertEqual(updated.nutrients.ingredients?.map(\.grams), [93.5,73,22,0.9])
    let oil = try XCTUnwrap(MealIntent.resolve("no oil",entries:[],editing:updated).match)
    XCTAssertTrue(oil.removing)
    XCTAssertEqual(oil.grams,0.9)
  }

  func testCookingHabitsStayWithTheSpeakerAndSpecificMeal() throws {
    let instructions: [(String, [CookingHabit])] = [
      ("I never cook with oil or butter", [.noOil, .noButter]),
      ("I don't use butter or oil", [.noOil, .noButter]),
      ("Please remember that I never use cooking oil", [.noOil]),
      ("We cook without any oil", [.noOil]),
      ("I stopped cooking with oil", [.noOil]),
      ("I eat my salad without dressing", [.noDressing]),
      ("I only drink black coffee", [.blackCoffee]),
      ("I take my morning coffee black", [.blackCoffee]),
      ("I usually take my coffee with a splash of almond milk", [.almondMilk]),
      ("I've switched to oat milk in my coffee", [.oatMilk]),
      ("I use soy milk in my coffee", [.soyMilk])
    ]
    for (text, habits) in instructions {
      let rules = try XCTUnwrap(CookingHabit.standalone(text), text)
      XCTAssertEqual(Set(rules.map(\.habit)), Set(habits), text)
      XCTAssertTrue(rules.allSatisfy { $0.recurring && !$0.revoked }, text)
    }
    for text in ["I never take my coffee black", "I don't drink black coffee", "I can't have black coffee",
                 "I no longer drink my coffee black", "It wasn't a black coffee", "Coffee and cereal with whole milk",
                 "I never use oat milk in my coffee", "I take coffee with oat milk or soy milk",
                 "My wife's black coffee", "Her usual latte with soy milk", "We ordered a latte with oat milk",
                 "I didn't say no butter", "I don't cook without oil", "I always use oil in salads",
                 "I never use oil when I cook eggs", "We never use oil for pancakes", "I never use olive oil"] {
      XCTAssertTrue(CookingHabit.signals(in: text).isEmpty, text)
      XCTAssertNil(CookingHabit.standalone(text), text)
    }

    let singleMeal = CookingHabit.signals(in: "I had black coffee and oatmeal made with oat milk")
    XCTAssertEqual(singleMeal.map(\.habit), [.blackCoffee])
    XCTAssertFalse(try XCTUnwrap(singleMeal.first).recurring)
    XCTAssertNil(CookingHabit.standalone("I never use oil, had eggs and toast"))
    XCTAssertEqual(CookingHabit.signals(in: "I never use oil, had eggs and toast").first?.habit, .noOil)
  }

  func testCookingInstructionsPreserveUnrelatedPreferencesAndDoNotLogFood() async throws {
    let (journal, plan, _) = try setupJournal()
    journal.enqueueMeal(ScanInput(description: "I don't cook with oil or butter"), subscription: plan)
    XCTAssertEqual(journal.homeDefaults, ["noButter", "noOil"])
    journal.enqueueMeal(ScanInput(description: "I take my coffee with oat milk"), subscription: plan)
    XCTAssertEqual(journal.homeDefaults, ["noButter", "noOil", "oatMilk"])
    journal.enqueueMeal(ScanInput(description: "Forget my no butter rule"), subscription: plan)
    XCTAssertEqual(journal.homeDefaults, ["noOil", "oatMilk"])
    journal.enqueueMeal(ScanInput(description: "I always drink black coffee"), subscription: plan)
    XCTAssertEqual(journal.homeDefaults, ["blackCoffee", "noOil"])
    XCTAssertTrue(journal.jobs.isEmpty && journal.entries.isEmpty)
    XCTAssertNil(journal.usage)
    journal.clearJournal()
    XCTAssertTrue(journal.homeDefaults.isEmpty)
  }

  func testRememberCookingOnlyFromRepeatedOrExplicitStatements() async throws {
    let (journal, plan, _) = try setupJournal()
    for text in ["I never cook with oil", "I don't use oil", "I cook without oil", "I never add oil at home"] {
      XCTAssertEqual(CookingHabit.standalone(text)?.first?.habit, .noOil, text)
    }
    for text in ["Eggs with no oil", "No oil today", "I ordered fries without oil", "No oil on the rice this time",
                 "I usually eat breakfast", "I had coffee today", "No oil, two eggs and toast"] {
      XCTAssertNil(CookingHabit.standalone(text), text)
    }
    let neg = CookingHabit.signals(in: "Homemade egg fried rice, no oil")
    XCTAssertEqual(neg.first?.recurring, false)
    var a = bowl()
    a.preparation = neg
    journal.entries = [a, bowl("b"), bowl("c")]
    XCTAssertTrue(journal.homeDefaults.isEmpty)
    journal.repeatMeal(a)
    XCTAssertNil(journal.entries.first(where: { !["a","b","c"].contains($0.scanId) })?.preparation)
    XCTAssertTrue(journal.homeDefaults.isEmpty)
    journal.entries = (0..<3).map { i in var x = bowl(String(i)); x.preparation = neg; return x }
    XCTAssertEqual(journal.homeDefaults, ["noOil"])
    journal.removeMeal(journal.entries[1])
    XCTAssertTrue(journal.homeDefaults.isEmpty)
    journal.clearJournal()
    journal.enqueueMeal(ScanInput(description: "I never cook with oil"), subscription: plan)
    XCTAssertEqual(journal.homeDefaults, ["noOil"])
    XCTAssertTrue(journal.jobs.isEmpty)
    XCTAssertNil(journal.usage)
    journal.enqueueMeal(ScanInput(description: "check home defaults"), subscription: plan)
    let meal = try await preview(journal)
    journal.discardPreview(jobId: meal.scanId)
    XCTAssertTrue(journal.entries.isEmpty)
    XCTAssertEqual(journal.homeDefaults, ["noOil"])
    journal.enqueueMeal(ScanInput(description: "I use oil now"), subscription: plan)
    XCTAssertTrue(journal.homeDefaults.isEmpty)
    XCTAssertTrue(journal.jobs.isEmpty)
    journal.remember(CookingHabit.signals(in: "I always drink my coffee black"))
    XCTAssertEqual(journal.homeDefaults, ["blackCoffee"])
    journal.remember(CookingHabit.signals(in: "I always use oat milk in my coffee"))
    XCTAssertEqual(journal.homeDefaults, ["oatMilk"])
    journal.clearJournal()
    XCTAssertTrue(journal.homeDefaults.isEmpty)
  }

  func testEditThenRepeatAComponentKeepsItsUnitAcrossPersistence() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    let first = try await preview(journal)
    journal.commitPreview(jobId: first.scanId)
    let loggedDate = try XCTUnwrap(journal.entries.first?.date)
    let text = "I got one more servicing of rice"
    let rice = try XCTUnwrap(MealIntent.resolve(text, entries: journal.entries).match)
    let draft = CalorieDraft(note: text, scale: 1, selected: [], suggestions: [], component: CalorieDraft.Component(rice))
    let prediction = await MacroScanAPI.shared.editPreview(meal: first, draft: draft, image: first.imageUri,
      requiresApple: false)
    XCTAssertEqual(prediction, 754)
    for factor in [1,2] {
      let old = try XCTUnwrap(journal.entries.first)
      journal.enqueueMeal(old.correctionInput(hint: text, preview: false), subscription: plan, replacesId: old.scanId)
      try await waitUntil { journal.pendingJobs.isEmpty }
      XCTAssertNil(journal.firstFailedJob?.message)
      let edit = try XCTUnwrap(journal.entries.first)
      XCTAssertEqual(journal.entries.count, 1)
      XCTAssertEqual(edit.date, loggedDate)
      XCTAssertEqual(edit.imageUri, first.imageUri)
      XCTAssertEqual(edit.calories, 546 + factor * 208)
      XCTAssertEqual(edit.nutrients.ingredients?.map(\.grams), [135,Double((factor + 1) * 160),45])
      XCTAssertNil(edit.nutrients.details?.summary)
      let copy = try JSONDecoder().decode(MealEntry.self, from: JSONEncoder().encode(edit))
      journal.entries = [copy]
      let remembered = try XCTUnwrap(MealIntent.resolve(text, entries: [copy]).match)
      XCTAssertEqual(remembered.grams, 160)
      XCTAssertEqual(remembered.known?.calories?.amount, 208)
      XCTAssertEqual(remembered.known?.ingredients?.first?.grams, 160)
    }
    journal.enqueueMeal(ScanInput(description: text), subscription: plan)
    let repeatEntry = try await preview(journal)
    XCTAssertEqual(journal.entries.first?.calories, 962)
    XCTAssertEqual(repeatEntry.calories, 208)
    XCTAssertEqual(repeatEntry.displayTitle, "White rice")
    XCTAssertNil(repeatEntry.imageUri)
    XCTAssertEqual(repeatEntry.nutrients.ingredients?.count, 1)
    journal.commitPreview(jobId: repeatEntry.scanId)
    XCTAssertEqual(journal.entries.reduce(0) { $0 + $1.calories }, 1170)
    journal.enqueueMeal(ScanInput(description: text), subscription: plan)
    let last = try await preview(journal)
    XCTAssertEqual(last.calories, 208)
    journal.discardPreview(jobId: last.scanId)
    XCTAssertEqual(journal.entries.count, 2)
  }

  func testPreviewCorrectionsRepeatOnlyTheChosenPortionAndCanBeDiscarded() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(ScanInput(image: photo), subscription: plan)
    let origin = try await preview(journal)
    let portion = origin.portioned(scale: 0.5,label: "")
    let text = "another serving of rice"
    let match = try XCTUnwrap(MealIntent.resolve(text, entries: [], editing: portion).match)
    journal.enqueueMeal(ScanInput(hint: text, reference: match, editScale: 0.5), subscription: plan,
                        correctingPreviewID: origin.scanId)
    let changed = try await preview(journal)
    XCTAssertEqual(changed.calories, 377)
    XCTAssertEqual(changed.nutrients.ingredients?.map(\.grams), [67.5,160,22.5])
    XCTAssertEqual(changed.imageUri, origin.imageUri)
    XCTAssertNotEqual(changed.scanId, origin.scanId)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.discardPreview(jobId: changed.scanId)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.entries = [origin]
    for expected in [1092,1638] {
      let prior = try XCTUnwrap(journal.entries.first)
      journal.enqueueMeal(ScanInput(hint: "I had seconds"), subscription: plan, replacesId: prior.scanId)
      try await waitUntil { journal.pendingJobs.isEmpty }
      XCTAssertEqual(journal.entries.first?.calories, expected)
    }
  }

  func testClarificationRetainsOriginalAndLeavesCounterAlone() async throws {
    let (journal, plan, _) = try setupJournal()
    journal.enqueueMeal(ScanInput(description: "unclear"), subscription: plan)
    try await waitUntil { journal.firstFailedJob != nil }
    let job = try XCTUnwrap(journal.firstFailedJob)
    XCTAssertEqual(job.message, "Which dish did you mean?")
    XCTAssertEqual(job.code, "clarify")
    XCTAssertNil(journal.usage)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.answerQuestion(job.id, answer: "    ", subscription: plan)
    XCTAssertEqual(journal.firstFailedJob?.id, job.id)
    journal.answerQuestion(job.id, answer: "salmon", subscription: plan)
    journal.answerQuestion(job.id, answer: "duplicate", subscription: plan)
    XCTAssertEqual(journal.jobs.count, 1)
    XCTAssertEqual(journal.jobs.first?.originalDescription, "unclear — salmon")
    let confirmed = try await preview(journal)
    XCTAssertEqual(confirmed.calories, 546)
    journal.discardPreview(jobId: confirmed.scanId)
    XCTAssertTrue(journal.jobs.isEmpty)
    journal.entries = [bowl()]
    journal.enqueueMeal(ScanInput(description: "Salmon bowl", hint: "unclear"), subscription: plan,
                        replacesId: "a", inlineEditID: "retry")
    var question: String?
    let failure = await journal.finishInlineEdit("retry") { question = $0 }
    XCTAssertEqual(question, failure)
    XCTAssertEqual(question, "Which dish did you mean?")
    XCTAssertEqual(journal.entries.first?.calories, 546)
    XCTAssertTrue(journal.jobs.isEmpty)
  }

  func testOutOfOrderQuestionsKeepTheReplyWithThePhotoAndMask() async throws {
    let (journal, plan, photo) = try await setupUnlimitedJournal()
    journal.enqueueMeal(ScanInput(image: photo, description: "nofood", selection: "include", fromGallery: true),
                        subscription: plan)
    try await waitUntil { journal.firstFailedJob != nil }
    let first = try XCTUnwrap(journal.firstFailedJob?.id)
    let retry = try XCTUnwrap(journal.jobs.first?.followUp)
    XCTAssertNil(retry.image)
    XCTAssertNotNil(retry.base64JPEG)
    XCTAssertEqual(retry.selection, "include")
    journal.enqueueMeal(ScanInput(description: "unclear"), subscription: plan)
    try await waitUntil { journal.pendingJobs.isEmpty }
    XCTAssertEqual(journal.firstFailedJob?.id, first)
    XCTAssertEqual(journal.jobs.count, 2)
    XCTAssertTrue(journal.entries.isEmpty)
    journal.answerQuestion(first, answer: "salmon and rice", subscription: plan)
    let next = try XCTUnwrap(journal.firstFailedJob)
    XCTAssertNotEqual(next.id, first)
    XCTAssertEqual(next.message, "Which dish did you mean?")
    journal.cancelJob(id: next.id)
    let meal = try await preview(journal)
    XCTAssertEqual(meal.imageUri, retry.base64JPEG)
    XCTAssertEqual(meal.scanMetadata?.selection, "include")
    journal.commitPreview(jobId: meal.scanId)
    let original = try XCTUnwrap(journal.entries.first)
    journal.enqueueMeal(ScanInput(hint: "one more serving of rice"), subscription: plan, replacesId: original.scanId)
    try await waitUntil { journal.pendingJobs.isEmpty }
    let edited = try XCTUnwrap(journal.entries.first)
    XCTAssertEqual(edited.calories, 754)
    XCTAssertEqual(edited.imageUri, original.imageUri)
    XCTAssertEqual(edited.rescanInput(mode: .accurate, preview: false).selection, "include")
    XCTAssertEqual(edited.scanMetadata?.usedCircleScan, true)
    XCTAssertTrue(journal.jobs.isEmpty)
  }

  func testChangingASourceServingInvalidatesPendingRepeats() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    let source = bowl()
    journal.entries = [source]
    journal.enqueueMeal(ScanInput(description: "another salmon bowl"), subscription: plan)
    let queued = try await preview(journal)
    XCTAssertTrue(journal.changePortion(of: source, previewID: nil, scale: 0.5, label: "Half"))
    journal.commitPreview(jobId: queued.scanId)
    XCTAssertTrue(journal.jobs.isEmpty)
    XCTAssertEqual(journal.entries.map(\.calories), [273])
  }

  func testDeletedReferenceOrCanceledRepeatCannotAddOldTotals() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    let meal = bowl()
    journal.entries = [meal]
    let text = "another serving of rice"
    let stale = try XCTUnwrap(MealIntent.resolve(text, entries: [meal]).match)
    journal.entries = [meal.portioned(scale: 0.5, label: "Half")]
    journal.enqueueMeal(ScanInput(description: text, reference: stale), subscription: plan)
    XCTAssertTrue(journal.jobs.isEmpty)
    journal.entries = [meal]
    journal.enqueueMeal(ScanInput(description: text), subscription: plan)
    journal.removeMeal(meal)
    journal.enqueueMeal(ScanInput(description: text, reference: stale), subscription: plan)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertTrue(journal.jobs.isEmpty)
    XCTAssertTrue(journal.entries.isEmpty)
  }

  func testPreparationCanBeForgottenOrRelearnedWithoutRemovingMeals() throws {
    let (journal, _, _) = try setupJournal()
    let e = CookingHabit.signals(in: "Scrambled eggs without oil or toast")
    XCTAssertEqual(e.first?.habit, .noOil)
    journal.entries = (0..<3).map { i in var m = bowl(String(i)); m.preparation = e; return m }
    journal.remember(CookingHabit.signals(in: "I take my coffee black"))
    XCTAssertEqual(journal.homeDefaults, ["blackCoffee", "noOil"])
    var preview = bowl("awaiting")
    preview.preparation = CookingHabit.signals(in: "I never cook with oil")
    journal.jobs = [ScanJob(id: preview.id, label: preview.displayTitle, status: .preview(preview), mode: .fast)]
    journal.forget(.noOil)
    XCTAssertNil(journal.activePreviewJob?.meal.preparation)
    journal.discardPreview(jobId: preview.id)
    XCTAssertEqual(journal.homeDefaults, ["blackCoffee"])
    XCTAssertEqual(journal.entries.count, 3)
    XCTAssertTrue(journal.entries.allSatisfy { $0.preparation == nil })
    journal.forget(.blackCoffee)
    XCTAssertTrue(journal.homeDefaults.isEmpty)
    XCTAssertTrue(CookingHabit.signals(in: "black beans with coffee").isEmpty)
    XCTAssertTrue(CookingHabit.signals(in: "no oil tonight").isEmpty)
    XCTAssertTrue(CookingHabit.signals(in: "restaurant salad without dressing").isEmpty)
    XCTAssertTrue(CookingHabit.signals(in: "coffee without oat milk").isEmpty)
    journal.remember(CookingHabit.signals(in: "I never cook with oil"))
    XCTAssertEqual(journal.homeDefaults, ["noOil"])
    try journal.resetApp()
    XCTAssertTrue(journal.entries.isEmpty)
    XCTAssertTrue(journal.homeDefaults.isEmpty)
  }

  func testMultilingualServingAndPreferencePatterns() throws {
    // Exercise one serving phrase per supported language. Names must still
    // match a real ingredient, even if the action precedes or follows it.
    let requests = [
      ("another serving of rice", "rice"), ("حصة أخرى من الأرز", "الأرز"), ("আরেক বাটি ভাত", "ভাত"),
      ("una altra ració de pasta", "pasta"), ("ještě jednu porci rýže", "rýže"),
      ("en portion ris mere", "ris"), ("noch eine Portion Reis", "Reis"), ("άλλη μια μερίδα ρύζι", "ρύζι"),
      ("otra porción de arroz", "arroz"), ("vielä yksi annos sushia", "sushia"),
      ("une autre portion de riz", "riz"), ("વધુ એક વાટકી દાળ", "દાળ"), ("עוד מנה של אורז", "אורז"),
      ("एक और कटोरी दाल", "दाल"), ("još jedna porcija brokule", "brokule"), ("még egy adag rizs", "rizs"),
      ("satu porsi nasi lagi", "nasi"), ("un’altra porzione di riso", "riso"), ("ご飯をもう一杯", "ご飯"),
      ("ಇನ್ನೊಂದು ಬಟ್ಟಲು ಅನ್ನ", "ಅನ್ನ"), ("밥 한 그릇 더", "밥"), ("ഒരു പാത്രം ചോറ് കൂടി", "ചോറ്"),
      ("आणखी एक वाटी भात", "भात"), ("satu lagi hidangan nasi", "nasi"), ("en porsjon ris til", "ris"),
      ("nog een portie rijst", "rijst"), ("ଆଉ ଗୋଟେ ଗିନା ଭାତ", "ଭାତ"), ("ਇੱਕ ਹੋਰ ਕੌਲੀ ਦਾਲ", "ਦਾਲ"),
      ("jeszcze jedna porcja tofu", "tofu"), ("mais uma porção de arroz", "arroz"),
      ("încă o porție de orez", "orez"), ("ещё одну порцию пюре", "пюре"),
      ("ešte jednu porciu tofu", "tofu"), ("še ena porcija tofuja", "tofuja"),
      ("en portion ris till", "ris"), ("இன்னொரு கிண்ணம் சாதம்", "சாதம்"), ("ఇంకో గిన్నె అన్నం", "అన్నం"),
      ("ขอข้าวอีกจาน", "ข้าว"), ("bir porsiyon daha pilav", "pilav"), ("ще одну порцію пюре", "пюре"),
      ("ایک اور پیالی چاول", "چاول"), ("thêm một bát cơm", "cơm"), ("再来一份米饭", "米饭"), ("再來一碗白飯", "白飯"),
    ]
    XCTAssertEqual(requests.count, 44)
    for (phrase, food) in requests {
      var a = bowl()
      a.nutrients.ingredients?[1].name = food
      let resolved = MealIntent.resolve(phrase, entries: [a])
      XCTAssertEqual(resolved.match?.grams, 160, phrase)
      XCTAssertEqual(MealIntent.resolve(phrase, entries: [], editing: a).match?.grams, 160, phrase)
      XCTAssertNil(MealIntent.resolve(phrase, entries: []).match, phrase)
    }
    for phrase in ["Nunca cocino con aceite", "Ich koche immer ohne Öl", "Je cuisine toujours sans huile",
                   "我做饭从不放油", "料理に油は使いません", "Siempre cocino sin aceite",
                   "אני תמיד מבשל בלי שמן", "ฉันทำอาหารโดยไม่ใช้น้ำมันเสมอ", "Jeg laver altid mad uden olie",
                   "मैं बिना तेल के खाना बनाती हूँ", "ਮੈਂ ਹਮੇਸ਼ਾ ਬਿਨਾਂ ਤੇਲ ਦੇ ਖਾਣਾ ਬਣਾਉਂਦੀ ਹਾਂ"] {
      XCTAssertEqual(CookingHabit.standalone(phrase)?.first?.habit, .noOil, phrase)
    }
  }

  func testQuickQuestionDoesNotConsumeQuotaOrAssumeAnotherPerson() async throws {
    let (journal, plan, _) = try setupJournal()
    journal.entries = [bowl()]
    journal.enqueueMeal(ScanInput(description: "one more"), subscription: plan)
    let missing = try XCTUnwrap(journal.firstFailedJob)
    XCTAssertEqual(missing.code, "clarify")
    XCTAssertTrue(journal.pendingJobs.isEmpty)
    XCTAssertNil(journal.usage)
    journal.answerQuestion(missing.id, answer: "rice", subscription: plan)
    let side = try await preview(journal)
    XCTAssertEqual(side.calories, 208)
    XCTAssertEqual(journal.entries.count, 1)
    XCTAssertEqual(journal.usage?.scans, 1)
    journal.discardPreview(jobId: side.scanId)
    journal.enqueueMeal(ScanInput(description: "same"), subscription: plan)
    journal.cancelAllJobs()
    XCTAssertEqual(journal.entries.count, 1)
    XCTAssertEqual(journal.usage?.scans, 1)
    journal.setAnalysisEnabled(false)
    journal.enqueueMeal(ScanInput(description: "another bowl of rice"), subscription: plan)
    XCTAssertTrue(journal.jobs.isEmpty)
    XCTAssertEqual(journal.usage?.scans, 1)
    journal.setAnalysisEnabled(true)
  }

  func testRepeatedBatchAndCountedServingsDoNotGrowWithEveryRequest() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    var a = bowl()
    a.nutrients.details?.batch = .init(count: 4, labels: ["1 bowl", "2 bowls", "3 bowls"])
    journal.entries = [a]
    for expected in [598,650] {
      let entry = try XCTUnwrap(journal.entries.first)
      journal.enqueueMeal(ScanInput(hint: "another serving of rice"), subscription: plan, replacesId: entry.scanId)
      try await waitUntil { journal.pendingJobs.isEmpty }
      XCTAssertEqual(journal.entries.first?.calories, expected)
    }
    journal.entries = [bowl()]
    journal.enqueueMeal(ScanInput(description: "two more servings of rice"), subscription: plan)
    let both = try await preview(journal)
    XCTAssertEqual(both.calories, 416)
    journal.commitPreview(jobId: both.scanId)
    let unit = try XCTUnwrap(MealIntent.resolve("one more serving of rice", entries: journal.entries).match)
    XCTAssertEqual(unit.grams, 160)
    XCTAssertEqual(unit.known?.edibleWeight, 160)
    journal.enqueueMeal(ScanInput(description: "one more serving of rice"), subscription: plan)
    let single = try await preview(journal)
    XCTAssertEqual(single.calories, 208)
    journal.discardPreview(jobId: single.scanId)
    var tacos = bowl("t", name: "Fish tacos")
    tacos.nutrients.details?.servingSize = "3 tacos (340 g)"
    journal.entries = [tacos]
    for n in [4,5] {
      let old = try XCTUnwrap(journal.entries.first)
      journal.enqueueMeal(ScanInput(hint: "another taco"), subscription: plan, replacesId: old.scanId)
      try await waitUntil { journal.pendingJobs.isEmpty }
      XCTAssertEqual(journal.entries.first?.calories, n * 182)
      XCTAssertEqual(journal.entries.first?.repeatUnit?.calories?.amount, 182)
    }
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
            let fastPacket = try XCTUnwrap(sample.scanEvidence(aspect: aspect, detailed: false))
            XCTAssertEqual(fastPacket.depth, grid)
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

  func testNormalScanDiagnosticRoundTripAndDeletion() async throws {
    let (journal, plan, _) = try await setupUnlimitedJournal()
    plan.setScanDebugMode(false)
    let data = try galleryFile(absolute: true, orientation: 6)
    let decoded = await MacroScanAPI.decodeMealPhoto(data, captureDebugRaw: true)
    let photo = try XCTUnwrap(decoded)
    let raw = try XCTUnwrap(photo.measurement?.rawDebugCapture)
    let native = try XCTUnwrap(raw.rawDepthMetersFloat32)
    journal.enqueueMeal(photo.input(mode: .fast, preview: true), subscription: plan)
    let meal = try await preview(journal)
    let id = meal.scanId
    XCTAssertNil(journal.debugRecord(for: id))
    journal.commitPreview(jobId: id)
    let store = DebugCaptureStore.shared
    let files = store.storedFiles(for: id)
    XCTAssertEqual(files.first { $0.name == "lidar_depth_raw_meters_float32.bin" }?.data, native)
    let saved = store.calculations(for: id)
    let json = try XCTUnwrap(saved.first { $0.name == "calculation.json" }?.data)
    let report = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
    let server = try XCTUnwrap(report["server"] as? [String: Any])
    XCTAssertEqual(server["durationMS"] as? Int, 141)
    XCTAssertTrue(String(decoding: json, as: UTF8.self).contains("93.1250"))
    let events = try XCTUnwrap(report["timeline"] as? [[String: Any]])
    let times = events.compactMap { $0["offsetMS"] as? Double }
    XCTAssertEqual(times.sorted(), times)
    XCTAssertTrue(events.contains { ($0["stage"] as? String) == "request.received" })
    let url = try DebugScanExporter.buildExportZip(scanId: id, meal: meal, debugRecord: nil)
    defer { try? FileManager.default.removeItem(at: url) }
    let zip = try Data(contentsOf: url)
    XCTAssertTrue(zip.contains(native))
    XCTAssertTrue(zip.contains(Data("final_nutrients.json".utf8)))
    XCTAssertTrue(zip.contains(json))
    XCTAssertFalse(zip.contains(Data("FixtureSecret".utf8)))
    XCTAssertTrue(zip.contains(try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(meal.imageUri)))))
    let photoFile = try XCTUnwrap(DebugRawCapture.shareableImage(data, name: "original_photo.jpg"))
    XCTAssertEqual(photoFile.0, "original_photo.jpg")
    let src = try XCTUnwrap(CGImageSourceCreateWithData(photoFile.1 as CFData, nil))
    let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
    XCTAssertNil(props[kCGImagePropertyGPSDictionary])
    XCTAssertEqual(props[kCGImagePropertyOrientation] as? Int, 6)
    XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 640)
    XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 480)
    print("TRACE_FIXTURE source=\(data.count) native=\(native.count) zip=\(zip.count) stored=\(store.storedBytes(for: id))")
    journal.removeMeal(meal)
    XCTAssertTrue(store.storedFiles(for: id).isEmpty)
    XCTAssertTrue(store.calculations(for: id).isEmpty)
  }

  func testARFrameRetainsSensorRowsConfidenceAndInvalidSamples() throws {
    func plane(width: Int, height: Int, format: OSType, values: Data) throws -> CVPixelBuffer {
      var pb: CVPixelBuffer?
      XCTAssertEqual(CVPixelBufferCreate(nil, width, height, format, nil, &pb), kCVReturnSuccess)
      let buffer = try XCTUnwrap(pb)
      CVPixelBufferLockBaseAddress(buffer, [])
      defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
      let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
      let stride = CVPixelBufferGetBytesPerRow(buffer)
      let span = values.count / height
      values.withUnsafeBytes { raw in
        for row in 0..<height {
          base.advanced(by: row * stride).copyMemory(from: raw.baseAddress!.advanced(by: row * span), byteCount: span)
        }
      }
      return buffer
    }
    let depth = [Float(0.32), .nan, 0.35, 0, 0.37, 0.38].withUnsafeBytes { Data($0) }
    let confidence = Data([2, 0, 1, 0, 1, 2])
    let z = try plane(width: 3, height: 2, format: kCVPixelFormatType_DepthFloat32, values: depth)
    let q = try plane(width: 3, height: 2, format: kCVPixelFormatType_OneComponent8, values: confidence)
    let rgb = try XCTUnwrap(UIImage(named: "WelcomeBowl")?.cgImage)
    let frame = ARScanFrame(image: rgb, depth: DebugRawCapture.copyFloatDepth(z),
        confidence: DebugRawCapture.copyConfidence(q), width: 3, height: 2, orientation: 6, calibration: nil)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DebugCaptureStore(baseURL: folder)
    store.saveFrame(frame, for: "ar")
    let files = store.storedFiles(for: "ar")
    XCTAssertEqual(files.first { $0.name == "lidar_depth_raw_meters_float32.bin" }?.data, depth)
    XCTAssertEqual(files.first { $0.name == "lidar_confidence_uint8.bin" }?.data, confidence)
    XCTAssertEqual(store.manifest(for: "ar")?.uprightDepthWidth, 2)
    let png = try XCTUnwrap(files.first { $0.name == "original_photo.png" }?.data)
    XCTAssertEqual(UIImage(data: png)?.cgImage?.width, rgb.width)
    XCTAssertEqual(UIImage(data: png)?.cgImage?.height, rgb.height)
  }

  func testScanRetentionKeepsCalculationsAndExactTensorBits() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = DebugCaptureStore(baseURL: dir, byteBudget: 16000)
    let values = (0..<1000).map { Float($0) / 113 }
    var raw = values.withUnsafeBytes { Data($0) }
    raw.append(withUnsafeBytes(of: Float.nan) { Data($0) })
    store.saveTensors(["test": raw], for: "a")
    store.saveCalculation(["stage": "first"], name: "calculation.json", for: "a")
    XCTAssertEqual(store.storedFiles(for: "a").first?.data, raw)
    store.cloneCapture(from: "a", to: "b")
    store.removeCapture(for: "a")
    XCTAssertEqual(store.storedFiles(for: "b").first?.data, raw)
    for i in 0..<26 { store.saveTensors(["test": raw], for: "id-\(i)") }
    XCTAssertTrue(store.storedFiles(for: "b").isEmpty)
    XCTAssertEqual(store.calculations(for: "b").first?.name, "original_calculation.json")
    XCTAssertEqual(store.storedFiles(for: "id-25").first?.data, raw)
    XCTAssertLessThanOrEqual((0..<26).reduce(0) { $0 + store.storedBytes(for: "id-\($1)") }, 16000)
    store.clearAll()
    XCTAssertTrue(store.calculations(for: "b").isEmpty)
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
          absolute == true ? "Depth received" : mode == .fast ? "Salmon bowl" : "Optics received"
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

  func testDepthSurfaceStatsAndNilSafety() throws {
    let flat = [Float](repeating: 360, count: 80 * 60)
    func meter(_ z: [Float], span: Float = 1.35) -> PortionMeter {
      PortionMeter(distances: z, horizontalSpan: span)
    }
    let mound = flat.indices.map { index -> Float in
      let distance = hypot(Float(index % 80 - 40), Float(index / 80 - 30))
      return 360 - max(0, 40 - distance*3)
    }
    XCTAssertNil(PortionMeter.from(nil))
    XCTAssertNil(NSDataAsset(name: "CameraMass"))
    XCTAssertEqual(meter([]).surfaceStats().validCount, 0)
    XCTAssertEqual(meter(flat).surfaceStats().reliefMM ?? -1, 0, accuracy: 0.01)
    XCTAssertGreaterThan(meter(mound).surfaceStats().reliefMM ?? 0, 20)
    XCTAssertEqual(meter(mound, span: .nan).surfaceStats().validCount, 0)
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
    let revisions = DebugCaptureStore.shared.calculations(for: "newScan").map(\.name)
    XCTAssertTrue(revisions.contains("original_calculation.json"))
    XCTAssertTrue(revisions.contains("revision_" + second.scanId + "_calculation.json"))
    XCTAssertTrue(revisions.contains("calculation.json"))
    XCTAssertTrue(revisions.contains { $0.hasPrefix("portion_") })
    let originals = DebugCaptureStore.shared.storedFiles(for: "newScan")
    XCTAssertEqual(originals.first { $0.name == "original_scan_photo.jpg" }?.data,
                   try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(first.imageUri))))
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
    journal.enqueueMeal(ScanInput(image: photo, hint: "finish last", mode: .accurate), subscription: plan)
    journal.enqueueMeal(ScanInput(image: photo, hint: "finish first"), subscription: plan)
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
      let files = DebugCaptureStore.shared.calculations(for: error.id)
      let failedAttempt = try XCTUnwrap(files.first { $0.name.hasPrefix("attempt_") }, bad)
      if bad == "busy" {
        XCTAssertTrue(String(decoding: failedAttempt.data, as: UTF8.self).contains("\"httpStatus\":429"))
      }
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
    // A linked profile requires an existing session. Seed the loopback
    // session explicitly so an isolated run actually starts the slow upload.
    _ = try await MacroScanAPI.shared.ensureSession(requiresApple: false)
    journal.saveProfile(name: "Sample", appleLinked: true)
    journal.setAvatar(photo.jpegData(compressionQuality: 0.5))
    journal.saveGoals(.default)
    journal.setWeightTarget(70)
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
      XCTAssertNil(store.targetWeightKg)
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

  func testJournalReopenThenResetWaitsForEveryQueuedPhotoSnapshot() throws {
    let (original, _, photo) = try setupJournal()
    var meal = bowl()
    meal.imageUri = try XCTUnwrap(photo.jpegData(compressionQuality: 0.87)).base64EncodedString()
    original.repeatMeal(meal)
    let reopened = JournalStore()
    XCTAssertEqual(reopened.entries.first?.scanId, original.entries.first?.scanId)
    XCTAssertEqual(reopened.entries.first?.imageUri?.count, meal.imageUri?.count)

    // A reset must drain writes queued by a different owner of this file.
    original.repeatMeal(meal)
    original.repeatMeal(meal)
    try reopened.resetApp()
    XCTAssertTrue(JournalStore().entries.isEmpty)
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
