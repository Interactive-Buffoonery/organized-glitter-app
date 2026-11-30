import XCTest

@MainActor
final class AnalyticsPreferenceUITests: XCTestCase {
  func testAnalyticsPreferenceSavesToTheAccount() {
    let app = launchFixture()
    let toggle = openPrivacy(app)
    let initialValue = toggle.value as? String
    XCTAssertNotNil(initialValue)
    toggle.switchControl.tap()
    let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", initialValue ?? ""), object: toggle)
    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    let changedValue = toggle.value as? String
    XCTAssertNotEqual(changedValue, initialValue)
    let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", changedValue ?? ""), object: toggle)
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: toggle)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    toggle.switchControl.tap()
    let reset = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", initialValue ?? ""), object: toggle)
    XCTAssertEqual(XCTWaiter.wait(for: [reset], timeout: 5), .completed)
    XCTAssertEqual(toggle.value as? String, initialValue)
  }

  func testLocalPauseShowsSeparateStatusAndKeepsAccountChoice() {
    let app = launchFixture()
    let toggle = openPrivacy(app)
    let initialValue = toggle.value as? String
    let pause = app.buttons["account.pauseAnalytics"]
    for _ in 0..<4 {
      if pause.exists && pause.isHittable { break }
      app.scrollViews["account.list"].swipeUp(velocity: .slow)
    }
    XCTAssertTrue(pause.isHittable)
    pause.tap()
    XCTAssertTrue(app.staticTexts["account.analyticsPaused"].waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, initialValue)
  }

  func testOfflineLocalPauseIsAvailableWhileAccountWritesAreDisabled() {
    let app = launchFixture(offline: true)
    let toggle = openPrivacy(app)
    let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: toggle)
    XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 5), .completed)
    let pause = app.buttons["account.pauseAnalytics"]
    for _ in 0..<4 {
      if pause.exists && pause.isHittable { break }
      app.scrollViews["account.list"].swipeUp(velocity: .slow)
    }
    XCTAssertTrue(pause.isEnabled)
    pause.tap()
    XCTAssertTrue(app.staticTexts["account.analyticsPaused"].waitForExistence(timeout: 5))
    let resume = app.buttons["account.resumeAnalytics"]
    if resume.exists { XCTAssertFalse(resume.isEnabled) }
  }

  func testAnalyticsDetailsAreCollapsedUntilOpened() {
    assertAnalyticsDetails(largeText: false)
  }

  func testPrivacyPreferenceIsReachableAtLargestDynamicType() {
    assertAnalyticsDetails(largeText: true)
  }

  private func assertAnalyticsDetails(largeText: Bool) {
    let app = launchFixture(largeText: largeText)
    let toggle = openPrivacy(app)
    XCTAssertTrue(toggle.switchControl.isHittable)
    XCTAssertEqual(toggle.label, "Share usage analytics")
    let summary = app.staticTexts["account.analyticsSummary"]
    let details = app.buttons["How analytics works"]
    let history = app.staticTexts["account.analyticsHistory"]
    for _ in 0..<6 {
      if summary.exists && summary.isHittable { break }
      app.scrollViews["account.list"].swipeUp(velocity: .slow)
    }
    XCTAssertTrue(summary.isHittable)
    XCTAssertTrue(summary.label.contains("tied to your account"))
    for _ in 0..<6 {
      if details.exists && details.isHittable { break }
      app.scrollViews["account.list"].swipeUp(velocity: .slow)
    }
    XCTAssertTrue(details.isHittable)
    XCTAssertFalse(history.exists)
    let collapsed = XCTAttachment(screenshot: app.screenshot())
    collapsed.name = largeText ? "Analytics collapsed at largest Dynamic Type" : "Analytics collapsed"
    collapsed.lifetime = .keepAlways
    add(collapsed)
    details.tap()
    for _ in 0..<6 {
      if history.exists && history.isHittable { break }
      app.scrollViews["account.list"].swipeUp(velocity: .slow)
    }
    XCTAssertTrue(history.isHittable)
    XCTAssertTrue(history.label.contains("does not delete past activity"))
    let expanded = XCTAttachment(screenshot: app.screenshot())
    expanded.name = largeText ? "Analytics expanded at largest Dynamic Type" : "Analytics expanded"
    expanded.lifetime = .keepAlways
    add(expanded)
    let navigationBar = app.navigationBars["Account"]
    let list = app.scrollViews["account.list"]
    for _ in 0..<6 {
      if details.isHittable && details.frame.midY > navigationBar.frame.maxY { break }
      list.swipeDown(velocity: .slow)
    }
    XCTAssertTrue(details.isHittable)
    XCTAssertGreaterThan(details.frame.midY, navigationBar.frame.maxY)
    details.tap()
    XCTAssertTrue(history.waitForNonExistence(timeout: 5))
  }

  private func launchFixture(largeText: Bool = false, offline: Bool = false) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-ui-testing-authenticated", "-overview-fixture", "design"]
    if largeText {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    }
    if offline { app.launchArguments += ["-fixture-offline-after-account-load"] }
    app.launch()
    return app
  }

  private func openPrivacy(_ app: XCUIApplication) -> XCUIElement {
    XCTAssertTrue(app.buttons["account.open"].waitForExistence(timeout: 10))
    app.buttons["account.open"].tap()
    let list = app.scrollViews["account.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 5))
    let toggle = app.switches["account.usageAnalytics"]
    for _ in 0..<8 {
      if toggle.exists && toggle.switchControl.isHittable { return toggle }
      list.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(toggle.exists)
    XCTAssertTrue(toggle.switchControl.isHittable)
    return toggle
  }

}
