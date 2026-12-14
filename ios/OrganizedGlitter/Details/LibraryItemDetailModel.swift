import Foundation
import Observation

enum BookPageFilter: String, CaseIterable, Identifiable {
  case all
  case inProgress = "in_progress"
  case completed
  case notStarted = "not_started"

  var id: Self { self }

  var title: String {
    switch self {
    case .all: "All"
    case .inProgress: "In progress"
    case .completed: "Completed"
    case .notStarted: "Not started"
    }
  }

  func includes(_ status: String) -> Bool {
    switch self {
    case .all: true
    case .inProgress:
      status == PageStatus.paletteChosen.rawValue || status == PageStatus.inProgress.rawValue
        || status == PageStatus.onHold.rawValue
    case .notStarted, .completed: status == rawValue
    }
  }
}

struct BookPageLocation {
  let book: ColoringBookRecord
  let previous: ColoringPageRecord?
  let next: ColoringPageRecord?

  init?(page: ColoringPageRecord, items: [LibraryItem], userID: String) {
    var parent: ColoringBookRecord?
    var before: ColoringPageRecord?
    var after: ColoringPageRecord?
    for item in items {
      switch item {
      case .book(let book) where book.id == page.book && book.user == userID:
        parent = book
      case .page(let other) where other.book == page.book:
        if other.pageNumber < page.pageNumber && other.pageNumber > (before?.pageNumber ?? 0) {
          before = other
        } else if other.pageNumber > page.pageNumber && other.pageNumber < (after?.pageNumber ?? .max) {
          after = other
        }
      default: break
      }
    }
    guard let parent else { return nil }
    book = parent
    previous = before
    next = after
  }
}

extension LibraryItemDetailModel: Identifiable {}

enum DetailUnresolvedWriteState: Equatable {
  case needsRefresh
  case refreshed
}

@MainActor
@Observable
final class LibraryItemDetailModel {
  let library: LibrarySession
  let initialNoteContent: String
  var client: PocketBaseClient { library.client }
  var userID: String { library.userID }

  private(set) var item: LibraryItem
  private(set) var progressNotes: [ProgressNoteItem] = []
  /// The note the server most recently confirmed from this model, for the saved-entry reveal.
  private(set) var lastAddedProgressNoteID: String?
  private(set) var statusSaveRevision = 0
  private var lastStatusOperationID: UUID?
  private(set) var bookPages: [ColoringPageRecord] = []
  private(set) var pageLocation: BookPageLocation?
  var isEditingTitle = false
  private(set) var bookPagePhotoNotes: [String: ProgressNoteItem] = [:]
  var needsBookPageRefresh = false
  private(set) var canLoadMoreBookPages = false
  private(set) var canLoadMoreProgressNotes = false

  var bookPageFilter = BookPageFilter.all
  var isLoading = false
  private(set) var hasLoaded = false
  var isLoadingMore = false
  var isMutating = false
  var errorMessage: String?
  var mutationErrorMessage: String? {
    didSet { photoMutationErrorMessage = nil }
  }
  var noteMutationErrorMessage: String? {
    photoMutationErrorMessage == nil ? mutationErrorMessage : nil
  }
  private(set) var editErrorMessage: String?
  private(set) var unresolvedWriteState: DetailUnresolvedWriteState?
  private(set) var unresolvedStatusWrite = false
  private(set) var unresolvedCoverWrite = false
  var albumUnavailable = false

  private var bookPagesPage = 0
  private var bookPagesTotalPages = 0
  private var progressNotesPage = 0
  var editingNoteIDs = Set<String>()
  private var generation = 0
  private(set) var unresolvedPhotoAction = false
  private(set) var unresolvedPagePhotoUpload = false
  private(set) var isChangingPagePhoto = false
  private(set) var photoMutationErrorMessage: String?
  private var unresolvedNoteWriteIncludesPhoto = false
  private var unresolvedNoteCreate = false
  private var unresolvedNoteAction: String?
  private static let bookPagesPerPage = 24
  static let projectExpand = "company,artist,project_tags_via_project.tag"

  init(item: LibraryItem, library: LibrarySession, initialNoteContent: String = "") {
    self.item = item
    self.initialNoteContent = initialNoteContent
    self.library = library
  }

