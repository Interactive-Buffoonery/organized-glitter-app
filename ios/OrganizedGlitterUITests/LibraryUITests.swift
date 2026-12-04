import XCTest

@MainActor
final class LibraryUITests: XCTestCase {
  private func launch(_ scenario: String, arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing-authenticated", "-overview-fixture", scenario] + arguments
    app.launch()
    return app
  }

  private func openLibrary(_ app: XCUIApplication) {
    XCTAssertTrue(app.openLibrary(), "The Library destination is unavailable")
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

  func testMysteryPageRevealsEditsAndHidesAnswer() throws {
    let app = launch("mystery")
    openLibrary(app)
    XCTAssertTrue(app.openCraft("Coloring"))
    let book = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@",
      "Moonlit meadows", "24 pages")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    book.tap()
    let page = app.buttons["detail.book.page.fictional-page"]
    XCTAssertTrue(app.buttons["detail.edit"].waitForExistence(timeout: 5))
    try capture(app, "mystery-book")
    if !page.waitForExistence(timeout: 2) { app.swipeUp() }
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    XCTAssertTrue(page.label.contains("Mystery"))
    page.tap()
    let status = app.buttons["detail.status"]
    XCTAssertTrue(status.waitForExistence(timeout: 3))
    let originalStatus = status.label
    let pageSubtitle = app.staticTexts["detail.page.subtitle"]
    XCTAssertTrue(pageSubtitle.waitForExistence(timeout: 3))
    XCTAssertEqual(pageSubtitle.label, "Moonlit meadows")
    try capture(app, "mystery-hidden")
    let reveal = app.buttons["detail.page.reveal"]
    if !reveal.waitForExistence(timeout: 2) { app.swipeUp() }
    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    reveal.tap()
    let subject = app.alerts.textFields.firstMatch
    XCTAssertTrue(subject.waitForExistence(timeout: 3))
    subject.tap()
    subject.typeText("Garden")
    app.alerts.buttons["Reveal"].tap()
    let answer = app.buttons["detail.page.answerMenu"]
    XCTAssertTrue(answer.waitForExistence(timeout: 5))
    XCTAssertTrue(answer.label.contains("Garden"))
    XCTAssertEqual(pageSubtitle.label, "Moonlit meadows · Page 12")
    let date = app.staticTexts["detail.page.revealedDate"]
    XCTAssertTrue(date.waitForExistence(timeout: 3))
    let originalDate = date.label
    answer.tap()
    let editAnswer = app.buttons["detail.page.editAnswer"]
    XCTAssertTrue(editAnswer.waitForExistence(timeout: 3))
    editAnswer.tap()
    let edit = app.alerts.textFields.firstMatch
    XCTAssertTrue(edit.waitForExistence(timeout: 3))
    edit.tap()
    edit.typeText(" flowers")
    app.alerts.buttons["Save"].tap()
    XCTAssertTrue(answer.waitForExistence(timeout: 5))
    let edited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Garden flowers"), object: answer)
    XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 5), .completed)
    XCTAssertEqual(date.label, originalDate)
    answer.tap()
    let hide = app.buttons["detail.page.hide"]
    XCTAssertTrue(hide.waitForExistence(timeout: 3))
    hide.tap()
    let confirmHide = app.buttons["Hide again"].firstMatch
    XCTAssertTrue(confirmHide.waitForExistence(timeout: 3))
    confirmHide.tap()
    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    XCTAssertFalse(answer.exists)
    XCTAssertFalse(date.exists)
    XCTAssertEqual(status.label, originalStatus)
    XCTAssertEqual(pageSubtitle.label, "Moonlit meadows")
    try capture(app, "mystery-hidden-again")
  }

  func testIPhoneBrowsesTwoCraftsAndOpensPagesThroughBook() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone peer craft browsing.")
    let app = launch("populated")
    openLibrary(app)
    XCTAssertTrue(app.staticTexts["Garden of stars"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Diamond art"].exists)
    XCTAssertTrue(app.buttons["Coloring"].exists)
    XCTAssertFalse(app.buttons["Pages"].exists)
    XCTAssertTrue(app.buttons["create.menu"].exists)
    try capture(app, "library-diamonds")

    app.buttons["Coloring"].tap()
    let book = app.buttons.matching(
      NSPredicate(
        format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@",
        "Moonlit meadows",
        "24 pages"
      )
    ).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    try capture(app, "library-books")

    book.tap()
    let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A moonlit garden")).firstMatch
    if !page.waitForExistence(timeout: 2) {
      app.swipeUp()
    }
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    try capture(app, "library-pages")
    page.tap()
    XCTAssertTrue(
      app.navigationBars["A moonlit garden with a very long, winding path"]
        .waitForExistence(timeout: 3))
  }

  func testPageMediumsToggleFromChipsAndSheet() throws {
    let app = launch("populated")
    openMoonlitPage(app)
    let edit = app.buttons["detail.page.mediums"]
    tapAfterScrolling(edit, in: app)
    let done = app.buttons["mediums.done"]
    let all = app.buttons["mediums.all"]
    let pencils = app.buttons["Pencils"]
    let markers = app.buttons["Markers"]
    XCTAssertTrue(pencils.waitForExistence(timeout: 5))
    XCTAssertEqual(all.label, "All coloring mediums (2)")
    tapAfterScrolling(pencils, in: app)
    waitForMedium(pencils, selected: true)
    try capture(app, "mediums-chips")

    tapAfterScrolling(all, in: app)
    let pencilsRow = app.buttons["mediums.row.fixturepencil01"]
    XCTAssertTrue(pencilsRow.waitForExistence(timeout: 5))
    XCTAssertTrue(pencilsRow.isSelected)
    XCTAssertEqual(pencilsRow.label, "Pencils")
    XCTAssertTrue(app.staticTexts["On this page"].exists)
    try capture(app, "mediums-sheet")
    let markersRow = app.buttons["mediums.row.fixturemarker01"]
    markersRow.tap()
    waitForMedium(markersRow, selected: true)
    tapWhenEnabled(app.buttons["mediums.close"])
    waitForMedium(markers, selected: true)
    tapWhenEnabled(done)

    let names = app.staticTexts["detail.page.mediumNames"]
    let hasNames = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Pencils", "Markers")
    expectation(for: hasNames, evaluatedWith: names)
    waitForExpectations(timeout: 8)
    let noNotes = app.staticTexts["No progress notes"]
    for _ in 0..<3 where !noNotes.isHittable { app.swipeUp() }
    XCTAssertTrue(noNotes.isHittable)
    try capture(app, "page-notes-empty")
    for _ in 0..<3 where !edit.isHittable { app.swipeDown() }
    XCTAssertTrue(edit.isHittable)
    edit.tap()
    XCTAssertTrue(pencils.waitForExistence(timeout: 5))
    tapAfterScrolling(pencils, in: app)
    tapAfterScrolling(markers, in: app)
    waitForMedium(pencils, selected: false)
    waitForMedium(markers, selected: false)
    tapWhenEnabled(done)
    expectation(for: NSPredicate(format: "label == %@", "None"), evaluatedWith: names)
    waitForExpectations(timeout: 8)
  }

  func testPageMediumsSearchAndAddFromSheet() throws {
    let app = launch("populated")
    openMoonlitPage(app)

    app.buttons["detail.edit"].tap()
    XCTAssertTrue(app.navigationBars["Edit Page"].waitForExistence(timeout: 5))
    let editor = app.collectionViews.containing(.button, identifier: "pageEditor.mediums").firstMatch
    tapAfterScrolling(app.buttons["pageEditor.mediums"], in: editor.exists ? editor : app)
    let all = app.buttons["mediums.all"]
    XCTAssertTrue(all.waitForExistence(timeout: 5))
    tapAfterScrolling(all, in: app)

    let search = app.textFields["mediums.search"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("Pen")
    let addNamed = app.buttons["mediums.sheet.new"]
    XCTAssertEqual(addNamed.label, "Add \"Pen\"")
    addNamed.tap()
    let name = app.textFields["mediums.newName"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    XCTAssertEqual(name.value as? String, "Pen")
    XCTAssertFalse(app.staticTexts["Nothing called that yet. Add it here."].exists)
    app.buttons["Cancel"].tap()

    search.tap()
    search.typeText("Watercolor set")
    XCTAssertTrue(app.staticTexts["Nothing called that yet. Add it here."].exists)
    XCTAssertEqual(name.value as? String, "Watercolor set")
    search.typeText("\n")
    XCTAssertTrue(app.staticTexts["Colors"].exists)
    try capture(app, "mediums-add")
    tapAfterScrolling(app.buttons["mediums.add"], in: app)

    let added = app.buttons.matching(NSPredicate(
      format: "identifier BEGINSWITH %@ AND label == %@", "mediums.row.", "Watercolor set")).firstMatch
    waitForMedium(added, selected: true)
    XCTAssertEqual(search.placeholderValue, "Search 3 coloring mediums")
    XCTAssertNotEqual(search.value as? String, "Watercolor set")

    tapAfterScrolling(app.buttons["mediums.manage"], in: app)
    let manageNavigation = app.navigationBars["Coloring mediums"]
    XCTAssertTrue(manageNavigation.waitForExistence(timeout: 5))
    manageNavigation.buttons["Add coloring medium"].tap()
    let managedName = app.textFields["Name"]
    XCTAssertTrue(managedName.waitForExistence(timeout: 5))
    managedName.tap()
    managedName.typeText("Brush markers")
    app.navigationBars["Add coloring medium"].buttons["Save"].tap()
    XCTAssertTrue(app.staticTexts["Brush markers"].waitForExistence(timeout: 5))
    manageNavigation.buttons.firstMatch.tap()
    let managed = app.buttons.matching(NSPredicate(
      format: "identifier BEGINSWITH %@ AND label == %@", "mediums.row.", "Brush markers")).firstMatch
    waitForMedium(managed, selected: false)
    waitForMedium(added, selected: true)
    app.buttons["mediums.close"].tap()
    XCTAssertEqual(all.label, "All coloring mediums (4)")
    waitForMedium(app.buttons["Watercolor set"], selected: true)
  }

  func testPageMediumsAtLargestAccessibilitySize() throws {
    let app = launch("populated", arguments: [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ])
    openMoonlitPage(app)
    tapAfterScrolling(app.buttons["detail.page.mediums"], in: app)
    let chip = app.buttons["Pencils"]
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    tapAfterScrolling(chip, in: app)
    waitForMedium(chip, selected: true)
    XCTAssertGreaterThanOrEqual(chip.frame.height, 44)
    XCTAssertLessThanOrEqual(chip.frame.maxX, app.frame.maxX)
    try capture(app, "mediums-chips-largest-type")

    tapAfterScrolling(app.buttons["mediums.all"], in: app)
    let row = app.buttons["mediums.row.fixturepencil01"]
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertEqual(row.label, "Pencils")
    XCTAssertTrue(row.isSelected)
    XCTAssertLessThanOrEqual(row.frame.maxX, app.frame.maxX)
    try capture(app, "mediums-sheet-largest-type")
  }

  private func openMoonlitPage(_ app: XCUIApplication) {
    openLibrary(app)
    XCTAssertTrue(app.openCraft("Coloring"))
    let book = app.buttons.matching(NSPredicate(
      format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "Moonlit meadows", "24 pages")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    book.tap()
    let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A moonlit garden")).firstMatch
    if !page.waitForExistence(timeout: 2) { app.swipeUp() }
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    tapAfterScrolling(page, in: app)
  }

  private func tapAfterScrolling(_ element: XCUIElement, in container: XCUIElement) {
    for _ in 0..<5 where !element.isHittable { container.swipeUp() }
    XCTAssertTrue(element.isHittable)
    element.tap()
  }

  private func tapWhenEnabled(_ element: XCUIElement) {
    expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: element)
    waitForExpectations(timeout: 8)
    element.tap()
  }

  private func waitForMedium(_ medium: XCUIElement, selected: Bool) {
    expectation(for: NSPredicate(
      format: "exists == true AND enabled == true AND selected == %@", NSNumber(value: selected)),
      evaluatedWith: medium)
    waitForExpectations(timeout: 8)
  }

  func testColoringSearchFindsPagesAndCreateChoosesTheirBook() throws {
    let app = launch("populated")
    openLibrary(app)
    XCTAssertTrue(app.openCraft("Coloring"))
    app.buttons["create.menu"].tap()
    app.buttons["create.page"].tap()
    let book = app.buttons["Add pages to Moonlit meadows"]
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    book.tap()
    XCTAssertTrue(app.textFields["pageCount.field"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].tap()

    XCTAssertTrue(app.openSearch())
    if app.segmentedControls.firstMatch.exists {
      app.segmentedControls.buttons["Coloring"].tap()
    } else {
      app.buttons["library.craft"].tap()
      app.buttons["Coloring"].tap()
    }
    XCTAssertTrue(app.navigationBars["Search"].exists)
    let search = app.searchFields.firstMatch
    if !search.waitForExistence(timeout: 2) {
      app.navigationBars["Search"].buttons["Search"].tap()
    }
    search.tap()
    search.typeText("moonlit\n")
    let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A moonlit garden")).firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 5))
    page.tap()
    XCTAssertTrue(app.navigationBars["A moonlit garden with a very long, winding path"].waitForExistence(timeout: 5))
  }

  func testViewModesRememberEachCraftAndOpenDetails() throws {
    let app = launch("design")
    openLibrary(app)
    let modes = app.segmentedControls["library.viewMode"]
    XCTAssertTrue(modes.waitForExistence(timeout: 5))
    modes.buttons["List"].tap()
    XCTAssertTrue(modes.buttons["List"].isSelected)
    XCTAssertTrue(app.openCraft("Coloring"))
    modes.buttons["Compact"].tap()
    XCTAssertTrue(modes.buttons["Compact"].isSelected)
    XCTAssertTrue(app.openCraft("Diamond art"))
    XCTAssertTrue(modes.buttons["List"].isSelected)
    app.terminate()
    app.launch()
    openLibrary(app)
    XCTAssertTrue(modes.buttons["List"].waitForExistence(timeout: 5))
    XCTAssertTrue(modes.buttons["List"].isSelected)
    let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Summer Garden Blooms,")).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    XCTAssertTrue(card.label.contains("40×50"))
    XCTAssertTrue(card.label.contains("Started"))
    card.tap()
    XCTAssertTrue(app.buttons["detail.title"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    modes.buttons["Covers"].tap()
    XCTAssertTrue(app.openCraft("Coloring"))
    XCTAssertTrue(modes.buttons["Compact"].isSelected)
    modes.buttons["Covers"].tap()
  }

  func testColoringBookRowsShowFormatBeforePublisher() throws {
    let app = launch("design")
    openLibrary(app)
    XCTAssertTrue(app.openCraft("Coloring"))
    let modes = app.segmentedControls["library.viewMode"]
    XCTAssertTrue(modes.waitForExistence(timeout: 5))
    modes.buttons["List"].tap()
    defer { modes.buttons["Covers"].tap() }

    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@",
      "Smithsonian Libraries Coloring Pages, Volume 2, PDF · Smithsonian Libraries")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    try capture(app, "coloring-book-rows")
  }

  func testTableSortsAndOpensDiamondDetails() throws {
    let app = launch("design")
    openLibrary(app)
    let modes = app.segmentedControls["library.viewMode"]
    XCTAssertTrue(modes.waitForExistence(timeout: 5))
    modes.buttons["Table"].tap()
    XCTAssertTrue(modes.buttons["Table"].isSelected)

    let compactSort = app.buttons["library.table.sort"]
    if compactSort.exists {
      compactSort.tap()
      app.buttons["Kit"].tap()
    } else {
      app.buttons["library.table.sort.Kit"].tap()
    }
    XCTAssertEqual(app.buttons["library.sort"].value as? String, "Title A to Z")
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Golden-Eyed Tabby,")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.tap()
    XCTAssertTrue(app.buttons["detail.title"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    modes.buttons["Covers"].tap()
  }

  func testRicherFiltersKeepClearReachableWithNoMatches() throws {
    let app = launch("design")
    openLibrary(app)
    let filters = app.buttons["library.filters"]
    XCTAssertTrue(filters.waitForExistence(timeout: 5))
    filters.tap()
    let garden = app.buttons["library.filter.Tags.tag-gardens"]
    for _ in 0..<8 where !garden.isHittable { app.swipeUp() }
    XCTAssertTrue(garden.exists)
    garden.tap()
    app.buttons["library.filters.done"].tap()
    XCTAssertTrue(app.staticTexts["Summer Garden Blooms"].waitForExistence(timeout: 5))
    XCTAssertEqual(filters.label, "Filters, 1 active")
    XCTAssertTrue(app.buttons["library.filters.clear"].exists)

    filters.tap()
    let year = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "2026")).firstMatch
    for _ in 0..<8 where !year.isHittable { app.swipeUp() }
    XCTAssertTrue(year.exists, app.debugDescription)
    year.tap()
    app.buttons["library.filters.done"].tap()
    XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
    XCTAssertEqual(filters.label, "Filters, 2 active")
    XCTAssertEqual(app.buttons.matching(identifier: "library.filters.clear").count, 1)
    XCTAssertEqual(app.buttons["library.status"].value as? String, "All, 0")
    app.buttons["library.filters.clear"].tap()
    XCTAssertTrue(app.staticTexts["Summer Garden Blooms"].waitForExistence(timeout: 5))
    XCTAssertEqual(filters.label, "Filters, 0 active")
    XCTAssertFalse(app.staticTexts["library.filters.summary"].exists)
  }

  func testFilterSheetSummaryClearsAndStaysOpen() throws {
    let app = launch("design")
    openLibrary(app)
    let filters = app.buttons["library.filters"]
    XCTAssertTrue(filters.waitForExistence(timeout: 5))
    filters.tap()
    let summary = app.staticTexts["library.filters.sheetSummary"]
    let clear = app.buttons["library.filters.sheetClear"]
    XCTAssertTrue(app.buttons["library.filters.done"].waitForExistence(timeout: 5))
    XCTAssertFalse(summary.exists)
    XCTAssertFalse(clear.exists)

    app.buttons["Example Atelier"].tap()
    XCTAssertTrue(summary.waitForExistence(timeout: 5))
    XCTAssertEqual(summary.label, "Filtered: Company")

    clear.tap()
    XCTAssertTrue(app.buttons["library.filters.done"].exists)
    XCTAssertFalse(summary.waitForExistence(timeout: 2))
    XCTAssertFalse(clear.exists)
    app.buttons["library.filters.done"].tap()
    XCTAssertEqual(filters.label, "Filters, 0 active")
  }

  func testLoadingEmptyAndErrorStates() throws {
    for (scenario, label) in [
      ("loading", "Loading diamond projects"),
      ("empty", "Add your first kit"),
      ("error", "Couldn’t load your library"),
    ] {
      let app = launch(scenario)
      openLibrary(app)
      XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5))
      XCTAssertFalse(app.navigationBars.buttons["Add"].exists)
      if scenario == "empty" {
        XCTAssertTrue(app.buttons["create.menu"].exists)
        XCTAssertFalse(app.buttons["library.sort"].exists)
        XCTAssertFalse(app.buttons["library.status"].exists)
        app.buttons["library.first"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
      }
      try capture(app, "library-\(scenario)")
      if scenario == "error" {
        app.buttons["library.retry"].tap()
        XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 5))
      }
      app.terminate()
    }
  }

  func testIPadListsCraftsInOneSidebar() throws {
    guard UIDevice.current.userInterfaceIdiom == .pad else {
      throw XCTSkip("iPad sidebar review.")
    }
    let app = launch("populated")
    let books = app.craftRow("Coloring")
    if !books.waitForExistence(timeout: 2) {
      app.buttons["ToggleSideBar"].tap()
    }
    XCTAssertTrue(books.waitForExistence(timeout: 5))
    XCTAssertTrue(app.craftRow("Diamond art").exists)
    XCTAssertFalse(app.craftRow("Pages").exists)
    XCTAssertTrue(app.cells["In progress, 5"].exists)
    XCTAssertTrue(app.cells["New coloring book"].exists)
    try capture(app, "library-ipad-sidebar")
    books.tap()
    XCTAssertTrue(app.staticTexts["Moonlit meadows"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["library.craft"].exists)
    XCTAssertTrue(app.buttons["create.menu"].exists)
    try capture(app, "library-ipad-books")
  }

  func testLargestAccessibilityCraftMenuChangesSelection() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Compact-width craft menu.")
    let app = XCUIApplication()
    app.launchArguments = [
      "-ui-testing-authenticated", "-overview-fixture", "populated",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    openLibrary(app)
    let craft = app.buttons["library.craft"]
    XCTAssertTrue(craft.waitForExistence(timeout: 5))
    XCTAssertEqual(craft.value as? String, "Diamond art")
    XCTAssertTrue(craft.frame.maxX <= app.frame.maxX)
    craft.tap()
    app.buttons["Coloring"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Moonlit meadows"].waitForExistence(timeout: 5))
    XCTAssertEqual(craft.value as? String, "Coloring")
    try capture(app, "library-largest-accessibility-craft")
  }

  func testAccessibleCraftMenuAndRotation() throws {
    try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone craft menu.")
    let app = launch("populated")
    openLibrary(app)
    XCTAssertTrue(app.staticTexts["Garden of stars"].waitForExistence(timeout: 5))
    try capture(app, "library-accessibility-portrait")
    if !app.segmentedControls.firstMatch.exists {
      let picker = app.buttons["library.craft"]
      XCTAssertTrue(picker.exists)
      picker.tap()
      app.buttons["Coloring"].tap()
      XCTAssertTrue(app.staticTexts["Moonlit meadows"].waitForExistence(timeout: 3))
      XCTAssertFalse(app.staticTexts["Garden of stars"].exists)
      try capture(app, "library-accessibility-filtered")
    }
    XCUIDevice.shared.orientation = .landscapeLeft
    defer { XCUIDevice.shared.orientation = .portrait }
    let landscape = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: app)
    XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
    try capture(app, "library-accessibility-landscape")
  }

  func testSearchStatusAndSortUseServerBackedControls() throws {
    let app = launch("design")
    openLibrary(app)
    XCTAssertTrue(app.staticTexts["Summer Garden Blooms"].waitForExistence(timeout: 5))

    let status = app.buttons["library.status"]
    XCTAssertEqual(status.value as? String, "All, 6")
    XCTAssertTrue(status.frame.maxX <= app.frame.maxX)
    XCTAssertTrue(app.buttons["library.sort"].frame.maxX <= app.frame.maxX)
    status.tap()
    XCTAssertTrue(app.buttons["In progress 2"].waitForExistence(timeout: 5))
    try capture(app, "library-status-menu")
    let completed = app.buttons["Completed 1"]
    for _ in 0..<6 where !completed.exists || !completed.isHittable {
      app.collectionViews.firstMatch.swipeUp()
    }
    completed.tap()
    XCTAssertTrue(app.staticTexts["Golden-Eyed Tabby"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Summer Garden Blooms"].exists)
    XCTAssertEqual(status.value as? String, "Completed, 1")
    try capture(app, "library-status-filtered")

    status.tap()
    let all = app.buttons["All 6"]
    for _ in 0..<6 where !all.exists || !all.isHittable {
      app.collectionViews.firstMatch.swipeDown()
    }
    all.tap()
    let progressShelf = app.descendants(matching: .any)["library.shelf.progress"]
    XCTAssertTrue(progressShelf.waitForExistence(timeout: 5))
    app.buttons["library.sort"].tap()
    app.buttons["Title A to Z"].tap()
    let monarch = app.staticTexts["Monarch in the Garden"]
    let summer = app.staticTexts["Summer Garden Blooms"]
    XCTAssertTrue(monarch.waitForExistence(timeout: 5))
    XCTAssertFalse(progressShelf.exists)
    XCTAssertTrue(summer.exists)
    XCTAssertTrue(
      monarch.frame.minY < summer.frame.minY
        || (monarch.frame.minY == summer.frame.minY
          && monarch.frame.minX < summer.frame.minX)
    )

    XCTAssertTrue(app.openSearch(), "The Search destination is unavailable")
    XCTAssertTrue(app.staticTexts["Search your library"].waitForExistence(timeout: 5))
    let search = app.searchFields.firstMatch
    // iPadOS collapses the field into a toolbar button at accessibility sizes.
    if !search.waitForExistence(timeout: 2) {
      app.navigationBars["Search"].buttons["Search"].tap()
    }
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("Monarch\n")
    XCTAssertTrue(app.staticTexts["Monarch in the Garden"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Misty Mount Rainier"].exists)
    try capture(app, "library-search")
  }
}

extension XCUIElement {
  /// The tappable switch inside a Toggle row, which outside a List ignores taps on its label.
  var switchControl: XCUIElement {
    let control = switches.firstMatch
    return control.exists ? control : self
  }

  func replaceText(with value: String) {
    // The edit menu differs between iPhone and iPad, so delete from the end instead.
    coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    let existing = self.value as? String ?? ""
    typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
    typeText(value)
    XCTAssertEqual(self.value as? String, value)
  }
}

extension XCUIApplication {
  func tapPresentedMenuChoice(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    let matches = buttons.matching(NSPredicate(format: "label == %@", title))
    XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 5), file: file, line: line)
    // The iPad sidebar can expose the same title beneath the menu.
    guard let choice = matches.allElementsBoundByIndex.last(where: { $0.isHittable }) else {
      XCTFail("Menu choice is not hittable: " + title, file: file, line: line)
      return
    }
    choice.tap()
  }

  /// iPhone dismisses the Account sheet; iPad pops the Account page off Home.
  func closeAccount() {
    let account = navigationBars["Account"]
    let done = account.buttons["Done"]
    if done.exists {
      done.tap()
    } else {
      account.buttons.element(boundBy: 0).tap()
    }
  }

  @discardableResult
  func openNotes() -> Bool {
    let destination: XCUIElement
    if UIDevice.current.userInterfaceIdiom == .pad {
      destination = cells["Notes"].firstMatch
      if !destination.exists || !destination.isHittable {
        let sidebar = buttons["ToggleSideBar"]
        guard sidebar.waitForExistence(timeout: 5), sidebar.isHittable else { return false }
        sidebar.tap()
      }
    } else {
      destination = tabBars.buttons["Notes"].firstMatch
    }
    guard destination.waitForExistence(timeout: 5), destination.isHittable else { return false }
    destination.tap()
    return true
  }

  /// The iPad "All" row for a craft, labeled "All <craft>, <count>".
  func craftRow(_ craft: String) -> XCUIElement {
    descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH %@", "All \(craft),")).firstMatch
  }

  @discardableResult
  func openLibrary() -> Bool {
    let tab = tabBars.buttons["Library"].firstMatch
    if tab.waitForExistence(timeout: 3) {
      tab.tap()
      return true
    }
    if openCraft("Diamond art") { return true }
    for destination in [
      popUpButtons["Library"].firstMatch,
      buttons["Library"].firstMatch,
      staticTexts["Library"].firstMatch,
    ] where destination.exists && destination.isHittable {
      destination.tap()
      return true
    }
    return false
  }

  @discardableResult
  func openSearch() -> Bool {
    let destination: XCUIElement
    if UIDevice.current.userInterfaceIdiom == .pad {
      destination = cells["Search"].firstMatch
      if !destination.exists || !destination.isHittable {
        let sidebar = buttons["ToggleSideBar"]
        guard sidebar.waitForExistence(timeout: 5), sidebar.isHittable else { return false }
        sidebar.tap()
      }
    } else {
      destination = tabBars.buttons["Search"].firstMatch
    }
    guard destination.waitForExistence(timeout: 5), destination.isHittable else { return false }
    destination.tap()
    return navigationBars["Search"].waitForExistence(timeout: 5)
  }

  @discardableResult
  func openCraft(_ craft: String) -> Bool {
    if UIDevice.current.userInterfaceIdiom == .pad {
      let row = craftRow(craft)
      if row.exists && row.isHittable {
        row.tap()
        return true
      }
    }
    let button = buttons[craft].firstMatch
    if button.waitForExistence(timeout: 3), button.isHittable {
      button.tap()
      return true
    }
    let menu = buttons.matching(identifier: "library.craft").firstMatch
    guard menu.waitForExistence(timeout: 5), menu.isHittable else { return false }
    menu.tap()
    guard button.waitForExistence(timeout: 5), button.isHittable else { return false }
    button.tap()
    return true
  }
}
