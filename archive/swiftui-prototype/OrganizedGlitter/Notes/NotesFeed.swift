import Foundation

enum NotesCraft: String, CaseIterable, Identifiable, Sendable {
  case all
  case diamond
  case coloring

  var id: Self { self }

  var title: String {
    switch self {
    case .all: "All"
    case .diamond: "Diamond"
    case .coloring: "Coloring"
    }
  }

  static func available(for verticals: VerticalPreferences) -> [NotesCraft] {
    switch (verticals.diamondPainting, verticals.coloringBooks) {
    case (true, true): [.all, .diamond, .coloring]
    case (true, false): [.diamond]
    case (false, true): [.coloring]
    case (false, false): []
    }
  }

  func resolved(for verticals: VerticalPreferences) -> NotesCraft? {
    let available = Self.available(for: verticals)
    return available.contains(self) ? self : available.first
  }
}

enum NotesSourceID: Hashable, Sendable {
  case project(String)
  case book(String)

  var sortKey: String {
    switch self {
    case .project(let id): "project:\(id)"
    case .book(let id): "book:\(id)"
    }
  }
}

struct NotesSource: Identifiable, Hashable, Sendable {
  let id: NotesSourceID
  let title: String
}

/// One progress note with the project or page it belongs to.
struct NotesFeedEntry: Identifiable, Hashable, Sendable {
  let note: ProgressNoteItem
  let target: LibraryItem
  /// "Peony Garden", or "Garden Friends · Page 3".
  let contextTitle: String
  var book: ColoringBookRecord?

  var hidesPhoto: Bool {
    guard case .page(let page) = target, note.image?.nonEmpty != nil else { return false }
    return MysteryPagePresentation(page: page, isMystery: book?.isMystery == true).hidesThumbnail
  }

  var sourceArtwork: LibraryItem? {
    switch target {
    case .diamond: target
    case .page, .book: book.map(LibraryItem.book)
    }
  }

  var id: String { note.id }

  var craft: NotesCraft {
    if case .diamond = note { return .diamond }
    return .coloring
  }

  var sourceID: NotesSourceID? {
    switch target {
    case .diamond(let project): .project(project.id)
    case .page(let page): .book(page.book)
    case .book: nil
    }
  }

  var year: Int? { Int(note.date.prefix(4)) }

  var searchableText: String {
    let source = note.content.projectNoteSource
    let caption = (try? AttributedString(markdown: source)).map { String($0.characters) } ?? source
    return contextTitle + "\n" + caption
  }
}

struct NotesFeedMonth: Identifiable, Hashable, Sendable {
  /// `yyyy-MM`.
  let id: String
  let entries: [NotesFeedEntry]

  /// "September 2026". Built from the key so a note on the 1st never drifts a month.
  func title(locale: Locale = .current) -> String {
    let parts = id.split(separator: "-").compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    guard parts.count == 2,
      let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1))
    else { return id }
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = .gmt
    formatter.locale = locale
    formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
    return formatter.string(from: date)
  }
}

enum NotesFeed {
  @concurrent
  static func searchIndex(for entries: [NotesFeedEntry]) async throws -> [String: String] {
    var index: [String: String] = [:]
    for entry in entries {
      try Task.checkCancellation()
      index[entry.id] = entry.searchableText
    }
    return index
  }

  /// Every downloaded note whose project or page is still in the library, newest first.
  static func entries(
    items: [LibraryItem],
    diamondNotes: [DiamondProgressNoteRecord],
    coloringNotes: [ColoringProgressNoteRecord]
  ) -> [NotesFeedEntry] {
    var projects: [String: LibraryItem] = [:]
    var pages: [String: ColoringPageRecord] = [:]
    var books: [String: ColoringBookRecord] = [:]
    for item in items {
      switch item {
      case .diamond(let project): projects[project.id] = item
      case .page(let page): pages[page.id] = page
      case .book(let book): books[book.id] = book
      }
    }
    let diamond = diamondNotes.compactMap { note -> NotesFeedEntry? in
      guard let target = projects[note.project] else { return nil }
      return NotesFeedEntry(note: .diamond(note), target: target, contextTitle: target.title)
    }
    let coloring = coloringNotes.compactMap { note -> NotesFeedEntry? in
      guard let page = pages[note.page] else { return nil }
      return NotesFeedEntry(
        note: .coloring(note), target: .page(page),
        contextTitle: pageTitle(page, bookTitle: books[page.book]?.title), book: books[page.book])
    }
    return (diamond + coloring).sorted(by: precedes)
  }

  static func pageTitle(_ page: ColoringPageRecord, bookTitle: String?) -> String {
    let book = bookTitle ?? page.expand?.book?.title
    return [book, "Page \(page.pageNumber)"].compactMap { $0 }.joined(separator: " · ")
  }

