import Foundation

enum LibraryCSVExport: String, CaseIterable, Identifiable, Sendable {
  case diamondProjects = "diamond-projects"
  case coloringBooks = "coloring-books"
  case coloringPages = "coloring-pages"

  var id: Self { self }

  var label: String {
    switch self {
    case .diamondProjects: "Diamond projects CSV"
    case .coloringBooks: "Coloring books CSV"
    case .coloringPages: "Coloring pages CSV"
    }
  }

  func filename(on date: Date, timeZone: TimeZone) -> String {
    "\(rawValue)-\(DetailDateOnly.string(from: date, timeZone: timeZone)).csv"
  }

  nonisolated static func diamondProjects(_ projects: [DiamondProjectRecord]) throws -> Data {
    let headers = [
      "Title", "Status", "Company", "Artist", "Width", "Height", "Drill Shape", "Canvas Type",
      "Drill Type", "Total Diamonds", "# of Colors", "Type of Kit", "Source URL", "Date Purchased",
      "Date Received", "Date Started", "Date Completed", "General Notes", "Tags",
    ]
    let rows = projects.map { project -> [String] in
      [
        project.title, project.status.isEmpty ? "wishlist" : project.status,
        project.expand?.company?.name ?? "", project.expand?.artist?.name ?? "",
        number(project.width), number(project.height), project.drillShape ?? "", "", "",
        number(project.totalDiamonds), number(project.colorCount), project.kitCategory,
        project.sourceURL ?? "", dateOnly(project.datePurchased), dateOnly(project.dateReceived),
        dateOnly(project.dateStarted), dateOnly(project.dateCompleted), project.generalNotes ?? "",
        (project.expand?.projectTags ?? []).compactMap(\.expand?.tag?.name).joined(separator: "; "),
      ]
    }
    return try document(headers, rows)
  }

  nonisolated static func coloringBooks(_ books: [ColoringBookRecord]) throws -> Data {
    let headers = [
      "Title", "Publisher", "Illustrator", "Series", "Theme", "ISBN", "Total Pages", "Status",
      "Date Purchased", "Date Started", "Date Completed", "Tags",
    ]
    let rows = books.map { book -> [String] in
      [
        book.title, book.expand?.publisher?.name ?? "", book.expand?.illustrator?.name ?? "",
        book.series ?? "", book.theme ?? "", book.isbn ?? "", String(book.totalPages), book.status,
        dateOnly(book.datePurchased), dateOnly(book.dateStarted), dateOnly(book.dateCompleted),
        (book.expand?.bookTags ?? []).compactMap(\.expand?.tag?.name).joined(separator: "; "),
      ]
    }
    return try document(headers, rows)
  }

  nonisolated static func coloringPages(
    _ pages: [ColoringPageRecord], books: [ColoringBookRecord], notePageIDs: [String], timeZone: TimeZone
  ) throws -> Data {
    let headers = [
      "Book Title", "Publisher", "Illustrator", "Page Number", "Status", "Mediums",
      "Revealed Subject", "Revealed At", "Started At", "Completed At", "Photo Count", "Progress Note Count",
    ]
    let pagesByBook = Dictionary(grouping: pages, by: \.book)
    var noteCounts: [String: Int] = [:]
    for pageID in notePageIDs { noteCounts[pageID, default: 0] += 1 }
    let rows = books.flatMap { book in
      (pagesByBook[book.id] ?? []).map { page -> [String] in
        let mediums = page.expand?.mediums ?? []
        let mediumNames = (page.mediumIDs ?? mediums.map(\.id)).filter { !$0.isEmpty }.map { id in
          mediums.first(where: { $0.id == id })?.name ?? id
        }
        return [
          book.title, book.expand?.publisher?.name ?? "", book.expand?.illustrator?.name ?? "",
          String(page.pageNumber), page.status, mediumNames.joined(separator: "; "),
          page.revealedSubject ?? "", LibraryCSVDate.exported(page.revealedAt, timeZone: timeZone),
          dateOnly(page.startedAt), dateOnly(page.completedAt), String(page.photos.count),
          String(noteCounts[page.id, default: 0]),
        ]
      }
    }
    return try document(headers, rows)
  }

  private static func dateOnly(_ value: String?) -> String {
    let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.range(of: #"^\d{4}-\d{2}-\d{2}(?:$|[T\s])"#, options: .regularExpression) != nil,
      DetailDateOnly.date(trimmed, timeZone: TimeZone(secondsFromGMT: 0)!) != nil {
      return String(trimmed.prefix(10))
    }
    return trimmed
  }

  private static func number(_ value: Double?) -> String {
    guard let value, value.isFinite, value != 0 else { return "" }
    if let integer = Int(exactly: value) { return String(integer) }
    return String(value)
  }

  private static func document(_ headers: [String], _ rows: [[String]]) throws -> Data {
    guard !rows.isEmpty else { throw LibraryCSVError.noRecords }
    return LibraryCSV.encode(headers: headers, rows: rows)
  }
}
