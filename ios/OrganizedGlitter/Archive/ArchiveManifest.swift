import CryptoKit
import Foundation

typealias ArchiveObject = [String: ArchiveValue]

indirect enum ArchiveValue: Codable, Sendable, Equatable {
  case string(String), number(Double), bool(Bool), array([Self]), object(ArchiveObject), null

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if let object = try? value.decode(ArchiveObject.self) { self = .object(object) }
    else if let array = try? value.decode([Self].self) { self = .array(array) }
    else if let string = try? value.decode(String.self) { self = .string(string) }
    else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
    else if let number = try? value.decode(Double.self) { self = .number(number) }
    else if value.decodeNil() { self = .null }
    else { throw ArchiveError.invalidManifest }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .string(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .bool(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    case .null: try container.encodeNil()
    }
  }

  var string: String? { if case .string(let value) = self { value } else { nil } }
  var number: Double? { if case .number(let value) = self { value } else { nil } }
  var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
  var array: [Self]? { if case .array(let value) = self { value } else { nil } }
  var object: ArchiveObject? { if case .object(let value) = self { value } else { nil } }
  var int: Int? { number.flatMap(Int.init(exactly:)) }

  // JavaScript sorts object keys by UTF-16 and uses ECMAScript number formatting.
  var canonical: String {
    switch self {
    case .object(let value):
      return "{" + value.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.map {
        Self.quote($0) + ":" + value[$0, default: .null].canonical
      }.joined(separator: ",") + "}"
    case .array(let value): return "[" + value.map(\.canonical).joined(separator: ",") + "]"
    case .string(let value): return Self.quote(value)
    case .bool(let value): return value ? "true" : "false"
    case .null: return "null"
    case .number(let value):
      if value == 0 { return "0" }
      let raw = String(value).split(separator: "e")
      guard raw.count == 2, let exponent = Int(raw[1]) else {
        return raw[0].hasSuffix(".0") ? String(raw[0].dropLast(2)) : String(raw[0])
      }
      let negative = value < 0 ? "-" : ""
      let unsigned = raw[0].dropFirst(negative.count)
      let mantissa = unsigned.hasSuffix(".0") ? unsigned.dropLast(2) : unsigned
      let digits = mantissa.filter { $0 != "." }
      if exponent >= 0, exponent < 21 {
        let point = exponent + 1
        if point >= digits.count {
          return negative + digits + String(repeating: "0", count: point - digits.count)
        }
        return negative + digits.prefix(point) + "." + digits.dropFirst(point)
      }
      if exponent < 0, exponent >= -6 {
        return negative + "0." + String(repeating: "0", count: -1 - exponent) + digits
      }
      return negative + mantissa + "e" + (exponent >= 0 ? "+" : "") + String(exponent)
    }
  }

  private static func quote(_ value: String) -> String {
    var result = "\""
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 8: result += "\\b"
      case 9: result += "\\t"
      case 10: result += "\\n"
      case 12: result += "\\f"
      case 13: result += "\\r"
      case 0...31: result += String(format: "\\u%04x", scalar.value)
      case 34: result += "\\\""
      case 92: result += "\\\\"
      default: result.unicodeScalars.append(scalar)
      }
    }
    return result + "\""
  }
}

extension ArchiveObject {
  func text(_ key: String) -> String { self[key]?.string ?? "" }
  func list(_ key: String) -> [ArchiveValue] { self[key]?.array ?? [] }
  func strings(_ key: String) -> [String] { list(key).compactMap(\.string) }
  func objects(_ key: String) -> [ArchiveObject] { list(key).compactMap(\.object) }
  func subset(_ keys: String) -> Self { subset(keys.split(separator: " ").map(String.init)) }
  func subset(_ keys: [String]) -> Self {
    Dictionary(uniqueKeysWithValues: keys.compactMap { key in self[key].map { (key, $0) } })
  }

  func without(_ key: String) -> Self {
    var copy = self
    copy.removeValue(forKey: key)
    return copy
  }

  var canonical: String { ArchiveValue.object(self).canonical }
  var digest: String { SHA256.hash(data: Data(canonical.utf8)).archiveHex }
}