  @discardableResult
  func load(preservingLoadedBookPages: Bool = false) async -> Bool {
    generation += 1
    isLoading = true
    errorMessage = nil
    defer {
      isLoading = false
      hasLoaded = true
    }

    do {
      try await library.loadLocal()
      if let current = library.items.first(where: { $0.id == item.id }) {
        item = current.retainingListingContext(from: item)
      } else if library.hasSnapshot {
        errorMessage = APIError.notFound.detailLoadMessage
        return false
      }
      switch item {
      case .diamond(let project):
        projectProgressNotes(projectID: project.id, pagesToShow: max(progressNotesPage, 1))
      case .book(let book):
        let pagesToShow = preservingLoadedBookPages ? max(bookPagesPage, 1) : 1
        projectBookPages(bookID: book.id, pagesToShow: pagesToShow)
      case .page(let page):
        if unresolvedWriteState == nil, library.photoReviewRequired(id: page.id) {
          unresolvedPhotoAction = true
          unresolvedWriteState = .needsRefresh
          mutationErrorMessage = "Photo action needs review. Refresh photos before changing this page again."
          photoMutationErrorMessage = mutationErrorMessage
        }
        pageLocation = BookPageLocation(page: page, items: library.items, userID: userID)
        pageProgressNotes(pageID: page.id, pagesToShow: max(progressNotesPage, 1))
      }
      return true
    } catch APIError.cancelled {
      return false
    } catch {
      errorMessage = error.detailLoadMessage
      return false
    }
  }

  func refresh() async {
    do { try await library.refresh() } catch { errorMessage = error.detailLoadMessage }
    await load(preservingLoadedBookPages: true)
  }

  func setBookPageFilter(_ filter: BookPageFilter) async {
    guard bookPageFilter != filter else { return }
    bookPageFilter = filter
    library.captureAnalytics(.pagesFilterChanged, properties: ["record_type": "coloring_pages", "filter_active": filter != .all])
    await reloadBookPages()
  }

  func reloadBookPages() async {
    guard case .book(let book) = item else { return }
    projectBookPages(bookID: book.id, pagesToShow: 1)
  }

  func loadMoreBookPages() async {
    guard case .book(let book) = item, canLoadMoreBookPages else { return }
    projectBookPages(bookID: book.id, pagesToShow: bookPagesPage + 1)
  }

  func loadMoreProgressNotes() async {
    guard canLoadMoreProgressNotes else { return }
    switch item {
    case .diamond(let project):
      projectProgressNotes(projectID: project.id, pagesToShow: progressNotesPage + 1)
    case .page(let page):
      pageProgressNotes(pageID: page.id, pagesToShow: progressNotesPage + 1)
    case .book:
      break
    }
  }

  private func projectProgressNotes(projectID: String, pagesToShow: Int) {
    let matching = library.progressNotes.filter { $0.project == projectID }
      .map(ProgressNoteItem.diamond)
      .sorted { Self.progressNote($0, precedes: $1) }
    showProgressNotes(matching, pagesToShow: pagesToShow)
  }

  private func pageProgressNotes(pageID: String, pagesToShow: Int) {
    let matching = library.coloringPageProgressNotes.filter { $0.page == pageID }
      .map(ProgressNoteItem.coloring)
      .sorted { Self.progressNote($0, precedes: $1) }
    showProgressNotes(matching, pagesToShow: pagesToShow)
  }

  private func showProgressNotes(_ matching: [ProgressNoteItem], pagesToShow: Int) {
    editingNoteIDs.formIntersection(matching.map(\.recordID))
    let lastOpenIndex = matching.lastIndex { editingNoteIDs.contains($0.recordID) } ?? -1
    let shown = max(pagesToShow * 20, lastOpenIndex + 1)
    progressNotesPage = pagesToShow
    progressNotes = Array(matching.prefix(shown))
    canLoadMoreProgressNotes = shown < matching.count
  }

  var canJumpToPage: Bool {
    guard case .book(let book) = item else { return false }
    return book.totalPages > Self.bookPagesPerPage
  }

  func showBookPage(number: Int) -> String? {
    guard case .book(let book) = item else { return nil }
    for case .page(let page) in library.items where page.book == book.id && page.pageNumber == number {
      if !bookPageFilter.includes(page.status) { bookPageFilter = .all }
      projectBookPages(bookID: book.id, pagesToShow: bookPagesPage, including: page.id)
      return page.id
    }
    return nil
  }

  func revealBookPageIfFilteredOut(_ pageID: String) -> Bool {
    guard case .book(let book) = item, bookPageFilter != .all else { return false }
    for case .page(let page) in library.items where page.id == pageID && page.book == book.id {
      guard !bookPageFilter.includes(page.status) else { return false }
      bookPageFilter = .all
      projectBookPages(bookID: book.id, pagesToShow: bookPagesPage, including: pageID)
      return true
    }
    return false
  }

