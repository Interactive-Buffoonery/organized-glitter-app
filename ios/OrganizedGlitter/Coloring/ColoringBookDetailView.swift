import SwiftUI

struct ColoringBookDetailView: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.theme) private var theme

  @State private var editedPage: LibraryItemDetailModel?
  @State private var changedPageID: String?
  @State private var lastPageNumber: Int?
  @State private var jumpTarget: String?

  let book: ColoringBookRecord
  let model: LibraryItemDetailModel
  let onEditNotes: () -> Void
  @Binding var logEditor: LibraryItemDetailModel?
  let onEditPageCount: () -> Void
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  var body: some View {
    ScrollViewReader { proxy in
      bookContent(proxy)
    }
  }

  private func bookContent(_ proxy: ScrollViewProxy) -> some View {
    let details = bookDetails
    let source = book.sourceURL.flatMap(DiamondProjectDraft.websiteLink)
    let publisher = book.expand?.publisher.flatMap { $0.name.nonEmpty == nil ? nil : $0 }
    let hasDetails = !details.isEmpty || publisher != nil || source != nil
    return ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        bookHeader(proxy, hasDetails: hasDetails)

        DetailStatusRecovery(model: model, onCollectionChanged: onCollectionChanged)

        DetailNotes(
          heading: "Notes about this book", source: book.notes,
          isDisabled: model.isMutating || model.unresolvedWriteState != nil,
          edit: onEditNotes)

        VStack(alignment: .leading, spacing: 6) {
          pagesHeader
          progress
        }

        if dynamicTypeSize.isAccessibilitySize {
          pageFilterPicker
            .pickerStyle(.menu)
        } else {
          pageFilterPicker
            .pickerStyle(.segmented)
        }

        if model.bookPages.isEmpty, !model.isLoading, model.errorMessage == nil {
          ContentUnavailableView(
            "No matching pages",
            systemImage: LibrarySection.pages.systemImage,
            description: Text(emptyPagesMessage)
          )
          .frame(maxWidth: .infinity)
        } else {
          LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(model.bookPages) { page in
              VStack(spacing: 4) {
                NavigationLink {
                  LibraryItemDetailDestination(
                    item: .page(page),
                    library: model.library,
                    logEditor: $logEditor,
                    onCollectionChanged: {
                      changedPageID = page.id
                      model.needsBookPageRefresh = true
                      await onCollectionChanged()
                    },
                    onPageTurn: { lastPageNumber = $0 }
                  )
                } label: {
                  ColoringBookPageCard(
                    page: page, isMystery: model.library.isMysteryBook(page.book),
                    progressPhoto: model.bookPagePhotoNotes[page.id])
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.book.page.\(page.id)")
                DetailStatusPicker<PageStatus>(
                  current: page.status, kind: .page, hasDate: page.completedAt?.nonEmpty != nil,
                  isDisabled: editedPage?.isMutating == true || model.isMutating
                    || model.library.mediumAttempts.contains { $0.pageID == page.id }
                    || model.library.photoReviewRequired(id: page.id),
                  pageNumber: page.pageNumber
                ) { status in
                  changeStatus(of: page, to: status)
                }
              }
            }
          }
          .accessibilityIdentifier("detail.book.pages")
        }

        if model.canLoadMoreBookPages {
          Button {
            Task { await model.loadMoreBookPages() }
          } label: {
            HStack {
              if model.isLoadingMore {
                ProgressView()
              }
              Text(model.isLoadingMore ? "Loading more pages" : "Load more pages")
            }
            .frame(maxWidth: .infinity, minHeight: 44)
          }
          .buttonStyle(.bordered)
          .disabled(model.isLoadingMore)
          .accessibilityLabel(
            model.isLoadingMore ? "Loading more pages" : "Load more pages"
          )
          .accessibilityIdentifier("detail.book.loadMore")
        }

        if hasDetails {
          VStack(alignment: .leading, spacing: 12) {
            Text("Book details")
              .font(.karla(.title3).weight(.semibold))
              .foregroundStyle(theme.foreground)
              .accessibilityAddTraits(.isHeader)
            DetailMetadataCard {
              if let publisher {
                DetailCreditRow(credit: publisher, kind: .publisher, library: model.library)
                  .id(publisher)
              }
              ForEach(details, id: \.label) { row in
                DetailMetadataRow(label: row.label, value: row.value)
              }
              if let source {
                DetailSourceRow(source: source)
                  .accessibilityIdentifier("detail.book.source")
              }
            }
          }
          .id("book-details")
        }

        DetailLoadError(model: model)

        if let mutationErrorMessage = model.mutationErrorMessage,
          !model.unresolvedStatusWrite
        {
          AccessibleErrorLabel(message: mutationErrorMessage)
        }
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 20)
      .padding(.vertical, 16)
      .frame(maxWidth: .infinity)
    }
    .background {
      theme.themedBackground.ignoresSafeArea()
    }
    .onAppear {
      if let lastPageNumber {
        self.lastPageNumber = nil
        changedPageID = nil
        jumpTarget = model.showBookPage(number: lastPageNumber)
        return
      }
      guard let changedPageID else { return }
      self.changedPageID = nil
      if model.revealBookPageIfFilteredOut(changedPageID) {
        jumpTarget = changedPageID
      }
    }
    .onChange(of: jumpTarget) { _, id in
      guard let id else { return }
      proxy.scrollTo(id, anchor: .center)
      jumpTarget = nil
    }
    .refreshable { await model.refresh() }
    .accessibilityIdentifier("detail.book")
    .safeAreaInset(edge: .bottom) {
      if let editedPage, case .page(let page) = editedPage.item,
        editedPage.pageStatusUndo != nil || editedPage.editErrorMessage != nil {
        HStack(spacing: 8) {
          if let error = editedPage.editErrorMessage {
            AccessibleErrorLabel(message: error)
          } else if let undo = editedPage.pageStatusUndo {
            PageStatusUndoButton(
              pageNumber: page.pageNumber, model: editedPage,
              undo: undo, onCollectionChanged: onCollectionChanged)
          }
          Spacer(minLength: 4)
          Button { self.editedPage = nil } label: {
            Image(systemName: "xmark").frame(width: 44, height: 44)
          }
          .accessibilityLabel("Dismiss page status message")
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 760)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 16)
      }
    }
  }

  private func changeStatus(of page: ColoringPageRecord, to status: String) {
    guard editedPage?.isMutating != true else { return }
    let detail = LibraryItemDetailModel(item: .page(page), library: model.library)
    editedPage = detail
    Task {
      if await detail.setStatus(status) { await onCollectionChanged() }
    }
  }

  private var bookDetails: [(label: String, value: String)] {
    let rows: [(String, String?)] = [
      ("Series", book.series),
      ("Illustrator", book.expand?.illustrator?.name),
      ("Format", LibraryItemMetadata.bookFormatLabel(book.bookFormat)),
      ("ISBN", book.isbn),
      ("Edition", book.edition),
      ("Published", book.publicationYear.flatMap { $0 > 0 ? String($0) : nil }),
      ("Language", book.language?.capitalized),
      ("Theme", book.theme),
      ("Tags", book.tags.map(\.name).formatted(.list(type: .and))),
      ("Purchased", book.datePurchased.flatMap { DetailDateOnly.formatted($0) }),
      ("Received", book.dateReceived.flatMap { DetailDateOnly.formatted($0) }),
      ("Started", book.dateStarted.flatMap { DetailDateOnly.formatted($0) }),
      ("Completed", book.dateCompleted.flatMap { DetailDateOnly.formatted($0) }),
    ]
    return rows.compactMap { label, value in
      value?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty.map { (label, $0) }
    }
  }

  private func bookHeader(_ proxy: ScrollViewProxy, hasDetails: Bool) -> some View {
    DetailHeader(model: model, photo: coverPhoto, surface: .coloringBookCover, artworkLabel: "Book cover") {
      DetailInlineTitle(
        value: book.title, field: "title", label: "Title", model: model,
        onCollectionChanged: onCollectionChanged)
      if book.isMystery == true {
        Label("Mystery book", systemImage: "questionmark.square.dashed")
          .font(.karla(.subheadline).weight(.semibold))
          .accessibilityIdentifier("detail.book.mystery")
      }
      if let credits = credits {
        Text(credits)
          .foregroundStyle(theme.pageSecondaryForeground)
      }
      DetailStatusMenu<BookStatus>(
        current: book.status, model: model, onCollectionChanged: onCollectionChanged)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { bookLinks(proxy, hasDetails: hasDetails) }.fixedSize()
        VStack(alignment: .leading, spacing: 0) { bookLinks(proxy, hasDetails: hasDetails) }
      }
      .buttonStyle(.plain)
      .foregroundStyle(theme.pageAction)
    }
  }

  @ViewBuilder private func bookLinks(_ proxy: ScrollViewProxy, hasDetails: Bool) -> some View {
    if hasDetails {
      Button {
        withAnimation(reduceMotion ? nil : .snappy) {
          proxy.scrollTo("book-details", anchor: .top)
        }
      } label: {
        Label("Book details", systemImage: "info.circle")
          .frame(minHeight: 44)
          .contentShape(.rect)
      }
      .accessibilityIdentifier("detail.book.showDetails")
    }
    NavigationLink {
      BookPageHistory(book: book, library: model.library, logEditor: $logEditor) {
        model.needsBookPageRefresh = true
        await onCollectionChanged()
      }
    } label: {
      Label("History", systemImage: "clock.arrow.circlepath")
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
    .accessibilityLabel("Page history")
    .accessibilityIdentifier("detail.book.history")
  }

  private var progress: some View {
    let count = max(0, min(book.completedPages ?? 0, book.totalPages))
    let fraction = Double(count) / Double(max(book.totalPages, 1))
    return HStack(spacing: 10) {
      ProgressView(value: fraction)
        .tint(theme.pageAction)
      Text(fraction, format: .percent.precision(.fractionLength(0)))
        .font(.karla(.caption).weight(.semibold).monospacedDigit())
        .foregroundStyle(theme.pageSecondaryForeground)
        .fixedSize()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Book completion")
    .accessibilityValue("\(count) of \(book.totalPages) pages, \(fraction.formatted(.percent.precision(.fractionLength(0))))")
  }

  private var credits: String? {
    [book.series, book.expand?.publisher?.name, book.expand?.illustrator?.name]
      .compactMap { $0?.nonEmpty }
      .joined(separator: " · ")
      .nonEmpty
  }

  private var coverPhoto: DetailPhoto? {
    guard let url = protectedFiles?.artworkURL(for: .book(book)) else { return nil }
    return DetailPhoto(
      id: "book-cover", url: url, fullSizeURL: url,
      accessibilityLabel: "Book cover"
    )
  }

  private var emptyPagesMessage: String {
    if model.bookPageFilter == .all {
      "Edit the page count to generate pages for this book."
    } else {
      "No pages have the \(model.bookPageFilter.title.lowercased()) status."
    }
  }

  private var columns: [GridItem] {
    if dynamicTypeSize.isAccessibilitySize {
      return Array(repeating: GridItem(.flexible(), spacing: 12), count: 1)
    }
    if horizontalSizeClass == .regular {
      return [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 10)]
    }
    return Array(repeating: GridItem(.flexible(), spacing: 8), count: 2)
  }

  private var pageFilterPicker: some View {
    Picker(
      "Page status",
      selection: Binding(
        get: { model.bookPageFilter },
        set: { filter in
          Task { await model.setBookPageFilter(filter) }
        }
      )
    ) {
      ForEach(BookPageFilter.allCases) { filter in
        Text(filter.title).tag(filter)
      }
    }
    .accessibilityIdentifier("detail.book.filter")
  }

  @ViewBuilder
  private var pagesHeader: some View {
    if model.canJumpToPage {
      VStack(alignment: .leading, spacing: 0) {
        pagesTitle
        let layout = dynamicTypeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
          : AnyLayout(HStackLayout(spacing: 16))
        layout {
          Button("Go to page", systemImage: "number") {
            formDrawer.present(detents: [.medium, .large]) {
              BookPageJump(pageCount: book.totalPages) { number in
                guard let id = model.showBookPage(number: number) else { return false }
                jumpTarget = id
                return true
              }
            }
          }
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
          .frame(minHeight: 44)
          .disabledWhileFormPresented(formDrawer)
          .accessibilityIdentifier("detail.book.jump")
          if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
          editPageCountButton
        }
      }
    } else if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 8) {
        pagesTitle
        editPageCountButton
      }
    } else {
      HStack(alignment: .firstTextBaseline) {
        pagesTitle
        Spacer()
        editPageCountButton
      }
    }
  }

  private var pagesTitle: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 8) { pageCounts }
      VStack(alignment: .leading, spacing: 3) { pageCounts }
    }
  }

  @ViewBuilder private var pageCounts: some View {
    Text("Pages")
      .font(.karla(.title3).weight(.semibold))
      .foregroundStyle(theme.foreground)
      .accessibilityAddTraits(.isHeader)
    Text("\(book.completedPages ?? 0) of \(book.totalPages) colored")
      .font(.karla(.subheadline).monospacedDigit())
      .foregroundStyle(theme.pageSecondaryForeground)
  }

  private var editPageCountButton: some View {
    Button {
      onEditPageCount()
    } label: {
      Text("Edit page count")
        .font(.karla(.subheadline))
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(theme.pageAction)
    .disabledWhileFormPresented(formDrawer, or: model.isMutating)
    .accessibilityIdentifier("detail.book.editPageCount")
  }
}