enum ArchiveRole: String, CaseIterable, Sendable {
  case projectCover = "project-cover"
  case projectAlbum = "project-album-photo"
  case projectNote = "project-progress-note"
  case bookCover = "coloring-book-cover"
  case pagePhoto = "coloring-page-photo"
  case pageNote = "coloring-page-progress-note"
  case swatch = "coloring-swatch-photo"

  var collection: String {
    switch self {
    case .projectCover, .projectAlbum: "projects"
    case .projectNote: "progress_notes"
    case .bookCover: "coloring_books"
    case .pagePhoto: "coloring_pages"
    case .pageNote: "coloring_page_progress_notes"
    case .swatch: "coloring_page_color_references"
    }
  }

  var field: String {
    switch self {
    case .projectAlbum: "album"
    case .bookCover: "cover_image"
    case .pagePhoto, .swatch: "photos"
    case .projectCover, .projectNote, .pageNote: "image"
    }
  }
}

enum ArchiveMetadata: String, CaseIterable {
  case project = "diamond-project"
  case projectNote = "diamond-project-note"
  case medium = "coloring-medium"
  case book = "coloring-book"
  case page = "coloring-page"
  case pageNote = "coloring-page-note"
  case reference = "coloring-color-reference"
  case key = "coloring-color-key"
  case asset

  var requiredText: String {
    switch self {
    case .project, .book: "title status"
    case .page: "status"
    case .medium: "name type"
    case .projectNote, .pageNote: "content date"
    case .reference: "notes"
    case .key: "symbol code color_name swatch note created updated"
    case .asset: ""
    }
  }

  var optionalText: String {
    switch self {
    case .project: "company artist kitCategory drillShape datePurchased dateReceived dateStarted dateCompleted generalNotes sourceUrl"
    case .book: "publisher illustrator series theme isbn edition language sourceUrl datePurchased dateReceived dateStarted dateCompleted bookFormat notes lastActivityAt"
    case .page: "revealedSubject revealedAt startedAt completedAt"
    case .medium: "brand notes"
    case .reference: "kind"
    case .asset: "ownerItemId"
    default: ""
    }
  }

  var requiredInteger: String {
    switch self {
    case .page: "pageNumber"
    case .book: "totalPages"
    case .key, .asset: "position"
    default: ""
    }
  }

  var optionalNumber: String {
    switch self {
    case .project: "width height totalDiamonds colorCount"
    case .book: "publicationYear completedPages completionPercentage"
    case .medium: "colorCount"
    default: ""
    }
  }

  var listField: String? {
    switch self {
    case .project, .book: "tags"
    case .page: "mediumItemIds"
    case .key: "tried"
    default: nil
    }
  }

  var parentKind: Self? {
    switch self {
    case .projectNote: .project
    case .page: .book
    case .pageNote, .reference, .key, .asset: .page
    default: nil
    }
  }

