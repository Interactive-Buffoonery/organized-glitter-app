import XCTest

@MainActor
final class OverviewUITests: XCTestCase {
  private func launch(_ scenario: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing-authenticated", "-overview-fixture", scenario]
    app.launch()
    return app
  }

  private func capture(_ app: XCUIApplication, _ name: String) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    if let directory = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
      try FileManager.default.createDirectory(
        atPath: directory, withIntermediateDirectories: true)
      try screenshot.pngRepresentation.write(
        to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
  }

  private func isOnScreen(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
    element.exists && !element.frame.isEmpty && app.frame.contains(element.frame)
  }

  func testLibrarySnapshotUsesShortCountLabels() throws {
    let app = launch("design")
    let heading = app.staticTexts["Library snapshot"]
    for _ in 0..<10 where !isOnScreen(heading, in: app) { app.swipeUp() }
    XCTAssertTrue(isOnScreen(heading, in: app))
    for label in ["Diamond paintings", "Coloring page"] {
      let row = app.descendants(matching: .any).matching(NSPredicate(
        format: "label == %@ OR label BEGINSWITH %@", label, "\(label),")).firstMatch
      XCTAssertTrue(row.exists, "Missing \(label) snapshot row")
    }
    try capture(app, "overview-library-snapshot")
  }

  func testOverviewCraftAndSortPersistAcrossLaunches() {
    let app = launch("populated")
    let craft = app.buttons["overview.craft"]
    let sort = app.buttons["overview.sort"]
    XCTAssertTrue(craft.waitForExistence(timeout: 5))

    func select(_ title: String, in menu: XCUIElement) {
      menu.tap()
      app.tapPresentedMenuChoice(title)
    }

    select("Coloring", in: craft)
    select("Name A to Z", in: sort)
    app.terminate()
    app.launch()
    XCTAssertTrue(craft.waitForExistence(timeout: 5))
    XCTAssertEqual(craft.value as? String, "Coloring")
    XCTAssertEqual(sort.value as? String, "Name A to Z")
    select("All crafts", in: craft)
    select("Recent activity", in: sort)
  }

  private func chooseStreakMode(_ title: String, in app: XCUIApplication) {
    XCTAssertTrue(app.buttons["account.open"].waitForExistence(timeout: 5))
    app.buttons["account.open"].tap()
    let picker = app.buttons["account.craftingStreak"]
    for _ in 0..<6 where !picker.isHittable { app.swipeUp() }
    XCTAssertTrue(picker.isHittable)
    picker.tap()
    app.buttons[title].tap()
    app.closeAccount()
  }