  private func projectBookPages(bookID: String, pagesToShow: Int, including pageID: String? = nil) {
    let matching = library.items.compactMap { item -> ColoringPageRecord? in
      guard case .page(let page) = item, page.book == bookID,
        bookPageFilter.includes(page.status) else { return nil }
      return page
    }.sorted { $0.pageNumber == $1.pageNumber ? $0.id < $1.id : $0.pageNumber < $1.pageNumber }
    let target = pageID.flatMap { id in matching.firstIndex { $0.id == id } } ?? 0
    bookPagesPage = max(pagesToShow, target / Self.bookPagesPerPage + 1)
    bookPagesTotalPages = (matching.count + Self.bookPagesPerPage - 1) / Self.bookPagesPerPage
    bookPages = Array(matching.prefix(bookPagesPage * Self.bookPagesPerPage))
    canLoadMoreBookPages = bookPagesPage < bookPagesTotalPages
    let missingArtwork = Set(bookPages.compactMap { page -> String? in
      guard !page.photos.contains(where: { !$0.isEmpty }),
        !library.hidesMysteryThumbnail(for: .page(page)) else { return nil }
      return page.id
    })
    var fallback: [String: ProgressNoteItem] = [:]
    if !missingArtwork.isEmpty {
      for note in library.coloringPageProgressNotes where missingArtwork.contains(note.page)
        && note.user == userID && note.image?.nonEmpty != nil
      {
        let candidate = ProgressNoteItem.coloring(note)
        if let current = fallback[note.page], !Self.progressNote(candidate, precedes: current) { continue }
        fallback[note.page] = candidate
      }
    }
    bookPagePhotoNotes = fallback
  }

  func acceptSaved(_ saved: LibraryItem) async {
    item = saved.retainingListingContext(from: item)
    await load()
  }

  func deleteItem() async -> Bool {
    guard !isMutating else { return false }
    let collection: String
    let recordID: String
    switch item {
    case .diamond(let project):
      collection = "projects"
      recordID = project.id
    case .book(let book):
      collection = "coloring_books"
      recordID = book.id
    case .page:
      return false
    }

    isMutating = true
    mutationErrorMessage = nil
    editErrorMessage = nil
    defer { isMutating = false }
    do {
      try await library.delete(collection: collection, id: recordID)
      return true
    } catch {
      mutationErrorMessage = error.userMessage(
        permission: "Your account does not have permission to delete this item.",
        offline: APIError.deleteNeedsConnectionMessage,
        fallback: "The item could not be deleted. Try again."
      )
      return false
    }
  }

  var pageStatusUndo: PageStatusUndo? {
    guard let lastStatusOperationID, case .page(let page) = item else { return nil }
    return library.pageStatusUndo(for: lastStatusOperationID, pageID: page.id)
  }

  func undoPageStatus(_ undo: PageStatusUndo) async -> Bool {
    guard !isMutating, unresolvedWriteState == nil, pageStatusUndo == undo else { return false }
    isMutating = true
    editErrorMessage = nil
    defer { isMutating = false }
    do {
      let restored: ColoringPageRecord = try await library.update(
        collection: "coloring_pages", id: undo.pageID, body: undo.patch, expectedPageUpdate: undo.updated)
      lastStatusOperationID = nil
      item = LibraryItem.page(restored).retainingListingContext(from: item)
      statusSaveRevision += 1
      await load()
      return true
    } catch LocalLibraryError.conflict {
      lastStatusOperationID = nil
      editErrorMessage = "This page changed since you set the status. The newer changes were kept."
    } catch {
      editErrorMessage = error.userMessage(
        permission: "Your account does not have permission to change the status.",
        fallback: "The status change couldn’t be undone. Try again.")
    }
    return false
  }

  /// Status changes leave the saved lifecycle days intact.
  func setStatus(_ status: String) async -> Bool {
    guard !isMutating, unresolvedWriteState == nil, item.status != status else { return false }
    isMutating = true
    mutationErrorMessage = nil
    editErrorMessage = nil
    defer { isMutating = false }
    do {
      let operationID = UUID()
      item = try await saveLocally(["status": status], operationID: operationID)
        .retainingListingContext(from: item)
      lastStatusOperationID = operationID
      statusSaveRevision += 1
      await load()
      return true
    } catch let error as APIError where error.leavesWriteUncertain {
      unresolvedStatusWrite = true
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return false
    } catch {
      editErrorMessage = error.userMessage(
        permission: "Your account does not have permission to change the status.",
        fallback: "The status could not be changed. Try again."
      )
      return false
    }
  }

