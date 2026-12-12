import Foundation

enum BulkPhotoTargetKind: String, CaseIterable, Sendable {
  case project
  case book = "coloring-book"
  case page = "coloring-page"

  static func parse(_ ref: String) -> (kind: Self, id: String)? {
    let parts = ref.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let kind = Self(rawValue: String(parts[0])),
      !parts[1].isEmpty, parts[1].rangeOfCharacter(from: .newlines) == nil
    else { return nil }
    return (kind, String(parts[1]))
  }

  func targetType(progress: Bool = false) -> BulkPhotoTargetType {
    switch self {
    case .project: progress ? .projectNote : .projectCover
    case .book: .bookCover
    case .page: progress ? .pageNote : .pagePhoto
    }
  }
}

enum BulkPhotoTargetType: String, CaseIterable, Identifiable, Sendable {
  case projectCover = "project-cover"
  case projectNote = "project-progress-note"
  case bookCover = "coloring-book-cover"
  case pagePhoto = "coloring-page-photo"
  case pageNote = "coloring-page-progress-note"

  var id: Self { self }

  var kind: BulkPhotoTargetKind {
    switch self {
    case .projectCover, .projectNote: .project
    case .bookCover: .book
    case .pagePhoto, .pageNote: .page
    }
  }

  var title: String {
    switch self {
    case .projectCover: "Diamond project cover"
    case .projectNote: "Diamond project progress note"
    case .bookCover: "Coloring book cover"
    case .pagePhoto: "Coloring page gallery"
    case .pageNote: "Coloring page progress note"
    }
  }

  var isCover: Bool { self == .projectCover || self == .bookCover }
  var isNote: Bool { self == .projectNote || self == .pageNote }
}

struct BulkPhotoTarget: Sendable {
  let kind: BulkPhotoTargetKind
  let id: String
  let title: String
  var bookID: String? = nil
  var pageNumber: Int? = nil
  var hasCover = false

  var label: String {
    if let pageNumber { "\(title), page \(pageNumber)" }
    else { title }
  }

  static func ownedTargets(_ items: [LibraryItem], userID: String, books: [String: String]) -> [Self] {
    items.compactMap { item in
      guard item.belongs(to: item.section, userID: userID, bookTitles: books) else { return nil }
      switch item {
      case .diamond(let project):
        return Self(kind: .project, id: project.id, title: project.title,
          hasCover: !(project.image ?? "").isEmpty)
      case .book(let book):
        return Self(kind: .book, id: book.id, title: book.title,
          hasCover: !(book.coverImage ?? "").isEmpty)
      case .page(let page):
        guard let title = books[page.book] else { return nil }
        return Self(kind: .page, id: page.id, title: title, bookID: page.book, pageNumber: page.pageNumber)
      }
    }
  }
}

struct BulkPhotoReviewRow: Identifiable, Sendable {
  enum Outcome: Equatable, Sendable {
    case pending
    case imported
    case skipped(String)
    case failed(String)
    case unconfirmed
  }

  let source: BulkPhotoSource
  var type: BulkPhotoTargetType?
  var targetID: String?
  var included: Bool
  var approvedCover: String?
  var overwrite: Bool { approvedCover != nil }
  var reason: String
  let date: String
  let note: String
  var outcome: Outcome = .pending

  var id: Int { source.id }
  var canImport: Bool {
    guard included, source.inputIssue == nil, type != nil, targetID != nil else { return false }
    switch outcome {
    case .pending, .failed: return true
    case .imported, .skipped, .unconfirmed: return false
    }
  }
}

struct BulkPhotoMatcher: Sendable {
  let targets: [BulkPhotoTarget]
  private let byID: [String: [BulkPhotoTarget]]
  private let byTitle: [String: [BulkPhotoTarget]]
  private let byPageNumber: [Int: [BulkPhotoTarget]]
  private let projectTokens: [(BulkPhotoTarget, [String])]

  init(targets: [BulkPhotoTarget]) {
    self.targets = targets
    let parents = targets.filter { $0.kind != .page }
    byID = Dictionary(grouping: targets) { $0.id.lowercased() }
    byTitle = Dictionary(grouping: parents) { Self.compact($0.title) }
    byPageNumber = Dictionary(grouping: targets.filter { $0.pageNumber != nil }) { $0.pageNumber ?? 0 }
    projectTokens = parents.filter { $0.kind == .project }.map {
      ($0, Self.words($0.title).filter { $0.count > 2 }.map(String.init))
    }
  }

  func rows(for input: BulkPhotoInput) throws -> [BulkPhotoReviewRow] {
    let basenames = input.sources.reduce(into: [String: Int]()) {
      $0[BulkPhotoManifestEntry.basename($1.path), default: 0] += 1
    }
    return try input.sources.map { source in
      try Task.checkCancellation()
      let path = BulkPhotoManifestEntry.normalizePath(source.path)
      let name = BulkPhotoManifestEntry.basename(path)
      let manifest = input.manifests[path] ?? (basenames[name] == 1 ? input.manifests[name] : nil)
      return row(for: source, manifest: manifest)
    }
  }

