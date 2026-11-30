import Foundation

enum DetailDateOnly {
  // Date pickers use UTC to represent a calendar day independently of the device zone.
  static func pickerToday(in accountTimeZone: TimeZone, now: Date = .now) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = accountTimeZone
    let day = calendar.dateComponents([.year, .month, .day], from: now)
    calendar.timeZone = .gmt
    return calendar.date(from: day) ?? calendar.startOfDay(for: now)
  }

  static func sameDay(_ lhs: Date?, _ rhs: Date?) -> Bool {
    lhs.map { string(from: $0, timeZone: .gmt) } == rhs.map { string(from: $0, timeZone: .gmt) }
  }

  static func write(_ value: Date?, replacing saved: Date?, isCreate: Bool) -> String? {
    guard isCreate || !sameDay(value, saved) else { return nil }
    return value.map { string(from: $0, timeZone: .gmt) } ?? ""
  }

  static func day(_ value: String?) -> String? {
    guard let value, date(value, timeZone: .gmt) != nil else { return nil }
    return String(value.prefix(10))
  }

  static func date(_ value: String, timeZone: TimeZone = .current) -> Date? {
    let prefix = String(value.prefix(10))
    guard prefix.count == 10 else { return nil }

    let parser = DateFormatter()
    parser.calendar = Calendar(identifier: .gregorian)
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = .gmt
    parser.dateFormat = "yyyy-MM-dd"
    parser.isLenient = false
    guard let date = parser.date(from: prefix), parser.string(from: date) == prefix else {
      return nil
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    calendar.timeZone = timeZone
    guard let localDate = calendar.date(from: components),
      string(from: localDate, timeZone: timeZone) == prefix else { return nil }
    return localDate
  }

  /// The calendar day of `date` in `timeZone`, as PocketBase's `yyyy-MM-dd`.
  static func string(from date: Date, timeZone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let day = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
  }

  static func formatted(
    _ value: String,
    locale: Locale = .current,
    timeZone: TimeZone = .current
  ) -> String? {
    guard let date = date(value, timeZone: timeZone) else { return nil }
    return formatted(date, locale: locale, timeZone: timeZone)
  }

  static func formatted(
    _ date: Date,
    locale: Locale = .current,
    timeZone: TimeZone = .current
  ) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    return formatter.string(from: date)
  }

  /// "Sep 3", for the spec strip.
  static func monthDay(
    _ value: String,
    locale: Locale = .current,
    timeZone: TimeZone = .current
  ) -> String? {
    guard let date = date(value, timeZone: timeZone) else { return nil }
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.setLocalizedDateFormatFromTemplate("MMMd")
    return formatter.string(from: date)
  }

  static func activityLabel(start: String?, end: String?, finished: Bool) -> String? {
    guard let start, let end,
      let first = date(start, timeZone: .gmt), let last = date(end, timeZone: .gmt)
    else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    guard let days = calendar.dateComponents([.day], from: first, to: last).day, days >= 0 else { return nil }
    if !finished { return "Day \(days + 1)" }
    if days == 0 { return "Finished same day" }
    return days == 1 ? "Finished in 1 day" : "Finished in \(days) days"
  }

  /// One whole unit: days below 14 days, weeks below 63 days, then completed
  /// calendar months rather than fixed 30-day periods.
  static func elapsed(
    from start: Date,
    to end: Date,
    calendar: Calendar = .current
  ) -> String? {
    guard let days = calendar.dateComponents([.day], from: start, to: end).day, days >= 0 else {
      return nil
    }
    var components = DateComponents()
    let unit: NSCalendar.Unit
    switch days {
    case ..<14:
      components.day = days
      unit = .day
    case ..<63:
      components.weekOfMonth = days / 7
      unit = .weekOfMonth
    default:
      components.month = calendar.dateComponents([.month], from: start, to: end).month ?? 0
      unit = .month
    }
    let formatter = DateComponentsFormatter()
    formatter.calendar = calendar
    formatter.unitsStyle = .full
    formatter.allowedUnits = unit
    formatter.zeroFormattingBehavior = .dropLeading
    return formatter.string(from: components)
  }
}

extension String {
  /// general_notes is rich text from the web editor. Show it as plain text.
  var plainTextFromHTML: String {
    guard contains("<") || contains("&") else { return self }
    var text = replacingOccurrences(
      of: #"<\s*(br|/p|/li|/h[1-6]|/div)\b[^>]*>"#, with: "\n",
      options: [.regularExpression, .caseInsensitive])
    text = text.replacingOccurrences(of: #"<li\b[^>]*>"#, with: "• ", options: [.regularExpression, .caseInsensitive])
    text = text.replacingOccurrences(
      of: #"<\s*/?\s*(?:p|div|span|br|strong|b|em|i|u|ul|ol|li|h[1-6]|a|blockquote)\b(?:\s+[\w:-]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))*\s*/?>"#,
      with: "", options: [.regularExpression, .caseInsensitive])
    for (entity, character) in [
      ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
      ("&apos;", "'"), ("&amp;", "&"),
    ] {
      text = text.replacingOccurrences(of: entity, with: character)
    }
    return text
      .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