  /// In-place edits of offline-capable fields, queued locally like status.
  @discardableResult
  func updateFields(_ patch: [String: String]) async -> Bool {
    guard !isMutating, unresolvedWriteState == nil, !patch.isEmpty else { return false }
    isMutating = true
    editErrorMessage = nil
    defer { isMutating = false }
    do {
      item = try await saveLocally(patch).retainingListingContext(from: item)
      await load()
      return true
    } catch APIError.cancelled {
      return false
    } catch {
      editErrorMessage = error.userMessage(
        permission: "Your account does not have permission to change this item.",
        fallback: "The change could not be saved. Try again."
      )
      return false
    }
  }

  /// `nil` clears the date. PocketBase stores these as `yyyy-MM-dd`.
  @discardableResult
  func setDate(_ field: String, to date: Date?) async -> Bool {
    let day = date.map { DetailDateOnly.string(from: $0, timeZone: .gmt) }
    guard !isMutating, unresolvedWriteState == nil,
      day != DetailDateOnly.day(item.dateValue(for: field))
    else { return false }
    if let day {
      let today = DetailDateOnly.string(from: .now, timeZone: library.dateTimeZone)
      guard day <= today else {
        editErrorMessage = "Dates cannot be in the future."
        return false
      }
      let completionField = item.localRecordKey.kind.completionDateField
      let startedField = completionField == "completed_at" ? "started_at" : "date_started"
      let started = field == startedField ? day : DetailDateOnly.day(item.dateValue(for: startedField))
      let completed = field == completionField ? day : DetailDateOnly.day(item.completionDate)
      let purchased = field == "date_purchased" ? day : DetailDateOnly.day(item.dateValue(for: "date_purchased"))
      if field == startedField || field == "date_purchased",
        let purchased, let started, started < purchased
      {
        editErrorMessage = "Started date cannot be before purchased date."
        return false
      }
      if field == startedField || field == completionField,
        let started, let completed, completed < started
      {
        editErrorMessage = "Completed date cannot be before started date."
        return false
      }
    }
    return await updateFields([field: day ?? ""])
  }

  private func saveLocally(_ patch: [String: String], operationID: UUID = UUID()) async throws -> LibraryItem {
    switch item {
    case .diamond(let project):
      .diamond(try await library.update(collection: "projects", id: project.id, body: patch))
    case .book(let book):
      .book(try await library.update(collection: "coloring_books", id: book.id, body: patch))
    case .page(let page):
      .page(try await library.update(
        collection: "coloring_pages", id: page.id, body: patch, operationID: operationID))
    }
  }

  func addProgressNote(
    content: String,
    date: Date,
    photo: ProcessedDetailPhoto?
  ) async -> Bool {
    guard !isMutating,
      unresolvedWriteState == nil
    else {
      return false
    }
    let createNote: @MainActor (PocketBaseMultipartForm) async throws -> ProgressNoteItem
    let parent: (String, String)
    switch item {
    case .diamond(let project):
      parent = ("project", project.id)
      createNote = { form in
        let note: DiamondProgressNoteRecord = try await self.library.create(
          collection: "progress_notes", multipart: form)
        return .diamond(note)
      }
    case .page(let page):
      parent = ("page", page.id)
      createNote = { form in
        let note: ColoringProgressNoteRecord = try await self.library.create(
          collection: "coloring_page_progress_notes", multipart: form)
        return .coloring(note)
      }
    case .book:
      return false
    }
    isMutating = true
    mutationErrorMessage = nil
    editErrorMessage = nil
    unresolvedNoteCreate = true
    defer { isMutating = false }

    var files: [PocketBaseMultipartFile] = []
    if let photo {
      files.append(
        PocketBaseMultipartFile(
          fieldName: "image",
          fileName: photo.fileName,
          contentType: photo.contentType,
          data: photo.data
        ))
    }
    let form = PocketBaseMultipartForm(
      fields: [
        parent.0: parent.1,
        "content": content.trimmingCharacters(in: .whitespacesAndNewlines),
        "date": DetailDateOnly.string(from: date),
      ],
      files: files
    )

    do {
      let saved = try await createNote(form)
      mergeProgressNote(saved)
      lastAddedProgressNoteID = saved.recordID
      unresolvedNoteCreate = false
      return true
    } catch let error as APIError where error.leavesWriteUncertain && error != .decoding {
      unresolvedNoteWriteIncludesPhoto = photo != nil
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return false
    } catch {
      unresolvedNoteCreate = false
      mutationErrorMessage = error.userMessage(
        permission: "Your account does not have permission to add a progress note.",
        offline: APIError.needsConnection("Adding a progress note"),
        fallback: "The progress note could not be added. Try again."
      )
      return false
    }
  }

