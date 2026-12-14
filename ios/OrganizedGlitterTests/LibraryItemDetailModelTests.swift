import Foundation
import Testing

@testable import OrganizedGlitter

@MainActor
@Suite(.serialized)
struct LibraryItemDetailModelTests {
  @Test func statusFeedbackFollowsCommittedChanges() async throws {
    let library = try localFeatureLibrary()
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(model.statusSaveRevision == 0)
    #expect(!(await model.setStatus("wishlist")))
    #expect(model.statusSaveRevision == 0)
    #expect(await model.setStatus("progress"))
    #expect(model.statusSaveRevision == 1)
    #expect(model.item.status == "progress")
    #expect(!(await model.setStatus("progress")))
    #expect(model.statusSaveRevision == 1)
    #expect(await model.setStatus("completed"))
    #expect(model.statusSaveRevision == 2)
    try await library.close(removingData: false)
    #expect(!(await model.setStatus("stash")))
    #expect(model.statusSaveRevision == 2)
    #expect(model.item.status == "completed")
  }

  @Test func bookStatusAlsoConfirmsCommittedChanges() async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Quiet Pages")
    try await library.store.ingest(.book(book), scope: library.scope)
    let model = LibraryItemDetailModel(item: .book(book), library: library)
    #expect(await model.setStatus("completed"))
    #expect(model.statusSaveRevision == 1)
    #expect(model.item.status == "completed")
    try await library.close(removingData: false)
  }

  @Test func pageStatusQueuesPlainStatusPatch() async throws {
    let library = try localFeatureLibrary()
    let page = featurePage("page", book: "book", number: 3)
    try await library.store.ingest(.book(featureBook("book", title: "Quiet Pages")), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    #expect(await model.setStatus("in_progress"))
    #expect(model.statusSaveRevision == 1)
    #expect(model.item.status == "in_progress")
    let patch = try #require(await library.store.pendingOperations(scope: library.scope).last?.patch)
    #expect(patch == ["status": .string("in_progress")])
    try await library.close(removingData: false)
  }

  @Test func queuedPageCompletionCanUndoToInProgressAndKeepAnEarlierFinishDate() async throws {
    let library = try localFeatureLibrary()
    let scope = library.scope
    let finishDate = "2026-08-31 00:00:00.000Z"
    let page = featurePage("page", book: "book", number: 1, completedAt: finishDate)
    let key = LibraryItem.page(page).localRecordKey
    let startID = UUID()
    let finishID = UUID()
    try await library.store.ingest(.book(featureBook("book", title: "Garden")), scope: scope)
    try await library.store.ingest(.page(page), scope: scope)
    try await library.store.queueEdit(
      scope: scope, key: key, patch: ["status": .string("in_progress")], operationID: startID)
    try await library.store.queueEdit(
      scope: scope, key: key, patch: ["status": .string("completed")], operationID: finishID)

    let started = featurePage(
      page.id, book: page.book, number: 1, status: "in_progress", completedAt: finishDate)
    try await library.store.acknowledge(scope: scope, operationID: startID, record: .page(started))
    let operation = try #require(await library.store.nextPendingOperation(scope: scope))
    let completed = featurePage(
      page.id, book: page.book, number: 1, status: "completed", completedAt: finishDate)
    try await library.store.acknowledge(scope: scope, operationID: operation.id, record: .page(completed))
    let undo = try #require(PageStatusUndo(operation: operation, record: .page(completed)))
    #expect(undo.operationID == finishID)
    #expect(undo.previousStatus == .inProgress)
    #expect(undo.patch == ["status": "in_progress"])
    let restored = try await library.store.queueEdit(
      scope: scope, key: key, patch: undo.patch.mapValues { .string($0) },
      expectedPageUpdate: undo.updated)
    guard case .page(let restoredPage) = restored.item else {
      Issue.record("Expected a restored page")
      return
    }
    #expect(restoredPage.status == "in_progress")
    #expect(restoredPage.completedAt == finishDate)
    try await library.close(removingData: false)
  }

  @Test func reopenQueuedBeforeCompletionResponseUsesOriginalBase() async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Quiet Pages")
    let page = featurePage("page", book: book.id, number: 1)
    try await library.store.ingest(.book(book), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    #expect(await model.setStatus("completed"))
    let finish = try #require(await library.store.nextPendingOperation(scope: library.scope))
    #expect(finish.patch == ["status": .string("completed")])
    #expect(await model.setStatus("in_progress"))
    let date = "2026-11-29 00:00:00.000Z"
    let dated = featurePage(page.id, book: book.id, number: 1, status: "completed", completedAt: date)
    let accepted = try await library.store.acknowledge(
      scope: library.scope, operationID: finish.id, record: .page(dated))
    #expect(accepted.conflictTransition == nil)
    let reopen = try #require(await library.store.nextPendingOperation(scope: library.scope))
    #expect(reopen.base["completed_at"] == .null)
    #expect(reopen.base["status"] == .string("completed"))
    #expect(reopen.patch == ["status": .string("in_progress")])
    let activePage = featurePage(page.id, book: book.id, number: 1, status: "in_progress", completedAt: date)
    let reopened = try await library.store.acknowledge(
      scope: library.scope, operationID: reopen.id, record: .page(activePage))
    guard case .page(let saved) = reopened.entry?.item else { Issue.record("Expected saved page"); return }
    #expect(saved.completedAt == dated.completedAt)
    #expect(saved.status == "in_progress")
    try await library.close(removingData: false)
  }

  @Test(arguments: ["started_at", "completed_at"])
  func pageDateEditsQueueOnlyTheDateAndProjectCompletion(field: String) async throws {
    let library = try localFeatureLibrary()
    let page = featurePage("page", book: "book", number: 3)
    try await library.store.ingest(.book(featureBook("book", title: "Quiet Pages")), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    let day = try #require(DetailDateOnly.date("2026-09-17", timeZone: .gmt))

    #expect(await model.setDate(field, to: day))
    guard case .page(let saved) = model.item else { Issue.record("Expected page"); return }
    #expect((field == "started_at" ? saved.startedAt : saved.completedAt)?.hasPrefix("2026-09-17") == true)
    let first = try #require(await library.store.pendingOperations(scope: library.scope).first)
    #expect(first.patch == [field: .string("2026-09-17")])
    #expect(saved.status == (field == "completed_at" ? "completed" : page.status))

    #expect(await model.setDate(field, to: nil))
    guard case .page(let cleared) = model.item else { Issue.record("Expected page"); return }
    #expect((field == "started_at" ? cleared.startedAt : cleared.completedAt)?.nonEmpty == nil)
    _ = try await library.store.acknowledge(
      scope: library.scope, operationID: first.id, record: .page(saved))
    let patch = try #require(await library.store.pendingOperations(scope: library.scope).first?.patch)
    #expect(patch == [field: .string("")])
    #expect(cleared.status == saved.status)
    try await library.close(removingData: false)
  }

  @Test func clearingPageCompletionDatePreservesInProgressStatus() async throws {
    let library = try localFeatureLibrary()
    let page = featurePage(
      "page", book: "book", number: 3, status: "in_progress", completedAt: "2026-09-01")
    try await library.store.ingest(.book(featureBook("book", title: "Quiet Pages")), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)

    #expect(await model.setDate("completed_at", to: nil))
    #expect(model.item.status == "in_progress")
    let patch = try #require(await library.store.pendingOperations(scope: library.scope).first?.patch)
    #expect(patch == ["completed_at": .string("")])
    try await library.close(removingData: false)
  }

  @Test func inlineDateEditsQueueDateOnlyStringsAndClear() async throws {
    let library = try localFeatureLibrary()
    let project = featureProject(
      "project", title: "Moon Garden", status: "completed", dateCompleted: "2026-09-01")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    let day = try #require(DetailDateOnly.date("2026-09-17", timeZone: .gmt))

    #expect(await model.setDate("date_completed", to: day))
    guard case .diamond(let saved) = model.item else { Issue.record("Expected project"); return }
    #expect(saved.dateCompleted?.hasPrefix("2026-09-17") == true)
    var patch = try #require(await library.store.pendingOperations(scope: library.scope).last?.patch)
    #expect(patch["date_completed"] == .string("2026-09-17"))
    #expect(patch["status"] == nil)

    #expect(await model.setDate("date_completed", to: nil))
    guard case .diamond(let cleared) = model.item else { Issue.record("Expected project"); return }
    #expect(cleared.dateCompleted?.nonEmpty == nil)
    let first = try #require(await library.store.pendingOperations(scope: library.scope).first)
    _ = try await library.store.acknowledge(
      scope: library.scope, operationID: first.id,
      record: .diamond(featureProject(
        "project", title: "Moon Garden", status: "completed", dateCompleted: "2026-09-17 00:00:00.000Z")))
    patch = try #require(await library.store.pendingOperations(scope: library.scope).first?.patch)
    #expect(patch["date_completed"] == .string(""))
    try await library.close(removingData: false)
  }

  @Test(arguments: ["progress", "archived", "destashed"])
  func projectCompletionProjectsStatusWithoutWritingIt(status: String) async throws {
    let library = try localFeatureLibrary()
    let project = featureProject("project", title: "Moon Garden", status: status)
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    let day = try #require(DetailDateOnly.date("2026-09-17", timeZone: .gmt))

    #expect(await model.setDate("date_completed", to: day))
    #expect(model.item.status == (status == "progress" ? "completed" : status))
    let operation = try #require(await library.store.nextPendingOperation(scope: library.scope))
    #expect(operation.patch == ["date_completed": .string("2026-09-17")])
    #expect(operation.base["status"] == .string(status))
    try await library.close(removingData: false)
  }

  @Test func reselectingTheSamePageDayLeavesHistoricalStatusAlone() async throws {
    let library = try localFeatureLibrary()
    let page = featurePage(
      "page", book: "book", number: 1, status: "on_hold", completedAt: "2026-09-17 12:00:00.000Z")
    try await library.store.ingest(.book(featureBook("book", title: "Quiet Pages")), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    let day = try #require(DetailDateOnly.date("2026-09-17", timeZone: .gmt))
    #expect(!(await model.setDate("completed_at", to: day)))
    #expect(model.item.status == "on_hold")
    #expect(try await library.store.nextPendingOperation(scope: library.scope) == nil)
    try await library.close(removingData: false)
  }

  @Test func bookProgressIncludesOfflinePageStatusAndReopen() async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Quiet Pages", totalPages: 3)
    let page = featurePage("page", book: book.id, number: 1)
    let other = featurePage("other", book: book.id, number: 2, status: "completed")
    let outside = featurePage("outside", book: book.id, number: 4, status: "completed")
    _ = try await library.store.ingestSnapshot(LocalFullSnapshot(
      version: 1, projects: [], coloringBooks: [book], coloringPages: [page, other, outside],
      progressNotes: [], coloringPageProgressNotes: []), scope: library.scope)
    try await library.loadLocal()
    let bookModel = LibraryItemDetailModel(item: .book(book), library: library)
    let pageModel = LibraryItemDetailModel(item: .page(page), library: library)
    let day = try #require(DetailDateOnly.date("2026-09-17", timeZone: .gmt))

    #expect(await pageModel.setDate("completed_at", to: day))
    #expect(await bookModel.load())
    guard case .book(let completed) = bookModel.item else { Issue.record("Expected book"); return }
    #expect(completed.completedPages == 2)
    #expect(completed.completionPercentage == 67)
    await bookModel.setBookPageFilter(.completed)
    #expect(Set(bookModel.bookPages.map(\.id)) == [page.id, other.id, outside.id])

    #expect(await pageModel.setStatus("in_progress"))
    #expect(await bookModel.load())
    guard case .book(let reopened) = bookModel.item else { Issue.record("Expected book"); return }
    #expect(reopened.completedPages == 1)
    #expect(reopened.completionPercentage == 33)
    #expect(bookModel.bookPages.map(\.id) == [other.id, outside.id])
    #expect(DetailDateOnly.day(pageModel.item.completionDate) == "2026-09-17")
    try await library.close(removingData: false)
  }

  @Test func inlineRenameAndSpecEditsSaveLocally() async throws {
    let library = try localFeatureLibrary()
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(await model.updateFields(["title": "Sun Garden", "kit_category": "mini"]))
    guard case .diamond(let saved) = model.item else { Issue.record("Expected project"); return }
    #expect(saved.title == "Sun Garden")
    #expect(saved.kitCategory == "mini")
    #expect(!(await model.updateFields([:])))
    try await library.close(removingData: false)
  }

  @Test func rejectedInlineEditKeepsSavedValueAndShowsError() async throws {
    let library = try localFeatureLibrary()
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(!(await model.updateFields(["total_pages": "100"])))
    #expect(model.item.title == "Moon Garden")
    #expect(model.editErrorMessage != nil)
    #expect(model.statusSaveRevision == 0)
    try await library.close(removingData: false)
  }

  @Test func dateOnlyStringUsesTheGivenTimeZone() throws {
    let instant = try #require(ISO8601DateFormatter().date(from: "2026-09-18T02:30:00Z"))
    #expect(DetailDateOnly.string(from: instant, timeZone: .gmt) == "2026-09-18")
    let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
    #expect(DetailDateOnly.string(from: instant, timeZone: pacific) == "2026-09-17")
    let day = try #require(DetailDateOnly.date("2026-03-08", timeZone: pacific))
    #expect(DetailDateOnly.string(from: day, timeZone: pacific) == "2026-03-08")
  }

  @Test(arguments: [false, true])
  func statusFeedbackRepeatsAfterEditorSave(isBook: Bool) async throws {
    let library = try localFeatureLibrary()
    let item: LibraryItem = isBook
      ? .book(featureBook("book", title: "Quiet Pages"))
      : .diamond(featureProject("project", title: "Moon Garden"))
    try await library.store.ingest(item, scope: library.scope)
    let model = LibraryItemDetailModel(item: item, library: library)
    #expect(await model.setStatus("completed"))
    #expect(model.statusSaveRevision == 1)

    let saved: LibraryItem
    if isBook {
      saved = .book(try await library.update(
        collection: "coloring_books", id: "book", body: ["status": "purchased"]))
    } else {
      saved = .diamond(try await library.update(
        collection: "projects", id: "project", body: ["status": "progress"]))
    }
    await model.acceptSaved(saved)
    #expect(model.statusSaveRevision == 1)
    #expect(await model.setStatus("completed"))
    #expect(model.statusSaveRevision == 2)
    #expect(model.item.status == "completed")
    try await library.close(removingData: false)
  }

  @Test func changingANoteDateKeepsNewerFormattingAndViceVersa() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://note-edit.example.test")!,
      sessionStore: KeychainSessionStore(service: "NoteEdit.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let original = DiamondProgressNoteRecord(
      id: "note-edit", project: project.id, content: "<p><strong>First</strong> colors</p>",
      date: "2026-09-01 00:00:00.000Z", image: "shown.jpg", created: "2026-09-01",
      updated: "2026-09-01", expand: nil)
    try await library.store.ingestNote(original, scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(await model.load())

    let day = try #require(DetailDateOnly.date("2026-09-02"))
    #expect(await model.updateProgressNote(
      .diamond(original), content: original.content.projectNoteSource, date: day) == nil)
    let dated = try #require(model.progressNotes.first)
    #expect(dated.date == "2026-09-02")
    #expect(dated.content == "**New caption**")

    #expect(await model.updateProgressNote(dated, content: "Final colors", date: day) == nil)
    #expect(model.progressNotes.first?.content == "Final colors")
    #expect(model.progressNotes.first?.date == "2026-09-03")
    try await library.close(removingData: true)
  }

  @Test func removingANotePhotoKeepsAReplacementFromAnotherDevice() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://photo-change.example.test")!,
      sessionStore: KeychainSessionStore(service: "PhotoChange.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let original = DiamondProgressNoteRecord(
      id: "photo-change", project: project.id, content: "First colors", date: "2026-09-01",
      image: "shown.jpg", created: "2026-09-01", updated: "2026-09-01", expand: nil)
    try await library.store.ingestNote(original, scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(await model.load())

    let message = await model.removeProgressNotePhoto(.diamond(original))

    #expect(message == "This photo has changed. Refresh and try again.")
    #expect(model.progressNotes.first?.image == "replacement.jpg")
    #expect(model.progressNotes.first?.content == "New caption")
    try await library.close(removingData: true)
  }

  @Test func lostNoteResponseNeedsAuthoritativeRefreshBeforeRetry() async throws {
    LostNoteURLProtocol.snapshotAvailable = false
    LostNoteURLProtocol.createRequests = 0
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://lost-note.example.test")!,
      sessionStore: KeychainSessionStore(service: "LostNoteTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(
      client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(await model.load())

    let saved = await model.addProgressNote(
      content: "Half finished", date: Date(timeIntervalSince1970: 0), photo: nil)
    #expect(!saved)
    #expect(model.unresolvedWriteState == .needsRefresh)
    #expect(model.mutationErrorMessage?.contains("Adding a progress note needs a connection") == true)
    #expect(model.mutationErrorMessage?.contains("refresh status before adding another note") == true)
    #expect(model.progressNotes.isEmpty)
    #expect(LostNoteURLProtocol.createRequests == 1)
    let duplicate = await model.addProgressNote(
      content: "Half finished", date: Date(timeIntervalSince1970: 0), photo: nil)
    #expect(!duplicate)
    #expect(LostNoteURLProtocol.createRequests == 1)

    LostNoteURLProtocol.snapshotAvailable = true
    #expect(await model.refreshUnresolvedWriteStatus())
    #expect(model.unresolvedWriteState == .refreshed)
    #expect(model.progressNotes.map(\.recordID) == ["saved-note"])
    #expect(model.lastAddedProgressNoteID == nil)
  }

  @Test(arguments: [false, true])
  func disconnectedPageWritesRequireRefreshBeforeRetry(isNote: Bool) async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OfflinePagePhotoURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://offline-page-photo.example.test")!,
      sessionStore: KeychainSessionStore(service: "OfflinePagePhotoTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(
      client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let page = featurePage("page", book: "book", number: 1)
    try await library.store.ingest(.book(featureBook("book", title: "Quiet Pages")), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    #expect(await model.load())

    let photo = ProcessedDetailPhoto(
      data: Data([1, 2, 3]), fileName: "example.jpg", contentType: "image/jpeg")
    if isNote {
      #expect(!(await model.addProgressNote(content: "Half finished", date: .now, photo: nil)))
      #expect(model.mutationErrorMessage?.contains("Adding a progress note needs a connection") == true)
      #expect(model.mutationErrorMessage?.contains("refresh status before adding another note") == true)
      #expect(!(await model.addProgressNote(content: "Half finished", date: .now, photo: nil)))
    } else {
      #expect(!(await model.appendPagePhoto(photo)))
      #expect(model.mutationErrorMessage?.contains("Adding a photo needs a connection") == true)
      #expect(model.mutationErrorMessage?.contains("refresh status before starting another upload") == true)
      #expect(!(await model.appendPagePhoto(photo)))
    }
    #expect(model.unresolvedWriteState == .needsRefresh)
  }

  @Test func unsupportedBookNoteDoesNotChangeFollowingWriteRecovery() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OfflinePagePhotoURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://unsupported-book-note.example.test")!,
      sessionStore: KeychainSessionStore(service: "UnsupportedBookNoteTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(
      client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let book = featureBook("book", title: "Quiet Pages")
    let page = featurePage("page", book: book.id, number: 1)
    try await library.store.ingest(.book(book), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .book(book), library: library)
    #expect(await model.load())

    #expect(!(await model.addProgressNote(content: "Progress", date: .now, photo: nil)))
    #expect(!model.isMutating)
    #expect(model.unresolvedWriteState == nil)
    #expect(model.mutationErrorMessage == nil)
    #expect(model.editErrorMessage == nil)

    await model.acceptSaved(.page(page))
    let photo = ProcessedDetailPhoto(
      data: Data([1, 2, 3]), fileName: "example.jpg", contentType: "image/jpeg")
    #expect(!(await model.appendPagePhoto(photo)))
    #expect(model.mutationErrorMessage?.contains("Adding a photo needs a connection") == true)
    #expect(model.mutationErrorMessage?.contains("Adding a progress note") == false)
  }

  @Test func confirmedNoteRevealClearsOnlyWhenThatNoteIsDeleted() async throws {
    LostNoteURLProtocol.snapshotAvailable = false
    LostNoteURLProtocol.createSucceeds = true
    LostNoteURLProtocol.deleteSucceeds = true
    defer {
      LostNoteURLProtocol.createSucceeds = false
      LostNoteURLProtocol.deleteSucceeds = false
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://saved-note.example.test")!,
      sessionStore: KeychainSessionStore(service: "SavedNoteTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(
      client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    try await library.store.ingestNote(
      DiamondProgressNoteRecord(
        id: "older-note", project: project.id, content: "Earlier work",
        date: "1969-12-31", image: nil, created: "1969-12-31",
        updated: "1969-12-31", expand: nil),
      scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(await model.load())
    #expect(model.lastAddedProgressNoteID == nil)

    #expect(
      await model.addProgressNote(
        content: "Half finished", date: Date(timeIntervalSince1970: 0), photo: nil))
    #expect(model.lastAddedProgressNoteID == "created-note")
    #expect(model.progressNotes.map(\.recordID) == ["created-note", "older-note"])

    let older = try #require(model.progressNotes.first { $0.recordID == "older-note" })
    #expect(await model.deleteProgressNote(older) == nil)
    #expect(model.lastAddedProgressNoteID == "created-note")
    #expect(model.progressNotes.map(\.recordID) == ["created-note"])

    let created = try #require(model.progressNotes.first { $0.recordID == "created-note" })
    #expect(await model.deleteProgressNote(created) == nil)
    #expect(model.lastAddedProgressNoteID == nil)
    #expect(model.progressNotes.isEmpty)
  }

  @Test func pageNoteCreationDecodesColoringRecord() async throws {
    LostNoteURLProtocol.createPageSucceeds = true
    defer { LostNoteURLProtocol.createPageSucceeds = false }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://saved-page-note.example.test")!,
      sessionStore: KeychainSessionStore(service: "SavedPageNoteTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "feature-user"))
    let library = LibrarySession(
      client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let book = featureBook("book", title: "Quiet Pages")
    let page = featurePage("page", book: book.id, number: 1)
    try await library.store.ingest(.book(book), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    #expect(await model.load())

    #expect(
      await model.addProgressNote(
        content: "First colors", date: Date(timeIntervalSince1970: 0), photo: nil))
    #expect(model.lastAddedProgressNoteID == "created-coloring-note")
    #expect(model.progressNotes.count == 1)
    #expect(model.progressNotes.first?.collection == "coloring_page_progress_notes")
    #expect(model.progressNotes.first?.recordID == "created-coloring-note")
  }

  @Test func addingAPhotoKeepsTheCaptionAnotherDeviceSaved() async throws {
    let library = try await photoEditLibrary()
    let project = featureProject("project", title: "Moon Garden")
    let original = DiamondProgressNoteRecord(
      id: "cloud", project: "project", content: "Started", date: "2026-09-01", image: nil,
      created: "2026-09-01", updated: "2026-09-01", expand: nil)
    try await library.store.ingest(.diamond(project), scope: library.scope)
    try await library.store.ingestNote(original, scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    try #require(await model.load())
    let day = try #require(DetailDateOnly.date("2026-09-02"))
    let photo = ProcessedDetailPhoto(data: Data([1, 2, 3]), fileName: "sky.jpg", contentType: "image/jpeg")

    #expect(await model.updateProgressNote(.diamond(original), content: "Started", date: day, photo: photo) == nil)
    let saved = try #require(model.progressNotes.first)
    #expect(saved.image == "sky-saved.jpg")
    #expect(saved.date == "2026-09-02")
    #expect(saved.content == "Clouds finished")
    #expect(library.progressNotes.first?.image == "sky-saved.jpg")
    try await library.close(removingData: false)
  }

  @Test func photoReplacementChecksForANewerPageAttachmentBeforeUploading() async throws {
    let library = try await photoEditLibrary()
    let page = featurePage("page", book: "book", number: 1)
    let original = ColoringProgressNoteRecord(
      id: "leaf", user: library.userID, page: "page", content: "Leaves", date: "2026-09-01",
      image: "leaves.jpg", created: "2026-09-01", updated: "2026-09-01", expand: nil)
    try await library.store.ingest(.book(featureBook("book", title: "Garden")), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    try await library.store.ingestNote(original, scope: library.scope)
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    try #require(await model.load())
    let day = try #require(DetailDateOnly.date("2026-09-01"))
    let photo = ProcessedDetailPhoto(data: Data([4, 5, 6]), fileName: "fern.jpg", contentType: "image/jpeg")

    let error = await model.updateProgressNote(.coloring(original), content: "Leaves", date: day, photo: photo)
    #expect(error == "This note changed. Your photo wasn’t uploaded. Reopen the note to review the latest version.")
    #expect(model.unresolvedWriteState == nil)
    try await library.close(removingData: false)
  }

  private func photoEditLibrary() async throws -> LibrarySession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://note-attachment.example.test")!,
      sessionStore: KeychainSessionStore(service: "NoteAttachmentTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(.init(token: "fixture-token", userID: "feature-user"))
    return LibrarySession(client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
  }

  @Test func lostProgressPhotoResponseRequiresReviewingTheNewCover() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LostNoteURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://lost-cover.example.test")!,
      sessionStore: KeychainSessionStore(service: "LostCoverTests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(.init(token: "fixture-token", userID: "feature-user"))
    let library = LibrarySession(client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    try await library.store.ingestNote(
      DiamondProgressNoteRecord(
        id: "moon", project: "project", content: "Half finished", date: "2026-09-01",
        image: "moon.jpg", created: "2026-09-01", updated: "2026-09-01", expand: nil),
      scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    try #require(await model.load())
    let note = try #require(model.progressPhotoNotes.first)
    let choice = try #require(ProgressPhotoSelection(item: model.item, note: note, userID: library.userID))

    let message = await model.useProgressPhoto(choice)
    #expect(message == "We couldn’t confirm the change. Check the refreshed cover and album before trying again.")
    #expect(model.unresolvedWriteState == .refreshed)
    guard case .diamond(let saved) = model.item else { Issue.record("Expected a kit"); return }
    #expect(saved.image == "saved-cover.jpg")
    #expect(!(await model.setStatus("progress")))
    await model.clearUnresolvedWriteRecovery()
    #expect(model.unresolvedWriteState == nil)
    try await library.close(removingData: false)
  }

  @Test func progressNotesKeepLoadedPagesAfterReloadsAndSaves() async throws {
    let library = try localFeatureLibrary()
    let project = featureProject("project", title: "Moon Garden")
    try await library.store.ingest(.diamond(project), scope: library.scope)
    for index in 0..<45 {
      let note = DiamondProgressNoteRecord(
        id: "note-\(index)", project: project.id, content: "Progress",
        date: "2026-09-01", image: nil, created: "2026-09-01",
        updated: "2026-09-01", expand: nil)
      try await library.store.ingestNote(note, scope: library.scope)
    }
    let model = LibraryItemDetailModel(item: .diamond(project), library: library)
    #expect(await model.load())
    #expect(model.progressNotes.count == 20)
    await model.loadMoreProgressNotes()
    let loadedIDs = model.progressNotes.map(\.recordID)
    #expect(loadedIDs.count == 40)
    #expect(await model.load())
    #expect(model.progressNotes.map(\.recordID) == loadedIDs)
    #expect(await model.setStatus("progress"))
    #expect(model.progressNotes.map(\.recordID) == loadedIDs)
    let edited: DiamondProjectRecord = try await library.update(
      collection: "projects", id: project.id, body: ["title": "Moon Garden updated"])
    await model.acceptSaved(.diamond(edited))
    #expect(model.progressNotes.map(\.recordID) == loadedIDs)
    #expect(model.canLoadMoreProgressNotes)
    await model.loadMoreProgressNotes()
    #expect(model.progressNotes.count == 45)
    #expect(!model.canLoadMoreProgressNotes)
    #expect(await model.load())
    #expect(model.progressNotes.count == 45)
    try await library.close(removingData: false)
  }

  @Test(arguments: [false, true])
  func refreshKeepsAnOpenNoteThatSlipsPastTheFirstPage(onPage: Bool) async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Quiet Pages")
    let page = featurePage("page", book: book.id, number: 1)
    let project = featureProject("project", title: "Moon Garden")
    let item: LibraryItem = onPage ? .page(page) : .diamond(project)
    if onPage { try await library.store.ingest(.book(book), scope: library.scope) }
    try await library.store.ingest(item, scope: library.scope)
    func addNote(_ day: Int) async throws {
      let date = String(format: "2026-09-%02d", day)
      if onPage {
        try await library.store.ingestNote(
          ColoringProgressNoteRecord(
            id: "note-\(day)", user: library.userID, page: page.id, content: "Leaves",
            date: date, image: nil, created: date, updated: date, expand: nil),
          scope: library.scope)
      } else {
        try await library.store.ingestNote(
          DiamondProgressNoteRecord(
            id: "note-\(day)", project: project.id, content: "Leaves", date: date,
            image: nil, created: date, updated: date, expand: nil),
          scope: library.scope)
      }
    }
    for day in 1...20 { try await addNote(day) }
    let model = LibraryItemDetailModel(item: item, library: library)
    #expect(await model.load())
    #expect(model.progressNotes.last?.recordID == "note-1")
    model.editingNoteIDs.insert("note-1")

    try await addNote(21)
    #expect(await model.load())

    #expect(model.progressNotes.map(\.recordID) == (1...21).reversed().map { "note-\($0)" })
    #expect(model.editingNoteIDs == ["note-1"])
    #expect(!model.canLoadMoreProgressNotes)
    try await library.close(removingData: false)
  }

  @Test func bookGridUsesProgressOnlyForRevealedPagesWithoutArtwork() async throws {
    let library = try localFeatureLibrary()
    var book = featureBook("book", title: "Mystery garden")
    book.isMystery = true
    try await library.store.ingest(.book(book), scope: library.scope)
    for number in 1...3 {
      let page = ColoringPageRecord(
        id: "page-\(number)", book: book.id, pageNumber: number, status: "in_progress",
        photos: number == 2 ? ["main.png"] : [], revealedSubject: number == 3 ? nil : "Flower",
        completedAt: nil, startedAt: nil, created: "2026-09-01", updated: "2026-09-01", expand: nil)
      try await library.store.ingest(.page(page), scope: library.scope)
      for day in 1...3 {
        let date = "2026-09-0\(day)"
        try await library.store.ingestNote(
          ColoringProgressNoteRecord(
            id: "note-\(number)-\(day)", user: library.userID, page: page.id, content: "Leaves",
            date: date, image: day == 3 ? nil : "photo-\(day).png", created: date, updated: date, expand: nil),
          scope: library.scope)
      }
    }
    let model = LibraryItemDetailModel(item: .book(book), library: library)
    #expect(await model.load())
    #expect(model.bookPagePhotoNotes.mapValues(\.recordID) == ["page-1": "note-1-2"])
  }

  @Test func inProgressGridKeepsPausedPagesAndChosenPalettesInView() async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Night Garden")
    try await library.store.ingest(.book(book), scope: library.scope)
    for (index, status) in ["not_started", "palette_chosen", "in_progress", "on_hold", "completed"].enumerated() {
      let page = featurePage(status, book: book.id, number: index + 1, status: status)
      try await library.store.ingest(.page(page), scope: library.scope)
    }
    let model = LibraryItemDetailModel(item: .book(book), library: library)
    #expect(await model.load())
    await model.setBookPageFilter(.inProgress)
    #expect(model.bookPages.map(\.pageNumber) == [2, 3, 4])
    #expect(!model.revealBookPageIfFilteredOut("on_hold"))
    #expect(model.showBookPage(number: 2) == "palette_chosen")
    #expect(model.bookPageFilter == .inProgress)
  }

  @Test func bookPagesFilterAndPaginateFromLocalLibrary() async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Quiet Pages")
    try await library.store.ingest(.book(book), scope: library.scope)
    for number in 1...30 {
      try await library.store.ingest(
        .page(featurePage("page-\(number)", book: book.id, number: number,
          status: number.isMultiple(of: 2) ? "completed" : "in_progress")),
        scope: library.scope)
    }
    let model = LibraryItemDetailModel(item: .book(book), library: library)
    #expect(await model.load())
    #expect(model.bookPages.count == 24)
    #expect(model.canLoadMoreBookPages)
    await model.loadMoreBookPages()
    #expect(model.bookPages.count == 30)
    await model.setBookPageFilter(.completed)
    #expect(model.bookPages.count == 15)
    #expect(model.bookPages.allSatisfy { $0.status == "completed" })
  }

  @Test func detailLoadsCurrentLocalRecordAfterUpdate() async throws {
    let library = try localFeatureLibrary()
    let initial = featureProject("project", title: "First", status: "wishlist")
    try await library.store.ingest(.diamond(initial), scope: library.scope)
    let model = LibraryItemDetailModel(item: .diamond(initial), library: library)
    #expect(await model.load())
    try await library.store.ingest(
      .diamond(featureProject("project", title: "Changed", status: "progress")),
      scope: library.scope)
    #expect(await model.load())
    #expect(model.item.title == "Changed")
    #expect(model.item.status == "progress")
  }

  @Test func diamondNotesLoadFromDownloadedSnapshotInDateOrder() async throws {
    let library = try localFeatureLibrary()
    let snapshot = try JSONDecoder().decode(LocalFullSnapshot.self, from: Data(#"""
    {
      "version":1,
      "projects":[{"id":"project","title":"Moon Garden","user":"feature-user","status":"progress","kit_category":"full","created":"2026-09-01","updated":"2026-09-01"}],
      "coloringBooks":[],"coloringPages":[],"coloringPageProgressNotes":[],
      "progressNotes":[
        {"id":"older","project":"project","content":"First","date":"2026-09-02","created":"2026-09-02","updated":"2026-09-02"},
        {"id":"newer","project":"project","content":"Next","date":"2026-09-03","created":"2026-09-03","updated":"2026-09-03"}
      ]
    }
    """#.utf8))
    try await library.store.ingestSnapshot(snapshot, scope: library.scope)
    let model = LibraryItemDetailModel(
      item: .diamond(featureProject("project", title: "Moon Garden", status: "progress")),
      library: library)
    #expect(await model.load())
    #expect(model.progressNotes.map(\.recordID) == ["newer", "older"])
  }

  @Test func pageNotesShareNewestFirstTimelineAndDeleteLocally() async throws {
    let library = try localFeatureLibrary()
    let book = featureBook("book", title: "Quiet Pages")
    let page = featurePage("page", book: book.id, number: 3)
    try await library.store.ingest(.book(book), scope: library.scope)
    try await library.store.ingest(.page(page), scope: library.scope)
    for (id, date) in [("older", "2026-09-02"), ("newer", "2026-09-03")] {
      try await library.store.ingestNote(
        ColoringProgressNoteRecord(
          id: id, user: library.userID, page: page.id, content: "**Progress**",
          date: date, image: nil, created: date, updated: date, expand: nil),
        scope: library.scope)
    }
    let model = LibraryItemDetailModel(item: .page(page), library: library)
    #expect(await model.load())
    #expect(model.progressNotes.map(\.recordID) == ["newer", "older"])
    #expect(model.progressNotes.allSatisfy { $0.collection == "coloring_page_progress_notes" })

    try await library.store.removeNote(
      kind: .coloring, id: "newer", scope: library.scope)
    #expect(await model.load())
    #expect(model.progressNotes.map(\.recordID) == ["older"])
  }
}

private final class LostNoteURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var snapshotAvailable = false
  nonisolated(unsafe) static var createRequests = 0
  nonisolated(unsafe) static var createSucceeds = false
  nonisolated(unsafe) static var createPageSucceeds = false
  nonisolated(unsafe) static var deleteSucceeds = false

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    if request.url?.host == "note-attachment.example.test" {
      switch (request.httpMethod, request.url?.path) {
      case ("GET", "/api/collections/progress_notes/records/cloud"):
        respond("""
          {"id":"cloud","project":"project","content":"Clouds finished","date":"2026-09-01","image":"",
           "created":"2026-09-01","updated":"2026-09-02"}
          """)
      case ("PATCH", "/api/collections/progress_notes/records/cloud"):
        let body = String(decoding: request.bodyData, as: UTF8.self)
        guard body.contains("name=\"date\"\r\n\r\n2026-09-02"),
          body.contains("name=\"image\"; filename=\"sky.jpg\""), !body.contains("name=\"content\"")
        else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        respond("""
          {"id":"cloud","project":"project","content":"Clouds finished","date":"2026-09-02",
           "image":"sky-saved.jpg","created":"2026-09-01","updated":"2026-09-03"}
          """)
      case ("GET", "/api/collections/coloring_page_progress_notes/records/leaf"):
        respond("""
          {"id":"leaf","user":"feature-user","page":"page","content":"Leaves","date":"2026-09-01",
           "image":"newer.jpg","created":"2026-09-01","updated":"2026-09-02"}
          """)
      case ("PATCH", "/api/collections/coloring_page_progress_notes/records/leaf"):
        Issue.record("The reviewed photo had already been replaced")
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      default: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      }
      return
    }
    if request.url?.host == "lost-cover.example.test" {
      let kit = """
        {"id":"project","user":"feature-user","title":"Moon Garden","status":"wishlist",
         "kit_category":"full","created":"2026-09-01","updated":"2026-09-02","album":[],"revision":1,
         "image":"saved-cover.jpg"}
        """
      switch request.url?.path {
      case "/api/collections/projects/records/project":
        respond(kit.replacingOccurrences(of: "saved-cover.jpg", with: ""))
      case "/api/detail/kit/project/progress-photo":
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
      case "/api/mobile/sync/snapshot":
        respond("""
          {"version":1,"projects":[\(kit)],"coloringBooks":[],"coloringPages":[],"coloringPageProgressNotes":[],
           "progressNotes":[{"id":"moon","project":"project","content":"Half finished","date":"2026-09-01",
           "image":"moon.jpg","created":"2026-09-01","updated":"2026-09-01"}]}
          """)
      default: client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      }
      return
    }
    if request.httpMethod == "PATCH", request.url?.path == "/api/collections/progress_notes/records/note-edit",
      let patch = try? JSONDecoder().decode([String: String].self, from: request.bodyData) {
      // Each request races with an edit to the other field.
      let caption = patch["content"] ?? "**New caption**"
      let day = patch["date"] ?? "2026-09-03"
      respond("""
        {"id":"note-edit","project":"project","content":"\(caption)","date":"\(day)",
         "image":"shown.jpg","created":"2026-09-01","updated":"2026-09-03"}
        """)
      return
    }
    if request.httpMethod == "PATCH", request.url?.path == "/api/collections/progress_notes/records/photo-change" {
      let patch = try? JSONDecoder().decode([String: [String]].self, from: request.bodyData)
      let image = patch == ["image-": ["shown.jpg"]] ? "replacement.jpg" : ""
      respond("""
        {"id":"photo-change","project":"project","content":"New caption","date":"2026-09-01",
         "image":"\(image)","created":"2026-09-01","updated":"2026-09-02"}
        """)
      return
    }
    if Self.createPageSucceeds, request.httpMethod == "POST",
      request.url?.path == "/api/collections/coloring_page_progress_notes/records"
    {
      respond(#"{"id":"created-coloring-note","user":"feature-user","page":"page","content":"First colors","date":"1970-01-01","created":"2026-09-01","updated":"2026-09-01"}"#)
      return
    }
    if Self.createSucceeds, request.httpMethod == "POST" {
      respond(#"{"id":"created-note","project":"project","content":"Half finished","date":"1970-01-01","created":"2026-09-01","updated":"2026-09-01"}"#)
      return
    }
    if Self.deleteSucceeds, request.httpMethod == "DELETE" {
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    guard request.url?.path == "/api/mobile/sync/snapshot" else {
      Self.createRequests += 1
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
      return
    }
    guard Self.snapshotAvailable else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    respond(#"{"version":1,"projects":[{"id":"project","user":"feature-user","title":"Moon Garden","status":"wishlist","kit_category":"full","created":"2026-09-01","updated":"2026-09-01"}],"coloringBooks":[],"coloringPages":[],"progressNotes":[{"id":"saved-note","project":"project","content":"Half finished","date":"2026-09-01","created":"2026-09-01","updated":"2026-09-01"}],"coloringPageProgressNotes":[]}"#)
  }

  private func respond(_ body: String) {
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class OfflinePagePhotoURLProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
  }
  override func stopLoading() {}
}
