import XCTest

@MainActor
final class NativeRefinementUITests: XCTestCase {
  func testCapturesSixApprovedScreensAndBookPageHierarchy() throws {
    let usesLandscape =
      ProcessInfo.processInfo.environment["SCREENSHOT_ORIENTATION"] == "landscape"
    if usesLandscape {
      XCUIDevice.shared.orientation = .landscapeLeft
    }
    defer {
      if usesLandscape {
        XCUIDevice.shared.orientation = .portrait
      }
    }

    let app = launchFixture()
    if usesLandscape {
      let landscape = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in app.frame.width > app.frame.height },
        object: app
      )
      XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
    }
    XCTAssertTrue(app.buttons["create.menu"].waitForExistence(timeout: 5))
    try capture("refinement-01-overview")

    openLibrary(app)
    XCTAssertTrue(app.staticTexts["Summer Garden Blooms"].waitForExistence(timeout: 5))
    try capture("refinement-02-diamond-gallery")

    openCard(named: "Summer Garden Blooms", in: app)
    XCTAssertTrue(element("detail.diamond", in: app).waitForExistence(timeout: 5))
    assertArtworkLoaded("Project artwork", in: app)
    try capture("refinement-03-diamond-detail")

    app.navigationBars.buttons.element(boundBy: 0).tap()
    selectCraft("Coloring", in: app)
    XCTAssertTrue(app.staticTexts["Smithsonian Libraries Coloring Pages, Volume 2"].waitForExistence(timeout: 5))
    try capture("refinement-04-book-gallery")

    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    XCTAssertTrue(element("detail.book", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(element("detail.book.pages", in: app).waitForExistence(timeout: 5))
    assertArtworkLoaded("Book cover", in: app)
    try capture("refinement-05-book-detail")

    let page = element("detail.book.page.design-page-0", in: app)
    makeHittable(page, in: app)
    page.tap()
    XCTAssertTrue(element("detail.page", in: app).waitForExistence(timeout: 5))
    assertArtworkLoaded("Page artwork", in: app)
    try capture("refinement-06-page-detail")
    let status = button("detail.status", in: app)
    makeHittable(status, in: app)
    XCTAssertEqual(status.value as? String, "In progress")
    let dayCounter = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "Day [0-9]+"))
    XCTAssertFalse(dayCounter.firstMatch.exists)
    try capture("coloring-page-status")
  }

  func testLargeBookJumpsToAPageOutsideTheCurrentFilter() throws {
    let app = launchFixture(scenario: "many-pages")
    openLibrary(app)
    selectCraft("Coloring", in: app)
    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    let filters = app.segmentedControls["detail.book.filter"]
    let inProgress = filters.buttons["In progress"]
    guard inProgress.waitForExistence(timeout: 5) else { return XCTFail("Missing page filters") }
    inProgress.tap()
    let jump = button("detail.book.jump", in: app)
    guard jump.waitForExistence(timeout: 5) else { return XCTFail("Missing Go to page") }
    jump.tap()
    let field = app.textFields["book.jump.number"]
    guard field.waitForExistence(timeout: 5) else { return XCTFail("Missing page number") }
    field.tap()
    field.typeText("25")
    button("book.jump.go", in: app).tap()
    let page = element("detail.book.page.design-page-24", in: app)
    guard page.waitForExistence(timeout: 5) else { return XCTFail("Page 25 was not loaded") }
    XCTAssertTrue(page.wait(for: \.isHittable, toEqual: true, timeout: 5))
    try capture("book-jump-result")
    page.tap()
    XCTAssertTrue(app.navigationBars["Page 25"].waitForExistence(timeout: 5))
  }

  func testCompletingAPageInTheFilteredGridKeepsItInView() {
    let app = launchFixture(scenario: "many-pages")
    openLibrary(app)
    selectCraft("Coloring", in: app)
    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    let filters = app.segmentedControls["detail.book.filter"]
    let inProgress = filters.buttons["In progress"]
    guard inProgress.waitForExistence(timeout: 5) else { return XCTFail("Missing page filters") }
    inProgress.tap()
    XCTAssertTrue(element("detail.book.page.design-page-1", in: app).waitForNonExistence(timeout: 5))
    let status = button("detail.book.pageStatus.26", in: app)
    makeHittable(status, in: app)
    status.tap()
    app.tapPresentedMenuChoice("Completed")
    XCTAssertTrue(filters.buttons["All"].wait(for: \.isSelected, toEqual: true, timeout: 8))
    XCTAssertTrue(status.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(status.value as? String, "Completed")
  }

  func testReturningToABookKeepsTheNewlyCompletedPageInView() throws {
    let app = launchFixture(scenario: "many-pages")
    openLibrary(app)
    selectCraft("Coloring", in: app)
    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    let filters = app.segmentedControls["detail.book.filter"]
    let inProgress = filters.buttons["In progress"]
    guard inProgress.waitForExistence(timeout: 5) else { return XCTFail("Missing page filters") }
    inProgress.tap()
    let page = element("detail.book.page.design-page-25", in: app)
    XCTAssertTrue(element("detail.book.page.design-page-1", in: app).waitForNonExistence(timeout: 5))
    makeHittable(page, in: app)
    page.tap()

    let status = button("detail.status", in: app)
    guard status.waitForExistence(timeout: 5) else { return XCTFail("Missing page status") }
    status.tap()
    app.tapPresentedMenuChoice("Completed")
    let undo = button("detail.page.undoStatus", in: app)
    guard undo.waitForExistence(timeout: 8) else { return XCTFail("The page did not finish saving") }
    app.navigationBars.buttons.element(boundBy: 0).tap()

    XCTAssertTrue(filters.waitForExistence(timeout: 5))
    guard page.waitForExistence(timeout: 5) else { return XCTFail("Page 26 was not loaded on return") }
    XCTAssertTrue(page.wait(for: \.isHittable, toEqual: true, timeout: 5))
    try capture("book-return")
    XCTAssertTrue(filters.buttons["All"].isSelected)
    XCTAssertEqual(button("detail.book.pageStatus.26", in: app).value as? String, "Completed")
  }

  func testBookHistoryOpensItsPageAndReturnsToTheSameGrid() throws {
    let app = launchFixture()
    openLibrary(app)
    selectCraft("Coloring", in: app)
    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    let history = element("detail.book.history", in: app)
    guard history.waitForExistence(timeout: 5) else { return XCTFail("Book history is missing") }
    history.tap()
    let grid = app.buttons["notes.grid"]
    guard grid.waitForExistence(timeout: 5) else { return XCTFail("Page photo grid is missing") }
    XCTAssertTrue(app.buttons["notes.entry.design-page-note-1"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Summer Garden Blooms"].exists)
    try capture("book-history")
    grid.tap()
    let tile = app.buttons["notes.photo.coloring-note:design-page-note-1"]
    guard tile.waitForExistence(timeout: 5) else { return XCTFail("This page's photo is missing") }
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "notes.photo.")).count, 1)
    try capture("book-history-photos")
    tile.tap()
    let source = app.buttons["notes.entry.design-page-note-1"]
    guard source.waitForExistence(timeout: 5) else { return XCTFail("Could not open the note") }
    source.tap()
    XCTAssertTrue(element("detail.page", in: app).waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(tile.waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(element("detail.book.page.design-page-0", in: app).waitForExistence(timeout: 5))
  }

  func testFullAlbumOffersSpaceManagementBeforeRemovingTheCover() throws {
    let app = launchFixture(arguments: ["-fixture-full-album"])
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    let album = button("album.open", in: app)
    guard album.waitForExistence(timeout: 5) else { return XCTFail("Missing album") }
    album.tap()
    XCTAssertTrue(element("album.full", in: app).waitForExistence(timeout: 5))
    XCTAssertEqual(element("album.capacity", in: app).label, "20 of 20 photos")
    XCTAssertFalse(button("album.add", in: app).exists)
    try capture("kit-full-album")
    app.navigationBars["Kit album"].buttons["Done"].tap()
    button("detail.edit", in: app).tap()
    let manage = button("editor.manageAlbum", in: app)
    guard manage.waitForExistence(timeout: 5) else { return XCTFail("Missing album management") }
    makeHittable(manage, in: app)
    manage.tap()
    XCTAssertTrue(app.buttons["Delete Album photo 1 of 20"].waitForExistence(timeout: 5))
    try capture("kit-manage-album")
    app.navigationBars["Manage photos"].buttons["Done"].tap()
    XCTAssertTrue(manage.waitForExistence(timeout: 5))
  }

  func testLibraryOpensTheProjectRandomizerDirectly() throws {
    let app = launchFixture()
    openLibrary(app)

    let randomizer = button("library.randomizer", in: app)
    guard randomizer.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
      return XCTFail("Randomizer should be visible before opening More")
    }
    XCTAssertEqual(randomizer.label, "Randomizer")
    try capture("navigation-library")
    randomizer.tap()
    XCTAssertTrue(app.navigationBars["Randomizer"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["pickForMe.pick"].waitForExistence(timeout: 5))
    try capture("navigation-randomizer")
  }

  func testIPadSidebarOpensAccountFromLibrary() throws {
    // Compact width has a tab bar and opens Account from the Home avatar.
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad sidebar.")
    let app = launchFixture()
    openLibrary(app)
    XCTAssertTrue(element("library.heading", in: app).waitForExistence(timeout: 5))

    let home = app.cells["Home"].firstMatch
    if !home.exists || !home.isHittable {
      app.buttons["ToggleSideBar"].tap()
    }
    let account = app.cells["Account"].firstMatch
    guard account.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
      return XCTFail("Account should be visible in the sidebar")
    }
    try capture("navigation-sidebar")
    account.tap()
    XCTAssertTrue(app.staticTexts["Profile name"].waitForExistence(timeout: 5))
  }

  func testCapturesShellActions() throws {
    let app = launchFixture()
    XCTAssertTrue(app.buttons["create.menu"].waitForExistence(timeout: 5))

    app.buttons["create.menu"].tap()
    XCTAssertTrue(app.buttons["create.diamond"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["create.book"].exists)
    try capture("shell-01-create-menu")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()

    app.buttons["account.open"].tap()
    XCTAssertTrue(app.staticTexts["Profile name"].waitForExistence(timeout: 3))
    try capture("shell-02-account")
    app.closeAccount()

    XCTAssertTrue(app.openSearch(), "The Search destination is unavailable")
    XCTAssertTrue(app.staticTexts["Search your library"].waitForExistence(timeout: 5))
    try capture("shell-03-search")
  }

  func testSyncStatusKeepsNavigationAvailable() {
    for scenario in ["loading", "error"] {
      let app = launchFixture(scenario: scenario)
      let status = element("library.syncStatus", in: app)
      XCTAssertTrue(status.waitForExistence(timeout: 5), "Missing sync status for \(scenario)")

      let libraryTab = app.tabBars.buttons["Library"].firstMatch
      if libraryTab.exists {
        XCTAssertTrue(libraryTab.isHittable, "Library tab is covered during \(scenario)")
      }
      openLibrary(app)
      XCTAssertTrue(
        app.navigationBars["Library"].waitForExistence(timeout: 5)
          || app.navigationBars["Diamond art"].exists
          || element("library.heading", in: app).isHittable,
        "Library cannot be opened during \(scenario)")
      app.terminate()
    }
  }

  func testSwipingDownOnANoteAsksBeforeDroppingTheDraft() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPad uses a side inspector.")
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    let add = button("detail.progress.addNote", in: app)
    makeHittable(add, in: app)
    add.tap()
    let editor = app.navigationBars["Log progress"]
    let caption = app.textFields["Caption (optional)"].firstMatch
    guard caption.waitForExistence(timeout: 5) else { return XCTFail("Missing note editor") }
    caption.tap()
    caption.typeText("Working on the petals")
    let start = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 330)))
    let keep = app.alerts.buttons["Keep editing"]
    guard keep.waitForExistence(timeout: 5) else { return XCTFail("Missing discard confirmation after swipe") }
    keep.tap()
    XCTAssertEqual(caption.value as? String, "Working on the petals")
    editor.buttons["Cancel"].tap()
    let discard = app.alerts.buttons["Discard changes"]
    guard discard.waitForExistence(timeout: 5) else { return XCTFail("Missing discard confirmation") }
    discard.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
  }

  func testCancelKeepsTheProjectDraftUntilDiscardIsConfirmed() {
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    button("detail.edit", in: app).tap()
    let editor = app.navigationBars["Edit Project"]
    let title = app.textFields["Title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.replaceText(with: "My unfinished kit")
    editor.buttons["Cancel"].tap()
    let keep = app.alerts.buttons["Keep editing"]
    guard keep.waitForExistence(timeout: 5) else { return XCTFail("The editor dropped an unsaved title") }
    keep.tap()
    XCTAssertEqual(title.value as? String, "My unfinished kit")

    editor.buttons["Cancel"].tap()
    let discard = app.alerts.buttons["Discard changes"]
    guard discard.waitForExistence(timeout: 5) else { return XCTFail("Missing discard confirmation") }
    discard.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    XCTAssertEqual(button("detail.title", in: app).label, "Summer Garden Blooms")
  }

  func testDiamondEditCancelSaveAndDeleteRemainStateful() {
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    XCTAssertTrue(element("detail.diamond", in: app).waitForExistence(timeout: 5))

    button("detail.edit", in: app).tap()
    XCTAssertTrue(app.navigationBars["Edit Project"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].tap()
    XCTAssertTrue(element("detail.diamond", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Summer Garden Blooms"].exists)

    button("detail.edit", in: app).tap()
    let title = app.textFields["Title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.replaceText(with: "Summer Garden Blooms updated")
    app.buttons["Save"].tap()
    XCTAssertTrue(element("detail.diamond", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Summer Garden Blooms updated"].waitForExistence(timeout: 5))

    button("detail.more", in: app).tap()
    button("detail.delete", in: app).tap()
    let confirmation = confirmationButton(named: "Delete Project", in: app)
    XCTAssertTrue(confirmation.waitForExistence(timeout: 2))
    confirmation.tap()
    XCTAssertTrue(element("detail.diamond", in: app).waitForNonExistence(timeout: 5))
    XCTAssertTrue(
      app.navigationBars["Library"].waitForExistence(timeout: 5)
        || app.navigationBars["Diamond art"].exists)
    XCTAssertFalse(app.staticTexts["Summer Garden Blooms updated"].exists)
  }

  func testDiamondDetailShowsSpecsDetailsAndChangesStatus() throws {
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    XCTAssertTrue(element("detail.diamond", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(element("detail.specs", in: app).waitForExistence(timeout: 5))
    let started = element("detail.specs", in: app).descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Started")).firstMatch
    XCTAssertTrue(started.exists)
    XCTAssertFalse((started.value as? String ?? "").contains("Day "))
    XCTAssertTrue(button("detail.progress.addNote", in: app).exists)
    let photo = app.images.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Progress photo from")
    ).firstMatch
    for _ in 0..<6 where !photo.waitForExistence(timeout: 1) {
      app.swipeUp()
    }
    XCTAssertTrue(photo.exists)

    let status = button("detail.status", in: app)
    for _ in 0..<6 where !status.isHittable {
      app.swipeDown()
    }
    XCTAssertEqual(status.value as? String, "In progress")
    status.tap()
    let completed = app.buttons["Completed"].firstMatch
    XCTAssertTrue(completed.waitForExistence(timeout: 3))
    completed.tap()
    let changed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "Completed"), object: status)
    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)

    let source = element("detail.diamond.source", in: app)
    makeHittable(source, in: app)
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Florals and Gardens"))
        .firstMatch.exists)
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Bright summer blooms"))
        .firstMatch.exists)
    try capture("detail-diamond-lower")
  }

  func testLeavingDatedCompletedRequiresConfirmationAndKeepsTheDate() {
    let app = launchFixture()
    openLibrary(app)
    let kit = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Golden-Eyed Tabby,")).firstMatch
    makeHittable(kit, in: app)
    kit.tap()
    let status = button("detail.status", in: app)
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    XCTAssertEqual(status.value as? String, "Completed")

    func requestReopen() -> XCUIElement {
      status.tap()
      let inProgress = app.buttons["In progress"].firstMatch
      XCTAssertTrue(inProgress.waitForExistence(timeout: 3))
      inProgress.tap()
      let alert = app.alerts["Change from Completed?"]
      XCTAssertTrue(alert.waitForExistence(timeout: 3))
      return alert
    }

    requestReopen().buttons["Keep Completed"].tap()
    XCTAssertEqual(status.value as? String, "Completed")
    requestReopen().buttons["Change status"].tap()
    let changed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value == %@", "In progress"), object: status)
    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
    let date = app.buttons["Change completed date"].firstMatch
    makeHittable(date, in: app)
    XCTAssertTrue(date.exists)
  }

  func testProjectFormPreviewsCompletionAndRestoresStatusWhenCleared() {
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    button("detail.edit", in: app).tap()
    let formList = app.collectionViews["editor.project.form"].firstMatch
    XCTAssertTrue(formList.waitForExistence(timeout: 5))
    let status = formList.buttons["editor.status"].firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    XCTAssertEqual(status.value as? String, "In progress")

    let add = button("editor.date.completed.add", in: app)
    makeHittable(add, in: app, scrolling: formList)
    add.tap()
    let clear = button("editor.date.completed.clear", in: app)
    XCTAssertTrue(clear.waitForExistence(timeout: 3))
    let form = app.navigationBars["Edit Project"]
    XCTAssertTrue(form.exists)
    let hint = app.staticTexts["Clear the new completion date to choose another status."]
    for _ in 0..<5 where !hint.isHittable { formList.swipeDown() }
    XCTAssertTrue(hint.exists)
    XCTAssertEqual(status.value as? String, "Completed")

    makeHittable(clear, in: app, scrolling: formList)
    clear.tap()
    for _ in 0..<5 where !status.isHittable { formList.swipeDown() }
    XCTAssertEqual(status.value as? String, "In progress")
    XCTAssertFalse(hint.exists)
  }

  func testPhotoViewerOpensCoverAndPagesProgressPhotos() {
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    XCTAssertTrue(element("detail.diamond", in: app).waitForExistence(timeout: 5))

    let cover = element("detail.hero", in: app)
    makeHittable(cover, in: app)
    cover.tap()
    XCTAssertTrue(element("photoViewer.image", in: app).waitForExistence(timeout: 5))
    button("photoViewer.close", in: app).tap()
    XCTAssertTrue(element("photoViewer", in: app).waitForNonExistence(timeout: 5))

    app.scrollViews["detail.diamond"].swipeUp()
    let photo = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Open progress photo from")
    ).firstMatch
    makeHittable(photo, in: app)
    // The out-of-process picker reports its cells as not hittable.
    photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(element("photoViewer.image", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(button("photoViewer.next", in: app).isEnabled)
    button("photoViewer.next", in: app).tap()
    XCTAssertTrue(button("photoViewer.previous", in: app).isEnabled)
    button("photoViewer.close", in: app).tap()
    XCTAssertTrue(element("detail.diamond", in: app).exists)
  }

  func testPageArtworkAndPhotoOpenFullScreen() {
    let app = launchFixture()
    openFirstDesignPage(in: app)

    let cover = element("detail.hero", in: app)
    makeHittable(cover, in: app)
    cover.tap()
    XCTAssertTrue(element("photoViewer.image", in: app).waitForExistence(timeout: 5))
    button("photoViewer.close", in: app).tap()
    XCTAssertTrue(element("photoViewer", in: app).waitForNonExistence(timeout: 5))

    let photo = app.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Open Page photo")
    ).firstMatch
    let pageScroll = app.scrollViews.containing(.button, identifier: "detail.page.addPhoto").firstMatch
    for _ in 0..<8 where !photo.isHittable {
      pageScroll.swipeUp()
    }
    XCTAssertTrue(photo.isHittable)
    // The out-of-process picker reports its cells as not hittable.
    photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(element("photoViewer.image", in: app).waitForExistence(timeout: 5))
    button("photoViewer.close", in: app).tap()
    XCTAssertTrue(element("detail.page", in: app).exists)
  }

  func testPageInspectorReopensAfterCancel() throws {
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "The side inspector requires iPad.")
    let app = launchFixture()
    openFirstDesignPage(in: app)
    let edit = button("detail.edit", in: app)
    let editor = app.navigationBars["Edit Page"]
    let cancel = editor.buttons["Cancel"].firstMatch
    for _ in 0..<2 {
      guard edit.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
        return XCTFail("Page didn’t return to editing")
      }
      edit.tap()
      guard cancel.waitForExistence(timeout: 5) else { return XCTFail("Missing page inspector") }
      cancel.tap()
      XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    }
  }

  func testTurningPagesKeepsEditsOnTheSelectedPage() throws {
    let app = launchFixture()
    openFirstDesignPage(in: app)
    let next = button("detail.page.next", in: app)
    let previous = button("detail.page.previous", in: app)
    guard next.waitForExistence(timeout: 5) else { return XCTFail("No way to turn to page 2") }
    XCTAssertFalse(previous.isEnabled)
    next.tap()
    guard app.navigationBars["Garden Lady"].waitForExistence(timeout: 5) else {
      return XCTFail("The second page did not open")
    }
    next.tap()
    guard app.navigationBars["Ornament Panels"].waitForExistence(timeout: 5) else {
      return XCTFail("The third page did not open")
    }
    let status = button("detail.status", in: app)
    makeHittable(status, in: app)
    status.tap()
    app.tapPresentedMenuChoice("On hold")
    guard button("detail.page.undoStatus", in: app).waitForExistence(timeout: 8) else {
      return XCTFail("Page 3 did not save")
    }
    try capture("page-turn")
    previous.tap()
    XCTAssertTrue(app.navigationBars["Garden Lady"].waitForExistence(timeout: 5))
    XCTAssertEqual(status.value as? String, "Completed")
    app.navigationBars.buttons.element(boundBy: 0).tap()

    let third = button("detail.book.pageStatus.3", in: app)
    guard third.waitForExistence(timeout: 5) else { return XCTFail("Back did not return to the book") }
    XCTAssertEqual(third.value as? String, "On hold")
    XCTAssertEqual(button("detail.book.pageStatus.1", in: app).value as? String, "In progress")
  }

  func testBookPagesPaginateAndNavigateToTheNextPage() {
    let app = launchFixture(scenario: "many-pages")
    openLibrary(app)
    selectCraft("Coloring", in: app)
    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    XCTAssertTrue(element("detail.book", in: app).waitForExistence(timeout: 5))

    let loadMore = element("detail.book.loadMore", in: app)
    makeHittable(loadMore, in: app)
    loadMore.tap()
    let twentyFifthPage = element("detail.book.page.design-page-24", in: app)
    makeHittable(twentyFifthPage, in: app)
    twentyFifthPage.tap()
    XCTAssertTrue(element("detail.page", in: app).waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Page 25"].exists || app.navigationBars["Page 25"].exists)
  }

  func testPagePhotoPickerCanCancelWithoutChangingThePage() {
    let app = launchFixture()
    openFirstDesignPage(in: app)
    let addPhoto = button("detail.page.addPhoto", in: app)
    XCTAssertTrue(addPhoto.waitForExistence(timeout: 5))

    addPhoto.tap()
    let pickerCancel = app.navigationBars.buttons["Cancel"]
    let cancel = pickerCancel.exists
      ? pickerCancel : app.buttons.matching(identifier: "Cancel").firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    cancel.tap()
    XCTAssertTrue(element("detail.page", in: app).waitForExistence(timeout: 5))
  }

  func testPagePhotoPickerUploadsSeededPhoto() throws {
    guard ProcessInfo.processInfo.environment["RUN_PHOTO_PICKER_UPLOAD"] == "1" else {
      throw XCTSkip(
        "Photo selection is opt-in; seed the simulator with simctl addmedia and set RUN_PHOTO_PICKER_UPLOAD=1."
      )
    }

    let app = launchFixture()
    openFirstDesignPage(in: app)
    let addPhoto = button("detail.page.addPhoto", in: app)
    XCTAssertTrue(addPhoto.waitForExistence(timeout: 5))
    addPhoto.tap()
    let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 5))
    photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

    let confirm = button("detail.page.photoSubmit", in: app)
    XCTAssertTrue(confirm.waitForExistence(timeout: 10))
    confirm.tap()

    let uploadedPhoto = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Page photo 2: Passionflowers")
    ).firstMatch
    XCTAssertTrue(uploadedPhoto.waitForExistence(timeout: 10))
    XCTAssertTrue(element("detail.page", in: app).exists)
  }

  func testColorKeysSetUpEnterAndAddSymbols() throws {
    let app = launchFixture()
    let setUp = colorKeySetupButton(in: app)
    try capture("colorkeys-01-empty")
    setUp.tap()

    let z = element("colorKeys.setup.u:007A", in: app)
    XCTAssertTrue(z.waitForExistence(timeout: 5))
    XCTAssertEqual(z.label, "Lowercase z")
    for letter in ["007A", "0079", "0078"] { element("colorKeys.setup.u:\(letter)", in: app).tap() }
    try capture("colorkeys-02-setup")
    button("colorKeys.setup.save", in: app).tap()

    let first = button("colorKeys.row.0", in: app)
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(button("colorKeys.row.32", in: app).exists)
    XCTAssertFalse(button("colorKeys.row.33", in: app).exists)
    XCTAssertTrue(first.label.hasPrefix("One, No code yet"))
    makeHittable(first, in: app)
    first.tap()

    let code = app.textFields["colorKeys.entry.code"]
    XCTAssertTrue(code.waitForExistence(timeout: 5))
    code.tap()
    code.typeText("B000")
    let name = app.textFields["colorKeys.entry.colorName"]
    name.tap()
    name.typeText("Pale porcelain")
    try capture("colorkeys-03-entry")
    let saveNext = button("colorKeys.entry.saveNext", in: app)
    makeHittable(saveNext, in: app)
    saveNext.tap()

    let nextCode = app.textFields["colorKeys.entry.code"]
    let nextReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Code"), object: nextCode)
    XCTAssertEqual(XCTWaiter.wait(for: [nextReady], timeout: 5), .completed)
    nextCode.tap()
    nextCode.typeText("B0")
    let suggestion = app.buttons["Use B000 Pale porcelain"]
    XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
    suggestion.tap()
    XCTAssertEqual(app.textFields["colorKeys.entry.colorName"].value as? String, "Pale porcelain")
    let saveColor = button("colorKeys.entry.save", in: app)
    makeHittable(saveColor, in: app)
    saveColor.tap()

    XCTAssertTrue(first.waitForExistence(timeout: 5))
    XCTAssertTrue(first.label.hasPrefix("One, B000, Pale porcelain"))
    XCTAssertTrue(button("colorKeys.row.1", in: app).label.hasPrefix("Two, B000"))

    let add = button("colorKeys.add", in: app)
    makeHittable(add, in: app)
    add.tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("trident")
    XCTAssertTrue(element("symbolPicker.footer", in: app).waitForExistence(timeout: 5))
    try capture("colorkeys-04-picker")
    let psi = button("symbolPicker.u:03C8", in: app)
    XCTAssertTrue(psi.waitForExistence(timeout: 5))
    XCTAssertEqual(psi.label, "Psi")
    psi.tap()
    XCTAssertTrue(app.textFields["colorKeys.entry.code"].waitForExistence(timeout: 5))
    makeHittable(saveColor, in: app)
    saveColor.tap()

    let added = button("colorKeys.row.33", in: app)
    XCTAssertTrue(added.waitForExistence(timeout: 5))
    XCTAssertTrue(added.label.hasPrefix("Psi, No code yet"))
    try capture("colorkeys-05-rows")
  }

  func testColorKeysReorderInPanel() throws {
    let app = launchFixture()
    colorKeySetupButton(in: app).tap()
    button("colorKeys.setup.save", in: app).tap()
    XCTAssertTrue(button("colorKeys.row.0", in: app).waitForExistence(timeout: 10))

    let reorder = button("colorKeys.reorder", in: app)
    makeHittable(reorder, in: app)
    reorder.tap()
    XCTAssertTrue(app.navigationBars["Sort Color Order"].waitForExistence(timeout: 5))
    let rows = app.cells
    XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 5))
    try capture("colorkeys-09-reorder")

    let handle = rows.element(boundBy: 1).buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Reorder")).firstMatch
    XCTAssertTrue(handle.exists)
    handle.press(forDuration: 0.6, thenDragTo: rows.element(boundBy: 0))
    let firstInPanel = rows.element(boundBy: 0).otherElements.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "colorKeys.reorder.")).firstMatch
    XCTAssertTrue(firstInPanel.label.hasPrefix("Two"))
    button("colorKeys.reorder.done", in: app).tap()

    XCTAssertTrue(app.navigationBars["Sort Color Order"].waitForNonExistence(timeout: 5))
    let first = button("colorKeys.row.0", in: app)
    let moved = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label BEGINSWITH %@", "Two"), object: first)
    XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed)
    XCTAssertTrue(button("colorKeys.row.1", in: app).label.hasPrefix("One"))
  }

  func testColorKeysSendSymbolPhoto() throws {
    let app = launchFixture()
    openFirstDesignPage(in: app)
    openColors(in: app)

    let addFirst = button("colorKeys.addFirst", in: app)
    XCTAssertTrue(addFirst.waitForExistence(timeout: 5))
    makeHittable(addFirst, in: app)
    addFirst.tap()
    let footer = button("symbolPicker.footer", in: app)
    XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
    for _ in 0..<30 where !(footer.exists && footer.isHittable) { app.swipeUp() }
    footer.tap()

    XCTAssertTrue(app.navigationBars["Send a symbol"].waitForExistence(timeout: 5))
    XCTAssertTrue((app.textFields["symbolRequest.bookLabel"].value as? String ?? "").contains("· Page"))
    XCTAssertFalse(button("symbolRequest.send", in: app).isEnabled)
    button("symbolRequest.choosePhoto", in: app).tap()
    // The system picker shows the simulator's sample library; any photo will do.
    let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 10))
    // The out-of-process picker reports its cells as not hittable.
    photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.images["Symbol photo"].waitForExistence(timeout: 15))
    let description = app.textFields["symbolRequest.description"]
    makeHittable(description, in: app)
    description.tap()
    description.typeText("Two w’s stacked")
    let email = app.textFields["symbolRequest.email"]
    if (email.value as? String ?? "").contains("@") == false {
      makeHittable(email, in: app)
      email.tap()
      email.typeText("crafter@example.com")
    }
    try capture("colorkeys-06-request")
    button("symbolRequest.send", in: app).tap()

    XCTAssertTrue(app.textFields["colorKeys.entry.code"].waitForExistence(timeout: 10))
    try capture("colorkeys-07-request-entry")
    let saveColor = button("colorKeys.entry.save", in: app)
    makeHittable(saveColor, in: app)
    saveColor.tap()
    let row = button("colorKeys.row.0", in: app)
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertTrue(row.label.hasPrefix("Requested symbol, No code yet"))
    for _ in 0..<8 where !row.isHittable { app.swipeDown() }
    try capture("colorkeys-08-request-row")
  }

  func testColorKeysAtLargestTextSize() throws {
    let app = launchFixture(arguments: [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ])
    colorKeySetupButton(in: app).tap()
    let save = button("colorKeys.setup.save", in: app)
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    try capture("colorkeys-ax5-setup")
    save.tap()

    let copy = button("colorKeys.copy", in: app)
    XCTAssertTrue(copy.waitForExistence(timeout: 10))
    for _ in 0..<12 where !copy.isHittable { app.swipeDown() }
    XCTAssertTrue(copy.isHittable)
    try capture("colorkeys-ax5-rows")
    let first = button("colorKeys.row.0", in: app)
    makeHittable(first, in: app)
    first.tap()
    XCTAssertTrue(app.textFields["colorKeys.entry.code"].waitForExistence(timeout: 5))
    try capture("colorkeys-ax5-entry")
  }

  func testPageColorsShowsSwatchPhotosOnceInsideColorKey() throws {
    let app = launchFixture(arguments: ["-fixture-color-reference"])
    colorKeySetupButton(in: app).tap()
    button("colorKeys.setup.save", in: app).tap()
    let first = button("colorKeys.row.0", in: app)
    XCTAssertTrue(first.waitForExistence(timeout: 10))

    let photo = button("colorReference.photo.fixture-strip-1.jpg", in: app)
    XCTAssertTrue(photo.waitForExistence(timeout: 5))
    XCTAssertEqual(photo.label, "Open swatch photo 1")
    let removeFirst = button("colorReference.remove.fixture-strip-1.jpg", in: app)
    let removeSecond = button("colorReference.remove.fixture-strip-2.jpg", in: app)
    XCTAssertGreaterThan(removeFirst.frame.minY, app.staticTexts["Color key"].frame.maxY + 224)
    XCTAssertLessThan(removeSecond.frame.maxY, first.frame.minY)
    makeHittable(removeFirst, in: app)
    try capture("colors-swatch-photos")

    makeHittable(first, in: app)
    first.tap()
    XCTAssertTrue(app.textFields["colorKeys.entry.code"].waitForExistence(timeout: 5))
    let keyboardTip = app.buttons["Continue"]
    if keyboardTip.waitForExistence(timeout: 2) { keyboardTip.tap() }
    XCTAssertFalse(button("colorReference.pinnedStrip", in: app).exists)
    XCTAssertEqual(app.buttons.matching(identifier: "colorReference.photo.fixture-strip-1.jpg").count, 1)
    try capture("colors-editing-row")

    let second = button("colorKeys.row.1", in: app)
    let code = app.textFields["colorKeys.entry.code"]
    code.tap()
    code.typeText("B000")
    makeHittable(second, in: app)
    second.tap()
    XCTAssertTrue(first.waitForExistence(timeout: 5))
    XCTAssertTrue(first.label.hasPrefix("One, B000"))

    let cancel = app.buttons["Cancel"]
    makeHittable(cancel, in: app)
    cancel.tap()

    let editNote = button("colorReference.editNote", in: app)
    makeHittable(editNote, in: app)
    editNote.tap()
    let notes = element("colorReference.notes", in: app)
    notes.tap()
    notes.typeText(" Try blue.")
    let saveNote = button("colorReference.saveNote", in: app)
    XCTAssertTrue(saveNote.waitForExistence(timeout: 5))
    saveNote.tap()
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Try blue."))
      .firstMatch.waitForExistence(timeout: 5))

    let remove = button("colorReference.remove.fixture-strip-2.jpg", in: app)
    makeHittable(remove, in: app)
    remove.tap()
    let confirm = button("colorReference.confirmRemove", in: app)
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    confirm.tap()
    XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    for _ in 0..<4 where !removeFirst.exists { app.swipeDown() }
    XCTAssertTrue(removeFirst.exists)
  }

  func testKitProgressKeepsTheSavedMonthWestOfUTC() {
    let app = XCUIApplication()
    app.launchArguments = [
      "-ui-testing-authenticated", "-overview-fixture", "design", "-fixture-notes-source-years",
    ]
    app.launchEnvironment["TZ"] = "America/New_York"
    app.launch()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    let actions = button("progressNote.actions.design-note-1", in: app)
    makeHittable(actions, in: app)
    XCTAssertEqual(actions.label, "Actions for progress note from Sep 1, 2025")
    XCTAssertTrue(app.staticTexts["September 2025"].exists)
  }

  func testDiamondProgressNotePhotoRemovalKeepsCaption() {
    let app = launchFixture()
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    removeProgressPhoto("design-note-1", caption: "The flowers are starting to take shape.", in: app)

  }

  func testColoringProgressNotePhotoRemovalKeepsCaption() {
    let app = launchFixture()
    openFirstDesignPage(in: app)
    removeProgressPhoto("design-page-note-1", caption: "The first colors are in place.", in: app)
  }

  private func removeProgressPhoto(_ id: String, caption: String, in app: XCUIApplication) {
    let actions = button("progressNote.actions.\(id)", in: app)
    makeHittable(actions, in: app)
    actions.tap()
    let remove = button("progressNote.removePhoto", in: app)
    XCTAssertTrue(remove.waitForExistence(timeout: 5))
    remove.tap()
    let confirm = button("progressNote.confirmRemovePhoto", in: app)
    XCTAssertTrue(confirm.waitForExistence(timeout: 5))
    confirm.tap()
    XCTAssertTrue(app.staticTexts[caption].waitForExistence(timeout: 5))
    makeHittable(actions, in: app)
    actions.tap()
    XCTAssertTrue(app.buttons["Edit note"].waitForExistence(timeout: 5))
    XCTAssertFalse(remove.exists)
  }

  func testKitNoteLocksCaptionAndDateWhileSaving() {
    let app = launchFixture(arguments: ["-fixture-note-save-rejected-slowly"])
    openLibrary(app)
    openCard(named: "Summer Garden Blooms", in: app)
    assertNoteLocksWhileSaving("design-note-1", in: app)
  }

  func testPageNoteLocksCaptionAndDateWhileSaving() {
    let app = launchFixture(arguments: ["-fixture-note-save-rejected-slowly"])
    openFirstDesignPage(in: app)
    assertNoteLocksWhileSaving("design-page-note-1", in: app)
  }

  private func assertNoteLocksWhileSaving(_ id: String, in app: XCUIApplication) {
    let actions = button("progressNote.actions.\(id)", in: app)
    makeHittable(actions, in: app)
    actions.tap()
    let edit = app.buttons["Edit note"]
    XCTAssertTrue(edit.waitForExistence(timeout: 5))
    edit.tap()
    let caption = element("progressNote.captionEditor", in: app)
    XCTAssertTrue(caption.waitForExistence(timeout: 5))
    caption.tap()
    caption.typeText(" Kept")
    button("progressNote.save", in: app).tap()
    let date = element("progressNote.dateEditor", in: app)
    XCTAssertTrue(app.buttons["Saving…"].waitForExistence(timeout: 2))
    XCTAssertFalse(caption.isEnabled)
    XCTAssertFalse(date.isEnabled)
    XCTAssertTrue(app.buttons["Saving…"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(caption.isEnabled)
    let kept = caption.value as? String ?? ""
    XCTAssertTrue(kept.contains(" Kept"), kept)
  }

  func testPageTitleDraftSurvivesLogProgress() {
    assertPageTitleDraftSurvives { app in
      button("detail.logProgress", in: app).tap()
      let editor = app.navigationBars["Log progress"]
      XCTAssertTrue(editor.waitForExistence(timeout: 5))
      editor.buttons["Cancel"].tap()
      XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    }
  }

  func testPageTitleDraftSurvivesEdit() {
    assertPageTitleDraftSurvives { app in
      button("detail.edit", in: app).tap()
      let editor = app.navigationBars["Edit Page"]
      XCTAssertTrue(editor.waitForExistence(timeout: 5))
      editor.buttons["Cancel"].tap()
      XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    }
  }

  func testPageTitleDraftSurvivesStatusChange() {
    assertPageTitleDraftSurvives(fromNotes: true) { app in
      button("detail.status", in: app).tap()
      app.tapPresentedMenuChoice("On hold")
      XCTAssertTrue(button("detail.page.undoStatus", in: app).waitForExistence(timeout: 8))
    }
  }

  private func assertPageTitleDraftSurvives(
    fromNotes: Bool = false, _ interrupt: (XCUIApplication) -> Void
  ) {
    let app = launchFixture()
    if fromNotes {
      XCTAssertTrue(app.buttons["account.open"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.openNotes())
      let entry = button("notes.entry.design-page-note-1", in: app)
      XCTAssertTrue(entry.waitForExistence(timeout: 5))
      entry.tap()
      XCTAssertTrue(element("detail.page", in: app).waitForExistence(timeout: 5))
    } else {
      openFirstDesignPage(in: app)
    }
    let title = button("detail.title", in: app)
    makeHittable(title, in: app)
    title.tap()
    let draft = app.textFields["detail.title.field"]
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    draft.typeText(" Kept")
    interrupt(app)
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    XCTAssertEqual(draft.value as? String, "Passionflowers Kept")
    draft.typeText("\n")
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.label, "Passionflowers Kept")
    if fromNotes {
      let book = button("detail.page.book", in: app)
      makeHittable(book, in: app)
      XCTAssertTrue(book.isEnabled)
      book.tap()
      XCTAssertTrue(element("detail.book", in: app).waitForExistence(timeout: 5))
      return
    }
    let next = button("detail.page.next", in: app)
    makeHittable(next, in: app)
    XCTAssertTrue(next.isEnabled)
    next.tap()
    let nextTitle = app.buttons.matching(
      NSPredicate(format: "identifier == %@ AND label == %@", "detail.title", "Garden Lady")
    ).firstMatch
    XCTAssertTrue(nextTitle.waitForExistence(timeout: 5))
  }

  func testPagePhotoViewerPromotesAndDeletesAnAttachment() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-ui-testing-authenticated", "-overview-fixture", "design", "-fixture-page-photo-actions"]
    app.launch()
    openFirstDesignPage(in: app)
    let second = app.buttons["detail.photo.design-page-2.jpg"]
    XCTAssertFalse(second.label.contains("Main photo"))
    makeHittable(second, in: app)
    second.tap()
    let setMain = button("photoViewer.setMain", in: app)
    XCTAssertTrue(setMain.waitForExistence(timeout: 5))
    setMain.tap()
    XCTAssertTrue(element("photoViewer", in: app).waitForNonExistence(timeout: 5))
    let main = app.buttons.matching(NSPredicate(
      format: "identifier == %@ AND label CONTAINS %@", "detail.photo.design-page-2.jpg", "Main photo")).firstMatch
    XCTAssertTrue(main.waitForExistence(timeout: 5))
    makeHittable(main, in: app)
    main.tap()
    XCTAssertFalse(button("photoViewer.setMain", in: app).exists)
    let delete = button("photoViewer.delete", in: app)
    XCTAssertTrue(delete.waitForExistence(timeout: 5))
    delete.tap()
    let confirmation = app.alerts["Delete this photo?"]
    XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
    XCTAssertTrue(confirmation.buttons["Cancel"].exists)
    confirmation.buttons["Delete photo"].tap()
    XCTAssertTrue(element("photoViewer", in: app).waitForNonExistence(timeout: 5))
    XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    let remaining = app.buttons["detail.photo.design-page-1.jpg"]
    XCTAssertTrue(remaining.waitForExistence(timeout: 5))
    XCTAssertTrue(remaining.label.contains("Main photo"))
  }

  private func launchFixture(scenario: String = "design", arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-ui-testing-authenticated", "-overview-fixture", scenario] + arguments
    app.launch()
    return app
  }

  /// Opens the first design page and brings its color key setup button on screen.
  private func colorKeySetupButton(in app: XCUIApplication) -> XCUIElement {
    openFirstDesignPage(in: app)
    openColors(in: app)
    let setUp = button("colorKeys.setup", in: app)
    XCTAssertTrue(setUp.waitForExistence(timeout: 5))
    makeHittable(setUp, in: app)
    return setUp
  }

  private func openColors(in app: XCUIApplication) {
    let colors = button("detail.page.colors", in: app)
    makeHittable(colors, in: app)
    colors.tap()
    XCTAssertTrue(app.navigationBars["Colors"].waitForExistence(timeout: 5))
  }

  private func openLibrary(_ app: XCUIApplication) {
    XCTAssertTrue(app.openLibrary(), "The Library destination is unavailable")
  }

  private func selectCraft(_ title: String, in app: XCUIApplication) {
    XCTAssertTrue(app.openCraft(title), "\(title) is unavailable")
  }

  private func openCard(named title: String, in app: XCUIApplication) {
    let card = app.buttons.matching(
      NSPredicate(format: "label CONTAINS[c] %@", title)
    ).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    card.tap()
  }

  private func openFirstDesignPage(in app: XCUIApplication) {
    openLibrary(app)
    selectCraft("Coloring", in: app)
    openCard(named: "Smithsonian Libraries Coloring Pages, Volume 2", in: app)
    let page = element("detail.book.page.design-page-0", in: app)
    makeHittable(page, in: app)
    page.tap()
    XCTAssertTrue(element("detail.page", in: app).waitForExistence(timeout: 5))
  }

  private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  private func button(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(identifier: identifier).firstMatch
  }

  private func assertArtworkLoaded(_ label: String, in app: XCUIApplication) {
    let artwork = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", label)
    ).firstMatch
    XCTAssertTrue(artwork.waitForExistence(timeout: 5), "\(label) never finished loading")
  }

  private func confirmationButton(named label: String, in app: XCUIApplication) -> XCUIElement {
    let sheetButton = app.sheets.buttons[label]
    return sheetButton.exists
      ? sheetButton : app.buttons.matching(identifier: label).firstMatch
  }

  private func makeHittable(_ element: XCUIElement, in app: XCUIApplication, scrolling container: XCUIElement? = nil) {
    let scrollArea = container ?? app
    // XCUITest reports an element under the translucent navigation bar as hittable,
    // but a tap at its center lands on the bar. Rows not built yet sit below.
    let bar = app.navigationBars.firstMatch
    func isReachable() -> Bool {
      element.isHittable && (!bar.exists || element.frame.midY >= bar.frame.maxY)
    }
    for _ in 0..<8 where !isReachable() {
      if element.exists, element.frame.midY < scrollArea.frame.midY { scrollArea.swipeDown() } else { scrollArea.swipeUp() }
    }
    XCTAssertTrue(isReachable())
  }

  private func capture(_ name: String) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    if let directory = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
      try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
      try screenshot.pngRepresentation.write(
        to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
      )
    }
  }
}
