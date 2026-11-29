import Foundation

enum CraftingStreakMode: String, CaseIterable, Identifiable {
  case off
  case home
  case notes

  var id: Self { self }

  var title: String {
    switch self {
    case .off: "Off"
    case .home: "Show on Home"
    case .notes: "Show in Notes"
    }
  }
}

enum CraftingStreak {
  static func preferenceKey(userID: String) -> String {
    "show-crafting-streak.\(userID)"
  }

  static func modeKey(userID: String) -> String {
    "crafting-streak-mode.\(userID)"
  }

  static func migrateMode(userID: String, defaults: UserDefaults = .standard) -> String {
    let key = modeKey(userID: userID)
    if defaults.object(forKey: key) != nil {
      return defaults.string(forKey: key) ?? CraftingStreakMode.off.rawValue
    }
    let mode: CraftingStreakMode = defaults.bool(forKey: preferenceKey(userID: userID)) ? .home : .off
    defaults.set(mode.rawValue, forKey: key)
    return mode.rawValue
  }

  static func savedDay(_ value: String) -> String? {
    guard value.range(
      of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:[ T][0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z?)?$"#,
      options: .regularExpression
    ) != nil else { return nil }
    let label = String(value.prefix(10))
    return DetailDateOnly.date(label, timeZone: .gmt) == nil ? nil : label
  }

  static func slot(_ value: String) -> Date? {
    guard value.range(
      of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z$"#,
      options: .regularExpression
    ) != nil else { return nil }
    return PocketBaseDate.date(from: value)
  }

  static func count(
    noteDates: [String], now: Date = .now, timeZone: TimeZone = .current
  ) -> Int {
    let labels = Set(noteDates.filter { savedDay($0) == $0 })
    return count(days: labels, today: calendarDay(for: now, timeZone: timeZone))
  }

  static func summary(
    _ history: CraftingHistory, now: Date, timeZone: TimeZone
  ) -> CraftingStreakSummary {
    let today = calendarDay(for: now, timeZone: timeZone)
    var activeDays = history.noteDays
    for slot in history.slots {
      activeDays.insert(dayLabel(for: slot, timeZone: timeZone))
    }
    let marks = Dictionary(history.marks.map { ($0.day, $0.id) }, uniquingKeysWith: { first, _ in first })
    let week = (0...6).reversed().compactMap { offset -> CraftingWeekDay? in
      guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
      let label = dayLabel(for: date, timeZone: .gmt)
      let status: CraftingWeekDay.Status = if activeDays.contains(label) {
        .activity
      } else if let markID = marks[label] {
        .marked(markID)
      } else {
        .none
      }
      return CraftingWeekDay(label: label, date: date, isToday: offset == 0, status: status)
    }
    return CraftingStreakSummary(
      count: count(days: activeDays.union(marks.keys), today: today), week: week)
  }

  private static var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }

  private static func dayLabel(for date: Date, timeZone: TimeZone) -> String {
    DetailDateOnly.string(from: date, timeZone: timeZone)
  }

  private static func calendarDay(for date: Date, timeZone: TimeZone) -> Date {
    // Anchor the account's Gregorian label to UTC for day arithmetic across DST.
    var local = calendar
    local.timeZone = timeZone
    return calendar.date(from: local.dateComponents([.year, .month, .day], from: date)) ?? date
  }

  private static func count(days: Set<String>, today: Date) -> Int {
    let calendar = self.calendar
    var cursor = today
    if !days.contains(dayLabel(for: cursor, timeZone: .gmt)),
      let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) {
      cursor = yesterday
    }
    var count = 0
    while days.contains(dayLabel(for: cursor, timeZone: .gmt)) {
      count += 1
      guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
      cursor = previous
    }
    return count
  }
}

struct CraftingHistory: Sendable {
  let noteDays: Set<String>
  let slots: [Date]
  var marks: [CraftingDayMark]
}

struct CraftingDayMark: Decodable, Identifiable, Sendable {
  static let collection = "crafting_day_marks"
  let id: String
  let user: String
  let day: String
}

struct CraftingStreakSummary {
  let count: Int
  let week: [CraftingWeekDay]

  var hasWeekActivity: Bool { week.contains { $0.status != .none } }
}

struct CraftingWeekDay: Identifiable {
  enum Status: Equatable {
    case activity
    case marked(String)
    case none
  }

  var id: String { label }
  let label: String
  let date: Date
  let isToday: Bool
  let status: Status
}