private struct BookPageHistory: View {
  let book: ColoringBookRecord
  let library: LibrarySession
  @Binding var logEditor: LibraryItemDetailModel?
  let onCollectionChanged: @MainActor @Sendable () async -> Void
  @State private var selectedPage: LibraryItem?

  var body: some View {
    NotesFeedView(
      library: library, verticals: VerticalPreferences(diamondPainting: false, coloringBooks: true),
      history: .book(book), openItem: { selectedPage = $0 }
    )
    .navigationDestination(item: $selectedPage) { page in
      LibraryItemDetailDestination(
        item: page, library: library, logEditor: $logEditor, onCollectionChanged: onCollectionChanged)
    }
  }
}

/// The page link and its status picker are separate tap targets.
private struct ColoringBookPageCard: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme

  let page: ColoringPageRecord
  let isMystery: Bool
  let progressPhoto: ProgressNoteItem?

  private var presentation: MysteryPagePresentation {
    MysteryPagePresentation(page: page, isMystery: isMystery)
  }

  private var showsNumberOnCover: Bool {
    if presentation.hidesThumbnail { return !dynamicTypeSize.isAccessibilitySize }
    return !presentation.isRevealed && progressPhoto == nil
      && !page.photos.contains(where: { !$0.isEmpty })
  }

  var body: some View {
    VStack(spacing: 4) {
      if presentation.hidesThumbnail {
        MysteryPagePlaceholder(pageNumber: page.pageNumber)
      } else {
        CoverArtwork(
          item: .page(page),
          url: protectedFiles?.artworkURL(for: .page(page), thumb: ArtworkThumb.gallery)
            ?? progressPhoto.flatMap { protectedFiles?.photoURL(for: $0, thumb: ArtworkThumb.gallery) }
        )
      }

      if !showsNumberOnCover {
        Text("Page \(page.pageNumber)")
          .font(.karla(.caption).weight(.semibold))
          .foregroundStyle(theme.pageSecondaryForeground)
      }
    }
    .frame(maxWidth: .infinity)
    .contentShape(.rect)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
  }

  private var accessibilityLabel: String {
    [
      "Page \(page.pageNumber)",
      presentation.hidesThumbnail ? "Mystery" : page.revealedSubject?.nonEmpty,
      PageStatus.label(for: page.status),
    ].compactMap { $0 }.joined(separator: ", ")
  }
}

private struct BookPageJump: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  let pageCount: Int
  let jump: (Int) -> Bool
  @State private var number = ""
  @State private var unavailable = false
  @FocusState private var focused: Bool

  private var target: Int? {
    guard let value = Int(number), value > 0, value <= pageCount else { return nil }
    return value
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Page number", text: $number)
            .keyboardType(.numberPad)
            .focused($focused)
            .onSubmit(go)
            .onChange(of: number) { unavailable = false }
            .accessibilityIdentifier("book.jump.number")
        } footer: {
          if unavailable {
            Text("This page isn’t on this device. Refresh the book and try again.")
          } else {
            Text("Page 1 to \(pageCount)")
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .navigationTitle("Go to page")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Go", action: go)
            .disabled(target == nil)
            .accessibilityIdentifier("book.jump.go")
        }
      }
      .onAppear { focused = true }
    }
  }

  private func go() {
    guard let target else { return }
    if jump(target) { dismiss() } else { unavailable = true }
  }
}