  func updateProgressNote(
    _ note: ProgressNoteItem, content: String, date: Date, photo: ProcessedDetailPhoto? = nil
  ) async -> String? {
    guard let current = progressNotes.first(where: { $0.id == note.id }) else {
      return "This note is unavailable. Refresh and try again."
    }
    var fields: [String: String] = [:]
    if content != note.content.editableNoteSource {
      guard current.content == note.content else {
        return "The caption changed. Copy your draft and reopen this note to review the latest text."
      }
      let caption = content.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !caption.isEmpty || current.image?.nonEmpty != nil || photo != nil else {
        return "Add a caption or a photo to keep this note."
      }
      fields["content"] = caption
    }
    let day = DetailDateOnly.string(from: date)
    if day != String(note.date.prefix(10)) {
      guard current.date.prefix(10) == note.date.prefix(10) else {
        return "The date changed. Reopen this note to review the latest date."
      }
      fields["date"] = day
    }
    if let photo {
      return await saveProgressNote(note, action: "edit") {
        guard current.image?.nonEmpty == note.image?.nonEmpty else { throw NotePhotoError.changed }
        return try await library.updateNotePhoto(note, fields: fields, photo: photo)
      }
    }
    guard !fields.isEmpty else { return nil }
    return await updateProgressNote(note, fields: fields, action: "edit")
  }

  func removeProgressNotePhoto(_ note: ProgressNoteItem) async -> String? {
    guard let filename = note.image?.nonEmpty,
      progressNotes.first(where: { $0.id == note.id })?.image == filename
    else { return "This photo has changed. Refresh and try again." }
    if let error = await updateProgressNote(note, fields: ["image-": [filename]], action: "photo removal") {
      return error
    }
    guard progressNotes.first(where: { $0.id == note.id })?.image?.nonEmpty == nil else {
      return "This photo has changed. Refresh and try again."
    }
    return nil
  }

  private func updateProgressNote(
    _ note: ProgressNoteItem, fields: some Encodable & Sendable, action: String
  ) async -> String? {
    await saveProgressNote(note, action: action) {
      switch note {
      case .diamond:
        let updated: DiamondProgressNoteRecord = try await library.updateOnline(
          collection: note.collection, id: note.recordID, body: fields)
        return .diamond(updated)
      case .coloring:
        let updated: ColoringProgressNoteRecord = try await library.updateOnline(
          collection: note.collection, id: note.recordID, body: fields)
        return .coloring(updated)
      }
    }
  }

  private func saveProgressNote(
    _ note: ProgressNoteItem, action: String, write: () async throws -> ProgressNoteItem
  ) async -> String? {
    guard !isMutating, unresolvedWriteState == nil,
      progressNotes.contains(where: { $0.id == note.id })
    else { return "This note is unavailable. Refresh and try again." }
    isMutating = true
    defer { isMutating = false }
    do {
      let saved = try await write()
      mergeProgressNote(saved)
      mutationErrorMessage = nil
      return nil
    } catch NotePhotoError.changed {
      await refresh()
      return "This note changed. Your photo wasn’t uploaded. Reopen the note to review the latest version."
    } catch NotePhotoError.checkFailed {
      return "The current photo couldn’t be checked. Connect and try again."
    } catch let error as LibrarySessionError {
      return error.errorDescription
    } catch let error as APIError where error.leavesWriteUncertain {
      unresolvedNoteAction = action
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return mutationErrorMessage
    } catch {
      return error.userMessage(
        permission: "Your account does not have permission to edit this note.",
        offline: APIError.needsConnection("Changing a progress note"),
        fallback: "The change could not be saved. Try again.")
    }
  }

