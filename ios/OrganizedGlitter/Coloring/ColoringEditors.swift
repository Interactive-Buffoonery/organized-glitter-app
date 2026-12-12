import SwiftUI

struct ColoringBookDraft: Equatable {
  var title: String
  var series: String
  var status: String
  var totalPages: Int
  var publisher: String
  var illustrator: String
  var notes: String
  var isMystery: Bool
  var isbn: String
  var bookFormat: String
  var edition: String
  var publicationYear: Int?
  var language: String
  var theme: String
  var sourceURL: String
  var tags: Set<String>
  var datePurchased: Date?
  var dateReceived: Date?
  var dateStarted: Date?
  var dateCompleted: Date?

  init(book: ColoringBookRecord? = nil) {
    title = book?.title ?? ""
    series = book?.series ?? ""
    status = book?.status ?? "purchased"
    totalPages = book?.totalPages ?? 1
    publisher = book?.publisher ?? ""
    illustrator = book?.illustrator ?? ""
    notes = book?.notes?.editableNoteSource ?? ""
    isMystery = book?.isMystery ?? false
    isbn = book?.isbn ?? ""
    bookFormat = book?.bookFormat ?? ""
    edition = book?.edition ?? ""
    publicationYear = book?.publicationYear.flatMap { $0 == 0 ? nil : $0 }
    language = book?.language ?? ""
    theme = book?.theme ?? ""
    sourceURL = book?.sourceURL ?? ""
    tags = Set(book?.tags.map(\.id) ?? [])
    datePurchased = book?.datePurchased.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    dateReceived = book?.dateReceived.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    dateStarted = book?.dateStarted.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    dateCompleted = book?.dateCompleted.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
  }

  var sourceValidationMessage: String? {
    DiamondProjectDraft.normalizedSourceURL(sourceURL) == nil
      ? "Enter a valid http or https link, or leave it empty." : nil
  }

  var isValid: Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && totalPages >= 1
      && sourceValidationMessage == nil
  }

  /// Deliberately ignores server-computed fields (`completedPages`,
  /// `completionPercentage`) and `coverImage`: the editor never writes them,
  /// so they cannot disagree with the draft.
  func matchesSavedRecord(_ record: ColoringBookRecord) -> Bool {
    title.trimmingCharacters(in: .whitespacesAndNewlines) == record.title
      && series.trimmingCharacters(in: .whitespacesAndNewlines) == (record.series ?? "")
      && status == record.status
      && totalPages == record.totalPages
      && publisher == (record.publisher ?? "")
      && illustrator == (record.illustrator ?? "")
      && notes == (record.notes?.editableNoteSource ?? "")
      && isMystery == (record.isMystery ?? false)
      && isbn == (record.isbn ?? "")
      && bookFormat == (record.bookFormat ?? "")
      && edition == (record.edition ?? "")
      && publicationYear == record.publicationYear.flatMap { $0 == 0 ? nil : $0 }
      && language == (record.language ?? "")
      && theme == (record.theme ?? "")
      && sourceURL == (record.sourceURL ?? "")
      && DetailDateOnly.sameDay(datePurchased, record.datePurchased.flatMap { DetailDateOnly.date($0, timeZone: .gmt) })
      && DetailDateOnly.sameDay(dateReceived, record.dateReceived.flatMap { DetailDateOnly.date($0, timeZone: .gmt) })
      && DetailDateOnly.sameDay(dateStarted, record.dateStarted.flatMap { DetailDateOnly.date($0, timeZone: .gmt) })
      && DetailDateOnly.sameDay(dateCompleted, record.dateCompleted.flatMap { DetailDateOnly.date($0, timeZone: .gmt) })
  }
}

struct ColoringBookEditor: View {
  @Environment(\.protectedFiles) private var protectedFiles
  let library: LibrarySession
  var client: PocketBaseClient { library.client }
  var userID: String { library.userID }
  let book: ColoringBookRecord?
  let onLibraryRefresh: () async -> Void
  let onSaved: (ColoringBookRecord) -> Void
  private let notesFirst: Bool

