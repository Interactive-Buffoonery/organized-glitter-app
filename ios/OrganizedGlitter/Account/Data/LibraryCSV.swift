import Foundation

enum LibraryCSVError: LocalizedError {
  case fileTooLarge, encoding, malformed(Int), missingColumns, noRecords, tooManyRows

  var errorDescription: String? {
    switch self {
    case .fileTooLarge: "Choose a CSV file smaller than 50 MB."
    case .encoding: "Save the CSV as UTF-8 or UTF-16 and try again."
    case .malformed(let row): "Check the CSV formatting in row \(row)."
    case .missingColumns: "The CSV is missing the required columns for this import."
    case .noRecords: "There are no records to export."
    case .tooManyRows: "Split the file into CSVs of 10,000 projects or fewer."
    }
  }
}

enum LibraryCSV {
  private static let formulaPrefixes: Set<Unicode.Scalar> = [
    "=", "+", "-", "@", "\t", "\r", "\n", "＝", "＋", "－", "＠",
  ]
  static let projectLimit = 10_000

  static func read(_ url: URL) throws -> String {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let maxBytes = 50 * 1024 * 1024
    if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
      throw LibraryCSVError.fileTooLarge
    }
    let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
    guard data.count <= maxBytes else { throw LibraryCSVError.fileTooLarge }
    let encoding: String.Encoding
    if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
      encoding = .utf16
    } else {
      encoding = .utf8
    }
    guard let text = String(data: data, encoding: encoding), !text.contains("\0") else {
      throw LibraryCSVError.encoding
    }
    return text
  }

  // Some kit spreadsheets use a literal inch mark after a digit in unquoted dimensions.
  static func rows(in text: String) throws -> [(number: Int, cells: [String])] {
    enum FieldState { case start, unquoted, quoted, afterQuote }
    let text = text.first == "\u{feff}" ? text.dropFirst() : text[...]
    let delimiter = delimiter(in: text)
    var result: [(Int, [String])] = []
    var state = FieldState.start
    var field: [UInt8] = []
    var row: [String] = []
    var number = 1
    var physicalLine = 1
    var quotedCR = false
    var previousCR = false

    func finishField() {
      row.append(String(decoding: field, as: UTF8.self))
      field.removeAll(keepingCapacity: true)
      state = .start
    }

    func finishRow() throws {
      try Task.checkCancellation()
      finishField()
      if row.count > 1 || row.first?.trimmingCharacters(in: .whitespaces).isEmpty == false {
        result.append((number, row))
        guard result.count <= projectLimit + 1 else { throw LibraryCSVError.tooManyRows }
      }
      row.removeAll(keepingCapacity: true)
      physicalLine += 1
      number = physicalLine
    }

    for byte in text.utf8 {
      if previousCR {
        previousCR = false
        if byte == 10 { continue }
      }
      if state == .quoted {
        if byte == 13 || (byte == 10 && !quotedCR) { physicalLine += 1 }
        quotedCR = byte == 13
        if byte == 34 { state = .afterQuote }
        else { field.append(byte) }
        continue
      }
      switch byte {
      case 34 where state == .afterQuote:
        field.append(byte)
        state = .quoted
      case 34 where state == .start:
        state = .quoted
      case 34 where state == .unquoted && field.last.map({ (48...57).contains($0) }) == true:
        field.append(byte)
      case delimiter:
        guard row.count < 127 else { throw LibraryCSVError.malformed(number) }
        finishField()
      case 10, 13:
        try finishRow()
        previousCR = byte == 13
      case 32 where state == .afterQuote, 9 where state == .afterQuote:
        break
      default:
        guard state != .afterQuote, byte != 34 else { throw LibraryCSVError.malformed(number) }
        state = .unquoted
        field.append(byte)
      }
    }
    guard state != .quoted else { throw LibraryCSVError.malformed(number) }
    if state != .start || !row.isEmpty { try finishRow() }
    return result
  }

  private static func delimiter(in text: Substring) -> UInt8 {
    let candidates: [UInt8] = [44, 59, 9]
    var counts: [UInt8: Int] = [:]
    var quoted = false
    var hasContent = false
    for byte in text.utf8 {
      if byte == 34 { quoted.toggle() }
      if !quoted {
        if byte == 10 || byte == 13 {
          if hasContent { break }
          counts = [:]
          continue
        }
        if candidates.contains(byte) { counts[byte, default: 0] += 1 }
      }
      if byte != 32 && byte != 9 { hasContent = true }
    }
    return candidates.reduce(44) { counts[$1, default: 0] > counts[$0, default: 0] ? $1 : $0 }
  }

  static func encode(headers: [String], rows: [[String]]) -> Data {
    let lines = rows.map { $0.map(escape).joined(separator: ",") }
    return Data(([headers.joined(separator: ",")] + lines).joined(separator: "\n").utf8)
  }

  static func escape(_ value: String) -> String {
    let field = value.unicodeScalars.first.map { $0 == "'" || formulaPrefixes.contains($0) } == true
      ? "'" + value : value
    if field.utf8.contains(where: { [34, 44, 10, 13].contains($0) }) {
      return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    return field
  }

  static func restoreText(_ value: String) -> String {
    let scalars = value.unicodeScalars
    let rest = scalars.dropFirst()
    if scalars.first == "'", let first = rest.first, first == "'" || formulaPrefixes.contains(first) {
      return String(rest)
    }
    return value
  }
}

