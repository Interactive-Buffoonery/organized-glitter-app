import SwiftUI

struct LibraryItemDetailDestination: View {
  let item: LibraryItem
  let library: LibrarySession
  @Binding var logEditor: LibraryItemDetailModel?
  let onCollectionChanged: @MainActor @Sendable () async -> Void
  var onEditPageCount: ((ColoringBookRecord) -> Void)?
  var onPageTurn: ((Int) -> Void)?
  @State private var selectedPage: ColoringPageRecord?

  var body: some View {
    let selection = selectedPage.map(LibraryItem.page) ?? item
    LibraryItemDetailScreen(
      item: selection, library: library, logEditor: $logEditor,
      onCollectionChanged: onCollectionChanged, onEditPageCount: onEditPageCount,
      fromBook: onPageTurn != nil,
      turnPage: { page in
        selectedPage = page
        onPageTurn?(page.pageNumber)
      }
    )
    // Replace all page-scoped editors and photo selections together on each turn.
    .id(selection.id)
  }
}

private struct LibraryItemDetailScreen: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var width
  @Environment(\.theme) private var theme
  @Environment(\.connectionAvailable) private var connectionAvailable
  @State private var model: LibraryItemDetailModel
  @State private var capturedOpen = false
  @State private var showingMediumPicker = false
  @State private var isConfirmingDelete = false
  @State private var deleteErrorMessage: String?
  @Binding private var logEditor: LibraryItemDetailModel?

  let onCollectionChanged: @MainActor @Sendable () async -> Void
  let onEditPageCount: ((ColoringBookRecord) -> Void)?
  let fromBook: Bool
  let turnPage: (ColoringPageRecord) -> Void

  init(
    item: LibraryItem,
    library: LibrarySession,
    logEditor: Binding<LibraryItemDetailModel?>,
    onCollectionChanged: @escaping @MainActor @Sendable () async -> Void,
    onEditPageCount: ((ColoringBookRecord) -> Void)?,
    fromBook: Bool, turnPage: @escaping (ColoringPageRecord) -> Void
  ) {
    _model = State(
      initialValue: LibraryItemDetailModel(item: item, library: library))
    _logEditor = logEditor
    self.onCollectionChanged = onCollectionChanged
    self.onEditPageCount = onEditPageCount
    self.fromBook = fromBook
    self.turnPage = turnPage
  }

  private var detailTitle: String {
    if case .page(let page) = model.item, model.library.isMysteryBook(page.book) {
      return MysteryPagePresentation(page: page, isMystery: true).title
    }
    return model.item.title
  }

  var body: some View {
    Group {
      switch model.item {
      case .diamond(let project):
        DiamondProjectDetailView(
          project: project,
          model: model,
          onEdit: { presentEditor() },
          onEditNotes: { presentEditor(notesFirst: true) },
          logEditor: $logEditor,
          onCollectionChanged: onCollectionChanged
        )
        .accessibilityIdentifier("detail.diamond")
      case .book(let book):
        ColoringBookDetailView(
          book: book,
          model: model,
          onEditNotes: { presentEditor(notesFirst: true) },
          logEditor: $logEditor,
          onEditPageCount: { onEditPageCount?(book) },
          onCollectionChanged: onCollectionChanged
        )
      case .page(let page):
        ColoringPageDetailView(
          page: page,
          model: model,
          onEdit: { presentEditor() },
          logEditor: $logEditor,
          showingMediumPicker: $showingMediumPicker,
          fromBook: fromBook, turnPage: turnPage,
          onCollectionChanged: onCollectionChanged
        )
        .accessibilityIdentifier("detail.page")
      }
    }
    .navigationTitle(detailTitle)
    .navigationBarTitleDisplayMode(.inline)
    .background {
      theme.themedBackground.ignoresSafeArea()
    }
    .toolbar {
      ToolbarItem(placement: width == .regular ? .topBarLeading : .topBarTrailing) {
        if model.item.section != .books {
          Button("Log progress", systemImage: "square.and.pencil") {
            logEditor = model
          }
          .disabledWhileFormPresented(
            formDrawer, or: model.isMutating || model.unresolvedWriteState != nil || hasMediumRecovery)
          .accessibilityIdentifier("detail.logProgress")
        }
      }
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button("Edit") { presentEditor() }
        .disabledWhileFormPresented(formDrawer, or: model.isMutating || model.unresolvedCoverWrite || hasMediumRecovery)
        .accessibilityIdentifier("detail.edit")

        if model.item.canDeleteFromDetail {
          Menu {
            NeedsConnectionHint()
            Button(model.item.deleteLabel, role: .destructive) {
              isConfirmingDelete = true
            }
            .accessibilityIdentifier("detail.delete")
          } label: {
            Label("More", systemImage: "ellipsis.circle")
          }
          .disabledWhileFormPresented(formDrawer, or: model.isMutating || model.unresolvedCoverWrite)
          .accessibilityIdentifier("detail.more")
        }
      }
    }
    .task {
      if !capturedOpen {
        capturedOpen = true
        model.library.captureAnalytics(model.item.section == .diamonds ? .projectOpened : .recordOpened,
          properties: ["record_type": model.item.section.analyticsCollection])
      }
      if !model.hasLoaded {
        await model.load()
      }
    }
    .onChange(of: model.library.generation) { _, _ in
      Task { await model.load(preservingLoadedBookPages: true) }
    }
    .onAppear {
      guard model.hasLoaded, model.needsBookPageRefresh, case .book = model.item else {
        return
      }
      model.needsBookPageRefresh = false
      Task {
        if !(await model.load(preservingLoadedBookPages: true)) {
          model.needsBookPageRefresh = true
        }
      }
    }
    .confirmationDialog(
      "Delete \(model.item.title)?",
      isPresented: $isConfirmingDelete,
      titleVisibility: .visible
    ) {
      Button(model.item.deleteLabel, role: .destructive) {
        Task {
          if await model.deleteItem() {
            await onCollectionChanged()
            dismiss()
          } else if let message = model.mutationErrorMessage {
            deleteErrorMessage = message
            model.mutationErrorMessage = nil
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(model.item.deleteMessage
        + (connectionAvailable ? "" : " " + APIError.deleteNeedsConnectionMessage))
    }
    .alert(
      "Couldn’t delete item",
      isPresented: Binding(
        get: { deleteErrorMessage != nil },
        set: { if !$0 { deleteErrorMessage = nil } }
      )
    ) {
      Button("OK") { deleteErrorMessage = nil }
    } message: {
      Text(deleteErrorMessage ?? "")
    }
  }

  private var hasMediumRecovery: Bool {
    guard case .page(let page) = model.item else { return false }
    return model.library.mediumAttempts.contains { $0.pageID == page.id }
  }

  private func presentEditor(notesFirst: Bool = false) {
    let editor = DetailEditor(item: model.item)
    formDrawer.present(detents: editor.detents) {
      editorView(for: editor, notesFirst: notesFirst)
    }
  }

  @ViewBuilder
  private func editorView(for editor: DetailEditor, notesFirst: Bool) -> some View {
    switch editor {
    case .diamond(let project):
      DiamondProjectEditor(
        library: model.library,
        project: project,
        notesFirst: notesFirst,
        onLibraryRefresh: refreshCollection,
        onSaved: { saved in
          Task { await acceptSaved(.diamond(saved)) }
        }
      )
    case .book(let book):
      ColoringBookEditor(
        library: model.library,
        book: book,
        notesFirst: notesFirst,
        onLibraryRefresh: refreshCollection,
        onSaved: { saved in
          Task { await acceptSaved(.book(saved)) }
        }
      )
    case .page(let page):
      ColoringPageEditor(
        library: model.library,
        page: page,
        onLibraryRefresh: refreshCollection,
        onOpenMediumPicker: {
          formDrawer.dismiss()
          showingMediumPicker = true
        },
        onSaved: { saved in
          Task { await acceptSaved(.page(saved)) }
        }
      )
    }
  }

  private func acceptSaved(_ item: LibraryItem) async {
    await model.acceptSaved(item)
    await onCollectionChanged()
  }

  private func refreshCollection() async {
    await model.load()
    await onCollectionChanged()
  }
}

private enum DetailEditor: Identifiable {
  case diamond(DiamondProjectRecord)
  case book(ColoringBookRecord)
  case page(ColoringPageRecord)

  init(item: LibraryItem) {
    switch item {
    case .diamond(let project): self = .diamond(project)
    case .book(let book): self = .book(book)
    case .page(let page): self = .page(page)
    }
  }

  var id: String {
    switch self {
    case .diamond(let project): "diamond:\(project.id)"
    case .book(let book): "book:\(book.id)"
    case .page(let page): "page:\(page.id)"
    }
  }

  var detents: Set<PresentationDetent> {
    switch self {
    case .diamond: [.medium, .large]
    case .book, .page: [.large]
    }
  }
}

extension LibraryItem {
  fileprivate var canDeleteFromDetail: Bool {
    if case .page = self { return false }
    return true
  }

  fileprivate var deleteLabel: String {
    switch self {
    case .diamond: "Delete Project"
    case .book: "Delete Book"
    case .page: ""
    }
  }

  fileprivate var deleteMessage: String {
    switch self {
    case .diamond:
      "This deletes the project and its progress notes."
    case .book:
      "This deletes the book and its generated pages."
    case .page:
      ""
    }
  }
}