  @State private var baseline: ColoringBookDraft
  @State private var reviewed: BookVersion?
  @State private var showingReview = false

  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @State private var draft: ColoringBookDraft
  @State private var isSaving = false
  @State private var errorMessage: String?

  @State private var coverChange: CoverChange = .unchanged
  @State private var preparingCover = false
  @State private var triedTagIDs: Set<String> = []
  @State private var confirmedTagIDs: Set<String>
  @State private var savedBook: ColoringBookRecord?

  private var hasUnsavedChanges: Bool {
    (savedBook == nil && draft != baseline)
      || draft.tags != confirmedTagIDs || coverChange != .unchanged || preparingCover
  }

  private var currentCoverURL: URL? {
    guard let book = savedBook ?? reviewed?.book ?? book, let cover = book.coverImage?.nonEmpty else { return nil }
    return protectedFiles?.url(
      collection: "coloring_books", recordID: book.id,
      filename: cover)
  }

  init(
    library: LibrarySession,
    book: ColoringBookRecord? = nil,
    notesFirst: Bool = false,
    onLibraryRefresh: @escaping () async -> Void = {},
    onSaved: @escaping (ColoringBookRecord) -> Void
  ) {
    self.library = library
    self.book = book
    self.onLibraryRefresh = onLibraryRefresh
    self.notesFirst = notesFirst
    self.onSaved = onSaved
    let initialDraft = ColoringBookDraft(book: book)
    _baseline = State(initialValue: initialDraft)
    _draft = State(initialValue: initialDraft)
    _confirmedTagIDs = State(initialValue: initialDraft.tags)
  }

  private var notesSection: some View {
    Section("Notes about this book") {
      FormattedNoteField(title: "Notes", text: $draft.notes, identifier: "editor.notes")
    }
    .disabled(savedBook != nil || isSaving)
  }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          if notesFirst { notesSection }

          CoverImageSection(
            currentCoverURL: currentCoverURL,
            placeholderSystemImage: "book.closed",
            accessibilityNoun: "Book cover", change: $coverChange, isProcessing: $preparingCover)
            .disabled(isSaving)

