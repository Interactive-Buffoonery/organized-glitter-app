import SwiftUI

@MainActor
@Observable
final class NotesFilterModel {
  private let library: LibrarySession
  private(set) var craft: NotesCraft = .all
  private(set) var source: NotesSourceID?
  private(set) var year: Int?

  init(library: LibrarySession) {
    self.library = library
  }

  func selectCraft(_ craft: NotesCraft) {
    guard self.craft != craft else { return }
    self.craft = craft
    source = nil
    year = nil
    library.captureAnalytics(.notesCraftFilterChanged, properties: ["craft": craft.rawValue])
  }

  func selectYear(_ year: Int?) {
    guard self.year != year else { return }
    self.year = year
    library.captureAnalytics(.notesYearFilterChanged, properties: ["filter_active": year != nil])
  }

  func selectSource(_ source: NotesSourceID?) {
    guard self.source != source else { return }
    self.source = source
    let sourceKind = switch source {
    case .project: "project"
    case .book: "book"
    case nil: "all"
    }
    library.captureAnalytics(.notesSourceFilterChanged, properties: [
      "source_kind": sourceKind, "craft": craft.rawValue,
    ])
  }

  func align(to verticals: VerticalPreferences) {
    let selected = craft.resolved(for: verticals) ?? .all
    if selected != craft {
      craft = selected
      source = nil
      year = nil
    }
  }

  func reconcile(availableSources: [NotesSource], availableYears: [Int]) {
    let resolved = NotesFeed.resolvedSource(source, in: availableSources)
    if resolved != source { source = resolved }
    if let year, !availableYears.contains(year) { self.year = nil }
  }

  func reset() {
    source = nil
    year = nil
  }
}