  func deleteProgressNote(_ note: ProgressNoteItem) async -> String? {
    guard !isMutating, unresolvedWriteState == nil,
      progressNotes.contains(where: { $0.id == note.id })
    else { return "This note is unavailable. Refresh and try again." }
    isMutating = true
    defer { isMutating = false }
    do {
      try await library.delete(collection: note.collection, id: note.recordID)
      progressNotes.removeAll { $0.id == note.id }
      if lastAddedProgressNoteID == note.recordID {
        lastAddedProgressNoteID = nil
      }
      mutationErrorMessage = nil
      return nil
    } catch let error as APIError where error.leavesWriteUncertain && error != .decoding {
      unresolvedNoteAction = "delete"
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return mutationErrorMessage
    } catch {
      return error.userMessage(
        permission: "Your account does not have permission to delete this note.",
        fallback: "The note could not be deleted. Try again.")
    }
  }

  var progressPhotoNotes: [ProgressNoteItem] {
    let notes: [ProgressNoteItem]
    switch item {
    case .diamond(let project):
      guard project.user == userID else { return [] }
      notes = library.progressNotes.filter { $0.project == project.id && $0.image?.nonEmpty != nil }
        .map(ProgressNoteItem.diamond)
    case .page(let page):
      notes = library.coloringPageProgressNotes.filter {
        $0.page == page.id && $0.user == userID && $0.image?.nonEmpty != nil
      }.map(ProgressNoteItem.coloring)
    case .book:
      return []
    }
    return notes.sorted { Self.progressNote($0, precedes: $1) }
  }

  func useProgressPhoto(_ selection: ProgressPhotoSelection) async -> String? {
    guard !isMutating, unresolvedWriteState == nil,
      let entry = progressPhotoNotes.first(where: { $0.recordID == selection.payload.noteId }),
      ProgressPhotoSelection(item: item, note: entry, userID: userID) == selection else {
      return "These photos have changed. Refresh and choose a photo again."
    }
    if case .page(let page) = item {
      guard page.photos.count < 99 else {
        return "This page already has 99 photos. Remove one to make room."
      }
      return await changePagePhoto(selection.payload.filename, setMain: true, copy: selection)
        ? nil : photoMutationErrorMessage ?? "Check the page photos before trying again."
    }
    isMutating = true
    mutationErrorMessage = nil
    defer { isMutating = false }
    do {
      let saved = try await library.copyProgressPhotoToCover(selection)
      await acceptSaved(.diamond(saved))
      return nil
    } catch let error as CoverAlbumError {
      if error == .unavailable { albumUnavailable = true }
      return error.message
    } catch APIError.conflict {
      await refresh()
      return "The photos have changed. Check the cover and album before trying again."
    } catch APIError.notFound {
      return "Copying this photo isn’t available. Refresh the project to check it."
    } catch let error as APIError where error.leavesWriteUncertain {
      unresolvedCoverWrite = true
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return mutationErrorMessage ?? "Check the cover before trying again."
    } catch let error as LibrarySessionError {
      return error.errorDescription
    } catch {
      return error.userMessage(
        permission: "Your account does not have permission to change this cover.",
        offline: APIError.needsConnection("Changing a cover"),
        fallback: "The cover could not be changed. Try again.")
    }
  }

  func setMainPagePhoto(_ filename: String) async -> Bool {
    guard case .page = item, !isMutating, unresolvedWriteState == nil else { return false }
    return await changePagePhoto(filename, setMain: true)
  }

  func deletePagePhoto(_ filename: String) async -> Bool {
    await changePagePhoto(filename, setMain: false)
  }

  private func changePagePhoto(
    _ filename: String, setMain: Bool, copy: ProgressPhotoSelection? = nil
  ) async -> Bool {
    guard case .page(let page) = item, !isMutating, unresolvedWriteState == nil,
      copy != nil || page.photos.contains(filename) else { return false }
    let targetID = item.id
    isMutating = true
    mutationErrorMessage = nil
    editErrorMessage = nil
    photoMutationErrorMessage = nil
    isChangingPagePhoto = true
    defer {
      isMutating = false
      isChangingPagePhoto = false
      photoMutationErrorMessage = mutationErrorMessage
    }
    do {
      _ = try await library.changePagePhoto(id: page.id, filename: filename, setMain: setMain, copy: copy)
      guard item.id == targetID else { throw APIError.cancelled }
      try await library.refreshPagePhotos()
      guard item.id == targetID, await load(), item.id == targetID else { throw APIError.server }
      return true
    } catch APIError.notFound where copy != nil {
      mutationErrorMessage = "Copying this photo isn’t available. Refresh the page to check it."
      return false
    } catch APIError.conflict {
      guard item.id == targetID else { return false }
      do {
        try await library.refreshPagePhotos()
        guard item.id == targetID, await load() else { throw APIError.server }
        mutationErrorMessage = "Photo list changed. Review the refreshed photos and try again."
      } catch {
        try? await library.requirePhotoReview(id: page.id)
        unresolvedPhotoAction = true
        unresolvedWriteState = .needsRefresh
        _ = await reconcileUnresolvedWrite()
      }
      return false
    } catch LibrarySessionError.photoActionNeedsReview {
      unresolvedPhotoAction = true
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return false
    } catch let error as LibrarySessionError {
      mutationErrorMessage = error.errorDescription
      return false
    } catch let error as APIError where error.leavesWriteUncertain {
      guard item.id == targetID else { return false }
      guard await client.isAuthenticated(as: userID) else {
        mutationErrorMessage = APIError.sessionExpiredMessage
        return false
      }
      try? await library.requirePhotoReview(id: page.id)
      unresolvedPhotoAction = true
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return false
    } catch {
      mutationErrorMessage = error.userMessage(
        permission: "Your account does not have permission to change these photos.",
        fallback: "The photo could not be changed. Try again.")
      return false
    }
  }