  /// Date, then creation time, then ID, matching the web feed.
  static func precedes(_ lhs: NotesFeedEntry, _ rhs: NotesFeedEntry) -> Bool {
    let left = lhs.note.date.prefix(10)
    let right = rhs.note.date.prefix(10)
    if left != right { return left > right }
    if lhs.note.created != rhs.note.created { return lhs.note.created > rhs.note.created }
    return lhs.note.recordID > rhs.note.recordID
  }

  static func filter(
    _ entries: [NotesFeedEntry], craft: NotesCraft, year: Int?, verticals: VerticalPreferences,
    source: NotesSourceID? = nil, photosOnly: Bool = false
  ) -> [NotesFeedEntry] {
    let available = NotesCraft.available(for: verticals)
    guard let selected = craft.resolved(for: verticals) else { return [] }
    return entries.filter {
      available.contains($0.craft)
        && (selected == .all || $0.craft == selected)
        && (year == nil || $0.year == year)
        && (source == nil || $0.sourceID == source)
        && (!photosOnly || ($0.note.image?.nonEmpty != nil && !$0.hidesPhoto))
    }
  }

  /// Only current account sources with notes in the selected craft are offered.
  static func sources(in entries: [NotesFeedEntry], items: [LibraryItem]) -> [NotesSource] {
    let sourceIDs = Set(entries.compactMap(\.sourceID))
    return items.compactMap { item -> NotesSource? in
      let id: NotesSourceID
      switch item {
      case .diamond(let project): id = .project(project.id)
      case .book(let book): id = .book(book.id)
      case .page: return nil
      }
      guard sourceIDs.contains(id) else { return nil }
      return NotesSource(id: id, title: item.title)
    }.sorted {
      let comparison = $0.title.localizedStandardCompare($1.title)
      if comparison != .orderedSame { return comparison == .orderedAscending }
      return $0.id.sortKey < $1.id.sortKey
    }
  }

  static func resolvedSource(_ source: NotesSourceID?, in sources: [NotesSource]) -> NotesSourceID? {
    source.flatMap { selected in sources.contains { $0.id == selected } ? selected : nil }
  }

  /// Newest year first.
  static func years(in entries: [NotesFeedEntry]) -> [Int] {
    Set(entries.compactMap(\.year)).sorted(by: >)
  }

  /// Consecutive month groups; `entries` must already be sorted newest first.
  static func months(_ entries: [NotesFeedEntry]) -> [NotesFeedMonth] {
    var months: [NotesFeedMonth] = []
    var current: [NotesFeedEntry] = []
    var key: String?
    for entry in entries {
      let entryKey = String(entry.note.date.prefix(7))
      if entryKey != key, let key {
        months.append(NotesFeedMonth(id: key, entries: current))
        current = []
      }
      key = entryKey
      current.append(entry)
    }
    if let key { months.append(NotesFeedMonth(id: key, entries: current)) }
    return months
  }

  /// Projects and pages a note can attach to, with current work first.
  static func noteTargets(
    items: [LibraryItem], verticals: VerticalPreferences, search: String,
    source: NotesSourceID? = nil
  ) -> [NoteTarget] {
    let available = NotesCraft.available(for: verticals)
    var bookTitles: [String: String] = [:]
    for case .book(let book) in items { bookTitles[book.id] = book.title }
    let targets = items.compactMap { item -> NoteTarget? in
      switch item {
      case .diamond(let project) where available.contains(.diamond):
        guard source == nil || source == .project(project.id) else { return nil }
        return NoteTarget(
          item: item, title: project.title, subtitle: item.subtitle.nonEmpty ?? "Diamond painting",
          isInProgress: project.status == "progress")
      case .page(let page) where available.contains(.coloring):
        guard source == nil || source == .book(page.book) else { return nil }
        return NoteTarget(
          item: item, title: pageTitle(page, bookTitle: bookTitles[page.book]),
          subtitle: page.revealedSubject?.nonEmpty ?? PageStatus.label(for: page.status),
          isInProgress: page.status == "in_progress")
      default:
        return nil
      }
    }
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = query.isEmpty
      ? targets
      : targets.filter {
        $0.title.localizedStandardContains(query) || $0.subtitle.localizedStandardContains(query)
      }
    return matches.sorted {
      if $0.isInProgress != $1.isInProgress { return $0.isInProgress }
      if $0.item.updated != $1.item.updated { return $0.item.updated > $1.item.updated }
      return $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
  }
}

struct NoteTarget: Identifiable, Hashable, Sendable {
  let item: LibraryItem
  let title: String
  let subtitle: String
  let isInProgress: Bool

  var id: String { item.id }
}
