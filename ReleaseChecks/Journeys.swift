import XCTest

@MainActor
final class Journeys: XCTestCase {
  private func launch(
    _ route: String, dark: Bool = false, large: Bool = false, camera: String? = nil,
    prior: Bool = false, mode: String = "fast", paidEditor: Bool = false, history: Bool = false, firstMeal: Bool = false
  ) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--route", route, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-ms_appearance", dark ? "Dark" : "Light", "-ms_scan_mode", mode,
    ]
    if large {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM",
      ]
    }
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    if paidEditor {
      app.launchEnvironment["CHECK_PAID_EDITOR"] = "yes"
      app.launchArguments += ["-ms_paid_scan_mode", mode]
    }
    if prior { app.launchEnvironment["CHECK_PRIOR"] = "yes" }
    if history { app.launchEnvironment["CHECK_MEAL_HISTORY"] = "yes" }
    if firstMeal { app.launchEnvironment["CHECK_FIRST_MEAL"] = "yes" }
    app.launchEnvironment["CHECK_CAMERA"] = camera
    app.launch()
    return app
  }

  func testInternalUnlimitedSwitch() {
    let app = XCUIApplication()
    app.launchArguments = ["--route", "settings", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    app.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "yes"
    app.launch()
    let control = app.switches["testflight.unlimited"].firstMatch
    func toggle(to expected: String, line: UInt = #line) {
      XCTAssertTrue(control.isEnabled, line: line)
      control.tap()
      // The accessibility value can trail the native switch animation on relaunch.
      let updated = XCTNSPredicateExpectation(
        predicate: NSPredicate(format: "value == %@", expected), object: control)
      XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 4), .completed, line: line)
      XCTAssertEqual(control.value as? String, expected, line: line)
    }
    XCTAssertTrue(control.waitForExistence(timeout: 8))
    XCTAssertEqual(control.value as? String, "0")
    capture("Off")
    toggle(to: "1")
    capture("On")
    app.terminate()
    app.launchArguments += ["-ms_appearance", "Dark"]
    app.launch()
    XCTAssertTrue(control.waitForExistence(timeout: 8))
    XCTAssertEqual(control.value as? String, "1")
    capture("Relaunch")
    toggle(to: "0")
    app.terminate()
    app.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "no"
    app.launch()
    XCTAssertTrue(app.staticTexts["Scan mode"].waitForExistence(timeout: 8))
    XCTAssertFalse(control.exists)
  }

  private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @discardableResult
  private func tap(
    _ button: XCUIElement, timeout: TimeInterval = 7,
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    XCTAssertTrue(
      button.waitForExistence(timeout: timeout), "Missing \(button)", file: file, line: line)
    button.tap()
    return button
  }

  private func button(_ app: XCUIApplication, containing label: String) -> XCUIElement {
    app.buttons.containing(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
  }

  func testOptionalUsageSharing() {
    let app = launch("settings")
    let privacy = button(app, containing: "Privacy & Data")
    XCTAssertTrue(privacy.waitForExistence(timeout: 6))
    if !privacy.isHittable { app.swipeUp() }
    tap(privacy)
    let control = app.buttons["privacy.usage"]
    XCTAssertTrue(control.waitForExistence(timeout: 6))
    XCTAssertEqual(control.label, "Send usage report")
    capture("Usage settings")
    tap(control)
    let sent = NSPredicate(format: "label == %@ AND enabled == NO", "Report sent")
    let complete = XCTNSPredicateExpectation(predicate: sent, object: control)
    XCTAssertEqual(XCTWaiter.wait(for: [complete], timeout: 6), .completed)
  }

  func testFirstLaunchGoesStraightToMealGuide() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--route", "blueprint", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    app.launchEnvironment["CHECK_FIRST_MEAL"] = "yes"
    app.launchEnvironment["CHECK_OFFER"] = "onboarding"
    app.launch()
    tap(app.buttons["Continue"])
    let close = app.buttons["guide.close"]
    XCTAssertTrue(close.waitForExistence(timeout: 6))
    capture("First meal guide")
    tap(close)
    // Dismissing the tutorial must not release a queued offer.
    XCTAssertFalse(app.buttons["offer.purchase"].waitForExistence(timeout: 3.5))
    XCTAssertTrue(app.buttons["Add meal"].isHittable)
  }

  func testContextualOffers() {
    continueAfterFailure = false
    for placement in ["feature-showcase", "onboarding", "last-scan", "first-meal"] {
      let app = XCUIApplication()
      let route = placement == "onboarding" ? "blueprint" : placement == "feature-showcase" ? "settings" : "home"
      app.launchArguments = ["--route", route, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
      app.launchEnvironment["CHECK_GOALS"] = "yes"
      if placement == "last-scan" { app.launchEnvironment["CHECK_CAMERA"] = "frame" }
      app.launchEnvironment["CHECK_OFFER"] = placement
      app.launch()
      if placement == "feature-showcase" {
        let toggle = app.switches.containing(NSPredicate(format: "label CONTAINS[c] %@", "Circle to scan")).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
      } else if placement == "onboarding" {
        tap(app.buttons["Continue"])
      } else if placement == "last-scan" {
        tap(app.buttons["Add meal"])
        tap(app.buttons["Take Photo"])
        XCTAssertFalse(app.buttons["offer.purchase"].exists)
        tap(app.buttons["Take Photo"])
      }
      let buy = app.buttons["offer.purchase"]
      XCTAssertTrue(buy.waitForExistence(timeout: 10))
      XCTAssertTrue(buy.isEnabled)
      // The last link comes in after the CTA. Capture the fully settled frame.
      Thread.sleep(forTimeInterval: 0.7)
      if placement == "feature-showcase" {
        let plate = app.descendants(matching: .any)["offer.demo"].firstMatch
        XCTAssertTrue(plate.waitForExistence(timeout: 5))
        XCTAssertEqual(plate.value as? String, "1 chicken taco")
        for index in 0..<4 {
          XCTAssertTrue(app.descendants(matching: .any)["offer.macro.\(index)"].firstMatch.exists)
        }
        capture(placement)
        plate.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertEqual(plate.value as? String, "1 chicken taco")
        // The accessibility value updates at touch-up, before the stroke finishes.
        Thread.sleep(forTimeInterval: 0.65)
        capture("portion")
        let left = plate.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        left.tap()
        XCTAssertEqual(plate.value as? String, "1 chicken taco")
        let lime = plate.coordinate(withNormalizedOffset: CGVector(dx: 0.595, dy: 0.84))
        lime.tap()
        XCTAssertEqual(plate.value as? String, "Lime wedge")
        lime.tap()
        XCTAssertEqual(plate.value as? String, "Lime wedge")
        tap(app.buttons["offer.undo"])
        XCTAssertEqual(plate.value as? String, "1 chicken taco")
        tap(app.buttons["offer.replay"])
        XCTAssertTrue(app.buttons["offer.undo"].waitForNonExistence(timeout: 2))
        plate.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        tap(app.buttons["offer.replay"])
      } else {
        capture(placement)
      }
      if placement == "last-scan" {
        XCTAssertTrue(app.staticTexts.containing(
          NSPredicate(format: "label CONTAINS %@", "3 free scans")).firstMatch.exists)
      }
      if placement == "onboarding" {
        // At standard text size the trial timeline and footer fit without scrolling.
        XCTAssertTrue(app.buttons["offer.plans"].isHittable)
        let reminder = app.switches["offer.reminder"].firstMatch
        XCTAssertEqual(reminder.value as? String, "1")
        reminder.tap()
        XCTAssertEqual(reminder.value as? String, "0")
      }
      let trial = placement == "feature-showcase" ? "Try free for 7 days" : "Continue for $0.00"
      XCTAssertEqual(buy.label, trial)
      if placement == "last-scan" {
        XCTAssertFalse(app.buttons["offer.plans"].exists)
      } else {
        tap(app.buttons["offer.plans"])
        capture("choose-"+placement)
      }
      tap(app.buttons["offer.month"])
      XCTAssertEqual(buy.label, "Subscribe Monthly")
      if placement == "last-scan" { capture("monthly") }
      XCTAssertFalse(app.staticTexts["First payment"].exists)
      if placement != "last-scan" { tap(app.buttons["offer.plans"]) }
      tap(app.buttons["offer.year"])
      XCTAssertEqual(buy.label, trial)
      tap(app.buttons["offer.close"])
      XCTAssertTrue(buy.waitForNonExistence(timeout: 3))
      let add = app.buttons["Add meal"]
      XCTAssertTrue(add.waitForExistence(timeout: 3))
      XCTAssertTrue(add.isHittable)
      app.terminate()
    }
  }

  func testRegionalLabelAndLocalMealEntry() {
    continueAfterFailure = false
    let app = XCUIApplication()
    for (language, region, source) in [("ja", "JP", "消費者庁"), ("ko", "KR", "MFDS"), ("fr", "CA", "CFIA / ACIA")] {
      app.launchArguments = ["--route", "labels", "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_\(region)"]
      app.launch()
      let panel = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", source)).firstMatch
      XCTAssertTrue(panel.waitForExistence(timeout: 8), region)
      XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "FDA")).firstMatch.exists)
      if region == "KR" { XCTAssertTrue(panel.label.contains("299 kcal"), panel.label) }
      panel.tap()
      panel.tap()
      app.terminate()
    }
    app.launchArguments = ["--route", "typemeal", "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
    app.launch()
    tap(app.buttons["鮭おにぎり1個"])
    tap(app.buttons["納豆ごはん"])
    let draft = app.descendants(matching: .any).matching(NSPredicate(format: "value == %@", "鮭おにぎり1個、納豆ごはん")).firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 4))
  }

  func testTypedClarificationAsksOnceAndResumes() {
    let app = launch("typemeal")
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("one more")
    XCTAssertFalse(app.buttons["Estimate meal"].isEnabled)
    capture("Missing reference")
    tap(app.buttons["Clear description"])
    field.typeText("Mystery dish")
    tap(app.buttons["Estimate meal"])
    XCTAssertTrue(app.staticTexts["Which dish did you mean?"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.staticTexts["Mystery dish"].exists)
    XCTAssertFalse(app.buttons["question.submit"].isEnabled)
    let reply = app.textFields["question.reply"]
    tap(reply)
    reply.typeText("salmon")
    capture("Quick clarification")
    XCTAssertTrue(app.buttons["question.submit"].isEnabled)
    tap(app.buttons["question.submit"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testTwoQuestionsPreserveTheFirstReplyAndClearTheSecondField() {
    let app = XCUIApplication()
    app.launchArguments = ["--route", "home", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    app.launchEnvironment["CHECK_QUESTIONS"] = "yes"
    app.launch()
    XCTAssertTrue(app.staticTexts["Which dish did you mean?"].waitForExistence(timeout: 6))
    let reply = app.textFields["question.reply"]
    tap(reply)
    reply.typeText("salmon")
    XCTAssertTrue(app.buttons["question.submit"].isEnabled)
    tap(app.buttons["question.submit"])
    XCTAssertTrue(app.staticTexts["What was in your bowl?"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["question.submit"].isEnabled)
    XCTAssertNotEqual(reply.value as? String, "salmon")
    capture("Next photo")
    tap(app.buttons["question.cancel"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").waitForExistence(timeout: 8))
    tap(app.buttons["Not now"])
    XCTAssertFalse(reply.exists)
  }

  func testTwoQuestionsSwipeDismissesOnlyTheCurrentOne() {
    let app = XCUIApplication()
    app.launchArguments = ["--route", "home", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    app.launchEnvironment["CHECK_QUESTIONS"] = "yes"
    app.launch()
    let first = app.staticTexts["Which dish did you mean?"]
    XCTAssertTrue(first.waitForExistence(timeout: 7))
    let reply = app.textFields["question.reply"]
    tap(reply)
    reply.typeText("rice")
    // Reverse a short pull. Text and a queued second photo must survive.
    let title = first.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.4))
    title.press(forDuration: 0.1, thenDragTo: title.withOffset(CGVector(dx: 0, dy: 19)), withVelocity: .slow, thenHoldForDuration: 0.34)
    XCTAssertTrue(first.exists)
    XCTAssertEqual(reply.value as? String, "rice")
    // A committed pull cancels that one question, never the rest of the batch.
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.97))
    title.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    let next = app.staticTexts["What was in your bowl?"]
    XCTAssertTrue(next.waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["question.submit"].isEnabled)
    XCTAssertNotEqual(reply.value as? String, "rice")
    capture("Photo after canceling typed question")
    tap(app.buttons["question.cancel"])
    XCTAssertTrue(next.waitForNonExistence(timeout: 6))
    XCTAssertFalse(reply.exists)
    XCTAssertFalse(app.buttons["Add to Today"].exists)
  }

  func testTypedMatchUsesLatestAmountAndCanBeIgnored() {
    let app = launch("typemeal", dark: true, history: true)
    XCTAssertTrue(app.buttons["context.recent"].firstMatch.waitForExistence(timeout: 6))
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("I got one more servicing of rice")
    let selected = app.buttons["context.match"]
    XCTAssertTrue(selected.waitForExistence(timeout: 4))
    XCTAssertTrue(selected.label.contains("White rice") && selected.label.contains("160"))
    XCTAssertTrue(app.buttons["Log again"].isHittable)
    capture("Typed repeat serving")
    tap(selected)
    XCTAssertTrue(app.buttons["Estimate meal"].exists)
    tap(app.buttons["Clear description"])
    // A pause can make the whole meal a valid choice. Completing the
    // thought must narrow it to the side, then release it for a new meal.
    field.typeText("one more serving")
    XCTAssertTrue(selected.waitForExistence(timeout: 4))
    XCTAssertTrue(selected.label.contains("Salmon bowl"))
    field.typeText(" of rice")
    XCTAssertTrue(selected.waitForExistence(timeout: 4))
    XCTAssertTrue(selected.label.contains("White rice") && selected.label.contains("160"))
    field.typeText(" and a coffee")
    XCTAssertFalse(selected.exists)
    XCTAssertTrue(app.buttons["Estimate meal"].isEnabled)
    tap(app.buttons["Clear description"])
    field.typeText("one more")
    XCTAssertTrue(app.staticTexts["Which one?"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Estimate meal"].isEnabled)
    capture("Choose meal or side")
    let choices = app.buttons.matching(identifier: "context.choice")
    XCTAssertGreaterThanOrEqual(choices.count, 3)
    tap(choices.element(boundBy: 2))
    tap(app.buttons["Log again"])
    XCTAssertTrue(button(app, containing: "White rice, 208").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testTypedConversationalRepeatAddsOnlyTheSecondHelping() {
    let app = launch("typemeal", history: true)
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("I went back for a second helping of rice")
    let match = app.buttons["context.match"]
    XCTAssertTrue(match.waitForExistence(timeout: 4))
    XCTAssertTrue(match.label.contains("White rice") && match.label.contains("160"))
    capture("Second helping request")
    tap(app.buttons["Log again"])
    XCTAssertTrue(button(app, containing: "White rice, 208").waitForExistence(timeout: 7))
    capture("Second helping preview")
    tap(button(app, containing: "Add to Today"))
    XCTAssertTrue(button(app, containing: "White rice, Protein").waitForExistence(timeout: 6))
    XCTAssertTrue(button(app, containing: "Salmon bowl, Protein").exists)
    let total = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "754", "calories logged")).firstMatch
    XCTAssertTrue(total.waitForExistence(timeout: 6))
    capture("Second helping logged")
  }

  func testServingChoicesWithLargerTypeAndKeyboard() {
    let app = launch("typemeal", dark: true, large: true, history: true)
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("one more")
    let choice = app.buttons["context.choice"].firstMatch
    XCTAssertTrue(choice.waitForExistence(timeout: 5))
    if !choice.isHittable { field.swipeUp() }
    XCTAssertTrue(choice.isHittable)
    capture("Larger type clarification")
    tap(choice)
    let action = app.buttons["Log again"]
    XCTAssertTrue(action.waitForExistence(timeout: 4))
    XCTAssertTrue(action.isHittable)
    XCTAssertTrue(app.buttons["context.match"].label.contains("Salmon bowl"))
  }

  func testTypedSaveHabitWithoutLoggingFood() {
    let app = launch("typemeal")
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("I never cook with oil")
    let save = app.buttons["Save preference"]
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    capture("Remember home preparation")
    tap(save)
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Add to Today"].exists)
  }

  func testEditUsesMatchedComponentWhileTyping() {
    let app = captureMeal()
    tap(app.buttons["Fix estimate"])
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("one more serving of rice")
    let matched = app.buttons["context.match"]
    XCTAssertTrue(matched.waitForExistence(timeout: 4))
    XCTAssertTrue(matched.label.contains("1 cup") || matched.label.contains("160"))
    XCTAssertTrue(app.staticTexts["correction.calories"].wait(for: \.label, toEqual: "754 calories", timeout: 4))
    XCTAssertTrue(note.isHittable && app.buttons["Apply"].isHittable)
    capture("Extra rice in editor")
    tap(app.buttons["Apply"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 754").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testEditUsesKeyboardAtLargerTypeSizes() {
    let app = captureMeal(dark: true, large: true)
    tap(app.buttons["Fix estimate"])
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("I split the rice with a friend")
    XCTAssertTrue(app.buttons["context.match"].waitForExistence(timeout: 4))
    let apply = app.buttons["Apply"]
    XCTAssertTrue(note.isHittable && apply.isHittable)
    XCTAssertLessThanOrEqual(note.frame.maxY, apply.frame.minY + 1)
    if app.keyboards.firstMatch.exists {
      XCTAssertLessThanOrEqual(apply.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
    }
    capture("Editing a meal in larger type")
    tap(apply)
    XCTAssertTrue(button(app, containing: "Salmon bowl, 442").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testEditAsksToClarifyWithoutLosingTheNote() {
    let app = captureMeal()
    tap(app.buttons["Fix estimate"])
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("unclear")
    let hadKeyboard = app.keyboards.firstMatch.exists
    tap(app.buttons["Apply"])
    XCTAssertTrue(app.staticTexts["Which dish did you mean?"].waitForExistence(timeout: 5))
    XCTAssertEqual(note.value as? String, "unclear")
    if hadKeyboard { XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4)) }
    XCTAssertFalse(app.buttons["Apply"].isEnabled)
    capture("Clarifying a correction")
    tap(app.buttons["correction.clear"])
    note.typeText("I split the rice with a friend")
    tap(app.buttons["Apply"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 442").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testEditUsesSplitComponentWithoutChangingTheRest() {
    let app = captureMeal()
    tap(app.buttons["Fix estimate"])
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("I split the rice with a friend")
    let matched = app.buttons["context.match"]
    XCTAssertTrue(matched.waitForExistence(timeout: 4))
    XCTAssertTrue(matched.label.contains("80"))
    XCTAssertTrue(app.staticTexts["correction.calories"].wait(for: \.label, toEqual: "442 calories", timeout: 4))
    XCTAssertTrue(note.isHittable && app.buttons["Apply"].isHittable)
    capture("Split a side in the editor")
    tap(app.buttons["Apply"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 442").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testRemovePreparationPreferenceFromSettings() {
    let app = launch("settings", history: true)
    let privacy = button(app, containing: "Privacy & Data")
    XCTAssertTrue(privacy.waitForExistence(timeout: 7))
    if !privacy.isHittable { app.swipeUp() }
    tap(privacy)
    let rule = app.buttons["preferences.noOil"]
    XCTAssertTrue(rule.waitForExistence(timeout: 5))
    XCTAssertEqual(rule.label, "No added oil")
    if !rule.isHittable { app.swipeUp() }
    capture("Preparation privacy")
    tap(rule)
    XCTAssertTrue(rule.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["privacy.usage"].exists)
  }

  func testTypedMealClear() {
    let app = launch("typemeal")
    let submit = app.buttons["Estimate meal"]
    XCTAssertTrue(submit.waitForExistence(timeout: 8))
    XCTAssertFalse(submit.isEnabled)
    tap(app.buttons["Chicken burrito bowl"])
    tap(app.buttons["Clear description"])
    XCTAssertFalse(submit.isEnabled)
  }

  private func captureMeal(dark: Bool = false, large: Bool = false, prior: Bool = false)
    -> XCUIApplication
  {
    let app = launch("camera", dark: dark, large: large, camera: "frame", prior: prior)
    tap(app.buttons["Take Photo"])
    XCTAssertTrue(button(app, containing: "Salmon bowl").waitForExistence(timeout: 8))
    return app
  }

  #if ISOLATED_PHOTOS
    func testGalleryPhoto() {
      let app = launch("scanmenu")
      tap(app.buttons["Choose Photo"])
      chooseBowl(in: app)
    }

    func testGalleryFromCamera() {
      let app = launch("camera", camera: "frame")
      tap(app.buttons["Choose Photo from Library"])
      chooseBowl(in: app)
    }

    private func chooseBowl(in app: XCUIApplication) {
      // Photos exposes grid images through a remote view. Some iOS versions
      // report them as non-hittable, even when the thumbnail is onscreen.
      let item = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 25))
      let rect = item.frame
      XCTAssertTrue(app.frame.contains(rect))
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rect.midX, dy: rect.midY))
        .tap()
      XCTAssertTrue(button(app, containing: "Salmon bowl").waitForExistence(timeout: 10))
      capture("Gallery preview")
      tap(app.buttons["Not now"])
      XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
    }
  #endif

  func testUnavailableCamera() {
    let app = launch("camera")
    let shutter = app.buttons["Take Photo"]
    XCTAssertTrue(shutter.waitForExistence(timeout: 8))
    XCTAssertFalse(shutter.isEnabled)
    XCTAssertFalse(app.buttons["Choose Photo from Library"].exists)
    tap(app.buttons["Close Camera"])
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
  }

  func testCameraDenied() {
    let app = launch("camera", camera: "denied")
    XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 7))
    XCTAssertTrue(app.buttons["Choose from Library"].exists)
    XCTAssertFalse(app.buttons["Take Photo"].exists)
    XCTAssertFalse(app.buttons["Choose Photo from Library"].exists)
    tap(app.buttons["Close Camera"])
  }

  func testFreeModePickerPreservesScannerAndDraft() {
    for route in ["camera", "typemeal", "home"] {
      let app = launch(route, camera: "frame", mode: "search")
      if route == "typemeal" { tap(app.buttons["Chicken burrito bowl"]) }
      let picker = route == "typemeal" ? app.buttons["typed.scanMode"].firstMatch :
        button(app, containing: route == "camera" ? "Scan Mode: Fast" : "Scan mode Fast")
      tap(picker)
      tap(app.buttons[route == "camera" ? "Ultra Accurate" : "Accurate"].firstMatch)
      tap(app.buttons["offer.close"])
      XCTAssertTrue(picker.waitForExistence(timeout: 6))
      if route == "typemeal" {
        XCTAssertTrue(picker.label.contains("Fast"))
        tap(app.buttons["Estimate meal"])
        XCTAssertTrue(button(app, containing: "Salmon bowl").waitForExistence(timeout: 8))
      }
      XCTAssertFalse(app.buttons["offer.purchase"].exists)
    }
  }

  func testViewfinderSwipesAndStableShutter() {
    let app = launch("camera", camera: "frame")
    let shutter = app.buttons["Take Photo"]
    XCTAssertTrue(shutter.waitForExistence(timeout: 8))
    let center = shutter.frame.midY
    let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.42))
    let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.77, dy: 0.42))
    let short = right.withOffset(CGVector(dx: -30, dy: 0))
    right.press(forDuration: 0.1, thenDragTo: short)
    XCTAssertTrue(app.buttons["Food"].isSelected)
    right.press(forDuration: 0.1, thenDragTo: left)
    XCTAssertTrue(app.buttons["Barcode"].isSelected)
    let barcode = app.buttons["Choose Photo from Library"]
    XCTAssertTrue(app.staticTexts["Scans automatically"].exists)
    XCTAssertFalse(shutter.exists)
    XCTAssertEqual(barcode.frame.midY, center, accuracy: 1)
    tap(app.buttons["Toggle Photography Tips"])
    XCTAssertTrue(app.staticTexts["Barcode + label scan"].exists)
    XCTAssertEqual(barcode.frame.midY, center, accuracy: 1)
    tap(app.buttons["Toggle Photography Tips"])
    right.press(forDuration: 0.1, thenDragTo: left)
    XCTAssertTrue(app.buttons["Circle"].isSelected)
    XCTAssertEqual(shutter.frame.midY, center, accuracy: 1)
    left.press(forDuration: 0.1, thenDragTo: right)
    XCTAssertTrue(app.buttons["Barcode"].isSelected)
    tap(app.buttons["Food"])
    XCTAssertTrue(shutter.isEnabled)
    tap(app.buttons["Close Camera"])
  }

  func testLocalPreviewKeepsShutterAvailableWithoutClaimingDepth() {
    let app = launch("camera", dark: true, large: true, camera: "local-preview")
    XCTAssertTrue(app.staticTexts["On-device analysis"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["camera.depth"].exists)
    XCTAssertTrue(app.buttons["Take Photo"].isHittable)
    tap(app.buttons["Barcode"])
    XCTAssertFalse(app.staticTexts["On-device analysis"].exists)
    XCTAssertTrue(app.staticTexts["Scans automatically"].exists)
  }

  func testDepthPreviewStaysOptional() {
    let app = launch("camera", camera: "depth-preview")
    let preview = app.buttons["camera.depth"]
    XCTAssertTrue(preview.waitForExistence(timeout: 8))
    XCTAssertEqual(preview.label, "Measuring in 3D")
    let shutter = app.buttons["Take Photo"]
    let center = shutter.frame.midY
    XCTAssertFalse(preview.isSelected)
    XCTAssertTrue(shutter.isHittable)
    tap(preview)
    XCTAssertTrue(preview.isSelected)
    XCTAssertTrue(shutter.isHittable)
    XCTAssertEqual(shutter.frame.midY, center, accuracy: 1)
    tap(preview)
    XCTAssertFalse(preview.isSelected)
    tap(preview)
    XCTAssertTrue(preview.isSelected)
    tap(app.buttons["Barcode"])
    XCTAssertFalse(preview.exists)
    tap(app.buttons["Food"])
    XCTAssertFalse(preview.exists)
    tap(app.buttons["Close Camera"])
  }

  func testBarcodeReadsWithoutShutter() {
    let app = launch("camera", camera: "barcode")
    tap(app.buttons["Toggle Photography Tips"])
    tap(app.buttons["Barcode"])
    XCTAssertTrue(app.staticTexts["Scans automatically"].exists)
    XCTAssertFalse(app.buttons["Take Photo"].exists)
    tap(app.buttons["Toggle Photography Tips"])
    XCTAssertTrue(button(app, containing: "Salmon bowl").waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Close Camera"].exists)
  }

  func testCameraModesAndFailedCapture() {
    let app = launch("camera", camera: "error")
    tap(app.buttons["Barcode"])
    XCTAssertTrue(app.staticTexts["Scans automatically"].exists)
    tap(app.buttons["Food"])
    tap(app.buttons["Flash Off"])
    tap(app.buttons["Flash Auto"])
    tap(app.buttons["Flash On"])
    tap(app.buttons["Take Photo"])
    tap(app.alerts.buttons["OK"])
    XCTAssertTrue(app.buttons["Take Photo"].isEnabled)
    tap(app.buttons["Close Camera"])
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
    XCTAssertFalse(button(app, containing: "Salmon bowl").exists)
  }

  func testCameraCircleUndoAndCancel() {
    let app = launch("camera", camera: "frame", paidEditor: true)
    tap(app.buttons["Circle"])
    tap(app.buttons["Take Photo"])
    tap(app.buttons["Exclude"])
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.38))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.58))
    start.press(forDuration: 0.12, thenDragTo: end)
    tap(app.buttons["Undo Last Stroke"])
    XCTAssertTrue(app.buttons["Confirm Selection"].isEnabled)
    XCTAssertFalse(app.buttons["Clear All Strokes"].isEnabled)
    tap(app.buttons["Cancel Circle to Scan"])
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
  }

  private func assertEstimateCard(_ app: XCUIApplication) {
    let dismiss = app.buttons["Not now"]
    XCTAssertTrue(dismiss.isHittable)
    // Equal 8pt outer margins plus the 20pt content inset.
    XCTAssertEqual(app.frame.maxY - dismiss.frame.maxY, dismiss.frame.minX - app.frame.minX, accuracy: 2)
    XCTAssertFalse(app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "calories left now,")).firstMatch.exists)
  }

  func testIngredientDetailAndDiscard() {
    let app = captureMeal(prior: true)
    assertEstimateCard(app)
    capture("Camera preview")
    tap(button(app, containing: "Salmon bowl"))
    XCTAssertTrue(app.staticTexts["774 calories left"].waitForExistence(timeout: 5))
    capture("Nutrition")

    tap(app.buttons["Ingredients"])
    let salmon = app.staticTexts["ingredient.0"]
    XCTAssertTrue(salmon.waitForExistence(timeout: 4))
    XCTAssertTrue(salmon.label.contains("135"))
    XCTAssertTrue(app.staticTexts["ingredient.1"].label.contains("1 cup, cooked"))
    XCTAssertFalse(app.buttons["Wiki"].exists)
    capture("Ingredients")
    tap(app.buttons["Details"])
    XCTAssertTrue(app.staticTexts["Assumed a cup of cooked rice."].waitForExistence(timeout: 4))
    capture("Details")
    tap(app.buttons["Nutrition"])
    // Stay in detail beyond the original auto-add deadline.
    Thread.sleep(forTimeInterval: 7)
    XCTAssertTrue(app.staticTexts["Meal preview"].exists)
    tap(app.buttons["detail.discard"])
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 5))
    XCTAssertFalse(button(app, containing: "Salmon bowl").exists)
  }

  func testHistoryPhotoAfterBackground() throws {
    let app = launch("camera", camera: "frame", mode: "accurate", paidEditor: true)
    tap(app.buttons["Take Photo"])
    tap(button(app, containing: "Add to Today"))
    XCTAssertTrue(button(app, containing: "Salmon bowl, Protein").waitForExistence(timeout: 6))
    capture("HomeInitial")
    tap(app.buttons["Insights"])
    tap(app.buttons["History"])
    let row = button(app, containing: "Salmon bowl")
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    // Compare only the center of the thumbnail. Ignore text, clock and edges.
    func pixels() throws -> Data {
      let image = try XCTUnwrap(row.screenshot().image.cgImage)
      let crop = CGRect(x: 0.10 * Double(image.width), y: 0.4 * Double(image.height),
                        width: 0.05 * Double(image.width), height: 0.2 * Double(image.height)).integral
      let center = try XCTUnwrap(image.cropping(to: crop))
      return try XCTUnwrap(UIImage(cgImage: center).pngData())
    }
    Thread.sleep(forTimeInterval: 0.8)
    capture("HistoryInitial")
    let before = try pixels()
    XCUIDevice.shared.press(.home)
    Thread.sleep(forTimeInterval: 1)
    app.activate()
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    Thread.sleep(forTimeInterval: 0.8)
    capture("HistoryReturn")
    XCTAssertEqual(try pixels(), before)
    tap(app.buttons["Home"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, Protein").waitForExistence(timeout: 5))
    capture("HomeReturn")
  }

  func testInterruptedTypedRequestReturnsForReview() {
    let app = launch("typemeal")
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("salmon with rice")
    tap(app.buttons["Estimate meal"])
    XCTAssertTrue(button(app, containing: "Analyzing meal").waitForExistence(timeout: 6))
    Thread.sleep(forTimeInterval: 0.6)
    app.terminate()
    app.launchArguments = ["--route", "home", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment = [:]
    app.launch()
    let preview = button(app, containing: "Salmon bowl, 546")
    XCTAssertTrue(preview.waitForExistence(timeout: 10))
    tap(app.buttons["Fix estimate"])
    XCTAssertEqual(app.buttons["correction.rescan"].label, "Recheck")
    tap(app.buttons["Cancel"])
    tap(app.buttons["Not now"])
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 8))
    XCTAssertFalse(preview.exists)
    XCTAssertFalse(app.buttons["Add to Today"].exists)
  }

  func testFirstTypedOffer() {
    let app = XCUIApplication()
    app.launchArguments = ["--route", "typemeal", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment = ["CHECK_GOALS": "yes", "CHECK_OFFER": "typed"]
    app.launch()
    let field = app.textFields["typed.note"]
    tap(field)
    field.typeText("salmon")
    tap(app.buttons["Estimate meal"])
    tap(app.buttons["Add to Today"])
    XCTAssertTrue(app.staticTexts["Love your first log?"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["Love your first scan?"].exists)
    Thread.sleep(forTimeInterval: 1.2)
    capture("First typed offer")
  }

  func testManualReviewSurvivesBackgroundAndRelaunch() {
    let app = captureMeal()
    let add = app.buttons["Add to Today"]
    XCTAssertTrue(add.waitForExistence(timeout: 8))
    Thread.sleep(forTimeInterval: 16)
    XCTAssertTrue(add.isHittable)
    XCUIDevice.shared.press(.home)
    app.activate()
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    app.terminate()
    app.launchArguments = ["--route", "home", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment = [:]
    app.launch()
    XCTAssertTrue(add.waitForExistence(timeout: 8))
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").exists)
    capture("Recovered review")
    tap(add)
    let logged = button(app, containing: "Salmon bowl, Protein")
    XCTAssertTrue(logged.waitForExistence(timeout: 6))
    app.terminate()
    app.launch()
    XCTAssertTrue(logged.waitForExistence(timeout: 6))
    XCTAssertFalse(add.exists)
  }

  func testCameraPhotoHasNoArtworkButton() {
    // Only the Fast fixture simulates a menu screenshot.
    let app = launch("camera", camera: "frame", mode: "accurate", paidEditor: true)
    tap(app.buttons["Take Photo"])
    tap(button(app, containing: "Salmon bowl"))
    XCTAssertTrue(app.buttons["detail.confirm"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["detail.photo"].exists)
    capture("Original camera photo")
    tap(app.buttons["detail.confirm"])
    tap(button(app, containing: "Salmon bowl, Protein"))
    XCTAssertTrue(app.buttons["Undo log"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["detail.photo"].exists)
  }

  private func assertPhotoMenuClearOfPanel(_ app: XCUIApplication) {
    let menu = app.buttons["detail.photo"]
    let status = app.staticTexts["Meal preview"]
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    XCTAssertTrue(menu.isHittable)
    XCTAssertGreaterThanOrEqual(menu.frame.height.rounded(), 44)
    // Status starts 20 pt inside the panel. Leave at least 9 pt above it,
    // allowing for rounding to the accessibility frame.
    XCTAssertGreaterThanOrEqual(status.frame.minY - menu.frame.maxY, 29)
    XCTAssertGreaterThanOrEqual(app.frame.maxX - menu.frame.maxX, 13)
  }

  func testChooseOriginalInPhotoDetail() {
    let app = captureMeal()
    tap(button(app, containing: "Salmon bowl"))
    assertPhotoMenuClearOfPanel(app)
    capture("Menu photo")
    tap(app.buttons["detail.photo"])
    tap(app.buttons["Original"])
    assertPhotoMenuClearOfPanel(app)
    capture("Original photo")
    tap(app.buttons["detail.confirm"])
    tap(button(app, containing: "Salmon bowl, Protein"))
    let photo = app.buttons["detail.photo"]
    XCTAssertTrue(photo.waitForExistence(timeout: 5))
    XCTAssertTrue(photo.label.contains("Original"))
    tap(photo)
    tap(app.buttons["Menu photo"])
    XCTAssertTrue(photo.label.contains("Menu photo"))
    capture("Saved menu photo")
  }

  func testConfirmFromPhotoDetail() {
    let app = captureMeal(dark: true, prior: true)
    tap(button(app, containing: "Salmon bowl"))
    let confirm = app.buttons["detail.confirm"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 6))
    XCTAssertTrue(app.frame.contains(confirm.frame))
    XCTAssertFalse(app.buttons["detail.discard"].frame.intersects(confirm.frame))
    capture("Dark preview")
    tap(confirm)
    let saved = button(app, containing: "Salmon bowl, Protein")
    tap(saved)
    XCTAssertTrue(app.staticTexts["774 calories left"].waitForExistence(timeout: 5))
    tap(app.buttons["Undo log"])
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
    XCTAssertFalse(saved.exists)
  }

  func testLargeTextPhotoDetails() {
    let app = captureMeal(dark: true, large: true)
    tap(button(app, containing: "Salmon bowl"))
    assertPhotoMenuClearOfPanel(app)
    capture("Large menu photo")
    tap(app.buttons["Ingredients"])
    XCTAssertTrue(app.staticTexts["ingredient.0"].waitForExistence(timeout: 5))
    app.swipeUp()
    capture("Large text")
    XCTAssertTrue(app.staticTexts["ingredient.2"].label.contains("45"))
    tap(app.buttons["detail.discard"])
  }

  func testRescanFromReviewAndLoggedTotals() {
    let app = launch("camera", camera: "frame", paidEditor: true)
    tap(app.buttons["Take Photo"])
    tap(app.buttons["Fix estimate"])
    XCTAssertTrue(app.buttons["I skipped the avocado"].waitForExistence(timeout: 6))
    capture("Editor")
    tap(app.buttons["correction.rescan"])
    capture("Rescan modes")
    tap(app.buttons["correction.rescan.accurate"])
    tap(button(app, containing: "Add to Today"))
    XCTAssertTrue(button(app, containing: "Salmon bowl, Protein").waitForExistence(timeout: 6))
    let total = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "546", "calories logged")).firstMatch
    XCTAssertTrue(total.waitForExistence(timeout: 6))
    capture("Total logged")
    tap(button(app, containing: "Salmon bowl, Protein"))
    tap(app.buttons["Undo log"])
    XCTAssertTrue(app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "0", "calories logged")).firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(total.exists)
    capture("Empty total")
  }

  func testPreparationIsOptionalAndEditable() {
    let app = captureMeal()
    XCTAssertFalse(app.buttons["With oil"].exists)
    tap(app.buttons["Fix estimate"])
    let note = app.textFields["correction.note"]
    let apply = app.buttons["Apply"]
    XCTAssertTrue(app.buttons["I skipped the avocado"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["With oil"].exists)
    tap(app.buttons["More options"])
    XCTAssertFalse(app.buttons["More options"].exists)
    let neither = tap(app.buttons["No oil or butter"])
    XCTAssertTrue(neither.isSelected)
    let oil = tap(app.buttons["With oil"])
    XCTAssertTrue(oil.isSelected)
    XCTAssertFalse(neither.isSelected)
    XCTAssertNotEqual(note.value as? String, "With oil")
    XCTAssertTrue(apply.isEnabled)
    tap(oil)
    XCTAssertFalse(apply.isEnabled)
    let butter = tap(app.buttons["With butter"])
    XCTAssertTrue(butter.isSelected)
    tap(note)
    note.typeText("1 tsp")
    XCTAssertTrue((note.value as? String)?.contains("1 tsp") == true)
    tap(app.buttons["Cancel"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").waitForExistence(timeout: 6))
    tap(app.buttons["Not now"])
  }

  private func checkScanIntroduction(_ app: XCUIApplication) {
    let message = app.descendants(matching: .any)["guide.allowance"].firstMatch
    XCTAssertTrue(message.waitForExistence(timeout: 5))
    XCTAssertTrue(message.label.contains("3 free scans"))
    Thread.sleep(forTimeInterval: 1.4)
    capture("Daily scan count")
    XCTAssertTrue(message.wait(for: \.label, toEqual: "This one’s on us!", timeout: 5))
    Thread.sleep(forTimeInterval: 0.6)
    capture("First scan credit")
    XCTAssertTrue(message.waitForNonExistence(timeout: 4))
    XCTAssertEqual(app.buttons["Scan mode Fast"].firstMatch.value as? String, "3")
  }

  func testFirstMealWithoutEditing() {
    let app = launch("home", camera: "frame", firstMeal: true)
    tap(app.buttons["Add meal"])
    tap(app.buttons["Take Photo"])
    XCTAssertTrue(app.buttons["Close Camera"].waitForExistence(timeout: 8))
    tap(app.buttons["Take Photo"])
    tap(app.buttons["Add to Today"], timeout: 15)
    checkScanIntroduction(app)
  }

  func testFirstMealWalkthrough() {
    let app = launch("home", camera: "frame", firstMeal: true)
    let close = app.buttons["guide.close"]
    XCTAssertTrue(close.waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["Log a meal"].exists)
    capture("Guide plus")
    tap(app.buttons["Add meal"])
    XCTAssertTrue(app.buttons["Choose Photo"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Type Food"].isHittable)
    XCTAssertTrue(close.exists)
    capture("Guide methods")
    tap(app.buttons["Take Photo"])
    let shutter = app.buttons["Take Photo"]
    XCTAssertTrue(app.buttons["Close Camera"].waitForExistence(timeout: 8))
    capture("Guide framing")
    tap(shutter)
    XCTAssertTrue(button(app, containing: "Salmon bowl").waitForExistence(timeout: 15))
    Thread.sleep(forTimeInterval: 1.55)
    capture("Guide review")
    tap(app.buttons["Fix estimate"])
    tap(app.buttons["Half"])
    tap(app.buttons["Apply"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 273").waitForExistence(timeout: 6))
    Thread.sleep(forTimeInterval: 1.4)
    capture("Guide after correction")
    tap(app.buttons["Not now"])
    checkScanIntroduction(app)
    tap(app.buttons["Add meal"])
    XCTAssertFalse(close.exists)
    tap(app.buttons["Close scan actions"])
  }

  func testFirstMealAndRepeatedScanMenu() {
    let app = launch("home", camera: "frame", firstMeal: true)
    tap(app.buttons["guide.close"])
    tap(app.buttons["Add meal"])
    XCTAssertFalse(app.buttons["guide.close"].exists)
    tap(app.buttons["Take Photo"])
    let closeCamera = app.buttons["Close Camera"]
    // Wait until capture controls are ready before dismissing the camera.
    let readyToShoot = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true AND enabled == true"),
                                                object: app.buttons["Take Photo"])
    XCTAssertEqual(XCTWaiter.wait(for: [readyToShoot], timeout: 10), .completed)
    tap(closeCamera)
    let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: closeCamera)
    XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 7), .completed)
    for _ in 0..<4 {
      let add = app.buttons["Add meal"]
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: add)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
      tap(add)
      XCTAssertTrue(app.buttons["Type Food"].waitForExistence(timeout: 4))
      XCTAssertTrue(app.buttons["Choose Photo"].isHittable)
      XCTAssertTrue(app.buttons["Take Photo"].isHittable)
      tap(app.buttons["Close scan actions"])
    }
  }

  func testCorrectionPortionAndCancel() {
    let app = captureMeal()
    tap(button(app, containing: "Salmon bowl"))
    tap(app.scrollViews.buttons["Fix estimate"])
    let rescan = app.buttons["Apply"]
    XCTAssertTrue(rescan.waitForExistence(timeout: 6))
    XCTAssertFalse(rescan.isEnabled)
    let question = app.buttons["I skipped the avocado"]
    XCTAssertTrue(question.waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["Three quarters"].exists)
    XCTAssertEqual(app.buttons["Three quarters"].frame.height, app.buttons["Half"].frame.height, accuracy: 1)
    XCTAssertTrue(app.buttons["One quarter"].exists)
    XCTAssertFalse(app.buttons["Double"].exists)
    capture("Fix estimate")
    tap(question)
    XCTAssertTrue(rescan.isEnabled)
    let note = app.textFields["correction.note"]
    XCTAssertTrue(question.isSelected)
    XCTAssertNotEqual(note.value as? String, question.label)
    XCTAssertTrue(app.staticTexts["I only ate"].exists)
    XCTAssertEqual(note.label, "What was different?")
    capture("Selected question")
    tap(question)
    XCTAssertFalse(rescan.isEnabled)
    tap(app.buttons["Half"])
    XCTAssertTrue(rescan.isEnabled)
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "273 calories")
    capture("Change portion")
    tap(app.buttons["Reset"])
    XCTAssertFalse(rescan.isEnabled)
    tap(app.buttons["Three quarters"])
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "410 calories")
    tap(app.buttons["One quarter"])
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "137 calories")
    tap(app.buttons["One quarter"])
    XCTAssertFalse(rescan.isEnabled)
    tap(app.buttons["Cancel"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").waitForExistence(timeout: 6))
    tap(app.buttons["Not now"])
  }

  func testSavedMealPortionCorrection() {
    let app = captureMeal()
    tap(button(app, containing: "Add to Today"))
    tap(button(app, containing: "Salmon bowl, Protein"))
    tap(app.scrollViews.buttons["Fix estimate"])
    tap(app.buttons["Half"])
    tap(app.buttons["Apply"])
    let saved = button(app, containing: "Salmon bowl, Protein")
    tap(saved)
    tap(app.scrollViews.buttons["Fix estimate"])
    XCTAssertTrue(app.buttons["Half"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Half"].isSelected)
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "273 calories")
    XCTAssertFalse(app.buttons["Apply"].isEnabled)
    tap(app.buttons["Reset"])
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "546 calories")
    tap(app.buttons["Apply"])
    XCTAssertTrue(saved.waitForExistence(timeout: 5))
  }

  func testFailedPhotoCorrectionRestoresOriginal() {
    let app = captureMeal()
    tap(app.buttons["Fix estimate"])
    let field = app.textFields["correction.note"]
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    field.tap()
    field.typeText("reject")
    let keyboard = app.keyboards.firstMatch
    let hadKeyboard = keyboard.exists
    let apply = app.buttons["Apply"]
    let before = apply.frame
    tap(apply)
    let error = app.staticTexts["correction.retryMessage"]
    XCTAssertTrue(error.waitForExistence(timeout: 5))
    XCTAssertTrue(error.label.contains("busy"))
    XCTAssertFalse(app.alerts.firstMatch.exists)
    XCTAssertEqual(field.value as? String, "reject")
    if hadKeyboard { XCTAssertTrue(keyboard.exists) }
    let retry = app.buttons["Try again"]
    XCTAssertTrue(retry.isHittable && field.isHittable)
    XCTAssertEqual(retry.frame.midY, before.midY, accuracy: 4)
    capture("Edit retry in place")
    tap(app.buttons["correction.clear"])
    XCTAssertFalse(error.exists)
    XCTAssertTrue(apply.exists && !apply.isEnabled)
    tap(app.buttons["Cancel"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").waitForExistence(timeout: 6))
    tap(app.buttons["Not now"])
  }

  func testInlineEditRetriesTheSameNoteAfterBusy() {
    let app = captureMeal(dark: true, large: true)
    tap(app.buttons["Fix estimate"])
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("Brown rice instead")
    let keyboard = app.keyboards.firstMatch
    let hadKeyboard = keyboard.exists
    tap(app.buttons["Apply"])
    let retry = app.buttons["Try again"]
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    XCTAssertFalse(app.alerts.firstMatch.exists)
    XCTAssertEqual(note.value as? String, "Brown rice instead")
    XCTAssertTrue(note.isHittable && retry.isHittable)
    XCTAssertLessThanOrEqual(note.frame.maxY, retry.frame.minY)
    if hadKeyboard {
      XCTAssertTrue(keyboard.exists)
      XCTAssertLessThanOrEqual(retry.frame.maxY, keyboard.frame.minY + 1)
    }
    capture("Retry with larger type")
    tap(retry)
    XCTAssertTrue(button(app, containing: "Brown rice bowl, 559").waitForExistence(timeout: 7))
    tap(app.buttons["Not now"])
  }

  func testCombinedPortionSuggestionAndNote() {
    let app = captureMeal()
    tap(app.buttons["Fix estimate"])
    let avocado = app.buttons["I skipped the avocado"]
    XCTAssertTrue(avocado.waitForExistence(timeout: 6))
    XCTAssertEqual(avocado.value as? String, "-72 cal")
    tap(app.buttons["Half"])
    tap(avocado)
    XCTAssertEqual(avocado.value as? String, "-36 cal")
    XCTAssertEqual(app.buttons["I had half the rice"].value as? String, "-52 cal")
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "237 calories")
    capture("Combined edit")
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("Brown rice")
    let updated = app.staticTexts["correction.calories"]
    XCTAssertTrue(updated.wait(for: \.label, toEqual: "240 calories", timeout: 4))
    let portion = app.staticTexts["correction.portion"]
    XCTAssertTrue(portion.exists)
    let portionLabel = portion.label
    XCTAssertLessThanOrEqual(portion.frame.maxY, updated.frame.minY)
    if app.frame.height < 830, app.keyboards.firstMatch.exists {
      XCTAssertFalse(avocado.exists, "Hide clipped suggestions above the compact keyboard")
    }
    capture("Edit with keyboard")
    let back = app.buttons["correction.keyboard"]
    let apply = app.buttons["Apply"]
    XCTAssertTrue(back.isHittable && note.isHittable && apply.isHittable)
    XCTAssertLessThan(note.frame.maxY, apply.frame.minY)
    XCTAssertGreaterThanOrEqual(app.buttons["Cancel"].frame.minY, 0)
    if app.keyboards.firstMatch.exists {
      XCTAssertLessThanOrEqual(apply.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
    }
    tap(app.buttons["correction.clear"])
    XCTAssertEqual(app.staticTexts["correction.calories"].label, "237 calories")
    tap(back)
    XCTAssertTrue(avocado.waitForExistence(timeout: 5))
    XCTAssertTrue(avocado.isSelected && app.buttons["Half"].isSelected)
    XCTAssertEqual(portion.label, portionLabel)
    XCTAssertLessThanOrEqual(portion.frame.maxY, updated.frame.minY)
    tap(note)
    note.typeText("Brown rice")
    tap(app.buttons["Apply"])
    XCTAssertTrue(button(app, containing: "Salmon with brown rice, 240").waitForExistence(timeout: 8))
    tap(app.buttons["Not now"])
  }

  func testInlineEditKeepsDraftAndCanCancel() {
    let app = captureMeal()
    tap(app.buttons["Fix estimate"])
    let first = app.buttons["I skipped the avocado"]
    let second = app.buttons["I had half the rice"]
    tap(first)
    tap(second)
    XCTAssertTrue(first.isSelected && second.isSelected)
    tap(first)
    XCTAssertTrue(second.isSelected)
    tap(second)
    let note = app.textFields["correction.note"]
    tap(note)
    note.typeText("wait for edit")
    let before = note.frame
    let keptKeyboard = app.keyboards.firstMatch.exists
    tap(app.buttons["Apply"])
    XCTAssertTrue(app.staticTexts["Updating…"].waitForExistence(timeout: 3))
    XCTAssertEqual(note.value as? String, "wait for edit")
    XCTAssertEqual(note.frame.minY, before.minY, accuracy: 4)
    if keptKeyboard { XCTAssertTrue(app.keyboards.firstMatch.exists) }
    XCTAssertFalse(first.exists && first.isEnabled)
    XCTAssertFalse(second.exists && second.isEnabled)
    capture("Applying edit")
    tap(app.buttons["Cancel"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 546").waitForExistence(timeout: 6))
    tap(app.buttons["Not now"])
  }

  func testPreviewCorrectionAndUndo() {
    let app = captureMeal(dark: true)
    tap(app.buttons["Fix estimate"])
    let field = app.textFields["correction.note"]
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    field.tap()
    field.typeText("half portion")
    capture("Correction note")
    tap(app.buttons["Apply"])
    let corrected = button(app, containing: "Half salmon bowl")
    XCTAssertTrue(corrected.waitForExistence(timeout: 8))
    XCTAssertTrue(corrected.label.contains("273"))
    capture("Corrected preview")
    tap(button(app, containing: "Add to Today"))
    // The correction is the second scan. There should still be one left.
    XCTAssertFalse(app.buttons["offer.close"].waitForExistence(timeout: 1.2))
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
    tap(button(app, containing: "Half salmon bowl"))
    capture("Saved correction")
    tap(app.buttons["Undo log"])
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 6))
    XCTAssertFalse(button(app, containing: "Half salmon bowl").exists)
  }

  func testDailyPlanOpensHome() {
    let app = launch("blueprint", dark: true)
    XCTAssertTrue(app.staticTexts["Your daily plan"].waitForExistence(timeout: 5))
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["Today’s meals"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Your daily plan"].exists)

    // The first render with a persisted profile builds the journal directly.
    // A forced route would start on Welcome and miss this launch path.
    app.terminate()
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment = [:]
    app.launch()
    XCTAssertTrue(app.staticTexts["Today’s meals"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["Add meal"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.state, .runningForeground)
  }

  func testSetupAnswerRows() {
    let app = launch("activity", large: true)
    let ruler = app.otherElements["Target weight"]
    for title in ["Intense daily training", "Lose Weight", "1.5 lb / week"] {
      if title == "1.5 lb / week" {
        XCTAssertTrue(ruler.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Continue"].isEnabled)
        ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
          .withOffset(CGVector(dx: 0, dy: 84)).tap()
        XCTAssertEqual(ruler.value as? String, "162 lb")
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        capture("Target weight")
        tap(app.buttons["Continue"])
        XCTAssertTrue(app.staticTexts["Choose your pace"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Losing 3 lbs is completely possible!"].exists)
        tap(app.buttons["Back"])
        XCTAssertTrue(ruler.waitForExistence(timeout: 5))
        XCTAssertEqual(ruler.value as? String, "162 lb")
        tap(app.buttons["Continue"])
        capture("Target pace")
      }
      let answer = app.buttons[title]
      XCTAssertTrue(answer.waitForExistence(timeout: 5))
      XCTAssertGreaterThanOrEqual(answer.frame.height.rounded(), 68)
      answer.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.91)).tap()
      XCTAssertTrue(answer.isSelected)
      tap(app.buttons["Continue"])
    }
    XCTAssertTrue(app.staticTexts["Losing 3 lbs is completely possible!"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Choose your pace"].exists)
    RunLoop.current.run(until: Date().addingTimeInterval(1.1))
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "2 weeks")).firstMatch.exists)
    capture("Target confirmation")
    tap(app.buttons["Back"])
    XCTAssertTrue(app.buttons["1.5 lb / week"].isSelected)
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    let estimate = app.staticTexts["plan.weightTimeline"]
    XCTAssertTrue(estimate.waitForExistence(timeout: 15))
    XCTAssertEqual(estimate.label, "162 lb in about 2 weeks")
    RunLoop.current.run(until: Date().addingTimeInterval(1.15))
    capture("Saved plan")
    tap(app.buttons["Back"])
    tap(app.buttons["0.5 lb / week"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    XCTAssertTrue(estimate.waitForExistence(timeout: 15))
    XCTAssertEqual(estimate.label, "162 lb in about 6 weeks")
    tap(app.buttons["Back"])
    tap(app.buttons["Back"])
    XCTAssertTrue(ruler.waitForExistence(timeout: 5))
    XCTAssertEqual(ruler.value as? String, "162 lb")
    tap(app.buttons["Back"])
    XCTAssertTrue(app.buttons["Lose Weight"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Lose Weight"].isSelected)
  }

  func testProfileWeightTarget() {
    let app = launch("profile")
    let target = app.buttons["weight.target"]
    XCTAssertTrue(target.waitForExistence(timeout: 7))
    XCTAssertTrue(app.buttons["Daily goals"].exists)
    tap(target)
    let input = app.textFields["Target weight"]
    XCTAssertTrue(input.waitForExistence(timeout: 6))
    if let existing = input.value as? String, !existing.isEmpty, existing != input.placeholderValue {
      input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
    }
    input.typeText("152")
    let update = app.buttons["Update weight"]
    tap(update.exists ? update : app.buttons["Save weight"])
    XCTAssertTrue(target.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Daily goals"].exists)
    capture("Profile target")
    tap(target)
    XCTAssertTrue(input.waitForExistence(timeout: 5))
    XCTAssertEqual(input.value as? String, "152")
    tap(app.buttons["Delete entry"])
    tap(app.buttons["Delete weight"])
    XCTAssertTrue(target.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Daily goals"].exists)
  }

  func testMetricWeightTargetAndMaintenance() {
    let app = launch("body", dark: true)
    tap(app.buttons["Metric"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Intense daily training"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Build & Gain"])
    tap(app.buttons["Continue"])
    let ruler = app.otherElements["Target weight"]
    XCTAssertTrue(ruler.waitForExistence(timeout: 5))
    XCTAssertEqual(ruler.value as? String, "75 kg")
    ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
      .withOffset(CGVector(dx: 0, dy: -84)).tap()
    XCTAssertEqual(ruler.value as? String, "78 kg")
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    capture("Gain target")
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["Choose your pace"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Gaining 3 kg is completely possible!"].exists)
    RunLoop.current.run(until: Date().addingTimeInterval(0.35))
    capture("Gain pace")
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["Gaining 3 kg is completely possible!"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Choose your pace"].exists)
    RunLoop.current.run(until: Date().addingTimeInterval(1.1))
    XCTAssertTrue(app.staticTexts["Progress starts slowly as you build new habits."].exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "13 weeks")).firstMatch.exists)
    capture("Gain confirmation")
    tap(app.buttons["Continue"])
    let estimate = app.staticTexts["plan.weightTimeline"]
    XCTAssertTrue(estimate.waitForExistence(timeout: 15))
    XCTAssertEqual(estimate.label, "78 kg in about 13 weeks")
    RunLoop.current.run(until: Date().addingTimeInterval(1.15))
    capture("Gain plan")
    tap(app.buttons["Back"])
    tap(app.buttons["Back"])
    tap(app.buttons["Back"])
    tap(app.buttons["Lose Weight"])
    tap(app.buttons["Continue"])
    XCTAssertTrue(ruler.waitForExistence(timeout: 5))
    XCTAssertEqual(ruler.value as? String, "75 kg")
    tap(app.buttons["Back"])
    tap(app.buttons["Maintain Weight"])
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["Your daily plan"].waitForExistence(timeout: 15))
    XCTAssertFalse(estimate.exists)
  }

  func testOnboardingFlickCarriesPastFingerTravel() {
    let app = launch("age")
    let age = app.otherElements["Age"]
    XCTAssertTrue(age.waitForExistence(timeout: 6))
    let center = age.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    center.withOffset(CGVector(dx: 0, dy: 70)).press(
      forDuration: 0.07, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -70)),
      withVelocity: XCUIGestureVelocity(rawValue: 1200), thenHoldForDuration: 0)
    // The finger travels fewer than two rows. The old braking stopped at 29.
    // Allow variation in the simulator's delivered velocity and frame rate.
    let passed = NSPredicate { _, _ in
      let value = age.value as? String ?? ""
      return (Int(value.prefix(while: { $0.isNumber })) ?? 0) >= 31
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: passed, object: nil)],
                                  timeout: 4), .completed)
  }

  func testOnboardingTouchTargets() {
    let app = launch("age", dark: true)
    func control(_ title: String) -> XCUIElement {
      let element = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", title)).firstMatch
      XCTAssertTrue(element.waitForExistence(timeout: 5))
      return element
    }
    func offset(_ element: XCUIElement, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .withOffset(CGVector(dx: x, dy: y))
    }

    let age = control("Age")
    offset(age, -90, 74).tap()
    XCTAssertEqual(age.value as? String, "27 years old")
    tap(app.buttons["Continue"])
    let metric = app.buttons["Metric"]
    XCTAssertTrue(metric.waitForExistence(timeout: 6))
    for button in [app.buttons["US"], metric, app.buttons["Back"], app.buttons["Continue"]] {
      XCTAssertGreaterThanOrEqual(button.frame.height.rounded(), 48)
      XCTAssertGreaterThanOrEqual(button.frame.width.rounded(), 48)
    }
    let height = control("Height")
    let weight = control("Weight")
    offset(height, 20, 64).tap()
    XCTAssertEqual(height.value as? String, "5′ 9″")
    offset(height, 0, 58).press(
      forDuration: 0.12, thenDragTo: offset(height, -48, 58), withVelocity: .slow,
      thenHoldForDuration: 0.15)
    XCTAssertEqual(height.value as? String, "5′ 10″")
    offset(height, height.frame.width / 2 - 26, -24).tap()
    XCTAssertEqual(height.value as? String, "5′ 11″")
    offset(weight, -108, 64).tap()
    XCTAssertEqual(weight.value as? String, "162 lb")
    offset(metric, 0, -20).tap()
    XCTAssertEqual(height.value as? String, "180 cm")
    XCTAssertEqual(weight.value as? String, "73 kg")
    offset(height, 0, -24).press(
      forDuration: 0.12, thenDragTo: offset(height, -44, -24), withVelocity: .slow,
      thenHoldForDuration: 0.15)
    XCTAssertEqual(height.value as? String, "181 cm")
    offset(height, 26 - height.frame.width / 2, -24).tap()
    XCTAssertEqual(height.value as? String, "180 cm")
    tap(app.buttons["US"])
    XCTAssertEqual(weight.value as? String, "162 lb")
    tap(metric)
    offset(weight, weight.frame.width / 2 - 26, -24).tap()
    XCTAssertEqual(weight.value as? String, "74 kg")
    offset(weight, 0, -24).press(
      forDuration: 0.12, thenDragTo: offset(weight, 36, -24), withVelocity: .slow,
      thenHoldForDuration: 0.15)
    XCTAssertEqual(weight.value as? String, "73 kg")
    tap(app.buttons["US"])
    XCTAssertEqual(weight.value as? String, "161 lb")
    offset(weight, 0, -24).press(
      forDuration: 0.12, thenDragTo: offset(weight, -36, -24), withVelocity: .slow,
      thenHoldForDuration: 0.15)
    XCTAssertEqual(weight.value as? String, "162 lb")
    XCTAssertEqual(height.value as? String, "5′ 11″")
    capture("Rulers")
    tap(app.buttons["Back"])
    XCTAssertEqual(control("Age").value as? String, "27 years old")
  }

  func testProfileAndSettingsScrollClearOfDock() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--route", "profile", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    app.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "yes"
    app.launch()
    let dock = app.buttons["Add meal"].firstMatch
    let settings = app.buttons["Settings"].firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 8))

    // A button underneath the glass may report isHittable but activate a tab.
    func checkBottom(_ button: XCUIElement) {
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      app.swipeUp(velocity: .fast)
      XCTAssertTrue(button.isHittable)
      XCTAssertLessThan(button.frame.maxY, dock.frame.minY)
    }

    checkBottom(app.buttons["Restore purchases"].firstMatch)
    app.swipeDown(velocity: .fast)
    settings.tap()
    let reset = app.buttons["Reset App"].firstMatch
    checkBottom(reset)
    capture("Settings above dock")
    reset.tap()
    tap(app.alerts["Reset MacroScan?"].buttons["Cancel"])
    tap(app.buttons["Privacy & Data"].firstMatch)
    let delete = app.buttons["Delete Account"].firstMatch
    checkBottom(delete)
    delete.tap()
    tap(app.alerts["Delete Account?"].buttons["Cancel"])
  }

  func testResetAppConfirmation() {
    let app = launch("settings", dark: true, prior: true)
    let reset = app.buttons["Reset App"]
    XCTAssertTrue(reset.waitForExistence(timeout: 7))
    if !reset.isHittable { app.swipeUp() }
    tap(reset)
    let prompt = app.alerts["Reset MacroScan?"]
    tap(prompt.buttons["Cancel"])
    XCTAssertTrue(reset.isHittable)
    tap(reset)
    capture("Confirm reset")
    tap(prompt.buttons["Reset App"])
    XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 6))
    XCTAssertFalse(reset.exists)
    capture("After reset")
  }

  func testPracticeRetryAndReturn() {
    let app = launch("welcome", dark: true, large: true)
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["A photo vs. a scale"].waitForExistence(timeout: 5))
    tap(app.buttons["Continue"])
    tap(app.buttons["Back"])
    XCTAssertTrue(app.staticTexts["A photo vs. a scale"].waitForExistence(timeout: 5))
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Take practice photo"])
    let retry = app.buttons["Try again"]
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    XCTAssertTrue(retry.isHittable)
    assertEstimateCard(app)
    tap(retry)
    tap(app.buttons["Take practice photo"])
    tap(app.buttons["Not now"])
    tap(app.buttons["Build my plan"])
    XCTAssertTrue(app.staticTexts["Choose your gender"].waitForExistence(timeout: 5))
    tap(app.buttons["Back"])
    XCTAssertTrue(app.buttons["Build my plan"].waitForExistence(timeout: 5))
    tap(app.buttons["Back"])
    XCTAssertTrue(app.buttons["Take practice photo"].waitForExistence(timeout: 5))
  }

  func testPracticeCanLeaveDuringProcessing() {
    let app = launch("welcome")
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Take practice photo"])
    tap(app.buttons["Back"])
    XCTAssertTrue(app.staticTexts["Even labels are estimates."].waitForExistence(timeout: 4))
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.buttons["Take practice photo"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Inspecting photo"].exists)
    XCTAssertFalse(button(app, containing: "Add to Today").exists)
  }

  func testPracticeServingChangeUsesLocalReviewOnly() {
    let app = launch("welcome")
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Continue"])
    tap(app.buttons["Take practice photo"])
    tap(app.buttons["Fix estimate"])
    tap(app.buttons["Half"])
    tap(app.buttons["Apply"])
    XCTAssertTrue(button(app, containing: "Salmon bowl, 361").waitForExistence(timeout: 5))
    tap(app.buttons["Not now"])
    tap(app.buttons["Build my plan"])
    XCTAssertTrue(app.staticTexts["Choose your gender"].waitForExistence(timeout: 5))
  }

  func testLeavingMessagesCancelsRating() {
    let app = launch("privacy")
    tap(app.buttons["Build my plan"])
    XCTAssertTrue(app.staticTexts["Choose your gender"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Not Now"].waitForExistence(timeout: 7))
    XCTAssertTrue(app.buttons["Female"].isHittable)
  }

  func testWelcomeBackAndForward() {
    let app = launch("welcome")
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["A photo vs. a scale"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.staticTexts["Before we start"].exists)
    XCTAssertTrue(app.descendants(matching: .any)["Weighed ingredients, 303 calories"].exists)
    XCTAssertTrue(app.descendants(matching: .any)["Photo scans, 309 calories"].exists)
    let title = app.staticTexts["A photo vs. a scale"]
    let copy = app.staticTexts["We weighted, measured, and scanned a bunch of the same dishes, and found on average, macroscan is 6 calories off!"]
    XCTAssertTrue(copy.waitForExistence(timeout: 3))
    XCTAssertLessThan(title.frame.minX, 30)
    XCTAssertLessThan(title.frame.minY, app.frame.height * 0.27)
    XCTAssertGreaterThan(copy.frame.minY, app.descendants(matching: .any)["Photo scans, 309 calories"].frame.maxY)
    XCTAssertFalse(app.staticTexts["Average calories across 48 meals"].exists)
    XCTAssertFalse(app.buttons["How we tested"].exists)
    capture("Accuracy")
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["Even labels are estimates."].waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any)["250 calories on the label. Up to 300 calories per serving on average."].exists)
    XCTAssertFalse(app.buttons["How we tested"].exists)
    XCTAssertTrue(app.staticTexts["The FDA allows all nutrition labels to be up to 20% off! That's way more than MacroScan’s 2%!"].exists)
    capture("Nutrition label")
    tap(app.buttons["Continue"])
    let shutter = app.buttons["Take practice photo"]
    XCTAssertTrue(shutter.waitForExistence(timeout: 6))
    XCTAssertGreaterThanOrEqual(shutter.frame.width, 74)
    XCTAssertTrue(app.staticTexts["Fit the whole dish in the frame, including any sides, sauces and drinks."].exists)
    XCTAssertEqual(app.staticTexts["Try a practice scan"].frame.minX, 22, accuracy: 2)
    capture("Practice camera")
    tap(shutter)
    let progress = app.staticTexts["Inspecting photo"]
    XCTAssertTrue(progress.waitForExistence(timeout: 3))
    XCTAssertFalse(button(app, containing: "Add to Today").exists)
    capture("Processing")
    XCTAssertFalse(app.staticTexts["Scan complete"].waitForExistence(timeout: 1.7))
    XCTAssertTrue(button(app, containing: "Salmon bowl, 721").waitForExistence(timeout: 6))
    XCTAssertFalse(progress.exists)
    let add = button(app, containing: "Add to Today")
    XCTAssertTrue(add.isHittable && app.buttons["Not now"].isHittable)
    assertEstimateCard(app)
    capture("Practice estimate")
    tap(add)
    XCTAssertTrue(app.staticTexts["One big favor"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Build my plan"].isHittable)
    XCTAssertTrue(app.staticTexts["Would you take a second to rate us?"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.staticTexts["Ready to build your daily plan?"].exists)
    XCTAssertFalse(app.staticTexts["Your meals stay right on this iPhone."].exists)
    for text in [
      "This app is made by humans, for humans.",
      "There’s never ANY ads.",
      "We have a super generous free tier.",
      "And, we never sell your data to ANYONE."
    ] {
      XCTAssertTrue(app.staticTexts[text].exists, text)
    }
    capture("Privacy")
    XCTAssertFalse(app.buttons["Not Now"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["Sure, I’ll rate you"].isHittable)
    tap(app.buttons["Build my plan"])
    XCTAssertTrue(app.staticTexts["Choose your gender"].waitForExistence(timeout: 6))
    let answer = app.buttons["Female"]
    XCTAssertGreaterThanOrEqual(answer.frame.height.rounded(), 68)
    answer.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.06)).tap()
    XCTAssertTrue(answer.isSelected)
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["How old are you?"].waitForExistence(timeout: 4))
    tap(app.buttons["Back"])
    XCTAssertTrue(app.staticTexts["Choose your gender"].waitForExistence(timeout: 4))
    tap(app.buttons["Continue"])
    XCTAssertTrue(app.staticTexts["How old are you?"].waitForExistence(timeout: 4))
  }

  func testScanDebugModeToggleAndVisualInspector() {
    // 1. Must NOT be visible outside TestFlight
    let nonTF = XCUIApplication()
    nonTF.launchArguments = ["--route", "settings", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    nonTF.launchEnvironment["CHECK_GOALS"] = "yes"
    nonTF.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "no"
    nonTF.launch()
    XCTAssertTrue(nonTF.staticTexts["Scan mode"].waitForExistence(timeout: 8))
    XCTAssertFalse(nonTF.switches["testflight.debug"].exists)
    nonTF.terminate()

    // 2. Visible on TestFlight, starts off, persists when toggled on
    let settings = XCUIApplication()
    settings.launchArguments = ["--route", "settings", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    settings.launchEnvironment["CHECK_GOALS"] = "yes"
    settings.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "yes"
    settings.launch()
    let debugSwitch = settings.switches["testflight.debug"].firstMatch
    XCTAssertTrue(debugSwitch.waitForExistence(timeout: 8))
    XCTAssertEqual(debugSwitch.value as? String, "0")
    debugSwitch.tap()
    let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: debugSwitch)
    XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 4), .completed)
    capture("Settings Debug Mode On")
    settings.terminate()

    // 3. Full scan flow with LiDAR depth fixture -> open visual Scan Inspector from preview & logged detail
    let app = XCUIApplication()
    app.launchArguments = [
      "--route", "camera", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-ms_appearance", "Light", "-ms_scan_mode", "accurate", "-ms_paid_scan_mode", "accurate",
      "-ms_testflight_scan_debug", "1"
    ]
    app.launchEnvironment["CHECK_GOALS"] = "yes"
    app.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "yes"
    app.launchEnvironment["CHECK_PAID_EDITOR"] = "yes"
    app.launchEnvironment["CHECK_CAMERA"] = "frame"
    app.launchEnvironment["CHECK_DEPTH_FIXTURE"] = "yes"
    app.launch()

    XCTAssertTrue(app.descendants(matching: .any)["camera.debug.lidar"].waitForExistence(timeout: 8))
    capture("Camera Debug Pill")
    tap(app.buttons["Take Photo"])

    let previewDebug = app.buttons["preview.debug"].firstMatch
    XCTAssertTrue(previewDebug.waitForExistence(timeout: 10))
    capture("Preview With Debug Strip")
    tap(previewDebug)

    XCTAssertTrue(app.navigationBars["Scan Inspector"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["debug.export"].waitForExistence(timeout: 4))
    let canvas = app.descendants(matching: .any)["debug.depth.canvas"].firstMatch
    XCTAssertTrue(canvas.waitForExistence(timeout: 6))
    capture("Debug Depth Overlay")

    // Probe the center of the depth canvas
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.descendants(matching: .any)["debug.depth.probe"].waitForExistence(timeout: 4))
    capture("Debug Depth Probe")

    // Switch to Apple Vision and Depth Pro 2 overlays, then Server Grid
    let visionMode = app.buttons["debug.depth.mode.vision"].firstMatch
    XCTAssertTrue(visionMode.waitForExistence(timeout: 4))
    tap(visionMode)
    capture("Debug Vision Depth Overlay")

    let dp2Mode = app.buttons["debug.depth.mode.depth-pro-2"].firstMatch
    XCTAssertTrue(dp2Mode.waitForExistence(timeout: 4))
    tap(dp2Mode)
    capture("Debug Depth Pro 2 Overlay")

    // Switch to Server Grid display mode (directly overlaid over photo with mm cell labels!)
    let gridMode = app.buttons["debug.depth.mode.server-grid"].firstMatch
    XCTAssertTrue(gridMode.waitForExistence(timeout: 4))
    tap(gridMode)
    capture("Debug Server Grid On Photo")

    // Switch to Split A|B Wipe comparison mode to verify pixel-exact alignment
    let splitBtn = app.buttons["debug.depth.split"].firstMatch
    XCTAssertTrue(splitBtn.waitForExistence(timeout: 4))
    tap(splitBtn)
    capture("Debug Split Wipe Compare")

    // Switch to synchronized 2x2 Compare All grid (Photo, LiDAR, Vision, Depth Pro 2)
    let compareAllBtn = app.buttons["debug.depth.view.compare-all"].firstMatch
    XCTAssertTrue(compareAllBtn.waitForExistence(timeout: 4))
    tap(compareAllBtn)
    capture("Debug Compare All 3 Engines")

    // Return to Overlay mode
    let overlayBtn = app.buttons["debug.depth.view.overlay"].firstMatch
    XCTAssertTrue(overlayBtn.waitForExistence(timeout: 4))
    tap(overlayBtn)

    // Scroll to verify 3-Engine Depth Benchmark & Depth Model Results cards
    app.swipeUp()
    XCTAssertTrue(app.staticTexts["3-Engine Depth Benchmark"].waitForExistence(timeout: 6))
    capture("Debug 3-Engine Benchmark")
    app.swipeUp()
    XCTAssertTrue(app.staticTexts["Depth Model Results"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.staticTexts["Server Depth Measurements"].waitForExistence(timeout: 4))
    capture("Debug Depth Model Results")
    app.swipeDown()
    app.swipeDown()

    // Switch to Inputs tab
    let tabs = app.segmentedControls["debug.tabs"].firstMatch
    XCTAssertTrue(tabs.waitForExistence(timeout: 4))
    tap(tabs.buttons["Inputs"])
    XCTAssertTrue(app.staticTexts["Image Sent to Model"].waitForExistence(timeout: 4))
    capture("Debug Inputs")

    // Switch to Payload tab and copy JSON
    tap(tabs.buttons["Payload"])
    XCTAssertTrue(app.staticTexts["POST /scan Payload"].waitForExistence(timeout: 4))
    let copyBtn = app.buttons["debug.payload.copy"].firstMatch
    XCTAssertTrue(copyBtn.waitForExistence(timeout: 4))
    tap(copyBtn)
    capture("Debug Payload")

    // Close inspector and confirm preview was paused & still available
    tap(app.buttons["debug.close"].firstMatch)
    XCTAssertTrue(previewDebug.waitForExistence(timeout: 4))
    tap(button(app, containing: "Add to Today"))

    // Verify Home debug icon exists and MealDetailSheet also exposes Scan Inspector
    XCTAssertTrue(app.buttons["home.debug"].waitForExistence(timeout: 6))
    capture("Home With Debug Icon")
    let loggedRow = button(app, containing: "Depth received")
    XCTAssertTrue(loggedRow.waitForExistence(timeout: 5))
    tap(loggedRow)
    let detailDebug = app.buttons["detail.debug"].firstMatch
    XCTAssertTrue(detailDebug.waitForExistence(timeout: 6))
    let detailExport = app.buttons["detail.debug.export"].firstMatch
    XCTAssertTrue(detailExport.waitForExistence(timeout: 4))
    capture("Logged Meal With Debug Button")
    app.terminate()

    // 4. Verify Dark Mode visual rendering
    let darkApp = XCUIApplication()
    darkApp.launchArguments = [
      "--route", "camera", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      "-ms_appearance", "Dark", "-ms_scan_mode", "accurate", "-ms_paid_scan_mode", "accurate",
      "-ms_testflight_scan_debug", "1"
    ]
    darkApp.launchEnvironment["CHECK_GOALS"] = "yes"
    darkApp.launchEnvironment["CHECK_INTERNAL_DOWNLOAD"] = "yes"
    darkApp.launchEnvironment["CHECK_PAID_EDITOR"] = "yes"
    darkApp.launchEnvironment["CHECK_CAMERA"] = "frame"
    darkApp.launchEnvironment["CHECK_DEPTH_FIXTURE"] = "yes"
    darkApp.launch()
    tap(darkApp.buttons["Take Photo"])
    let darkDebug = darkApp.buttons["preview.debug"].firstMatch
    XCTAssertTrue(darkDebug.waitForExistence(timeout: 10))
    tap(darkDebug)
    XCTAssertTrue(darkApp.navigationBars["Scan Inspector"].waitForExistence(timeout: 6))
    capture("Debug Dark Mode")
  }
}