  func appendPagePhoto(_ photo: ProcessedDetailPhoto) async -> Bool {
    guard case .page(let page) = item,
      !isMutating,
      unresolvedWriteState == nil
    else {
      return false
    }
    isMutating = true
    mutationErrorMessage = nil
    editErrorMessage = nil
    photoMutationErrorMessage = nil
    isChangingPagePhoto = true
    defer {
      isMutating = false
      isChangingPagePhoto = false
      photoMutationErrorMessage = mutationErrorMessage
    }

    let form = PocketBaseMultipartForm(
      files: [
        PocketBaseMultipartFile(
          fieldName: "photos+",
          fileName: photo.fileName,
          contentType: photo.contentType,
          data: photo.data
        )
      ]
    )
    do {
      _ = try await library.appendPagePhoto(id: page.id, multipart: form)
      guard item.id == LibraryItem.page(page).id else { throw APIError.cancelled }
      try await library.refreshPagePhotos()
      guard await load(), item.id == LibraryItem.page(page).id else { throw APIError.server }
      return true
    } catch let error as APIError where error.leavesWriteUncertain {
      guard item.id == LibraryItem.page(page).id else { return false }
      guard await client.isAuthenticated(as: userID) else {
        mutationErrorMessage = APIError.sessionExpiredMessage
        return false
      }
      try? await library.requirePhotoReview(id: page.id)
      unresolvedPagePhotoUpload = true
      unresolvedWriteState = .needsRefresh
      _ = await reconcileUnresolvedWrite()
      return false
    } catch {
      mutationErrorMessage = error.userMessage(
        permission: "Your account does not have permission to add a photo.",
        offline: APIError.needsConnection("Adding a photo"),
        fallback: "The photo could not be added. Try again."
      )
      return false
    }
  }

  @discardableResult
  func refreshUnresolvedWriteStatus() async -> Bool {
    guard unresolvedWriteState != nil, !isMutating else { return false }
    isMutating = true
    defer { isMutating = false }

    return await reconcileUnresolvedWrite()
  }

  func clearPhotoError() {
    mutationErrorMessage = nil
    photoMutationErrorMessage = nil
  }

  func clearUnresolvedWriteRecovery() async {
    guard unresolvedWriteState == .refreshed else { return }
    if unresolvedPhotoAction || unresolvedPagePhotoUpload, case .page(let page) = item {
      do { try await library.finishPhotoReview(id: page.id) }
      catch { return }
    }
    unresolvedWriteState = nil
    unresolvedPhotoAction = false
    unresolvedPagePhotoUpload = false
    photoMutationErrorMessage = nil
    unresolvedNoteWriteIncludesPhoto = false
    unresolvedNoteCreate = false
    unresolvedNoteAction = nil
    unresolvedStatusWrite = false
    unresolvedCoverWrite = false
    mutationErrorMessage = nil
  }