          Section("Book") {
            TextField("Title", text: $draft.title)
            TextField("Series", text: $draft.series)

            CompletionStatusPicker<BookStatus>(
              status: $draft.status, savedStatus: savedBook?.status ?? baseline.status,
              completionDate: draft.dateCompleted,
              savedDate: savedBook == nil ? baseline.dateCompleted : draft.dateCompleted,
              kind: .book)

            LabeledContent("Total pages") {
              TextField("Total pages", value: $draft.totalPages, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
            }

            Toggle("Mystery book", isOn: $draft.isMystery)
          }
          .disabled(savedBook != nil || isSaving)

          Section("Credits") {
            ListPicker(
              library: library,
              userID: userID,
              kind: .publisher,
              initialName: (reviewed?.book ?? book)?.expand?.publisher?.name,
              selection: $draft.publisher
            )
            ListPicker(
              library: library,
              userID: userID,
              kind: .illustrator,
              initialName: (reviewed?.book ?? book)?.expand?.illustrator?.name,
              selection: $draft.illustrator
            )
            TagPicker(library: library, userID: userID, kind: .coloringTag, selection: $draft.tags)
          }
          .disabled(savedBook != nil || isSaving)

          Section {
            textRow("ISBN", text: $draft.isbn)
            Picker("Format", selection: $draft.bookFormat) {
              Text("Not set").tag("")
              Text("Paperback").tag("paperback")
              Text("Hardcover").tag("hardcover")
              Text("PDF").tag("pdf")
              Text("Printable pages").tag("printable_pages")
              Text("Magazine").tag("magazine")
              Text("Other").tag("other")
            }
            textRow("Edition", text: $draft.edition)
            LabeledContent("Year") {
              TextField("Not set", value: Binding(
                get: { draft.publicationYear },
                set: { draft.publicationYear = $0 == 0 ? nil : $0 }),
                format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("Publication year")
            }
            Picker("Language", selection: $draft.language) {
              Text("Not set").tag("")
              Text("English").tag("english")
              Text("Spanish").tag("spanish")
              Text("French").tag("french")
              Text("German").tag("german")
              Text("Japanese").tag("japanese")
              Text("Other").tag("other")
              Text("Unknown").tag("unknown")
            }
            textRow("Theme", text: $draft.theme)
            TextField("Source link", text: $draft.sourceURL)
              .keyboardType(.URL)
              .autocorrectionDisabled()
              .textInputAutocapitalization(.never)
          } header: {
            Text("Bibliography")
          } footer: {
            if let message = draft.sourceValidationMessage {
              AccessibleErrorLabel(message: message)
            }
          }
          .disabled(savedBook != nil || isSaving)

          LifecycleDatesSection(
            purchased: $draft.datePurchased, received: $draft.dateReceived,
            started: $draft.dateStarted, completed: $draft.dateCompleted,
            today: DetailDateOnly.pickerToday(in: library.dateTimeZone), receivesAfterPurchase: true)
          .disabled(savedBook != nil || isSaving)

          if !notesFirst { notesSection }

          if book == nil || draft.totalPages != baseline.totalPages || coverChange != .unchanged || draft.tags != baseline.tags {
            Section { NeedsConnectionHint() }
          }

          if book != nil {
            Section {
              Text(
                "Pages you’ve worked on won’t be deleted."
              )
              .font(.karla(.footnote))
              .foregroundStyle(theme.mutedForeground)
            }
          }

          if let errorMessage {
            Section {
              AccessibleErrorLabel(message: errorMessage)
                .accessibilityIdentifier("bookSaveError")
            }
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .navigationTitle(book == nil ? "New Coloring Book" : "Edit Coloring Book")
      .navigationBarTitleDisplayMode(.inline)
      .editorCancellation(hasChanges: hasUnsavedChanges, isSaving: isSaving, dismiss: dismiss)
      .sheet(isPresented: $showingReview) {
        if let target = savedBook ?? book {
          BookChangeReviewSheet(
            library: library, bookID: target.id,
            original: savedBook == nil ? baseline : draft, draft: draft, coverChange: coverChange
          ) { latest, proposal in
            reviewed = latest
            if savedBook != nil { savedBook = latest.book }
            baseline = ColoringBookDraft(book: latest.book)
            confirmedTagIDs = baseline.tags
            triedTagIDs.removeAll()
            draft = proposal
          }
        }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            Task { await save() }
          }
          .disabled(!draft.isValid || isSaving || preparingCover)
        }
      }
    }
  }

  private func textRow(_ label: String, text: Binding<String>) -> some View {
    LabeledContent(label) {
      TextField("Not set", text: text)
        .multilineTextAlignment(.trailing)
        .accessibilityLabel(label)
    }
  }

  private func save() async {
    guard draft.isValid, !isSaving, !preparingCover else {
      return
    }

    isSaving = true
    errorMessage = nil
    defer { isSaving = false }

    let write = ColoringBookWrite.make(
      userID: userID, baseline: baseline, draft: draft, isCreate: book == nil)

    do {
      let saved: ColoringBookRecord
      if let savedBook {
        saved = savedBook
      } else if let book {
        if draft.totalPages != baseline.totalPages {
          saved = try await library.updateOnline(
            collection: "coloring_books", id: book.id, body: write,
            checkingBook: reviewed.map { .reviewed($0.revision) } ?? .lastUpdated(book.updated))
        } else {
          saved = try await library.update(
            collection: "coloring_books", id: book.id, body: write)
        }
      } else {
        saved = try await library.create(collection: "coloring_books", body: write)
      }
      savedBook = saved
      draft.status = saved.status
      do {
        if draft.tags != confirmedTagIDs {
          let submittedTags = draft.tags
          let previousTags = baseline.tags.union(triedTagIDs)
          triedTagIDs.formUnion(submittedTags)
          try await TagLinks.sync(
            kind: .coloringTag, recordID: saved.id,
            from: previousTags, to: submittedTags, library: library)
          confirmedTagIDs = submittedTags
        }
      } catch APIError.cancelled {
        return
      } catch is CancellationError {
        return
      } catch {
        errorMessage = "The book was saved, but the tags could not be updated. Connect and try again."
        return
      }
      if coverChange != .unchanged {
        do {
          let covered: ColoringBookRecord = try await CoverUpload.apply(
            coverChange, collection: "coloring_books", recordID: saved.id,
            field: "cover_image", library: library, expectedBookCover: (reviewed?.book ?? book)?.coverImage ?? "")
          onSaved(covered)
        } catch APIError.cancelled {
          return
        } catch is CancellationError {
          return
        } catch APIError.conflict {
          showingReview = true
          return
        } catch let error as APIError where error.leavesWriteUncertain {
          errorMessage = "Your book was saved. Check the cover before trying the photo again."
          try? await library.refresh()
          return
        } catch {
          errorMessage = "The book was saved, but the cover could not be uploaded. Try again."
          return
        }
      } else {
        onSaved(saved)
      }
      dismiss()
    } catch APIError.cancelled {
      return
    } catch is CancellationError {
      return
    } catch APIError.conflict {
      if book != nil {
        showingReview = true
      } else {
        errorMessage = "The book could not be created. Try again."
      }
    } catch {
      errorMessage = error.userMessage(
        permission: "Your account does not have permission to save this book.",
        offline: APIError.needsConnection(
          book == nil ? "Creating a book" : "Changing the page count"),
        fallback: "The book could not be saved. Try again."
      )
    }
  }
}

