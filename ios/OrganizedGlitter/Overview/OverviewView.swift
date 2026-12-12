import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class OverviewModel {
  let library: LibrarySession
  var userID: String { library.userID }

  private var activeItems: [LibraryItem] = []
  private var latestNoteCreated: [String: String] = [:]
  private var bookTitles: [String: String] = [:]
  private(set) var items: [LibraryItem] = []
  private(set) var snapshot = OverviewSnapshot()
  var sort = OverviewSort.recentActivity {
    didSet { if oldValue != sort { sortItems() } }
  }
  /// Latest progress-note date and text by record id.
  var latestNoteDates: [String: String] = [:]
  var latestNoteTexts: [String: String] = [:]
  /// Total pages by coloring book id.
  var bookPageCounts: [String: Int] = [:]
  var isLoading = false
  var hasLoaded = false
  var errorMessage: String?
  var onSessionExpired: (@MainActor @Sendable () async -> Void)?
  init(library: LibrarySession) {
    self.library = library
  }

  func load(animation: Animation? = nil) async {
    isLoading = true
    errorMessage = nil
    defer { isLoading = false }
    do {
      try await library.loadLocal()
      let projects = library.items.compactMap { item -> DiamondProjectRecord? in
        if case .diamond(let project) = item, project.user == userID { return project }
        return nil
      }
      var pageCounts: [String: Int] = [:]
      for case .book(let book) in library.items where book.user == userID {
        pageCounts[book.id] = book.totalPages
      }
      let pages = library.items.compactMap { item -> ColoringPageRecord? in
        if case .page(let page) = item, pageCounts[page.book] != nil { return page }
        return nil
      }
      let projectIDs = Set(projects.map(\.id))
      let pageIDs = Set(pages.map(\.id))
      let sharedIDs = projectIDs.intersection(pageIDs)
      var latest: [String: (date: String, created: String, content: String)] = [:]
      func keep(_ id: String, date: String, created: String, content: String) {
        if let current = latest[id], (current.date, current.created) >= (date, created) { return }
        latest[id] = (date, created, content)
      }
      for note in library.progressNotes where projectIDs.contains(note.project) {
        keep(sharedIDs.contains(note.project) ? "diamond:\(note.project)" : note.project,
          date: note.date, created: note.created, content: note.content)
      }
      for note in library.coloringPageProgressNotes where pageIDs.contains(note.page) {
        keep(sharedIDs.contains(note.page) ? "page:\(note.page)" : note.page,
          date: note.date, created: note.created, content: note.content)
      }
      activeItems = projects.filter { $0.status == "progress" }.map(LibraryItem.diamond)
        + pages.filter { $0.status == "in_progress" }.map(LibraryItem.page)
      snapshot = OverviewSnapshot(items: projects.map(LibraryItem.diamond) + pages.map(LibraryItem.page),
        timeZone: library.dateTimeZone)
      bookPageCounts = pageCounts
      bookTitles = library.ownedBookTitles()
      latestNoteTexts = latest.mapValues(\.content)
      latestNoteCreated = latest.mapValues(\.created)
      withAnimation(animation) {
        latestNoteDates = latest.mapValues(\.date)
        sortItems()
      }
      hasLoaded = true
    } catch APIError.unauthenticated {
      errorMessage = APIError.unauthenticated.overviewMessage
      await onSessionExpired?()
    } catch {
      guard !Task.isCancelled, error as? APIError != .cancelled else { return }
      errorMessage = error.overviewMessage
    }
  }

  func refresh() async {
    do {
      try await library.refresh()
      await load()
    } catch APIError.unauthenticated {
      errorMessage = APIError.unauthenticated.overviewMessage
      await onSessionExpired?()
    } catch {
      guard !Task.isCancelled, error as? APIError != .cancelled else { return }
      errorMessage = error.overviewMessage
    }
  }

  private func sortItems() {
    // Keep the Home preview bounded after sorting the full activity list.
    var perCraft: [LibrarySection: Int] = [:]
    items = Self.continueOrder(
      activeItems, latestNoteDates: latestNoteDates, noteCreated: latestNoteCreated,
      sort: sort, bookTitles: bookTitles
    ).filter { item in
      perCraft[item.section, default: 0] += 1
      return perCraft[item.section, default: 0] <= 10
    }
  }

  /// Most recently logged first, then most recently started; records with
  /// neither fall back to `updated`. Note dates are date-only, so a note
  /// logged today outranks a start or an edit today, and same-day notes
  /// compare by when they were created.
  static func continueOrder(
    _ items: [LibraryItem], latestNoteDates: [String: String], noteCreated: [String: String],
    sort: OverviewSort = .recentActivity, bookTitles: [String: String] = [:]
  ) -> [LibraryItem] {
    func key(_ item: LibraryItem) -> String {
      let id = latestNoteDates[item.id] == nil ? item.recordID : item.id
      if let note = latestNoteDates[id] {
        return String(note.prefix(10)) + "~" + (noteCreated[id] ?? "")
      }
      let started: String? =
        switch item {
        case .diamond(let project): project.dateStarted
        case .page(let page): page.startedAt
        case .book: nil
        }
      return started?.nonEmpty.map { String($0.prefix(10)) } ?? item.updated
    }
    func name(_ item: LibraryItem) -> String {
      if case .page(let page) = item {
        return "\(bookTitles[page.book] ?? page.expand?.book?.title ?? "Coloring") \(page.pageNumber)"
      }
      return item.title
    }
    return items.sorted { left, right in
      if sort == .nameAscending || sort == .nameDescending {
        let comparison = name(left).localizedStandardCompare(name(right))
        if comparison != .orderedSame {
          return comparison == (sort == .nameAscending ? .orderedAscending : .orderedDescending)
        }
      }
      let leftKey = key(left)
      let rightKey = key(right)
      if leftKey == rightKey { return left.id < right.id }
      return sort == .oldestActivity ? leftKey < rightKey : leftKey > rightKey
    }
  }

  /// "Logged today", "Logged yesterday", "Logged 3 days ago", then a date.
  static func loggedCaption(
    noteDate: String, now: Date = Date(), timeZone: TimeZone = .current
  ) -> String? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parser = DateFormatter()
    parser.calendar = calendar
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = timeZone
    parser.dateFormat = "yyyy-MM-dd"
    guard let date = parser.date(from: String(noteDate.prefix(10))),
      let days = calendar.dateComponents(
        [.day], from: date, to: calendar.startOfDay(for: now)
      ).day
    else { return nil }
    switch days {
    case ...0: return "Logged today"
    case 1: return "Logged yesterday"
    case 2..<7: return "Logged \(days) days ago"
    default: return DetailDateOnly.formatted(noteDate, timeZone: timeZone).map { "Logged \($0)" }
    }
  }
}

