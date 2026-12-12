import Foundation

struct LibraryItemMetadata: Equatable {
  let maker: String
  let specifications: String
  let lifecycle: String

  var detailLine: String {
    Self.join([specifications, lifecycle])
  }

  func accessibilityLabel(for item: LibraryItem, dateLabel: String? = nil) -> String {
    [item.title, maker, specifications, dateLabel ?? lifecycle, item.statusLabel]
      .filter { !$0.isEmpty }.joined(separator: ", ")
  }

  init(
    item: LibraryItem,
    mode: LibraryViewMode = .covers,
    sortField: LibrarySort.Field? = nil,
    locale: Locale = .current,
    timeZone: TimeZone = .current
  ) {
    switch item {
    case .diamond(let project):
      maker = Self.join([project.expand?.company?.name, project.expand?.artist?.name])
      let size: String?
      if let width = project.width, let height = project.height,
        width.isFinite, height.isFinite
      {
        let format = FloatingPointFormatStyle<Double>.number.locale(locale)
        size = "\(width.formatted(format))×\(height.formatted(format))"
      } else {
        size = nil
      }
      specifications = Self.join([size, project.drillShape?.capitalized])
      lifecycle = Self.lifecycle(project, sortField: sortField, locale: locale, timeZone: timeZone)
    case .book(let book):
      let credits = [
        Self.bookFormatLabel(book.bookFormat),
        book.expand?.publisher.flatMap { $0.id == book.publisher ? $0.name.nonEmpty : nil }
          ?? book.series,
        book.expand?.illustrator.flatMap { $0.id == book.illustrator ? $0.name : nil },
      ].compactMap { $0?.nonEmpty }.joined(separator: " · ")
      maker = credits.nonEmpty ?? (mode == .list ? "No publisher" : "")
      specifications =
        "\(book.completedPages ?? 0) of \(book.totalPages) \(book.totalPages == 1 ? "page" : "pages") colored"
      lifecycle = ""
    case .page(let page):
      maker = Self.join([page.expand?.book?.title])
      specifications = "Page \(page.pageNumber)"
      lifecycle = ""
    }
  }

  static func coverDate(
    for project: DiamondProjectRecord, timeZone: TimeZone, now: Date = .now, locale: Locale = .current
  ) -> String {
    let finished = project.status == DiamondStatus.completed.rawValue
    let date: Date?
    if finished {
      date = project.dateCompleted.flatMap { DetailDateOnly.date($0, timeZone: timeZone) }
    } else {
      let updated = project.updated.nonEmpty ?? project.created
      date = PocketBaseDate.date(from: updated) ?? DetailDateOnly.date(updated, timeZone: timeZone)
    }
    guard let date else { return "" }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let label = finished ? "Finished" : "Last updated"
    if calendar.isDate(date, inSameDayAs: now) { return "\(label) today" }
    var format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
      .month(.abbreviated).day()
    if calendar.component(.year, from: date) < calendar.component(.year, from: now) {
      format = format.year()
    }
    return "\(label) \(date.formatted(format))"
  }

  private static func bookFormatLabel(_ format: String?) -> String? {
    switch format {
    case "paperback": "Softcover"
    case "hardcover": "Hardcover"
    case "pdf": "PDF"
    case "printable_pages": "Printable pages"
    case "magazine": "Magazine"
    case "other": "Other"
    default: nil
    }
  }

  private static func join(_ parts: [String?]) -> String {
    parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
      .joined(separator: " · ")
  }

  private static func lifecycle(
    _ project: DiamondProjectRecord, sortField: LibrarySort.Field?, locale: Locale, timeZone: TimeZone
  ) -> String {
    let added = ("Added", Optional(project.created))
    let purchased = ("Purchased", project.datePurchased)
    let received = ("Received", project.dateReceived)
    let started = ("Started", project.dateStarted)
    let finished = ("Finished", project.dateCompleted)
    var candidates: [(String, String?)]
    switch DiamondStatus(rawValue: project.status) {
    case .wishlist: candidates = [added]
    case .purchased, .destashed, nil: candidates = [purchased, added]
    case .stash, .kitted: candidates = [received, purchased, added]
    case .progress, .onhold: candidates = [started, received, purchased, added]
    case .completed, .archived: candidates = [finished, started, received, purchased, added]
    }
    switch sortField {
    case .purchase: candidates.insert(purchased, at: 0)
    case .received: candidates.insert(received, at: 0)
    case .started: candidates.insert(started, at: 0)
    case .finished: candidates.insert(finished, at: 0)
    case .added: candidates.insert(added, at: 0)
    default: break
    }
    let format = Date.FormatStyle(
      locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: timeZone
    ).year(.twoDigits).month(.defaultDigits).day(.defaultDigits)
    for (label, value) in candidates {
      if let value, let date = DetailDateOnly.date(value, timeZone: timeZone) {
        return "\(label) \(date.formatted(format))"
      }
    }
    return ""
  }
}

enum LibraryViewMode: String, CaseIterable, Identifiable {
  case covers, compact, list, table

  var id: String { rawValue }
  var title: String { rawValue.capitalized }
  var systemImage: String {
    switch self {
    case .covers: "square.grid.2x2"
    case .compact: "square.grid.3x3"
    case .list: "list.bullet"
    case .table: "tablecells"
    }
  }
}
