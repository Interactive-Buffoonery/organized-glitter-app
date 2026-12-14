import Foundation

enum ProjectCSVSource: String, Sendable {
  case organizedGlitter, diamondArtClub

  var label: String {
    switch self {
    case .organizedGlitter: "Organized Glitter CSV"
    case .diamondArtClub: "Diamond Art Club CSV"
    }
  }
}

struct ProjectCSVImport: Sendable {
  struct Issue: Equatable, Sendable {
    let row: Int
    let message: String
  }

  let source: ProjectCSVSource
  let projects: [ProjectCSVRow]
  let skipped: Int
  let warnings: [Issue]

  nonisolated static func parse(_ text: String, source: ProjectCSVSource) throws -> Self {
    let rows = try LibraryCSV.rows(in: text)
    guard let header = rows.first else { throw LibraryCSVError.missingColumns }
    let headers = header.cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    let titleAliases = ["title", "name", "project name", "project title", "project_name", "project_title"]
    let required = source == .organizedGlitter
      ? headers.contains(where: titleAliases.contains)
      : headers.contains("products") && headers.contains("date")
    guard required else { throw LibraryCSVError.missingColumns }

    var projects: [ProjectCSVRow] = []
    var warnings: [Issue] = []
    var skipped = 0
    for (row, values) in rows.dropFirst() {
      func value(_ aliases: String...) -> String { field(aliases, restore: true) }
      func field(_ aliases: [String], restore: Bool) -> String {
        for alias in aliases {
          if let column = headers.firstIndex(of: alias), values.indices.contains(column) {
            let raw = values[column]
            let text = restore ? LibraryCSV.restoreText(raw) : raw
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
          }
        }
        return ""
      }
      func warn(_ message: String) { warnings.append(Issue(row: row, message: message)) }
      func date(_ label: String, _ aliases: String...) -> String? {
        let raw = field(aliases, restore: false)
        guard !raw.isEmpty else { return nil }
        if source == .organizedGlitter {
          guard let parsed = LibraryCSVDate.projectDay(raw) else {
            warn("Invalid \(label) “\(raw)”. Date omitted.")
            return nil
          }
          if parsed.correctedYear { warn("Corrected \(label) “\(raw)” to \(parsed.day).") }
          return parsed.day
        }
        let parsed = LibraryCSVDate.imported(raw)
        if parsed == nil { warn("Invalid \(label) omitted.") }
        return parsed
      }

      guard values.count <= headers.count else {
        skipped += 1
        warn("Extra columns. Row skipped.")
        continue
      }

      switch source {
      case .diamondArtClub:
        let raw = field(["products"], restore: false)
        let titles = raw.replacingOccurrences(of: #",(?!\s)"#, with: "\u{0}", options: .regularExpression)
          .components(separatedBy: "\u{0}")
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
        let valid = titles.filter { $0.utf16.count > 1 }
        if valid.count < titles.count { warn("Invalid product title omitted.") }
        guard !valid.isEmpty else {
          skipped += 1
          continue
        }
        guard projects.count + valid.count <= LibraryCSV.projectLimit else { throw LibraryCSVError.tooManyRows }
        let purchased = date("order date", "date")
        for title in valid {
          projects.append(ProjectCSVRow(
            row: row, title: title, company: "Diamond Art Club",
            status: .purchased, datePurchased: purchased))
        }
      case .organizedGlitter:
        let title = field(titleAliases, restore: true)
        guard !title.isEmpty else {
          skipped += 1
          warn("Project has no title. Row skipped.")
          continue
        }
        let storedTitle = shortenedTitle(title)
        var project = ProjectCSVRow(row: row, title: storedTitle)
        if storedTitle != title {
          project.originalTitle = title
          warn("Title shortened to the 200 character limit.")
        }
        let company = value("company", "manufacturer", "brand")
        let artist = value("artist", "creator", "designer")
        project.company = company.lowercased() == "other" ? "" : company
        project.artist = ["other", "unknown"].contains(artist.lowercased()) ? "" : artist

        let status = value("status", "state", "project status", "project_status").lowercased()
        if let canonical = DiamondStatus(rawValue: status) ?? statusAliases[status] {
          project.status = canonical
        } else if !status.isEmpty { warn("Unknown status set to Wishlist.") }

        let kit = value("type of kit", "kit category", "category", "kit_category").lowercased()
        if miniKits.contains(kit) { project.kit = "mini" }
        else if !kit.isEmpty && !fullKits.contains(kit) { warn("Unknown kit type set to Full.") }

        let shape = value("drill shape", "shape", "drill_shape").lowercased()
        switch shape {
        case "r", "round": project.drillShape = "round"
        case "s", "square": project.drillShape = "square"
        case "": break
        default: warn("Unknown drill shape omitted.")
        }

        let width = value("width")
        let height = value("height", "length")
        if width.isEmpty && height.isEmpty {
          let dimensions = value("dimensions")
          let parts = dimensions.lowercased().replacingOccurrences(of: "×", with: "x")
            .components(separatedBy: "x")
          if parts.count == 2 {
            let inches = parts[1].range(of: inchSuffix, options: .regularExpression) != nil
            project.width = dimension(parts[0], inches: inches)
            project.height = dimension(parts[1], inches: parts[0].range(of: inchSuffix, options: .regularExpression) != nil)
          }
          if !dimensions.isEmpty && (project.width == nil || project.height == nil) {
            project.width = nil
            project.height = nil
            warn("Invalid dimensions omitted.")
          }
        } else {
          project.width = dimension(width)
          project.height = dimension(height)
          if !width.isEmpty && project.width == nil { warn("Invalid width omitted.") }
          if !height.isEmpty && project.height == nil { warn("Invalid height omitted.") }
        }
        let total = value("total diamonds", "diamond count", "diamonds", "count", "total_diamonds")
        let colors = value("# of colors", "number of colors", "color count", "colors", "color_count")
        project.totalDiamonds = count(total, maximum: 2_000_000)
        project.colorCount = count(colors, maximum: 1_000)
        if !total.isEmpty && project.totalDiamonds == nil { warn("Invalid diamond count omitted.") }
        if !colors.isEmpty && project.colorCount == nil { warn("Invalid color count omitted.") }

        let sourceURL = value("source url", "project url", "source_url", "project_url", "url", "source", "link")
        if let url = DiamondProjectDraft.normalizedSourceURL(sourceURL), url.utf16.count <= 500 {
          project.sourceURL = url
        } else { warn("Invalid source URL omitted.") }
        project.datePurchased = date("purchase date", "date purchased", "date_purchased", "purchase date", "purchased")
        project.dateReceived = date("received date", "date received", "date_received", "received date", "received")
        project.dateStarted = date("start date", "date started", "date_started", "start date", "started")
        project.dateCompleted = date("completion date", "date completed", "date_completed", "completion date", "completed")
        let notes = value("notes", "general notes", "general_notes", "description")
        project.notes = notes.plainTextFromHTML
        project.tags = value("tags", "tag", "labels").split(separator: ";").map {
          $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        if !value("canvas type", "canvas", "canvas_type").isEmpty
          || !value("drill type", "drilltype", "drill_type").isEmpty {
          warn("Canvas Type and Drill Type are legacy columns and were omitted.")
        }
        projects.append(project)
      }
      guard projects.count <= LibraryCSV.projectLimit else { throw LibraryCSVError.tooManyRows }
    }
    return Self(source: source, projects: projects, skipped: skipped, warnings: warnings)
  }

  private static let statusAliases: [String: DiamondStatus] = [
    "wish list": .wishlist, "kitted up": .kitted, "kitted up, not started": .kitted,
    "ready to start": .kitted, "in progress": .progress, "in_progress": .progress,
    "on hold": .onhold, "on_hold": .onhold, "paused": .onhold, "waiting": .onhold,
    "suspended": .onhold, "done": .completed, "finished": .completed, "complete": .completed,
    "bought": .purchased, "owned": .stash,
  ]
  private static let miniKits: Set<String> = ["mini", "mini kit", "mini_kit", "partial", "small", "tiny"]
  private static let fullKits: Set<String> = [
    "full", "full drill", "full-drill", "full sized", "full sized kit", "full_sized_kit",
    "full coverage", "full size", "large", "big",
  ]
  private static let inchSuffix = #"\s*(?:inches|inch|in\.?|"|”|″)\s*$"#

  private static func dimension(_ raw: String, inches: Bool = false) -> Double? {
    let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    let hasInches = text.range(of: inchSuffix, options: .regularExpression) != nil
    let cmSuffix = #"\s*cm$"#
    let hasCentimeters = text.range(of: cmSuffix, options: .regularExpression) != nil
    let numeric = text.replacingOccurrences(of: inchSuffix, with: "", options: .regularExpression)
      .replacingOccurrences(of: cmSuffix, with: "", options: .regularExpression)
    guard numeric.range(of: #"^\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
      let value = Double(numeric) else { return nil }
    let centimeters = (hasInches || (inches && !hasCentimeters)) ? (value * 2.54 * 100).rounded() / 100 : value
    return centimeters.isFinite && centimeters >= 0 && centimeters <= 1_000 ? centimeters : nil
  }

  private static func shortenedTitle(_ title: String) -> String {
    guard title.utf16.count > 200 else { return title }
    var length = 0
    var prefix = ""
    var hardPrefix = ""
    var wordBoundary: String?
    for character in title {
      if character == " ", length > 140, length < 200 { wordBoundary = prefix }
      length += character.utf16.count
      guard length <= 200 else { break }
      prefix.append(character)
      if length <= 197 { hardPrefix = prefix }
    }
    return wordBoundary?.trimmingCharacters(in: .whitespaces) ?? hardPrefix + "..."
  }

  private static func count(_ raw: String, maximum: Int) -> Int? {
    let digits = raw.filter { $0 != "," && !$0.isWhitespace }
    guard let count = Int(digits), (0...maximum).contains(count) else { return nil }
    return count
  }
}

struct ProjectCSVRow: Sendable {
  let row: Int
  let title: String
  var originalTitle: String?
  var company = ""
  var artist = ""
  var status = DiamondStatus.wishlist
  var kit = "full"
  var drillShape = ""
  var width: Double?
  var height: Double?
  var totalDiamonds: Int?
  var colorCount: Int?
  var sourceURL = ""
  var datePurchased: String?
  var dateReceived: String?
  var dateStarted: String?
  var dateCompleted: String?
  var notes = ""
  var tags: [String] = []

  func createBody(userID: String, companyID: String?, artistID: String?) -> [String: LocalJSONValue] {
    var body: [String: LocalJSONValue] = [
      "user": .string(userID), "title": .string(title), "status": .string(status.rawValue),
      "kit_category": .string(kit), "drill_shape": .string(drillShape),
      "general_notes": .string(notes), "source_url": .string(sourceURL),
    ]
    for (field, value) in [
      ("company", companyID), ("artist", artistID),
      ("date_purchased", datePurchased), ("date_received", dateReceived),
      ("date_started", dateStarted), ("date_completed", dateCompleted),
    ] {
      if let value { body[field] = .string(value) }
    }
    for (field, value) in [
      ("width", width), ("height", height),
      ("total_diamonds", totalDiamonds.map(Double.init)), ("color_count", colorCount.map(Double.init)),
    ] {
      if let value { body[field] = .number(value) }
    }
    return body
  }
}

struct ProjectCSVImportResult: Sendable {
  let skippedRows: Int
  var imported = 0
  var duplicates = 0
  var failed = 0
  var unchecked = 0
  var issues: [ProjectCSVImport.Issue]
}

struct ProjectCSVDuplicates {
  private struct Key: Hashable {
    let title: String
    let company: String
    var day = ""

    init(title: String, company: String?, day: String? = nil) {
      self.title = ProjectCSVDuplicates.normalized(title)
      self.company = ProjectCSVDuplicates.normalized(company ?? "")
      self.day = day ?? ""
    }
  }

  private enum Detail {
    case length(Double)
    case text(String)

    func agrees(with other: Self) -> Bool {
      switch (self, other) {
      case let (.length(a), .length(b)): (abs(a - b) * 100).rounded() <= 10
      case let (.text(a), .text(b)): a == b
      default: false
      }
    }
  }

  private let source: ProjectCSVSource
  private let projects: [DiamondProjectRecord]

  init(source: ProjectCSVSource, projects: [DiamondProjectRecord]) {
    self.source = source
    self.projects = projects
  }

  func matchingIndices(in rows: [ProjectCSVRow]) -> Set<Int> {
    if source == .diamondArtClub {
      var seen = Set(projects.map {
        Key(title: $0.title, company: $0.expand?.company?.name, day: $0.datePurchased.flatMap(LibraryCSVDate.imported))
      })
      return Set(rows.indices.filter {
        let row = rows[$0]
        return !seen.insert(Key(title: row.title, company: row.company, day: row.datePurchased)).inserted
      })
    }

    var library: [Key: [[Detail?]]] = [:]
    for project in projects {
      let key = Key(title: project.title, company: project.expand?.company?.name)
      library[key, default: []].append(Self.details(
        project.width, project.height, project.drillShape, project.sourceURL, project.datePurchased))
    }
    let details = rows.map { Self.details($0.width, $0.height, $0.drillShape, $0.sourceURL, $0.datePurchased) }
    let known = details.map { $0.compactMap { $0 }.count }
    let order = rows.indices.sorted { known[$0] == known[$1] ? $0 < $1 : known[$0] > known[$1] }
    var matches: Set<Int> = []
    for index in order {
      let row = rows[index]
      for title in [row.originalTitle, row.title].compactMap({ $0 }) {
        let key = Key(title: title, company: row.company)
        var bestIndex: Int?
        var bestScore = -1
        for (candidate, kit) in (library[key] ?? []).enumerated() {
          let score = Self.agreement(details[index], kit)
          if score > bestScore {
            bestIndex = candidate
            bestScore = score
            if score == known[index] { break }
          }
        }
        if let bestIndex {
          library[key]?.remove(at: bestIndex)
          matches.insert(index)
          break
        }
      }
    }
    return matches
  }

  static func normalized(_ name: String) -> String {
    name.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace)
      .joined(separator: " ").lowercased()
  }

  private static func details(
    _ width: Double?, _ height: Double?, _ shape: String?, _ url: String?, _ purchased: String?
  ) -> [Detail?] {
    func length(_ value: Double?) -> Detail? {
      guard let value, value > 0 else { return nil }
      return .length(value)
    }
    func text(_ value: String?) -> Detail? {
      guard let value, !value.isEmpty else { return nil }
      return .text(value)
    }
    return [length(width), length(height), text(normalized(shape ?? "")), text(canonicalURL(url)),
            text(purchased.map { String($0.prefix(10)) })]
  }

  private static func agreement(_ row: [Detail?], _ kit: [Detail?]) -> Int {
    var shared = 0
    for (a, b) in zip(row, kit) {
      guard let a, let b else { continue }
      guard a.agrees(with: b) else { return -1 }
      shared += 1
    }
    return shared
  }

  private static func canonicalURL(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    guard var parts = URLComponents(string: value), let host = parts.host else { return value }
    parts.scheme = parts.scheme?.lowercased()
    parts.host = host.lowercased()
    if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
      parts.port = nil
    }
    parts.user = nil
    parts.password = nil
    if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
    else if parts.percentEncodedPath.count > 1 && parts.percentEncodedPath.hasSuffix("/") {
      parts.percentEncodedPath.removeLast()
    }
    return parts.string ?? value
  }
}