struct OverviewView: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  @State private var model: OverviewModel
  @State private var hasRoomForColumns = false
  @AppStorage private var craft: CraftScope
  @AppStorage private var sort: OverviewSort
  @Binding private var logEditor: LibraryItemDetailModel?
  let loggedItemID: LibraryItem.ID?
  let refreshGeneration: Int
  let craftingStreak: CraftingStreakView?
  let introduction: HomeIntroduction
  let verticals: VerticalPreferences
  let onLibraryRequest: (LibraryRequest) -> Void
  let onCreated: (LibraryItem) -> Void

  init(
    library: LibrarySession,
    verticals: VerticalPreferences,
    logEditor: Binding<LibraryItemDetailModel?>,
    loggedItemID: LibraryItem.ID?,
    refreshGeneration: Int,
    craftingStreak: CraftingStreakView?,
    introduction: HomeIntroduction,
    onLibraryRequest: @escaping (LibraryRequest) -> Void,
    onCreated: @escaping (LibraryItem) -> Void,
    onSessionExpired: @escaping @MainActor @Sendable () async -> Void = {}
  ) {
    let model = OverviewModel(library: library)
    model.onSessionExpired = onSessionExpired
    _model = State(initialValue: model)
    _craft = AppStorage(wrappedValue: .all, "overview.craft.\(library.scope.storageKey)")
    _sort = AppStorage(wrappedValue: .recentActivity, "overview.sort.\(library.scope.storageKey)")
    _logEditor = logEditor
    self.loggedItemID = loggedItemID
    self.refreshGeneration = refreshGeneration
    self.craftingStreak = craftingStreak
    self.introduction = introduction
    self.verticals = verticals
    self.onLibraryRequest = onLibraryRequest
    self.onCreated = onCreated
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        greeting
        introduction
        craftingStreak
        content
      }
      .padding(.horizontal, 20)
      .frame(maxWidth: usesColumns ? 1_080 : 720, alignment: .leading)
      .padding(.top, 8)
      .padding(.bottom, 32)
      .frame(maxWidth: .infinity)
    }
    .background {
      theme.themedBackground.ignoresSafeArea()
    }
    .onGeometryChange(for: Bool.self) { $0.size.width >= 810 } action: { hasRoomForColumns = $0 }
    .refreshable { await model.refresh() }
    // The greeting is the visible title: iPadOS 26 hides a tab root's bar
    // title, so "Home" only names the back button.
    .navigationTitle("Home")
    .toolbarTitleDisplayMode(.inline)
    .toolbar(removing: .title)
    .navigationDestination(for: LibraryItem.self) { item in
      LibraryItemDetailDestination(
        item: item,
        library: model.library,
        logEditor: $logEditor,
        onCollectionChanged: { await model.load() },
        onEditPageCount: { book in
          formDrawer.presentPageCountEditor(book: book, library: model.library)
        }
      )
      .environment(formDrawer)
    }
    .task(id: model.library.generation) { await model.load() }
    .onChange(of: sort, initial: true) { _, value in model.sort = value }
    .onChange(of: refreshGeneration) { _, _ in Task { await model.load() } }
    .onChange(of: loggedItemID) { _, id in
      guard id != nil else { return }
      // The confirmed item becomes the hero once the drawer closes.
      Task { await model.load(animation: reduceMotion ? nil : Theme.motion) }
    }
  }

  private var usesColumns: Bool { hasRoomForColumns && !dynamicTypeSize.isAccessibilitySize }
  private var isNewLibrary: Bool {
    guard model.library.hasSnapshot else { return false }
    let enabled = LibrarySection.available(for: verticals)
    return enabled.allSatisfy { model.library.shelfCounts(for: $0).isEmpty }
  }

  private var greeting: some View {
    HStack(alignment: .center, spacing: 20) {
      VStack(alignment: .leading, spacing: 1) {
        Text(isNewLibrary ? "Welcome" : "Welcome back")
          .font(.caveat(size: 42))
          .foregroundStyle(theme.foreground)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("overview.heading")
        Text(Date.now, format: .dateTime.weekday(.wide).month(.wide).day())
          .environment(\.timeZone, model.library.dateTimeZone)
          .font(.karla(.subheadline).weight(.medium))
          .foregroundStyle(theme.pageSecondaryForeground)
      }
      if usesColumns && model.hasLoaded && !isNewLibrary && visibleCraft != nil {
        Spacer(minLength: 0)
        controls
      }
    }
  }

  private var visibleCraft: CraftScope? { craft.available(in: verticals) }

  private var controls: some View {
    let craftOptions = CraftScope.options(for: verticals)
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 20) {
        craftPicker(craftOptions)
        if !usesColumns { Spacer(minLength: 0) }
        sortPicker
      }
      VStack(alignment: .leading) {
        craftPicker(craftOptions)
        sortPicker
      }
    }
    .font(.karla(.subheadline).weight(.semibold))
    .tint(theme.pageAction)
  }

  @ViewBuilder
  private func craftPicker(_ options: [CraftScope]) -> some View {
    if options.count > 1 {
      Menu {
        Picker("Craft", selection: $craft) {
          ForEach(options) { option in Text(option.title).tag(option) }
        }
      } label: {
        HStack(spacing: 6) {
          Text(visibleCraft?.title ?? CraftScope.all.title)
          Image(systemName: "chevron.down").font(.karla(.caption).weight(.bold))
        }
        .frame(minHeight: 44)
      }
      .accessibilityLabel("Craft")
      .accessibilityValue(visibleCraft?.title ?? CraftScope.all.title)
      .accessibilityIdentifier("overview.craft")
    }
  }

  private var sortPicker: some View {
    Menu {
      Picker("Sort in-progress projects", selection: $sort) {
        ForEach(OverviewSort.allCases) { option in Text(option.title).tag(option) }
      }
    } label: {
      Label(sort.title, systemImage: "arrow.up.arrow.down")
        .frame(minHeight: 44)
    }
    .accessibilityLabel("Sort in-progress projects")
    .accessibilityValue(sort.title)
    .accessibilityIdentifier("overview.sort")
  }

  @ViewBuilder
  private var librarySnapshot: some View {
    if let scope = CraftScope.all.available(in: verticals) {
      snapshot(scope)
    }
  }

  private func snapshot(_ scope: CraftScope) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      Text("Library snapshot")
        .font(.karla(.headline))
        .accessibilityAddTraits(.isHeader)
      snapshotGroup("In progress", scope: scope,
        diamonds: model.snapshot.activeDiamonds, pages: model.snapshot.activePages)
      Divider().padding(.vertical, 4)
      snapshotGroup("Completed this month", scope: scope,
        diamonds: model.snapshot.completed(in: .diamond), pages: model.snapshot.completed(in: .coloring))
    }
    .padding(Theme.Spacing.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .foregroundStyle(theme.cardForeground)
    .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
  }

  private func snapshotGroup(
    _ title: String, scope: CraftScope, diamonds: Int, pages: Int
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
        .font(.karla(.subheadline).weight(.semibold))
        .accessibilityAddTraits(.isHeader)
      if scope.includes(.diamonds) {
        snapshotRow(diamonds == 1 ? "Diamond painting" : "Diamond paintings", count: diamonds, group: title)
      }
      if scope.includes(.pages) {
        snapshotRow(pages == 1 ? "Coloring page" : "Coloring pages", count: pages, group: title)
      }
    }
  }

  private func snapshotRow(_ label: String, count: Int, group: String) -> some View {
    LabeledContent {
      Text(count, format: .number).monospacedDigit().fontWeight(.semibold)
    } label: {
      Text(label).foregroundStyle(theme.mutedForeground)
    }
    .font(.karla(.subheadline))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityValue("\(count) \(group.lowercased())")
  }

  @ViewBuilder
  private var content: some View {
    if !model.library.hasSnapshot, model.library.syncMessage == nil,
      model.errorMessage == nil
    {
      ProgressView("Loading your overview")
        .frame(maxWidth: .infinity, minHeight: 220)
    } else if !model.library.hasSnapshot || (model.errorMessage != nil && model.items.isEmpty) {
      ContentUnavailableView {
        Label("Couldn’t load your overview", systemImage: "exclamationmark.triangle")
      } description: {
        Text(model.errorMessage ?? model.library.syncMessage ?? "Connect to download your library.")
      } actions: {
        retryButton
      }
      .frame(minHeight: 280)
    } else if let scope = visibleCraft {
      if let errorMessage = model.errorMessage {
        VStack(alignment: .leading, spacing: 8) {
          AccessibleErrorLabel(message: errorMessage)
          retryButton
        }
      }
      if model.hasLoaded {
        if !usesColumns && !isNewLibrary { controls }
        let items = model.items.filter { scope.includes($0.section) }
        if let hero = items.first {
          let layout = usesColumns
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 28))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
          layout {
            heroCard(hero)
            VStack(alignment: .leading, spacing: 22) {
              remainingWork(Array(items.dropFirst()))
              librarySnapshot
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          emptyState
          if !isNewLibrary { librarySnapshot }
        }
      }
    } else {
      ContentUnavailableView(
        "No crafts enabled", systemImage: "sparkles",
        description: Text("Enable diamond art or coloring in Account to see your projects."))
    }
  }

  @ViewBuilder
  private func remainingWork(_ items: [LibraryItem]) -> some View {
    if sort == .recentActivity {
      pickUpSection("Diamond art in progress", id: "diamonds", items.filter { $0.section == .diamonds })
      pickUpSection("Coloring in progress", id: "coloring", items.filter { $0.section == .pages })
    } else {
      pickUpSection("Also in progress", id: "sorted", items)
    }
  }

  private func heroCard(_ item: LibraryItem) -> some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize || usesColumns
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
    return VStack(alignment: .leading, spacing: 14) {
      NavigationLink(value: item) {
        layout {
          LibraryThumbnail(item: item, library: model.library, maxPixelDimension: usesColumns ? 1_000 : 500)
            .frame(width: usesColumns ? 228 : 128, height: usesColumns ? 285 : 160)
            .frame(maxWidth: usesColumns ? .infinity : nil)
          VStack(alignment: .leading, spacing: 6) {
            Text(item.title)
              .font(.karla(.title3).weight(.bold))
              .foregroundStyle(theme.cardForeground)
            ForEach(heroDetails(item), id: \.self) { line in
              Text(line)
            }
            .font(.karla(.subheadline))
            .foregroundStyle(theme.mutedForeground)
            if let note = heroNote(item) {
              Text(note)
                .font(.karla(.footnote).italic())
                .foregroundStyle(theme.mutedForeground)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
            }
            if let caption = loggedCaption(item) {
              Text(caption)
                .font(.karla(.caption).weight(.semibold))
                .foregroundStyle(theme.pageAction)
            }
          }
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("overview.hero")

      if let log = logAction(for: item) {
        Button(action: log) {
          Label("Log progress", systemImage: "pencil")
            .font(.karla(.body).weight(.semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(theme.primary)
        .foregroundStyle(theme.primaryForeground)
        .disabledWhileFormPresented(formDrawer)
        .accessibilityLabel("Log progress for \(item.title)")
        .accessibilityIdentifier("overview.log.\(item.recordID)")
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity)
    .background(theme.card, in: .rect(cornerRadius: 18))
  }

  /// Artist then size and drill for kits; "Book · page N of M" for pages.
  private func heroDetails(_ item: LibraryItem) -> [String] {
    switch item {
    case .diamond(let project):
      let maker = project.expand?.artist?.name.nonEmpty ?? project.expand?.company?.name.nonEmpty
      let specifications = LibraryItemMetadata(item: item).specifications.nonEmpty
      return [maker, specifications].compactMap { $0 }
    case .page(let page):
      return [bookAndPage(page, withTotal: true)]
    case .book:
      return []
    }
  }

  /// "Garden Friends · page 4", or "Garden Friends · page 4 of 30" with the book's total.
  private func bookAndPage(_ page: ColoringPageRecord, withTotal: Bool = false) -> String {
    let total = withTotal ? model.bookPageCounts[page.book].map { " of \($0)" } ?? "" : ""
    return [page.expand?.book?.title.nonEmpty, "page \(page.pageNumber)\(total)"]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private func heroNote(_ item: LibraryItem) -> AttributedString? {
    guard let note = (model.latestNoteTexts[item.id] ?? model.latestNoteTexts[item.recordID])?
      .projectNoteSource.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    else { return nil }
    var text = AttributedString("“")
    text += (try? AttributedString(
      markdown: note, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(note)
    text += AttributedString("”")
    return text
  }

  private func loggedCaption(_ item: LibraryItem) -> String? {
    (model.latestNoteDates[item.id] ?? model.latestNoteDates[item.recordID]).flatMap {
      OverviewModel.loggedCaption(noteDate: $0, timeZone: model.library.dateTimeZone)
    }
  }

  @ViewBuilder
  private func pickUpSection(_ title: String, id: String, _ items: [LibraryItem]) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text(title)
          .font(.karla(.title3).weight(.bold))
          .foregroundStyle(theme.pageSecondaryForeground)
          .accessibilityAddTraits(.isHeader)
        VStack(spacing: 0) {
          ForEach(items) { item in
            if item.id != items.first?.id {
              Divider().padding(.leading, 76)
            }
            row(item)
          }
        }
        .background(theme.card, in: .rect(cornerRadius: 16))
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("overview.\(id)")
    }
  }

  private func row(_ item: LibraryItem) -> some View {
    HStack(spacing: 12) {
      NavigationLink(value: item) {
        HStack(spacing: 12) {
          LibraryThumbnail(item: item, library: model.library, maxPixelDimension: 200)
            .frame(width: 52, height: 65)
          VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
              .font(.karla(.body).weight(.semibold))
              .foregroundStyle(theme.cardForeground)
            Text(rowDetail(item))
              .font(.karla(.caption))
              .foregroundStyle(theme.mutedForeground)
          }
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .combine)

      if let log = logAction(for: item) {
        Button("Log progress for \(item.title)", systemImage: "pencil", action: log)
          .labelStyle(.iconOnly)
          .font(.karla(.body).weight(.semibold))
          .buttonStyle(.bordered)
          .controlSize(.large)
          .buttonBorderShape(.circle)
          .tint(theme.pageAction)
          .disabledWhileFormPresented(formDrawer)
          .accessibilityIdentifier("overview.log.\(item.recordID)")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
  }

  /// "40×50 · Square · Logged 2 days ago"; "Book · page 4 · Logged Sep 12".
  private func rowDetail(_ item: LibraryItem) -> String {
    let parts: [String?] =
      switch item {
      case .diamond(let project):
        [
          LibraryItemMetadata(item: item).specifications.nonEmpty,
          loggedCaption(item)
            ?? project.dateStarted.flatMap { DetailDateOnly.formatted($0) }.map { "Started \($0)" },
        ]
      case .page(let page):
        [bookAndPage(page), loggedCaption(item)]
      case .book:
        []
      }
    return parts.compactMap { $0 }.joined(separator: " · ")
  }

  private var stashRequest: LibraryRequest? {
    let shelves = [
      LibraryRequest(section: .diamonds, status: DiamondStatus.stash.rawValue),
      LibraryRequest(section: .books, status: BookStatus.inStash.rawValue)
    ].filter { visibleCraft?.includes($0.section) == true }
    return shelves.first { shelf in
      guard let status = shelf.status else { return false }
      return model.library.shelfCounts(for: shelf.section)[status, default: 0] > 0
    } ?? shelves.first
  }

  private var emptyState: some View {
    VStack(alignment: .center, spacing: 16) {
      Image(systemName: isNewLibrary ? "books.vertical" : "sparkles")
        .font(.system(size: 40, weight: .medium))
        .foregroundStyle(theme.pageAction)
        .accessibilityHidden(true)
      Text("Nothing in progress")
        .font(.karla(.title2).weight(.bold))
        .accessibilityAddTraits(.isHeader)
      if isNewLibrary {
        let layout = usesColumns
          ? AnyLayout(HStackLayout(spacing: 14))
          : AnyLayout(VStackLayout(spacing: 12))
        layout {
          if verticals.diamondPainting {
            firstItemButton("Add a diamond painting", target: .diamond, icon: LibrarySection.diamonds.systemImage)
          }
          if verticals.coloringBooks {
            firstItemButton("Add a coloring book", target: .book, icon: LibrarySection.books.systemImage)
          }
        }
        .frame(maxWidth: 600)
      }
      if let request = stashRequest {
        Button("Browse your stash") { onLibraryRequest(request) }
          .frame(minHeight: 44)
          .foregroundStyle(theme.pageAction)
          .accessibilityIdentifier("overview.stash")
      }
    }
    .multilineTextAlignment(.center)
    .foregroundStyle(theme.cardForeground)
    .padding(24)
    .frame(maxWidth: .infinity, minHeight: 280)
    .background(theme.card, in: .rect(cornerRadius: 18))
  }

  private func firstItemButton(_ label: String, target: CreateTarget, icon: String) -> some View {
    Button {
      formDrawer.present(detents: [.large]) {
        CreateEditor(target: target, library: model.library, onRefresh: { await model.load() }, onSaved: onCreated)
      }
    } label: {
      Label(label, systemImage: icon).frame(maxWidth: .infinity)
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.large)
    .tint(theme.primary)
    .foregroundStyle(theme.primaryForeground)
    .disabledWhileFormPresented(formDrawer)
    .accessibilityIdentifier("overview.create.\(target.rawValue)")
  }

  private func logAction(for item: LibraryItem) -> (() -> Void)? {
    switch item {
    case .diamond, .page:
      return { logEditor = LibraryItemDetailModel(item: item, library: model.library) }
    case .book:
      return nil
    }
  }

  private var retryButton: some View {
    Button("Try Again") {
      Task { await model.refresh() }
    }
    .buttonStyle(QuietActionStyle())
    .disabled(model.isLoading || model.library.isSyncing)
    .accessibilityIdentifier("overview.retry")
  }
}

extension Error {
  fileprivate var overviewMessage: String {
    switch self as? APIError {
    case .offline:
      "You’re offline. Your last in-memory overview remains visible."
    case .forbidden:
      "Your account does not have permission to load this overview."
    case .unauthenticated:
      "Your session has expired. Sign in again."
    default:
      "Your overview is unavailable right now. Try again shortly."
    }
  }
}
