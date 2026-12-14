import Foundation

/// A calendar month in the date-only fields shared by both crafts.
struct StatsMonth: Hashable, Sendable {
  let year: Int
  let month: Int

  var start: String { String(format: "%04d-%02d-01", year, month) }
  var end: String {
    month == 12 ? String(format: "%04d-01-01", year + 1) : String(format: "%04d-%02d-01", year, month + 1)
  }

  static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = .autoupdatingCurrent
    return calendar
  }

  var name: String { Self.calendar.standaloneMonthSymbols[month - 1] }
  var title: String { "\(name) \(year)" }

  func filter(for field: PocketBaseFilter.Field) -> String {
    PocketBaseFilter.all([
      PocketBaseFilter.greaterThanOrEqual(field, start),
      PocketBaseFilter.lessThan(field, end),
    ])
  }

  func finishes(projects: [DiamondProjectRecord], pages: [ColoringPageRecord]) -> [StatsFinish] {
    let paintings = projects.compactMap { project in
      StatsFinish(item: .diamond(project), start: project.dateStarted, end: project.dateCompleted, in: self)
    }
    let coloring = pages.compactMap { page -> StatsFinish? in
      guard page.status == PageStatus.completed.rawValue else { return nil }
      return StatsFinish(item: .page(page), start: page.startedAt, end: page.completedAt, in: self)
    }
    return (paintings + coloring).sorted {
      if $0.day != $1.day { return $0.day > $1.day }
      let order = $0.item.title.localizedStandardCompare($1.item.title)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
  }
}

struct StatsFinish: Identifiable, Sendable {
  let item: LibraryItem
  let day: String
  let duration: Int?

  var id: String { item.id }

  init?(item: LibraryItem, start: String?, end: String?, in month: StatsMonth) {
    guard let end, end >= month.start, end < month.end,
      let completed = DetailDateOnly.date(end, timeZone: .gmt) else { return nil }
    self.item = item
    day = String(end.prefix(10))
    if let start, let started = DetailDateOnly.date(start, timeZone: .gmt), started <= completed {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .gmt
      duration = calendar.dateComponents([.day], from: started, to: completed).day
    } else {
      duration = nil
    }
  }

  var detail: String {
    switch item {
    case .diamond: LibraryItemMetadata(item: item).specifications
    case .page(let page):
      [page.expand?.book?.title, page.expand?.mediums?.map(\.name).joined(separator: ", ")]
        .compactMap { $0?.nonEmpty }.joined(separator: " · ")
    case .book: ""
    }
  }
}