/// Page count alone. This must stay online because the server regenerates pages;
/// unlike other inline edits, it cannot be queued as a local record update.
struct ColoringBookPageCountEditor: View {
  let library: LibrarySession
  let book: ColoringBookRecord
  let onSaved: (ColoringBookRecord) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @State private var totalPages: Int?
  @State private var reviewed: BookVersion?
  @State private var showingReview = false
  private var currentBook: ColoringBookRecord { reviewed?.book ?? book }
  @State private var isSaving = false
  @State private var errorMessage: String?

  init(
    library: LibrarySession, book: ColoringBookRecord,
    onSaved: @escaping (ColoringBookRecord) -> Void
  ) {
    self.library = library
    self.book = book
    self.onSaved = onSaved
    _totalPages = State(initialValue: book.totalPages)
  }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          Section {
            TextField("Total pages", value: $totalPages, format: .number)
              .keyboardType(.numberPad)
              .disabled(isSaving)
              .accessibilityIdentifier("pageCount.field")
          } header: {
            Text("Total pages")
          } footer: {
            Text(
              "Pages you’ve worked on won’t be deleted."
            )
          }

          if let errorMessage {
            Section {
              AccessibleErrorLabel(message: errorMessage)
            }
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .navigationTitle("Page count")
      .navigationBarTitleDisplayMode(.inline)
      .editorCancellation(hasChanges: totalPages != currentBook.totalPages, isSaving: isSaving, dismiss: dismiss)
      .sheet(isPresented: $showingReview) {
        BookChangeReviewSheet(
          library: library, bookID: book.id,
          original: ColoringBookDraft(book: currentBook), draft: pageCountDraft, coverChange: .unchanged
        ) { latest, proposal in
          reviewed = latest
          totalPages = proposal.totalPages
        }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          if isSaving {
            ProgressView()
          } else {
            Button("Save") {
              Task { await save() }
            }
            .disabled((totalPages ?? 0) < 1 || totalPages == currentBook.totalPages)
            .accessibilityIdentifier("pageCount.save")
          }
        }
      }
    }
  }

  private var pageCountDraft: ColoringBookDraft {
    var draft = ColoringBookDraft(book: currentBook)
    draft.totalPages = totalPages ?? currentBook.totalPages
    return draft
  }

  private func save() async {
    guard let totalPages, totalPages >= 1, !isSaving else { return }
    isSaving = true
    errorMessage = nil
    defer { isSaving = false }
    do {
      let saved: ColoringBookRecord = try await library.updateOnline(
        collection: "coloring_books", id: book.id, body: ["total_pages": totalPages],
        checkingBook: reviewed.map { .reviewed($0.revision) } ?? .lastUpdated(book.updated))
      onSaved(saved)
      dismiss()
    } catch APIError.cancelled {
      return
    } catch APIError.offline {
      errorMessage = APIError.offlineMessage
    } catch APIError.conflict {
      showingReview = true
    } catch {
      errorMessage = error.userMessage(
        permission: "Your account does not have permission to change this book.",
        fallback: "The page count could not be saved. Try again."
      )
    }
  }
}