  func row(for source: BulkPhotoSource, manifest: BulkPhotoManifestEntry?) -> BulkPhotoReviewRow {
    let match = manifest.flatMap(explicitMatch) ?? inferredMatch(source.path)
    let hasCover = match.type?.isCover == true && match.target?.hasCover == true
    let reason = hasCover ? "This record already has a cover." : match.reason
    let date = manifest?.date.flatMap { $0.isEmpty ? nil : $0 } ?? DetailDateOnly.string(from: source.modified)
    let note = manifest?.note.flatMap { $0.isEmpty ? nil : $0 } ?? "Imported photo"
    return BulkPhotoReviewRow(source: source, type: match.type, targetID: match.target?.id,
      included: match.confirmed && !hasCover && source.inputIssue == nil,
      reason: reason, date: date, note: note)
  }

  private struct Match {
    var target: BulkPhotoTarget?
    var type: BulkPhotoTargetType?
    var confirmed = false
    let reason: String
  }

  private func explicitMatch(_ entry: BulkPhotoManifestEntry) -> Match? {
    let target: BulkPhotoTarget
    let reason: String
    if let ref = entry.targetRef.flatMap(BulkPhotoTargetKind.parse) {
      guard let found = byID[ref.id.lowercased()]?.first(where: { $0.kind == ref.kind && $0.id == ref.id }) else {
        return Match(type: entry.targetType ?? ref.kind.targetType(), reason: "Manifest target was not found.")
      }
      target = found
      reason = "Manifest target reference"
    } else if let title = entry.title, !title.isEmpty {
      let projects = (byTitle[Self.compact(title)] ?? []).filter { $0.kind == .project }
      guard projects.count <= 1 else {
        return Match(type: entry.targetType ?? .projectCover, reason: "Manifest project title is ambiguous.")
      }
      guard let project = projects.first else {
        return Match(type: entry.targetType ?? .projectCover, reason: "Manifest project title was not found.")
      }
      target = project
      reason = "Manifest project title"
    } else {
      return nil
    }
    let type = entry.targetType ?? target.kind.targetType()
    guard type.kind == target.kind else {
      return Match(type: type, reason: "Manifest target type does not match the record.")
    }
    return Match(target: target, type: type, confirmed: true, reason: reason)
  }

  private func inferredMatch(_ path: String) -> Match {
    let normalizedPath = BulkPhotoManifestEntry.normalizePath(path)
    let segments = normalizedPath.split(separator: "/").map {
      String($0).replacingOccurrences(of: #"\.[a-z0-9]+$"#, with: "", options: .regularExpression)
    }
    let progress = segments.flatMap(Self.words).contains { ["progress", "wip", "note", "notes"].contains($0) }
    let candidates = Set(Self.words(normalizedPath)).flatMap { byID[String($0)] ?? [] }
    for kind in BulkPhotoTargetKind.allCases {
      if let record = candidates.filter({ $0.kind == kind }).min(by: { $0.id < $1.id }) {
        return Match(target: record, type: kind.targetType(progress: progress), confirmed: true,
          reason: "Filename or folder contains the record ID")
      }
    }

    let titled = Set(segments.map(Self.compact)).flatMap { byTitle[$0] ?? [] }
    if titled.count > 1 { return Match(reason: "Folder title is ambiguous. Choose a record.") }
    let book = titled.first(where: { $0.kind == .book })
    if let number = Self.pageNumber(normalizedPath),
      let page = byPageNumber[number]?.first(where: { book == nil || $0.bookID == book?.id }) {
      return Match(target: page, type: BulkPhotoTargetKind.page.targetType(progress: progress), confirmed: book != nil,
        reason: book == nil ? "Suggested by page number" : "Book folder and page number match")
    }
    if let parent = titled.first {
      return Match(target: parent, type: parent.kind.targetType(progress: progress),
        confirmed: true, reason: "Folder or filename exactly matches the title")
    }

    let compactPath = Self.compact(path)
    if let (project, _) = projectTokens.first(where: { pair in
      pair.1.contains { compactPath.contains($0) }
    }) {
      return Match(target: project, type: BulkPhotoTargetKind.project.targetType(progress: progress),
        reason: "Suggested by a filename token")
    }
    return Match(reason: "No matching record found.")
  }

  private static func words(_ text: String) -> [Substring] {
    text.lowercased().split { character in
      guard let ascii = character.asciiValue else { return true }
      return !(97...122).contains(ascii) && !(48...57).contains(ascii)
    }
  }

  private static func compact(_ text: String) -> String { words(text).joined() }

  private static func pageNumber(_ path: String) -> Int? {
    for pattern in [#"(?:page|p)[\s_-]*(\d{1,4})"#, #"(?:^|/)(\d{1,4})(?:[/._-]|$)"#] {
      let regex = try? NSRegularExpression(pattern: pattern)
      if let match = regex?.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
        let range = Range(match.range(at: 1), in: path) {
        return Int(path[range])
      }
    }
    return nil
  }
}