enum LibraryCSVDate {
  private static let utc = TimeZone(secondsFromGMT: 0)!

  // Project spreadsheets store calendar days. An optional clock or offset
  // validates the cell but never moves that day across midnight.
  static func projectDay(_ value: String) -> (day: String, correctedYear: Bool)? {
    guard let date = parsedDate(value, correctYear: true) else { return nil }
    return (DetailDateOnly.string(from: date.midnight, timeZone: utc), date.correctedYear)
  }

  // Order exports use the UTC day of the purchase, including explicit offsets.
  static func imported(_ value: String) -> String? {
    guard let date = parsedDate(value, correctYear: false) else { return nil }
    let purchase = date.midnight.addingTimeInterval(TimeInterval(date.utcMinutes * 60))
    return DetailDateOnly.string(from: purchase, timeZone: utc)
  }

  private static func parsedDate(
    _ value: String, correctYear: Bool
  ) -> (midnight: Date, correctedYear: Bool, utcMinutes: Int)? {
    let yearText, monthText, dayText, suffix: Substring
    if let match = value.prefixMatch(of: #/(\d{4})([-\/])(\d{1,2})\2(\d{1,2})/#) {
      (yearText, monthText, dayText) = (match.1, match.3, match.4)
      suffix = value[match.range.upperBound...]
    } else if let match = value.prefixMatch(of: #/(\d{1,2})([\/-])(\d{1,2})\2(\d{4}|\d{2})/#) {
      (yearText, monthText, dayText) = (match.4, match.1, match.3)
      suffix = value[match.range.upperBound...]
    } else if let match = value.prefixMatch(of: #/([A-Za-z]{3,9})\.?\s+(\d{1,2}),?\s+(\d{4})/#) {
      (yearText, monthText, dayText) = (match.3, match.1, match.2)
      suffix = value[match.range.upperBound...]
    } else if let match = value.prefixMatch(of: #/(\d{1,2})[-\s]([A-Za-z]{3,9})\.?[-\s](\d{4}|\d{2})/#) {
      (yearText, monthText, dayText) = (match.3, match.2, match.1)
      suffix = value[match.range.upperBound...]
    } else {
      return nil
    }

    guard let minutes = utcMinutes(suffix), let parsedYear = Int(yearText), let day = Int(dayText) else { return nil }
    let months = ["january", "february", "march", "april", "may", "june",
                 "july", "august", "september", "october", "november", "december"]
    let month = Int(monthText) ?? months.firstIndex { $0.hasPrefix(monthText.lowercased()) }.map { $0 + 1 }
    let year = yearText.count == 2 ? parsedYear + (parsedYear < 50 ? 2000 : 1900) : parsedYear
    guard let month, let validYear = correctYear ? correctedYear(year) : year else { return nil }
    let date = String(format: "%04d-%02d-%02d", validYear, month, day)
    guard let midnight = DetailDateOnly.date(date, timeZone: utc) else { return nil }
    return (midnight, validYear != year, minutes)
  }

  private static func utcMinutes(_ suffix: Substring) -> Int? {
    if suffix.isEmpty { return 0 }
    guard let match = suffix.wholeMatch(of: #/(?i)(?:T(?=\d{2})|,?\s+)(\d{1,2}):([0-5]\d)(?::([0-5]\d)(?:\.(\d+))?)?(?:\s*([ap]m))?(?:\s*(?:Z|GMT|UTC))?(?:\s*([+-])([01]\d|2[0-3]):?([0-5]\d))?/#),
      var hour = Int(match.1), let minute = Int(match.2) else { return nil }
    if let meridiem = match.5 {
      guard (1...12).contains(hour) else { return nil }
      hour = hour % 12 + (meridiem.lowercased() == "pm" ? 12 : 0)
    } else if hour == 24 {
      guard minute == 0, (match.3 ?? "00") == "00", (match.4 ?? "").allSatisfy({ $0 == "0" }) else { return nil }
    } else if hour > 24 {
      return nil
    }
    let local = hour * 60 + minute
    guard let sign = match.6, let hours = match.7, let minutes = match.8,
      let zoneHours = Int(hours), let zoneMinutes = Int(minutes) else { return local }
    let offset = zoneHours * 60 + zoneMinutes
    return sign == "-" ? local + offset : local - offset
  }

  private static func correctedYear(_ year: Int) -> Int? {
    if (1900...2100).contains(year) { return year }
    let now = Calendar(identifier: .gregorian).component(.year, from: Date())
    var candidates: [Int] = []
    if (10...999).contains(year) {
      let century = now / 100 * 100
      candidates = [century - 100 + year, century + year]
    } else if year >= 1000 {
      let digits = Array(String(year))
      for index in 1..<digits.count {
        var swapped = digits
        swapped.swapAt(index - 1, index)
        if let candidate = Int(String(swapped)) { candidates.append(candidate) }
      }
    }
    return candidates.filter { (max(1900, now - 20)...(now + 10)).contains($0) }
      .min { abs($0 - now) < abs($1 - now) }
  }

  static func exported(_ value: String?, timeZone: TimeZone) -> String {
    guard let value else { return "" }
    if value.count == 10 { return value }
    return PocketBaseDate.date(from: value).map { DetailDateOnly.string(from: $0, timeZone: timeZone) } ?? value
  }
}