extension FormDrawer {
  func presentPageCountEditor(
    book: ColoringBookRecord,
    library: LibrarySession,
    onSaved: @escaping (ColoringBookRecord) -> Void = { _ in }
  ) {
    present(detents: [.medium, .large]) {
      ColoringBookPageCountEditor(library: library, book: book, onSaved: onSaved)
    }
  }
}

// `user` is sent only on create; it is omitted on update so a save can never
// reassign ownership. Every other field is omitted on update when unchanged
// because the synthesized encoder drops nil keys, and a PATCH without a key
// leaves the server value untouched. When the user clears series, publisher,
// or illustrator, the key is included as `""`, PocketBase's unset value for a
// non-required text or relation field.
struct ColoringBookWrite: Encodable, Sendable {
  let user: String?
  let title: String?
  let series: String?
  let status: String?
  let totalPages: Int?
  let publisher: String?
  let illustrator: String?
  let notes: String?
  let isMystery: Bool?
  let isbn: String?
  let bookFormat: String?
  let edition: String?
  let publicationYear: Int?
  let language: String?
  let theme: String?
  let sourceURL: String?
  let datePurchased: String?
  let dateReceived: String?
  let dateStarted: String?
  let dateCompleted: String?

  enum CodingKeys: String, CodingKey {
    case user, title, series, status, publisher, illustrator
    case notes = "notes"
    case isMystery = "is_mystery"
    case isbn = "isbn"
    case bookFormat = "book_format"
    case edition = "edition"
    case publicationYear = "publication_year"
    case language = "language"
    case theme = "theme"
    case sourceURL = "source_url"
    case datePurchased = "date_purchased"
    case dateReceived = "date_received"
    case dateStarted = "date_started"
    case dateCompleted = "date_completed"
    case totalPages = "total_pages"
  }

  static func make(
    userID: String,
    baseline: ColoringBookDraft,
    draft: ColoringBookDraft,
    isCreate: Bool
  ) -> ColoringBookWrite {
    let trimmedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedSeries = draft.series.trimmingCharacters(in: .whitespacesAndNewlines)
    let sourceURL = DiamondProjectDraft.normalizedSourceURL(draft.sourceURL) ?? draft.sourceURL
    if isCreate {
      return ColoringBookWrite(
        user: userID,
        title: trimmedTitle,
        series: trimmedSeries,
        status: draft.status,
        totalPages: draft.totalPages,
        publisher: draft.publisher,
        illustrator: draft.illustrator,
        notes: draft.notes,
        isMystery: draft.isMystery,
        isbn: draft.isbn,
        bookFormat: draft.bookFormat,
        edition: draft.edition,
        publicationYear: draft.publicationYear ?? 0,
        language: draft.language,
        theme: draft.theme,
        sourceURL: sourceURL,
        datePurchased: DetailDateOnly.write(draft.datePurchased, replacing: baseline.datePurchased, isCreate: true),
        dateReceived: DetailDateOnly.write(draft.dateReceived, replacing: baseline.dateReceived, isCreate: true),
        dateStarted: DetailDateOnly.write(draft.dateStarted, replacing: baseline.dateStarted, isCreate: true),
        dateCompleted: DetailDateOnly.write(draft.dateCompleted, replacing: baseline.dateCompleted, isCreate: true)
      )
    }

    let baselineTitle = baseline.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return ColoringBookWrite(
      user: nil,
      title: trimmedTitle != baselineTitle ? trimmedTitle : nil,
      series: trimmedSeries != baseline.series ? trimmedSeries : nil,
      status: CompletionLifecycle.statusWrite(
        intended: draft.status, saved: baseline.status,
        hasNewDate: draft.dateCompleted != nil && !DetailDateOnly.sameDay(draft.dateCompleted, baseline.dateCompleted),
        isCreate: false),
      totalPages: draft.totalPages != baseline.totalPages ? draft.totalPages : nil,
      publisher: draft.publisher != baseline.publisher ? draft.publisher : nil,
      illustrator: draft.illustrator != baseline.illustrator ? draft.illustrator : nil,
      notes: draft.notes != baseline.notes ? draft.notes : nil,
      isMystery: draft.isMystery != baseline.isMystery ? draft.isMystery : nil,
      isbn: draft.isbn != baseline.isbn ? draft.isbn : nil,
      bookFormat: draft.bookFormat != baseline.bookFormat ? draft.bookFormat : nil,
      edition: draft.edition != baseline.edition ? draft.edition : nil,
      publicationYear: draft.publicationYear != baseline.publicationYear ? (draft.publicationYear ?? 0) : nil,
      language: draft.language != baseline.language ? draft.language : nil,
      theme: draft.theme != baseline.theme ? draft.theme : nil,
      sourceURL: sourceURL != DiamondProjectDraft.normalizedSourceURL(baseline.sourceURL)
        ? sourceURL : nil,
      datePurchased: DetailDateOnly.write(draft.datePurchased, replacing: baseline.datePurchased, isCreate: false),
      dateReceived: DetailDateOnly.write(draft.dateReceived, replacing: baseline.dateReceived, isCreate: false),
      dateStarted: DetailDateOnly.write(draft.dateStarted, replacing: baseline.dateStarted, isCreate: false),
      dateCompleted: DetailDateOnly.write(draft.dateCompleted, replacing: baseline.dateCompleted, isCreate: false)
    )
  }
}