  func validate(_ row: ArchiveObject, strict: Bool) throws {
    let required = requiredText.split(separator: " ").map(String.init)
    let strings = optionalText.split(separator: " ").map(String.init)
    let integers = requiredInteger.split(separator: " ").map(String.init)
    let numbers = optionalNumber.split(separator: " ").map(String.init)
    var known = Set(required + strings + integers + numbers)
    guard required.allSatisfy({ row[$0]?.string != nil }),
      strings.allSatisfy({ row[$0] == nil || row[$0]?.string != nil }),
      integers.allSatisfy({ (row[$0]?.int ?? -1) >= 0 }),
      numbers.allSatisfy({ row[$0] == nil || row[$0]?.number?.isFinite == true })
    else { throw ArchiveError.invalidManifest }
    if let listField, strict || self != .page {
      known.insert(listField)
      guard let fields = row[listField]?.array, fields.allSatisfy({ $0.string != nil })
      else { throw ArchiveError.invalidManifest }
    }
    if self == .book {
      known.insert("isMystery")
      guard row["isMystery"]?.bool != nil || (!strict && row["isMystery"] == nil)
      else { throw ArchiveError.invalidManifest }
    }
    guard !strict || Set(row.keys).isSubset(of: known) else { throw ArchiveError.invalidManifest }

    let statuses: Set<String>?
    switch self {
    case .project: statuses = ["wishlist", "purchased", "stash", "kitted", "progress", "onhold", "completed", "archived", "destashed"]
    case .book: statuses = ["wishlist", "purchased", "in_stash", "in_progress", "completed", "archived", "destashed"]
    case .page: statuses = ["not_started", "palette_chosen", "in_progress", "on_hold", "completed"]
    default: statuses = nil
    }
    guard statuses?.contains(row.text("status")) ?? true,
      row["title"] == nil || !row.text("title").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      self != .medium || ["colored_pencil", "alcohol_marker", "water_based_marker", "gel_pen",
        "watercolor", "pastel", "other", "acrylic_paint_pen", "acrylic_gel_pen"].contains(row.text("type")),
      self != .reference || row["kind"] == nil || ColorReferenceKind(rawValue: row.text("kind")) != nil,
      self != .page || (row["pageNumber"]?.int ?? 0) > 0,
      self != .project || row["kitCategory"] == nil || ["full", "mini"].contains(row.text("kitCategory"))
    else { throw ArchiveError.invalidManifest }

    if self == .key {
      let lengths = ["symbol": 64, "code": 100, "color_name": 100, "note": 2_000]
      let swatch = row.text("swatch")
      guard ColorKeySymbol(id: row.text("symbol")) != nil,
        lengths.allSatisfy({ row.text($0.key).unicodeScalars.count <= $0.value }),
        swatch.isEmpty || swatch.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil,
        row.list("tried").count <= 20, row.strings("tried").allSatisfy({ $0.unicodeScalars.count <= 100 }),
        ["created", "updated"].allSatisfy({
          row.text($0).utf16.count <= 40 && PocketBaseDate.date(from: row.text($0)) != nil
        })
      else { throw ArchiveError.invalidManifest }
    }
    for integer in ["totalDiamonds", "colorCount", "completedPages", "publicationYear"] where row[integer] != nil {
      guard let value = row[integer]?.int, integer == "publicationYear" || value >= 0
      else { throw ArchiveError.invalidManifest }
    }
    if strict {
      guard ["width", "height", "completionPercentage"].allSatisfy({
        row[$0]?.number.map { $0 >= 0 } ?? true
      }), (row["completionPercentage"]?.number ?? 0) <= 100
      else { throw ArchiveError.invalidManifest }
    }
  }
}

struct LegacyArchive: Sendable {
  let version: Int
  let fingerprint: String
  let projects: [ArchiveObject]
  let books: [ArchiveObject]
  let mediums: [ArchiveObject]
  let files: [String: ArchiveObject]
  let missing: Set<String>
  let warningCount: Int

