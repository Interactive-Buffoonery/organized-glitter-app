import XCTest

@MainActor
final class StatsUITests: XCTestCase {
  func testStatsShowsServerTotalsAndChangesYear() {
    let app = launch("populated")
    openStats(app)
    XCTAssertTrue(app.otherElements.matching(NSPredicate(format: "label == %@", "Total kits")).firstMatch.waitForExistence(timeout: 5))
    let total = app.otherElements.matching(NSPredicate(format: "label == %@", "Total kits")).firstMatch
    XCTAssertEqual(total.value as? String, "24")
    let year = Calendar(identifier: .gregorian).component(.year, from: .now)
    let finished = app.otherElements.matching(NSPredicate(format: "label == %@", "Finished in \(year)")).firstMatch
    XCTAssertEqual(finished.value as? String, "5")
    XCTAssertEqual(app.buttons["stats.year"].label, "Stats year, \(String(year))")
    app.buttons["stats.year"].tap()
    app.buttons[String(year - 1)].tap()
    let previous = app.otherElements.matching(NSPredicate(format: "label == %@", "Finished in \(year - 1)")).firstMatch
    XCTAssertTrue(previous.waitForExistence(timeout: 5))
    XCTAssertEqual(previous.value as? String, "2")
  }

  func testStatsSwitchesCraftAndShowsAllTimeHistory() {
    let app = launch("populated")
    openStats(app)
    let monthly = app.staticTexts["Completions by month"].firstMatch
    XCTAssertTrue(monthly.waitForExistence(timeout: 5))

    let craft = app.buttons["stats.craft"]
    XCTAssertTrue(craft.waitForExistence(timeout: 5))
    craft.tap()
    app.tapPresentedMenuChoice("Coloring")
    let books = app.otherElements.matching(NSPredicate(format: "label == %@", "Total books")).firstMatch
    XCTAssertTrue(books.waitForExistence(timeout: 5))
    XCTAssertEqual(books.value as? String, "12")

    app.buttons["stats.year"].tap()
    app.buttons["All time"].tap()
    XCTAssertTrue(app.staticTexts["Completions by year"].waitForExistence(timeout: 5))
    XCTAssertFalse(monthly.exists)
  }

  func testStatsOfflineOffersRetry() {
    let app = launch("stats-offline")
    openStats(app)
    XCTAssertTrue(app.staticTexts["Stats need a connection"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Retry"].exists)
    XCTAssertFalse(app.buttons["stats.year"].isEnabled)
    app.buttons["Retry"].tap()
    XCTAssertTrue(app.staticTexts["Stats need a connection"].waitForExistence(timeout: 5))
  }

  private func launch(_ scenario: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing-authenticated", "-overview-fixture", scenario]
    app.launch()
    return app
  }

  private func openStats(_ app: XCUIApplication) {
    XCTAssertTrue(app.openLibrary())
    let more = app.buttons["library.more"]
    XCTAssertTrue(more.waitForExistence(timeout: 5))
    more.tap()
    app.buttons["library.stats"].tap()
    XCTAssertTrue(app.buttons["stats.year"].waitForExistence(timeout: 5))
  }
}