/// Notes from every enabled craft, grouped by the date the maker chose.
struct NotesFeedView: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.locale) private var locale
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme
  @Environment(\.timeZone) private var timeZone

  let library: LibrarySession
  let verticals: VerticalPreferences
  let craftingStreak: CraftingStreakView?
  let history: LibraryItem?
  let onAddNote: ((NotesSourceID?) -> Void)?
  let openItem: (LibraryItem) -> Void

  @State private var filters: NotesFilterModel
  @State private var sources: [NotesSource] = []
  @State private var loadMessage: String?
  @State private var allEntries: [NotesFeedEntry] = []
  @State private var sections: [NotesFeedSection] = []
  @State private var years: [Int] = []
  @State private var photos: [DetailPhoto] = []
  @State private var search = ""
  @State private var searchIndex: [String: String]?
  @State private var entriesRevision = 0
  @State private var photosOnly = false
  @State private var grid = false
  @State private var hasRoomForSidebar = false
  @State private var selectedNote: JournalSelection?
  @State private var lastSelection: String?
  @State private var destination: LibraryItem?
  @AccessibilityFocusState private var focusedPhoto: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    library: LibrarySession, verticals: VerticalPreferences,
    craftingStreak: CraftingStreakView? = nil,
    history: LibraryItem? = nil,
    onAddNote: ((NotesSourceID?) -> Void)? = nil,
    openItem: @escaping (LibraryItem) -> Void
  ) {
    self.library = library
    self.verticals = verticals
    self.craftingStreak = craftingStreak
    self.history = history
    self.onAddNote = onAddNote
    self.openItem = openItem
    _filters = State(initialValue: NotesFilterModel(library: library))
  }

  private var title: String {
    switch history {
    case .book: "Page history"
    case .diamond, .page: "Progress history"
    case nil: "Notes"
    }
  }

  private var historyTitle: String? {
    if case .page(let page) = history {
      return NotesFeed.pageTitle(page, bookTitle: nil)
    }
    return history?.title
  }

  var body: some View {
    let availableCrafts = NotesCraft.available(for: verticals)
    ScrollViewReader { proxy in
      if sizeClass == .regular && hasRoomForSidebar && !dynamicTypeSize.isAccessibilitySize {
        HStack(alignment: .top, spacing: 26) {
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              Text(title)
                .font(.caveat(size: 38))
                .foregroundStyle(theme.foreground)
                .accessibilityAddTraits(.isHeader)
              craftingStreak
              controls(availableCrafts)
              if sections.count > 1 { monthPicker(proxy) }
              if history == nil { recentSources }
            }
            .padding(.vertical, 16)
          }
          .frame(width: 254)
          journal(proxy, compact: false)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: 1_140)
        .frame(maxWidth: .infinity)
      } else {
        journal(proxy, compact: true)
      }
    }
    .onGeometryChange(for: Bool.self) { $0.size.width >= 740 } action: { hasRoomForSidebar = $0 }
    .searchable(text: $search, prompt: history == nil ? "Search notes, projects and books" : "Search progress notes")
    .sheet(item: $selectedNote, onDismiss: finishReading) { selection in
      if let entry = allEntries.first(where: { $0.id == selection.id }) {
        JournalNoteSheet(
          entry: entry, photo: photos.first { $0.id == selection.id }, library: library,
          openItem: {
            destination = entry.target
            selectedNote = nil
          })
      }
    }
    .photoViewer(photos, library: library, surface: .notesFeed)
    .background { theme.themedBackground.ignoresSafeArea() }
    .refreshable { await refresh() }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(sizeClass == .regular ? .inline : .large)
    .accessibilityIdentifier("notes.feed")
    .toolbar {
      if years.count > 1 && sizeClass != .regular {
        ToolbarItem(placement: .topBarTrailing) { yearPicker }
      }
      if onAddNote != nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Add progress note", systemImage: "square.and.pencil", action: addNote)
            .disabledWhileFormPresented(formDrawer)
            .disabled(availableCrafts.isEmpty)
            .accessibilityIdentifier("notes.add")
        }
      }
    }
    .task(id: needsSearchIndex ? entriesRevision : nil) {
      guard needsSearchIndex else { return }
      let revision = entriesRevision
      guard let index = try? await NotesFeed.searchIndex(for: allEntries),
        !Task.isCancelled, revision == entriesRevision else { return }
      searchIndex = index
      updateResults()
    }
    .onChange(of: search) { _, _ in updateResults() }
    .onChange(of: photosOnly) { _, _ in updateResults() }
    .onChange(of: grid) { _, _ in updateResults() }
    .onChange(of: filters.craft) { _, _ in updateVisible() }
    .onChange(of: filters.source) { _, _ in updateVisible() }
    .onChange(of: filters.year) { _, _ in updateVisible() }
    .onChange(of: verticals) { _, _ in
      filters.align(to: verticals)
      updateVisible()
    }
    .onChange(of: protectedFiles?.token) { _, _ in updatePhotos() }
    .onChange(of: locale) { _, _ in updateVisible() }
    .onChange(of: timeZone) { _, _ in updatePhotos() }
    .onChange(of: library.scope) { _, _ in
      clearFilters()
      selectedNote = nil
      destination = nil
      lastSelection = nil
      searchIndex = nil
      entriesRevision &+= 1
      allEntries = []
      sources = []
      sections = []
      photos = []
    }
    .task(id: NotesFeedLoadID(scope: library.scope, generation: library.generation)) {
      await loadEntries()
    }
  }

  private func loadEntries() async {
    do {
      try await library.loadLocal()
      try Task.checkCancellation()
      loadMessage = nil
    } catch is CancellationError {
      return
    } catch {
      loadMessage = "Notes couldn’t load. Try again shortly."
      return
    }
    searchIndex = nil
    entriesRevision &+= 1
    switch history {
    case .diamond(let kit):
      allEntries = NotesFeed.entries(
        items: library.items, diamondNotes: library.progressNotes.filter { $0.project == kit.id },
        coloringNotes: [])
    case .page(let page):
      allEntries = NotesFeed.entries(
        items: library.items, diamondNotes: [],
        coloringNotes: library.coloringPageProgressNotes.filter { $0.page == page.id })
    case .book(let book):
      allEntries = NotesFeed.entries(
        items: library.items, diamondNotes: [],
        coloringNotes: library.coloringPageProgressNotes).filter { $0.sourceID == .book(book.id) }
    case nil:
      allEntries = NotesFeed.entries(
        items: library.items, diamondNotes: library.progressNotes, coloringNotes: library.coloringPageProgressNotes)
    }
    updateVisible()
  }

  private func journal(_ proxy: ScrollViewProxy, compact: Bool) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        if compact {
          craftingStreak
          controls(NotesCraft.available(for: verticals))
        }
        if !library.hasSnapshot {
          if library.isSyncing && loadMessage == nil {
            ProgressView("Loading notes").frame(maxWidth: .infinity, minHeight: 280)
          } else {
            ContentUnavailableView {
              Label("Couldn’t load notes", systemImage: "exclamationmark.triangle")
            } description: {
              Text(loadMessage ?? library.syncMessage ?? "Connect to download your notes.")
            } actions: {
              Button("Try Again") { Task { await refresh() } }
            }
          }
        } else {
          if let loadMessage { AccessibleErrorLabel(message: loadMessage) }
          if needsSearchIndex {
            ProgressView("Searching notes…")
              .frame(maxWidth: .infinity, minHeight: 120)
          } else if sections.isEmpty {
            emptyState(craft: filters.craft.resolved(for: verticals))
          } else {
            if grid {
              if compact && sections.count > 1 { monthPicker(proxy) }
              photoGrid
            } else {
              ForEach(sections) { month in
                HStack {
                  Text(month.title)
                    .font(.karla(.title3).weight(.bold))
                    .foregroundStyle(theme.foreground)
                    .accessibilityAddTraits(.isHeader)
                  if compact && sections.count > 1 {
                    Spacer(minLength: 8)
                    monthPicker(proxy, iconOnly: true)
                  }
                }
                .id(month.id)
                ForEach(month.entries) { entry in
                  if history != nil {
                    JournalNote(entry: entry, openItem: { openItem(entry.target) })
                  } else {
                    JournalNote(entry: entry)
                  }
                }
              }
            }
          }
        }
      }
      .frame(maxWidth: grid ? 840 : 610, alignment: .leading)
      .padding(.horizontal, compact ? 16 : 0)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.immediately)
  }

  private var yearPicker: some View {
    Menu {
      Picker("Year", selection: Binding(
        get: { filters.year }, set: { filters.selectYear($0) }
      )) {
        Text("All years").tag(Int?.none)
        ForEach(years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
      }
    } label: {
      Label(filters.year.map(String.init) ?? "All years", systemImage: "calendar")
        .frame(minHeight: sizeClass == .regular ? 44 : nil)
        .contentShape(Rectangle())
    }
    .accessibilityLabel("Filter notes by year")
    .accessibilityValue(filters.year.map(String.init) ?? "All years")
    .accessibilityIdentifier("notes.year")
  }

  @ViewBuilder
  private func controls(_ crafts: [NotesCraft]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if crafts.count > 1 {
        if dynamicTypeSize.isAccessibilitySize {
          craftPicker(crafts).pickerStyle(.menu)
        } else {
          craftPicker(crafts).pickerStyle(.segmented)
        }
      }
      if years.count > 1 && sizeClass == .regular {
        yearPicker.font(.karla(.subheadline).weight(.semibold))
      }
      if let historyTitle {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 12) {
            Text(historyTitle).fixedSize()
            Spacer(minLength: 0)
            displayControls
          }
          VStack(alignment: .leading, spacing: 8) {
            Text(historyTitle)
            displayControls
          }
        }
        .font(.karla(.headline))
        .foregroundStyle(theme.foreground)
      } else if library.hasSnapshot && !sources.isEmpty {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 6) {
            sourcePicker.fixedSize()
            Spacer(minLength: 0)
            displayControls
          }
          VStack(alignment: .leading, spacing: 4) {
            sourcePicker
            displayControls
          }
        }
        if let selectedSource {
          HStack(alignment: .center, spacing: 8) {
            sourceSummary(selectedSource)
            Spacer(minLength: 0)
            clearSourceButton
          }
        }
      }
    }
    .tint(theme.pageAction)
  }

  @ViewBuilder
  private var displayControls: some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 12) {
        if !grid {
          Toggle("Photos only", isOn: $photosOnly)
            .accessibilityIdentifier("notes.photos")
        }
        gridButton
          .multilineTextAlignment(.leading)
      }
      .font(.karla(.body))
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.card.opacity(0.72), in: .rect(cornerRadius: 18))
    } else {
      HStack(spacing: 4) {
        if !grid {
          Toggle(isOn: $photosOnly) {
            Label("Photos only", systemImage: photosOnly ? "photo.fill" : "photo")
              .frame(minWidth: 44, minHeight: 44)
              .background(theme.pageAction.opacity(photosOnly ? 0.13 : 0), in: .circle)
          }
          .toggleStyle(.button)
          .buttonStyle(.plain)
          .accessibilityIdentifier("notes.photos")
        }
        gridButton
      }
      .labelStyle(.iconOnly)
      .font(.karla(.body).weight(.semibold))
      .foregroundStyle(theme.pageAction)
      .background(theme.card.opacity(0.72), in: .capsule)
    }
  }

  private var gridButton: some View {
    Button {
      grid.toggle()
    } label: {
      Label(grid ? "Show feed" : "Show photo grid",
        systemImage: grid ? "list.bullet" : "square.grid.3x3")
        .frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityIdentifier("notes.grid")
  }

  private var photoGrid: some View {
    let minimum: CGFloat = dynamicTypeSize.isAccessibilitySize ? 136 : 112
    let columns = sizeClass == .regular
      ? [GridItem(.adaptive(minimum: minimum), spacing: 3)]
      : Array(repeating: GridItem(.flexible(), spacing: 3), count: dynamicTypeSize.isAccessibilitySize ? 2 : 3)
    return LazyVGrid(columns: columns, spacing: 3) {
      ForEach(photos) { photo in
        Button {
          lastSelection = photo.id
          selectedNote = JournalSelection(id: photo.id)
        } label: {
          DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: 540, cornerRadius: 3)
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([photo.accessibilityLabel, photo.date].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens the full note")
        .accessibilityIdentifier("notes.photo.\(photo.id)")
        .accessibilityFocused($focusedPhoto, equals: photo.id)
        .id(photo.id)
      }
    }
    .clipShape(.rect(cornerRadius: Theme.Radius.medium))
  }

  private func monthPicker(_ proxy: ScrollViewProxy, iconOnly: Bool = false) -> some View {
    Menu {
      ForEach(sections) { month in
        Button(month.title) {
          let anchor = grid ? month.entries.first?.id : month.id
          if let anchor {
            withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(anchor, anchor: .top) }
          }
        }
      }
    } label: {
      if iconOnly {
        Label("Jump to month", systemImage: "calendar")
          .labelStyle(.iconOnly)
          .frame(minWidth: 44, minHeight: 44)
      } else {
        Label("Jump to month", systemImage: "calendar")
          .font(.karla(.subheadline).weight(.semibold))
          .frame(minHeight: 44)
      }
    }
    .tint(theme.pageAction)
    .accessibilityIdentifier("notes.month")
  }

  @ViewBuilder
  private var recentSources: some View {
    if !sources.isEmpty {
      Text("Recent projects")
        .font(.karla(.headline))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
      ForEach(recentItems) { item in
        Button {
          filters.selectSource(filters.source == item.source ? nil : item.source)
        } label: {
          HStack(spacing: 12) {
            CoverArtwork(item: item.item,
              url: protectedFiles?.artworkURL(for: item.item, thumb: ArtworkThumb.gallery),
              maxPixelDimension: 200)
              .frame(width: 44, height: 55)
              .accessibilityHidden(true)
            Text(item.item.title)
              .font(.karla(.subheadline).weight(.semibold))
              .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if filters.source == item.source {
              Image(systemName: "checkmark")
            }
          }
          .foregroundStyle(theme.foreground)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter notes for \(item.item.title)")
        .accessibilityAddTraits(filters.source == item.source ? .isSelected : [])
      }
    }
  }

  private var recentItems: [JournalSource] {
    var ids = Set(sources.map(\.id))
    var result: [JournalSource] = []
    for entry in allEntries {
      guard let id = entry.sourceID, ids.remove(id) != nil, let item = entry.sourceArtwork else { continue }
      result.append(JournalSource(source: id, item: item))
      if result.count == 6 { break }
    }
    return result
  }

  private func finishReading() {
    if let destination {
      self.destination = nil
      if let item = library.items.first(where: { $0.id == destination.id }) { openItem(item) }
    } else {
      focusedPhoto = lastSelection
    }
    lastSelection = nil
  }

  private func clearFilters() {
    filters.reset()
    filters.selectCraft(.all.resolved(for: verticals) ?? .all)
    photosOnly = false
    grid = false
    search = ""
  }

  private func addNote() { onAddNote?(filters.source) }

  private var selectedSource: NotesSource? {
    sources.first { $0.id == filters.source }
  }

  private var sourcePicker: some View {
    Menu {
      Picker("Source", selection: Binding(
        get: { filters.source }, set: { filters.selectSource($0) }
      )) {
        Text("All projects and books").tag(NotesSourceID?.none)
        ForEach(sources) { option in
          Text(option.title).tag(NotesSourceID?.some(option.id))
        }
      }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(selectedSource == nil ? "Projects and books" : "Change source")
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(.leading)
        Image(systemName: "chevron.down")
          .accessibilityHidden(true)
      }
      .font(.karla(.body))
      .frame(minHeight: 44, alignment: .leading)
    }
    .tint(theme.pageAction)
    .accessibilityLabel("Filter notes by project or book")
    .accessibilityValue(selectedSource?.title ?? "All projects and books")
    .accessibilityIdentifier("notes.source")
  }

  private func sourceSummary(_ selected: NotesSource) -> some View {
    Text("Showing notes for \(selected.title)")
      .font(.karla(.subheadline))
      .foregroundStyle(theme.pageSecondaryForeground)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("notes.source.summary")
  }

  private var clearSourceButton: some View {
    Button("Clear", systemImage: "xmark.circle.fill") { filters.selectSource(nil) }
      .labelStyle(.iconOnly)
      .frame(minWidth: 44)
      .font(.karla(.subheadline))
      .frame(minHeight: 44)
      .tint(theme.pageAction)
      .accessibilityLabel("Clear source filter")
      .accessibilityIdentifier("notes.source.clear")
  }

  private func craftPicker(_ crafts: [NotesCraft]) -> some View {
    Picker("Craft", selection: Binding(
      get: { filters.craft }, set: { filters.selectCraft($0) }
    )) {
      ForEach(crafts) { Text($0.title).tag($0) }
    }
    .accessibilityLabel("Filter notes by craft")
    .accessibilityIdentifier("notes.craft")
  }

  private func updateVisible() {
    let craftEntries = NotesFeed.filter(
      allEntries, craft: filters.craft, year: nil, verticals: verticals)
    let availableSources = NotesFeed.sources(in: craftEntries, items: library.items)
    sources = availableSources
    let availableYears = NotesFeed.years(in: craftEntries)
    years = availableYears
    filters.reconcile(availableSources: availableSources, availableYears: availableYears)
    updateResults()
  }

  private var needsSearchIndex: Bool {
    searchIndex == nil && !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func updateResults() {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    var visibleEntries = NotesFeed.filter(
      allEntries, craft: filters.craft, year: filters.year, verticals: verticals,
      source: filters.source, photosOnly: grid || photosOnly)
    if !term.isEmpty {
      guard let searchIndex else { return }
      visibleEntries = visibleEntries.filter { searchIndex[$0.id]?.localizedStandardContains(term) == true }
    }
    if let selectedNote, !visibleEntries.contains(where: { $0.id == selectedNote.id }) {
      self.selectedNote = nil
    }
    sections = NotesFeed.months(visibleEntries).map {
      NotesFeedSection(id: $0.id, title: $0.title(locale: locale), entries: $0.entries)
    }
    updatePhotos(entries: visibleEntries)
  }

  private func updatePhotos(entries: [NotesFeedEntry]? = nil) {
    let entries = entries ?? sections.flatMap(\.entries)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parser = DateFormatter()
    parser.calendar = calendar
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = timeZone
    parser.dateFormat = "yyyy-MM-dd"
    parser.isLenient = false
    let display = DateFormatter()
    display.calendar = calendar
    display.locale = locale
    display.timeZone = timeZone
    display.dateStyle = .medium
    display.timeStyle = .none

    photos = entries.compactMap { entry -> DetailPhoto? in
      guard !entry.hidesPhoto,
        let thumbnail = protectedFiles?.photoURL(for: entry.note, thumb: ArtworkThumb.gallery),
        let fullSize = protectedFiles?.photoURL(for: entry.note)
      else { return nil }
      let source = String(entry.note.date.prefix(10))
      let date = parser.date(from: source).flatMap {
        parser.string(from: $0) == source ? display.string(from: $0) : nil
      }
      return DetailPhoto(
        id: entry.id, url: thumbnail, fullSizeURL: fullSize,
        accessibilityLabel: "Progress photo for \(entry.contextTitle)",
        date: date, caption: entry.note.content.nonEmpty)
    }
  }

  private func emptyState(craft: NotesCraft?) -> some View {
    let description = switch craft {
    case nil: "Enable a craft in account settings to start logging progress."
    case .all: "Add a progress note to a diamond painting or coloring page, and it will show up here."
    case .diamond: "Add a progress note to a diamond painting, and it will show up here."
    case .coloring: "Add a progress note to a coloring page, and it will show up here."
    }
    return ContentUnavailableView {
      if !search.isEmpty {
        Label("No matching notes", systemImage: "magnifyingglass")
      } else if grid || photosOnly {
        Label("No photos here", systemImage: "photo")
      } else if case .book = history {
        Label("No page notes yet", systemImage: "note.text")
      } else if history != nil {
        Label("No progress notes yet", systemImage: "note.text")
      } else if let selectedSource {
        Label("No notes for \(selectedSource.title)", systemImage: "note.text")
      } else if filters.year != nil {
        Label("No notes this year", systemImage: "note.text")
      } else {
        Label("Start logging progress", systemImage: "note.text")
      }
    } description: {
      Text(!search.isEmpty || grid || photosOnly
        ? "Try another search or clear the filters."
        : filters.year.map { "No notes in \($0)." } ?? description)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("notes.empty")
    } actions: {
      if filters.source != nil || filters.year != nil || !search.isEmpty || grid || photosOnly {
        Button("Show all notes", action: clearFilters)
          .buttonStyle(.borderedProminent)
          .tint(theme.primary)
          .accessibilityIdentifier("notes.filters.clear")
      } else if onAddNote != nil && !NotesCraft.available(for: verticals).isEmpty {
        Button("Add a progress note", action: addNote)
          .disabledWhileFormPresented(formDrawer)
          .buttonStyle(.borderedProminent)
          .tint(theme.primary)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 360)
  }

  private func refresh() async {
    do {
      try await library.refresh(force: true)
      loadMessage = nil
    } catch APIError.cancelled {
    } catch is CancellationError {
    } catch APIError.offline {
      loadMessage = library.hasSnapshot
        ? "You’re offline. Showing your downloaded notes."
        : "Connect to download your notes."
    } catch {
      loadMessage = library.syncMessage ?? "Notes couldn’t refresh. Try again shortly."
    }
  }
}

private struct NotesFeedSection: Identifiable {
  let id: String
  let title: String
  let entries: [NotesFeedEntry]
}

private struct NotesFeedLoadID: Hashable {
  let scope: LocalAccountScope
  let generation: Int
}
