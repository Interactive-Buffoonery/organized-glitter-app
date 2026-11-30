import Foundation

/// Status values per collection, matching the select options on backend `dev`.
/// Records keep the raw `String` so a value added by a newer backend still
/// decodes; use `label(for:)` and `systemImage(for:)` to present it.
protocol RecordStatus: RawRepresentable<String>, CaseIterable, Sendable
where AllCases == [Self] {
  var label: String { get }
  var systemImage: String { get }
}

extension RecordStatus {
  static func label(for rawValue: String) -> String {
    Self(rawValue: rawValue)?.label
      ?? rawValue.replacingOccurrences(of: "_", with: " ").capitalized
  }

  static func systemImage(for rawValue: String) -> String {
    Self(rawValue: rawValue)?.systemImage ?? "circle"
  }
}

enum DiamondStatus: String, RecordStatus {
  case wishlist, purchased, stash, kitted, progress, onhold, completed, archived, destashed

  var label: String {
    switch self {
    case .wishlist: "Wishlist"
    case .purchased: "Purchased"
    case .stash: "In stash"
    case .kitted: "Kitted up"
    case .progress: "In progress"
    case .onhold: "On hold"
    case .completed: "Completed"
    case .archived: "Archived"
    case .destashed: "Destashed"
    }
  }

  var systemImage: String {
    switch self {
    case .wishlist: "heart"
    case .purchased: "shippingbox"
    case .stash: "tray.full"
    case .kitted: "checklist.checked"
    case .progress: "play.circle"
    case .onhold: "pause.circle"
    case .completed: "checkmark.circle"
    case .archived: "archivebox"
    case .destashed: "shippingbox.and.arrow.backward"
    }
  }
}

enum BookStatus: String, RecordStatus {
  case wishlist, purchased
  case inStash = "in_stash"
  case inProgress = "in_progress"
  case completed, archived, destashed

  var label: String {
    switch self {
    case .wishlist: "Wishlist"
    case .purchased: "Purchased"
    case .inStash: "In library"
    case .inProgress: "In progress"
    case .completed: "Completed"
    case .archived: "Archived"
    case .destashed: "Destashed"
    }
  }

  var systemImage: String {
    switch self {
    case .wishlist: "heart"
    case .purchased: "shippingbox"
    case .inStash: "tray.full"
    case .inProgress: "play.circle"
    case .completed: "checkmark.circle"
    case .archived: "archivebox"
    case .destashed: "shippingbox.and.arrow.backward"
    }
  }
}

enum PageStatus: String, RecordStatus {
  case notStarted = "not_started"
  case paletteChosen = "palette_chosen"
  case inProgress = "in_progress"
  case onHold = "on_hold"
  case completed

  var label: String {
    switch self {
    case .notStarted: "Not started"
    case .paletteChosen: "Palette chosen"
    case .inProgress: "In progress"
    case .onHold: "On hold"
    case .completed: "Completed"
    }
  }

  var systemImage: String {
    switch self {
    case .notStarted: "circle.dashed"
    case .paletteChosen: "swatchpalette"
    case .inProgress: "play.circle"
    case .onHold: "pause.circle"
    case .completed: "checkmark.circle"
    }
  }
}

enum CompletionLifecycle {
  static func isProtected(_ status: String) -> Bool {
    status == "archived" || status == "destashed"
  }

  static func status(_ intended: String, hasNewDate: Bool) -> String {
    hasNewDate && !isProtected(intended) ? "completed" : intended
  }

  static func statusWrite(
    intended: String, saved: String, hasNewDate: Bool, isCreate: Bool
  ) -> String? {
    if isCreate { return intended }
    guard intended != saved else { return nil }
    return !hasNewDate || isProtected(intended) || isProtected(saved) ? intended : nil
  }

  static func needsConfirmation(from current: String, to next: String, hasDate: Bool) -> Bool {
    current == "completed" && hasDate && next != current && !isProtected(next)
  }
}