struct ColoringPageDraft: Equatable {
  var status: String
  var revealedSubject: String
  var startedAt: Date?
  var completedAt: Date?

  init(page: ColoringPageRecord) {
    status = page.status
    revealedSubject = page.revealedSubject ?? ""
    startedAt = page.startedAt.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    completedAt = page.completedAt.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
  }

  func matchesSavedRecord(_ record: ColoringPageRecord) -> Bool {
    status == record.status
      && DetailDateOnly.sameDay(startedAt, record.startedAt.flatMap { DetailDateOnly.date($0, timeZone: .gmt) })
      && DetailDateOnly.sameDay(completedAt, record.completedAt.flatMap { DetailDateOnly.date($0, timeZone: .gmt) })
      && revealedSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        == (record.revealedSubject ?? "")
  }
}

struct ColoringPageEditor: View {
  @Environment(\.protectedFiles) private var protectedFiles
  let library: LibrarySession
  let page: ColoringPageRecord
  let onLibraryRefresh: () async -> Void
  let onOpenMediumPicker: () -> Void
  let onSaved: (ColoringPageRecord) -> Void

  private let baseline: ColoringPageDraft

  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @State private var draft: ColoringPageDraft
  @State private var isSaving = false
  @State private var errorMessage: String?

  init(
    library: LibrarySession,
    page: ColoringPageRecord,
    onLibraryRefresh: @escaping () async -> Void = {},
    onOpenMediumPicker: @escaping () -> Void,
    onSaved: @escaping (ColoringPageRecord) -> Void
  ) {
    self.library = library
    self.page = page
    self.onLibraryRefresh = onLibraryRefresh
    self.onOpenMediumPicker = onOpenMediumPicker
    self.onSaved = onSaved
    let initialDraft = ColoringPageDraft(page: page)
    baseline = initialDraft
    _draft = State(initialValue: initialDraft)
  }