  func testCraftingStreakModesPersistAndOpenNotes() throws {
    let app = launch("design")
    chooseStreakMode("Off", in: app)
    XCTAssertFalse(app.buttons["home.craftingStreak"].exists)
    chooseStreakMode("Show on Home", in: app)
    let streak = app.buttons["home.craftingStreak"]
    XCTAssertTrue(streak.waitForExistence(timeout: 5))
    expectLabel("5-day crafting streak", for: streak)
    XCTAssertTrue(isOnScreen(streak, in: app))
    streak.tap()
    XCTAssertTrue(app.buttons["notes.add"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.descendants(matching: .any)["notes.craftingStreak"].exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(streak.waitForExistence(timeout: 5))
    chooseStreakMode("Show in Notes", in: app)
    XCTAssertFalse(streak.exists)
    XCTAssertTrue(app.openNotes())
    let status = app.descendants(matching: .any)["notes.craftingStreak"].firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    expectLabel("5-day crafting streak", for: status)
    XCTAssertFalse(app.buttons["notes.craftingStreak"].exists)
    try capture(app, "crafting-streak-notes")
    app.terminate()
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    XCTAssertFalse(streak.exists)
    XCTAssertTrue(app.openNotes())
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    XCTAssertTrue(isOnScreen(status, in: app))
    try capture(app, "crafting-streak-notes-accessibility")
  }

  func testCraftingWeekMarksUnmarksAndPrefillsNoteDate() throws {
    let app = launch("design")
    chooseStreakMode("Show on Home", in: app)
    let streak = app.buttons["home.craftingStreak"]
    expectLabel("5-day crafting streak", for: streak)

    let active = app.buttons[streakDayID(daysAgo: 6)]
    XCTAssertTrue(active.waitForExistence(timeout: 5))
    XCTAssertTrue(active.label.hasSuffix(", crafted"))
    let missed = app.buttons[streakDayID(daysAgo: 5)]
    XCTAssertTrue(missed.label.hasSuffix(", missed"))
    missed.tap()
    app.buttons["Mark as a crafting day"].tap()
    expectLabel("7-day crafting streak", for: streak)
    XCTAssertTrue(missed.label.hasSuffix(", marked by you"))

    missed.tap()
    app.buttons["Unmark this day"].tap()
    expectLabel("5-day crafting streak", for: streak)
    XCTAssertTrue(missed.label.hasSuffix(", missed"))

    missed.tap()
    app.buttons["Add a note for this day"].tap()
    let target = app.buttons["notes.target.design-project-0"]
    XCTAssertTrue(target.waitForExistence(timeout: 5))
    target.tap()
    let caption = app.descendants(matching: .any)
      .matching(NSPredicate(format: "placeholderValue == %@", "Caption (optional)")).firstMatch
    XCTAssertTrue(caption.waitForExistence(timeout: 5))
    caption.tap()
    caption.typeText("Crafting streak note")
    app.buttons["detail.progress.noteSubmit"].tap()
    expectLabel("7-day crafting streak", for: streak)
    XCTAssertTrue(missed.label.hasSuffix(", crafted"))
    try capture(app, "crafting-streak-week")
    active.tap()
    XCTAssertTrue(app.buttons["Add a note for this day"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Unmark this day"].exists)
    XCTAssertFalse(app.buttons["Mark as a crafting day"].exists)
  }

  private func expectLabel(_ label: String, for element: XCUIElement) {
    expectation(for: NSPredicate(format: "exists == true AND label == %@", label), evaluatedWith: element)
    waitForExpectations(timeout: 10)
  }

  private func streakDayID(daysAgo: Int) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    let date = calendar.date(byAdding: .day, value: -daysAgo, to: .now)!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "craftingStreak.day.%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }

  func testCraftingStreakDistinguishesZeroFromUnavailable() throws {
    for (scenario, label) in [
      ("empty", "Start a crafting streak"),
      ("error", "Crafting streak unavailable"),
    ] {
      let app = launch(scenario)
      chooseStreakMode("Show on Home", in: app)
      let streak = app.buttons["home.craftingStreak"]
      XCTAssertTrue(streak.waitForExistence(timeout: 5))
      let expected = NSPredicate(format: "label == %@", label)
      expectation(for: expected, evaluatedWith: streak)
      waitForExpectations(timeout: 5)
      XCTAssertTrue(isOnScreen(streak, in: app))
      try capture(app, "crafting-streak-\(scenario)")
      app.terminate()
    }
  }

  func testPhotoGridOpensTheWholeNoteBeforeZoomingAndReturnsToTheGrid() throws {
    let app = launch("design")
    XCTAssertTrue(app.openNotes())
    let grid = app.buttons["notes.grid"]
    guard grid.waitForExistence(timeout: 5) else { return XCTFail("Missing photo grid") }
    try capture(app, "journal-feed")
    grid.tap()
    let tile = app.buttons["notes.photo.coloring-note:design-page-note-1"]
    XCTAssertTrue(tile.waitForExistence(timeout: 5))
    try capture(app, "journal-grid")
    tile.tap()
    let done = app.buttons["notes.reader.done"]
    XCTAssertTrue(done.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].exists)
    let caption = app.staticTexts["progressNote.caption"].firstMatch
    XCTAssertEqual(caption.label, "The first colors are in place.")
    try capture(app, "journal-note")
    let photo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Open progress photo from")).firstMatch
    photo.tap()
    let close = app.buttons["photoViewer.close"]
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    close.tap()
    XCTAssertTrue(done.waitForExistence(timeout: 5))
    done.tap()
    XCTAssertTrue(tile.waitForExistence(timeout: 5))
    XCTAssertTrue(tile.isHittable)
    tile.tap()
    let entry = app.buttons["notes.entry.design-page-note-1"]
    guard entry.waitForExistence(timeout: 5) else { return XCTFail("Missing photo journal entry") }
    entry.tap()
    XCTAssertTrue(app.descendants(matching: .any)["detail.page"].waitForExistence(timeout: 5))
  }

  func testNotesTabSharesNewLogsAndKeepsItsOwnDetailStack() throws {
    let app = launch("design")
    XCTAssertTrue(app.buttons["account.open"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["overview.notes"].exists)
    XCTAssertTrue(app.openNotes())
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].waitForExistence(timeout: 5))

    app.buttons["notes.add"].tap()
    let target = app.buttons["notes.target.design-project-0"]
    XCTAssertTrue(target.waitForExistence(timeout: 5))
    target.tap()
    let caption = app.descendants(matching: .any)
      .matching(NSPredicate(format: "placeholderValue == %@", "Caption (optional)")).firstMatch
    XCTAssertTrue(caption.waitForExistence(timeout: 5))
    caption.tap()
    caption.typeText("Logged from the Notes tab")
    app.buttons["detail.progress.noteSubmit"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["detail.progress.noteEditor"]
      .waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Logged from the Notes tab"].waitForExistence(timeout: 5))

    let entry = app.buttons["notes.entry.design-note-1"]
    for _ in 0..<5 where !entry.isHittable { app.swipeUp() }
    XCTAssertTrue(entry.isHittable)
    entry.tap()
    XCTAssertTrue(app.descendants(matching: .any)["detail.diamond"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.openSearch())
    XCTAssertTrue(app.staticTexts["Search your library"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.openNotes())
    XCTAssertTrue(app.descendants(matching: .any)["detail.diamond"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["notes.add"].waitForExistence(timeout: 5))
  }

  func testNotesSourceFilterClearsAndResetsOnCraftChange() throws {
    let app = launch("design")
    XCTAssertTrue(app.openNotes())
    let source = app.buttons["notes.source"]
    XCTAssertTrue(source.waitForExistence(timeout: 5))
    source.tap()
    app.buttons["Summer Garden Blooms"].tap()
    XCTAssertTrue(app.buttons["notes.entry.design-note-1"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["notes.entry.design-page-note-1"].exists)
    XCTAssertEqual(source.value as? String, "Summer Garden Blooms")
    app.buttons["notes.source.clear"].tap()
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].waitForExistence(timeout: 5))

    source.tap()
    app.buttons["Summer Garden Blooms"].tap()
    app.segmentedControls["notes.craft"].buttons["Coloring"].tap()
    XCTAssertEqual(source.value as? String, "All projects and books")
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["notes.source.clear"].exists)
    source.tap()
    app.buttons["Smithsonian Libraries Coloring Pages, Volume 2"].tap()
    XCTAssertEqual(source.value as? String, "Smithsonian Libraries Coloring Pages, Volume 2")
    XCTAssertTrue(app.buttons["notes.source.clear"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].exists)
  }

  func testNotesSourceAndYearEmptyResultCanClearBothFilters() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "-ui-testing-authenticated", "-overview-fixture", "design", "-fixture-notes-source-years",
    ]
    app.launch()
    XCTAssertTrue(app.openNotes())
    let source = app.buttons["notes.source"]
    XCTAssertTrue(source.waitForExistence(timeout: 5))
    source.tap()
    app.buttons["Smithsonian Libraries Coloring Pages, Volume 2"].tap()
    app.buttons["notes.year"].tap()
    app.buttons["2025"].tap()
    XCTAssertTrue(app.buttons["notes.filters.clear"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["No notes in 2025."].exists)
    XCTAssertTrue(app.buttons["notes.source.clear"].exists)
    app.buttons["notes.filters.clear"].tap()
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].waitForExistence(timeout: 5))
    XCTAssertEqual(source.value as? String, "All projects and books")
    XCTAssertEqual(app.buttons["notes.year"].value as? String, "All years")
  }

  func testHomeLogAppearsInNotesTab() throws {
    let app = launch("design")
    XCTAssertTrue(app.openNotes())
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].waitForExistence(timeout: 5))
    let home = UIDevice.current.userInterfaceIdiom == .pad
      ? app.cells["Home"].firstMatch : app.tabBars.buttons["Home"].firstMatch
    if !home.isHittable, app.buttons["ToggleSideBar"].exists {
      app.buttons["ToggleSideBar"].tap()
    }
    XCTAssertTrue(home.waitForExistence(timeout: 5))
    home.tap()
    let log = app.buttons["overview.log.design-project-0"]
    XCTAssertTrue(log.waitForExistence(timeout: 5))
    for _ in 0..<5 where !log.isHittable { app.swipeUp() }
    log.tap()
    let caption = app.descendants(matching: .any)
      .matching(NSPredicate(format: "placeholderValue == %@", "Caption (optional)")).firstMatch
    XCTAssertTrue(caption.waitForExistence(timeout: 5))
    caption.tap()
    caption.typeText("Logged from Home")
    app.buttons["detail.progress.noteSubmit"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["detail.progress.noteEditor"]
      .waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.openNotes())
    XCTAssertTrue(app.staticTexts["Logged from Home"].waitForExistence(timeout: 5))
  }

  func testPickUpOpensDetailAndLogsProgress() throws {
    let app = launch("populated")
    XCTAssertTrue(app.staticTexts["Welcome back"].waitForExistence(timeout: 5))
    let hero = app.buttons["overview.hero"]
    XCTAssertTrue(hero.waitForExistence(timeout: 5))
    XCTAssertTrue(hero.label.contains("Garden of stars"))
    XCTAssertTrue(hero.label.contains("Finished the first section."))
    let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A moonlit garden"))
      .firstMatch
    XCTAssertTrue(page.exists)
    XCTAssertFalse(app.staticTexts["Wishlist garden"].exists)
    try capture(app, "overview-top")

    let log = app.buttons["overview.log.fictional-project-1"]
    XCTAssertEqual(log.label, "Log progress for Garden of stars")
    log.tap()
    XCTAssertTrue(app.descendants(matching: .any)["detail.progress.noteEditor"].waitForExistence(timeout: 5))
    try capture(app, "overview-log-sheet")
    app.buttons["Cancel"].tap()

    let logRow = app.buttons["overview.log.fictional-project-2"]
    for _ in 0..<5 where !logRow.isHittable { app.swipeUp() }
    logRow.tap()
    let caption = app.descendants(matching: .any)
      .matching(NSPredicate(format: "placeholderValue == %@", "Caption (optional)")).firstMatch
    XCTAssertTrue(caption.waitForExistence(timeout: 5))
    caption.tap()
    caption.typeText("Filled the corner")
    app.buttons["detail.progress.noteSubmit"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["detail.progress.noteEditor"].waitForNonExistence(timeout: 5))
    let promoted = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label CONTAINS %@", "Filled the corner"), object: hero)
    XCTAssertEqual(XCTWaiter.wait(for: [promoted], timeout: 5), .completed)
    XCTAssertTrue(hero.label.contains("chapter 2"))

    for _ in 0..<5 where !page.isHittable { app.swipeUp() }
    page.tap()
    XCTAssertTrue(
      app.navigationBars["A moonlit garden with a very long, winding path"]
        .waitForExistence(timeout: 3))
  }

  func testEmptyHomeOpensTheStash() throws {
    let app = launch("empty")
    let stash = app.buttons["overview.stash"]
    XCTAssertTrue(stash.waitForExistence(timeout: 5))
    stash.tap()
    assertOpenedShelf("In stash", in: app)
  }

  /// iPad opens the shelf's own sidebar row; iPhone selects its status.
  private func assertOpenedShelf(_ title: String, in app: XCUIApplication) {
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
      return
    }
    let menu = app.buttons["library.status"]
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    XCTAssertTrue((menu.value as? String)?.hasPrefix("\(title),") == true)
  }

  func testAccessibleLayoutAndRotation() throws {
    let app = launch("populated")
    let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A moonlit garden"))
      .firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    try capture(app, "overview-accessibility-portrait")
    XCUIDevice.shared.orientation = .landscapeLeft
    defer { XCUIDevice.shared.orientation = .portrait }
    // iPadOS 26 can run the app windowed, where its frame ignores rotation.
    if UIDevice.current.userInterfaceIdiom == .phone {
      let landscape = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: app)
      XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
    }
    app.swipeUp()
    app.swipeDown()
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    try capture(app, "overview-accessibility-landscape")
  }

  func testReducedMotion() throws {
    guard ProcessInfo.processInfo.environment["RUN_SYSTEM_ACCESSIBILITY"] == "1" else {
      throw XCTSkip("System Settings review is opt-in; set RUN_SYSTEM_ACCESSIBILITY=1.")
    }
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    settings.launch()
    let accessibility = settings.staticTexts["Accessibility"]
    for _ in 0..<8 where !accessibility.isHittable { settings.swipeUp() }
    XCTAssertTrue(accessibility.isHittable)
    accessibility.tap()
    settings.staticTexts["Motion"].tap()
    let reduceMotion = settings.switches["Reduce Motion"]
    XCTAssertTrue(reduceMotion.waitForExistence(timeout: 5))
    let wasEnabled = reduceMotion.value as? String == "1"
    if !wasEnabled {
      reduceMotion.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }
    let enabled = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == '1'"), object: reduceMotion)
    XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
    try capture(settings, "reduce-motion-setting")
    defer {
      if !wasEnabled {
        settings.activate()
        if reduceMotion.value as? String == "1" {
          reduceMotion.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
      }
    }
    let app = launch("populated")
    let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A moonlit garden"))
      .firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    try capture(app, "overview-reduced-motion")
    page.tap()
    XCTAssertTrue(
      app.navigationBars["A moonlit garden with a very long, winding path"]
        .waitForExistence(timeout: 3))
  }

  func testLoadingEmptyAndErrorStates() throws {
    for (scenario, label) in [
      ("loading", "Loading your overview"),
      ("empty", "Nothing in progress"),
      ("error", "Couldn’t load your overview"),
    ] {
      let app = launch(scenario)
      XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5))
      try capture(app, "overview-\(scenario)")
      if scenario == "error" {
        app.buttons["overview.retry"].tap()
        XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5))
      }
      app.terminate()
    }
  }
}