  private func reconcileUnresolvedWrite() async -> Bool {
    defer {
      if unresolvedPhotoAction || unresolvedPagePhotoUpload {
        photoMutationErrorMessage = mutationErrorMessage
      }
    }
    let didRefresh: Bool
    var refreshError: Error?
    do {
      if unresolvedCoverWrite {
        try await library.refreshLibrarySnapshot(schedulePendingSync: true)
      } else if unresolvedPhotoAction || unresolvedPagePhotoUpload {
        try await library.refreshPagePhotos()
      } else {
        try await library.refreshFromServer()
      }
      didRefresh = await load()
    } catch {
      refreshError = error
      didRefresh = false
    }
    if didRefresh {
      unresolvedWriteState = .refreshed
      if unresolvedCoverWrite {
        mutationErrorMessage =
          "We couldn’t confirm the change. Check the refreshed cover and album before trying again."
        return true
      }
      if unresolvedPhotoAction {
        mutationErrorMessage = "Photo action needs review. Review the refreshed photos before changing them again."
        return true
      }
      if let unresolvedNoteAction {
        mutationErrorMessage =
          "The \(unresolvedNoteAction) response was lost. Review the refreshed notes before changing them again."
        return true
      }
      if unresolvedStatusWrite {
        mutationErrorMessage =
          "The status response was lost. Review the refreshed status before changing it again."
        return true
      }
      switch item {
      case .diamond:
        mutationErrorMessage =
          unresolvedNoteWriteIncludesPhoto
          ? "The save response was lost. Review the refreshed progress notes and photos before adding another note."
          : "The save response was lost. Review the refreshed progress notes before adding another note."
      case .page:
        mutationErrorMessage = unresolvedNoteCreate
          ? "The save response was lost. Review the refreshed progress notes before adding another note."
          : "The upload response was lost. Review the refreshed photos before starting a new upload."
      case .book:
        mutationErrorMessage = "The save response was lost. Review the refreshed item."
      }
      return true
    }

    unresolvedWriteState = .needsRefresh
    if unresolvedPhotoAction || unresolvedPagePhotoUpload || unresolvedCoverWrite,
      refreshError as? APIError == .unauthenticated || refreshError as? APIError == .forbidden {
      mutationErrorMessage = APIError.sessionExpiredMessage
      return false
    }
    let needsConnection = refreshError as? APIError == .offline
    if unresolvedCoverWrite {
      mutationErrorMessage = "We couldn’t confirm the change. Reconnect and refresh the cover before trying again."
      return false
    }
    if unresolvedPhotoAction {
      mutationErrorMessage = "Photo action needs review. Connect and refresh photos before changing them again."
      return false
    }
    if let unresolvedNoteAction {
      mutationErrorMessage =
        "The \(unresolvedNoteAction) result is unknown. Connect and refresh notes before changing them again."
      return false
    }
    if unresolvedStatusWrite {
      mutationErrorMessage =
        needsConnection
        ? "Changing the status needs a connection. Reconnect and refresh status before changing it again."
        : "Status is unknown because the item could not be refreshed. Refresh status before changing it again."
      return false
    }
    switch item {
    case .diamond:
      mutationErrorMessage =
        needsConnection
        ? "Adding a progress note needs a connection. Reconnect and refresh status before adding another note."
        : "Progress note status is unknown because the project could not be refreshed. Refresh status before adding another note."
    case .page:
      if unresolvedNoteCreate {
        mutationErrorMessage = needsConnection
          ? "Adding a progress note needs a connection. Reconnect and refresh status before adding another note."
          : "Progress note status is unknown. Connect and refresh before adding another note."
      } else {
        mutationErrorMessage = needsConnection
          ? "Adding a photo needs a connection. Reconnect and refresh status before starting another upload."
          : "Upload status is unknown because the photos could not be refreshed. Refresh status before starting another upload."
      }
    case .book:
      mutationErrorMessage = "Save status is unknown. Refresh the item before trying again."
    }
    return false
  }

  private func mergeProgressNote(_ saved: ProgressNoteItem) {
    progressNotes.removeAll { $0.id == saved.id }
    let insertionIndex =
      progressNotes.firstIndex {
        Self.progressNote(saved, precedes: $0)
      } ?? progressNotes.endIndex
    progressNotes.insert(saved, at: insertionIndex)
  }

  private static func progressNote(
    _ lhs: ProgressNoteItem,
    precedes rhs: ProgressNoteItem
  ) -> Bool {
    if lhs.date != rhs.date {
      return lhs.date > rhs.date
    }
    return lhs.created > rhs.created
  }
}


extension Error {
  fileprivate var detailLoadMessage: String {
    switch self as? APIError {
    case .offline:
      APIError.offlineMessage
    case .unauthenticated:
      APIError.sessionExpiredMessage
    case .forbidden:
      "Your account does not have permission to view this item."
    case .notFound:
      "This item no longer exists."
    default:
      "This item could not be loaded. Try again."
    }
  }
}