  private var mediumAttempt: PageMediumAttempt? {
    library.mediumAttempts.first { $0.pageID == page.id }
  }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          if let mediumAttempt {
            Section("Review coloring medium save") {
              PageMediumRecovery(library: library, attempt: mediumAttempt)
            }
          }
          Section("Page \(page.pageNumber)") {
            if let photo = page.photos.first {
              RemoteArtwork(
                url: protectedFiles?.url(
                  collection: "coloring_pages",
                  recordID: page.id,
                  filename: photo,
                  thumb: ArtworkThumb.gallery
                ),
                maxPixelDimension: 360
              ) { phase in
                if case .success(let image) = phase {
                  image.resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: Theme.Radius.medium))
                } else {
                  RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .fill(theme.muted)
                    .overlay {
                      Image(systemName: LibrarySection.pages.systemImage)
                        .foregroundStyle(theme.mutedForeground)
                    }
                }
              }
              .frame(maxWidth: .infinity)
              .frame(height: 148)
              .accessibilityLabel("Page photo")
            }

            LabeledContent("Book", value: page.expand?.book?.title ?? "Unknown book")
          }

          Section {
            CompletionStatusPicker<PageStatus>(
              status: $draft.status, savedStatus: baseline.status,
              completionDate: draft.completedAt, savedDate: baseline.completedAt,
              kind: .page)

            if library.isMysteryBook(page.book) {
              Text("Use Reveal or Edit answer on the page to change its mystery answer.")
                .font(.karla(.footnote))
                .fixedSize(horizontal: false, vertical: true)
            } else {
              LabeledContent("Subject") {
                TextField("Add a subject", text: $draft.revealedSubject, axis: .vertical)
                  .multilineTextAlignment(.trailing)
                  .accessibilityLabel("Page subject")
              }
            }
          }

          LifecycleDatesSection(
            started: $draft.startedAt, completed: $draft.completedAt,
            today: DetailDateOnly.pickerToday(in: library.dateTimeZone))

          Section {
            Button(MediumCopy.title, action: onOpenMediumPicker)
              .disabled(isSaving || draft != baseline)
              .accessibilityIdentifier("pageEditor.mediums")
          }

          if let errorMessage {
            Section {
              AccessibleErrorLabel(message: errorMessage)
                .accessibilityIdentifier("pageSaveError")
            }
          }
        }
        .listRowBackground(theme.card)
      }
      .disabled(isSaving)
      .themedScrollBackground()
      .navigationTitle("Edit Page")
      .navigationBarTitleDisplayMode(.inline)
      .editorCancellation(hasChanges: draft != baseline, isSaving: isSaving, dismiss: dismiss)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            Task { await save() }
          }
          .disabled(isSaving || mediumAttempt != nil)
        }
      }
    }
  }

  private func save() async {
    guard !isSaving else {
      return
    }

    guard mediumAttempt == nil else { return }

    isSaving = true
    errorMessage = nil
    defer { isSaving = false }

    let write = ColoringPageWrite.make(baseline: baseline, draft: draft)

    do {
      let saved: ColoringPageRecord = try await library.update(
        collection: "coloring_pages",
        id: page.id,
        body: write
      )
      onSaved(saved)
      dismiss()
    } catch {
      if error as? PageMediumSaveError == .recoveryRequired {
        errorMessage = "A coloring medium save needs review. Check its result before saving again."
        return
      }
      errorMessage = error.userMessage(
        permission: "Your account does not have permission to save this page.",
        fallback: "The page could not be saved. Try again."
      )
    }
  }
}

// Ownership flows through the book. Only send fields the user changed.
struct ColoringPageWrite: Encodable, Sendable {
  let status: String?
  let revealedSubject: String?
  let startedAt: String?
  let completedAt: String?

  enum CodingKeys: String, CodingKey {
    case status
    case revealedSubject = "revealed_subject"
    case startedAt = "started_at"
    case completedAt = "completed_at"
  }

  static func make(
    baseline: ColoringPageDraft,
    draft: ColoringPageDraft
  ) -> ColoringPageWrite {
    let trimmedSubject = draft.revealedSubject.trimmingCharacters(in: .whitespacesAndNewlines)
    let changedSubject = draft.revealedSubject != baseline.revealedSubject && trimmedSubject != baseline.revealedSubject
    let completion = DetailDateOnly.write(draft.completedAt, replacing: baseline.completedAt, isCreate: false)
    return ColoringPageWrite(
      status: CompletionLifecycle.statusWrite(
        intended: draft.status, saved: baseline.status, hasNewDate: completion?.nonEmpty != nil, isCreate: false),
      revealedSubject: changedSubject ? trimmedSubject : nil,
      startedAt: DetailDateOnly.write(draft.startedAt, replacing: baseline.startedAt, isCreate: false),
      completedAt: completion
    )
  }
}
