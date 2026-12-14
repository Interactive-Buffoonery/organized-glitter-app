import Foundation

struct BulkPhotoManifestEntry: Equatable, Sendable {
  let path: String
  let targetType: BulkPhotoTargetType?
  let targetRef: String?
  let title: String?
  let date: String?
  let note: String?

  static func normalizePath(_ path: String) -> String {
    path.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"[\\/]+"#, with: "/", options: .regularExpression)
      .lowercased()
  }

  static func basename(_ path: String) -> String {
    normalizePath(path).components(separatedBy: "/").last ?? ""
  }

  static func index(_ entries: [Self], name: String) throws -> [String: Self] {
    var indexed: [String: Self] = [:]
    var seen: [String: Int] = [:]
    for (offset, entry) in entries.enumerated() {
      let path = normalizePath(entry.path)
      if let previous = seen[path] {
        throw BulkPhotoInputError("\(name) entry \(offset + 1) duplicates the path in entry \(previous).")
      }
      seen[path] = offset + 1
      indexed[path] = entry
    }
    return indexed
  }

  static func parse(_ data: Data, filename: String) throws -> [Self] {
    let entries: [Any]
    if filename.hasSuffix(".json") {
      let parsed: Any
      do { parsed = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
      catch { throw BulkPhotoInputError("\(filename) contains invalid JSON.") }
      guard let files = (parsed as? [Any]) ?? ((parsed as? [String: Any])?["files"] as? [Any]) else {
        throw BulkPhotoInputError("\(filename) must contain a files array.")
      }
      entries = files
    } else {
      entries = try csvEntries(data, filename: filename)
    }

    let parsed = try entries.enumerated().map { index, entry in
      try Task.checkCancellation()
      return try parseEntry(entry, filename: filename, row: index + 1)
    }
    _ = try index(parsed, name: filename)
    return parsed
  }

  private static func parseEntry(_ entry: Any, filename: String, row: Int) throws -> Self {
    let context = "\(filename) file entry \(row)"
    guard let fields = entry as? [String: Any] else {
      throw BulkPhotoInputError("\(context) must be an object.")
    }

    func field(_ key: String) throws -> String? {
      guard let value = fields[key] else { return nil }
      guard let string = value as? String else {
        throw BulkPhotoInputError("\(context) has an invalid \(key).")
      }
      return string
    }

    guard let path = try field("path"), !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw BulkPhotoInputError("\(context) has an invalid file path.")
    }
    let type = try field("targetType")
    let target = type.flatMap(BulkPhotoTargetType.init(rawValue:))
    guard type == nil || target != nil else {
      throw BulkPhotoInputError("\(context) has an invalid targetType.")
    }
    let ref = try field("targetRef")
    guard ref == nil || ref.flatMap(BulkPhotoTargetKind.parse) != nil else {
      throw BulkPhotoInputError("\(context) has an invalid targetRef.")
    }
    let date = try field("date")
    if let date, !date.isEmpty,
      (date.utf8.count != 10 || DetailDateOnly.date(date, timeZone: .gmt) == nil) {
      throw BulkPhotoInputError("\(context) has an invalid date.")
    }

    return try Self(path: path, targetType: target, targetRef: ref, title: field("title"), date: date, note: field("note"))
  }

  private static func csvEntries(_ data: Data, filename: String) throws -> [[String: Any]] {
    var parser = PhotoManifestCSV(data: data, filename: filename)
    guard let header = try parser.nextRow()?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) else {
      return []
    }
    var entries: [[String: Any]] = []
    while let row = try parser.nextRow() {
      try Task.checkCancellation()
      guard row.count <= header.count else { throw parser.malformed }
      var fields: [String: Any] = [:]
      for (key, value) in zip(header, row) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, fields[key] == nil { fields[key] = trimmed }
      }
      fields["path"] = fields["path"] ?? fields["filename"] ?? fields["file"]
      fields["targetRef"] = fields["targetRef"] ?? fields["id"]
      entries.append(fields)
    }
    return entries
  }
}

private struct PhotoManifestCSV {
  let data: Data
  let filename: String
  private var offset: Int
  private var row = 0

  init(data: Data, filename: String) {
    self.data = data
    self.filename = filename
    self.offset = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
  }

  var malformed: BulkPhotoInputError { BulkPhotoInputError("\(filename) row \(row) is malformed.") }

  mutating func nextRow() throws -> [String]? {
    while offset < data.count {
      row += 1
      var fields: [String] = []
      while true {
        fields.append(try nextField())
        guard offset < data.count, data[offset] == 44 else { break }
        offset += 1
      }
      if offset < data.count, data[offset] == 13 { offset += 1 }
      if offset < data.count, data[offset] == 10 { offset += 1 }
      if fields != [""] { return fields }
    }
    return nil
  }

  private mutating func nextField() throws -> String {
    let quoted = offset < data.count && data[offset] == 34
    if quoted { offset += 1 }
    let start = offset
    while offset < data.count {
      if quoted {
        if data[offset] == 34 {
          if offset + 1 < data.count, data[offset + 1] == 34 {
            offset += 2
            continue
          }
          let end = offset
          offset += 1
          while offset < data.count, data[offset] == 32 || data[offset] == 9 { offset += 1 }
          guard offset == data.count || isSeparator(data[offset]) else { throw malformed }
          return try decode(start..<end).replacingOccurrences(of: "\"\"", with: "\"")
        }
      } else {
        if isSeparator(data[offset]) { break }
        if data[offset] == 34 { throw malformed }
      }
      offset += 1
    }
    guard !quoted else { throw malformed }
    return try decode(start..<offset)
  }

  private func decode(_ range: Range<Int>) throws -> String {
    guard let field = String(data: data[range], encoding: .utf8) else { throw malformed }
    return field
  }

  private func isSeparator(_ byte: UInt8) -> Bool { byte == 44 || byte == 10 || byte == 13 }
}