  init(_ manifest: ArchiveObject, availablePaths: Set<String>, fingerprint: String) throws {
    version = manifest["schemaVersion"]?.int ?? 0
    self.fingerprint = fingerprint
    guard [1, 2, 4, 5].contains(version) else { throw ArchiveError.unsupportedVersion(version) }
    projects = try Self.records(manifest, "diamondProjects")
    books = try Self.records(manifest, "coloringBooks")
    mediums = manifest["coloringMediums"] == nil ? [] : try Self.records(manifest, "coloringMediums")
    let warnings = try Self.records(manifest, "warnings")
    let declaredFiles = try Self.records(manifest, "files")

    var refs = Set<String>()
    var referencedPaths = Set<String>()
    var fileMap: [String: ArchiveObject] = [:]
    var nested = 0
    var pages = 0
    var declaredPages = 0
    var keys = 0
    func addPath(_ path: String) throws {
      guard ArchiveLimits.safePath(path) else { throw ArchiveError.invalidManifest }
      referencedPaths.insert(path)
    }
    func addOptionalPath(_ row: ArchiveObject, _ field: String) throws {
      if let raw = row[field] {
        guard let path = raw.string else { throw ArchiveError.invalidManifest }
        try addPath(path)
      }
    }
    func record(_ row: ArchiveObject, kind: ArchiveMetadata, prefix: String) throws {
      try kind.validate(row, strict: false)
      let ref = row.text("ref")
      guard ref.hasPrefix(prefix + ":"), ref.count > prefix.count + 1,
        ref.utf8.count <= 255, refs.insert(ref).inserted
      else { throw ArchiveError.invalidManifest }
      if kind != .reference && kind != .key && row.text("oldId").isEmpty {
        throw ArchiveError.invalidManifest
      }
    }
    func array(_ row: ArchiveObject, _ field: String, maximum: Int = 10_000) throws -> [String] {
      guard let values = row[field]?.array else { throw ArchiveError.invalidManifest }
      let strings = values.compactMap(\.string)
      guard strings.count == values.count, strings.count <= maximum else { throw ArchiveError.limit }
      nested += strings.count
      return strings
    }
    func notes(_ row: ArchiveObject, kind: ArchiveMetadata, prefix: String) throws {
      let notes = try Self.records(row, "progressNotes")
      nested += notes.count
      for note in notes {
        try record(note, kind: kind, prefix: prefix)
        try addOptionalPath(note, "imagePath")
      }
    }
    for file in declaredFiles {
      let path = file.text("path")
      try addPath(path)
      guard fileMap.updateValue(file, forKey: path) == nil else { throw ArchiveError.invalidManifest }
    }
    for project in projects {
      try record(project, kind: .project, prefix: "project")
      try addOptionalPath(project, "coverPhotoPath")
      if project["albumPhotoPaths"] != nil {
        guard version == 5 else { throw ArchiveError.invalidManifest }
        for path in try array(project, "albumPhotoPaths", maximum: CoverAlbumCommand.albumLimit) {
          try addPath(path)
        }
      }
      _ = try array(project, "tags")
      try notes(project, kind: .projectNote, prefix: "project-note")
    }
    for medium in mediums { try record(medium, kind: .medium, prefix: "coloring-medium") }
    for book in books {
      try record(book, kind: .book, prefix: "coloring-book")
      try addOptionalPath(book, "coverPhotoPath")
      _ = try array(book, "tags")
      let total = book["totalPages"]?.int ?? 0
      let bookPages = try Self.records(book, "pages", maximum: 100_000)
      guard (1...100_000).contains(total), total <= 500 || total == bookPages.count
      else { throw ArchiveError.invalidManifest }
      pages += bookPages.count
      declaredPages += total
      guard pages <= 100_000, declaredPages <= 100_000 else { throw ArchiveError.limit }
      var pageNumbers = Set<Int>()
      for page in bookPages {
        try record(page, kind: .page, prefix: "coloring-page")
        let number = page["pageNumber"]?.int ?? 0
        guard (1...total).contains(number), pageNumbers.insert(number).inserted
        else { throw ArchiveError.invalidManifest }
        for path in try array(page, "photoPaths", maximum: 99) { try addPath(path) }
        if page["mediumRefs"] != nil {
          guard try array(page, "mediumRefs").allSatisfy({ $0.hasPrefix("coloring-medium:") })
          else { throw ArchiveError.invalidManifest }
        }
        if page["mediumIds"] != nil { _ = try array(page, "mediumIds") }
        try notes(page, kind: .pageNote, prefix: "coloring-page-note")
        for value in ["colorReference", "swatchReference"].compactMap({ page[$0] }) {
          guard version >= 2, let reference = value.object, reference.text("notes").utf16.count <= 100_000
          else { throw ArchiveError.invalidManifest }
          try record(reference, kind: .reference, prefix: "coloring-color-reference")
          for path in try array(reference, "photoPaths", maximum: 100) { try addPath(path) }
        }
        if page["colorKeys"] != nil {
          guard version >= 4 else { throw ArchiveError.invalidManifest }
          let pageKeys = try Self.records(page, "colorKeys", maximum: 500)
          keys += pageKeys.count
          for key in pageKeys { try record(key, kind: .key, prefix: "coloring-color-key") }
        }
      }
    }
    guard nested <= 10_000, keys <= 100_000,
      projects.count + books.count + mediums.count + pages + nested + keys <= 200_000,
      referencedPaths.count <= ArchiveLimits.entries
    else { throw ArchiveError.limit }
    files = fileMap
    missing = referencedPaths.subtracting(availablePaths)
    warningCount = warnings.count + missing.count
  }

  func availableAlbumPaths(in project: ArchiveObject) -> [String] {
    project.strings("albumPhotoPaths").filter { !missing.contains($0) }
  }

  private static func records(_ row: ArchiveObject, _ key: String, maximum: Int = 10_000) throws -> [ArchiveObject] {
    guard let values = row[key]?.array, values.count <= maximum else { throw ArchiveError.invalidManifest }
    let records = values.compactMap(\.object)
    guard records.count == values.count else { throw ArchiveError.invalidManifest }
    return records
  }
}
