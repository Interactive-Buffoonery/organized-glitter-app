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
        var project = ProjectCSVRow(row: row, title: title)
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
            project.height = dimension(parts[1])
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
  private static let inchSuffix = #"\s*(?:inches|inch|in|")\s*$"#

  private static func dimension(_ raw: String, inches: Bool = false) -> Double? {
    let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    let hasInches = text.range(of: inchSuffix, options: .regularExpression) != nil
    let cmSuffix = #"\s*cm$"#
    let hasCentimeters = text.range(of: cmSuffix, options: .regularExpression) != nil
    let numeric = text.replacingOccurrences(of: inchSuffix, with: "", options: .regularExpression)
      .replacingOccurrences(of: cmSuffix, with: "", options: .regularExpression)
    guard numeric.range(of: #"^\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
      let value = Double(numeric) else { return nil }
    let centimeters = (hasInches || (inches && !hasCentimeters)) ? value * 2.54 : value
    return centimeters.isFinite && centimeters >= 0 && centimeters <= 1_000 ? centimeters : nil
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

  private let source: ProjectCSVSource
  private var existing: [Key: [DiamondProjectRecord]]
  private var seenDAC: Set<Key> = []

  init(source: ProjectCSVSource, projects: [DiamondProjectRecord]) {
    self.source = source
    existing = Dictionary(grouping: projects) { project in
      Key(title: project.title, company: project.expand?.company?.name,
          day: source == .diamondArtClub ? Self.purchaseDay(project.datePurchased) : nil)
    }
  }

  mutating func contains(_ row: ProjectCSVRow) -> Bool {
    let key = Key(title: row.title, company: row.company, day: source == .diamondArtClub ? row.datePurchased : nil)
    if source == .diamondArtClub {
      return !seenDAC.insert(key).inserted || existing[key] != nil
    }
    guard let match = existing[key]?.firstIndex(where: { Self.matches(row, $0) }) else { return false }
    existing[key]?.remove(at: match)
    return true
  }

  static func normalized(_ name: String) -> String {
    name.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace)
      .joined(separator: " ").lowercased()
  }

  private static func matches(_ row: ProjectCSVRow, _ project: DiamondProjectRecord) -> Bool {
    compatible(row.width, project.width) && compatible(row.height, project.height)
      && compatible(row.drillShape, project.drillShape)
      && compatible(canonicalURL(row.sourceURL), canonicalURL(project.sourceURL))
      && compatible(row.datePurchased, purchaseDay(project.datePurchased))
  }

  private static func purchaseDay(_ value: String?) -> String? {
    value.flatMap(LibraryCSVDate.imported)
  }

  private static func canonicalURL(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    guard var components = URLComponents(string: value) else { return value }
    components.scheme = components.scheme?.lowercased()
    components.host = components.host?.lowercased()
    let url = components.string ?? value
    return url.hasSuffix("/") ? String(url.dropLast()) : url
  }

  private static func compatible(_ lhs: String?, _ rhs: String?) -> Bool {
    guard let lhs, !lhs.isEmpty, let rhs, !rhs.isEmpty else { return true }
    return lhs == rhs
  }

  private static func compatible(_ lhs: Double?, _ rhs: Double?) -> Bool {
    guard let lhs, lhs > 0, let rhs, rhs > 0 else { return true }
    return abs(lhs - rhs) <= 0.1
  }
}
