import Foundation

struct LocalAccountScope: Hashable, Sendable {
  let backendURL: URL
  let userID: String

  init(backendURL: URL, userID: String) {
    self.backendURL = backendURL
    self.userID = userID
  }

  var storageKey: String {
    let origin = backendURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return "\(origin)|\(userID)"
  }
}

enum LocalJSONValue: Codable, Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() { self = .null }
    else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
    else if let number = try? value.decode(Double.self) { self = .number(number) }
    else { self = .string(try value.decode(String.self)) }
  }

  func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .string(let string): try value.encode(string)
    case .number(let number): try value.encode(number)
    case .bool(let bool): try value.encode(bool)
    case .null: try value.encodeNil()
    }
  }
}

enum LocalRecordKind: String, Codable, Sendable {
  case project = "projects"
  case book = "coloring_books"
  case page = "coloring_pages"

  var completionDateField: String { self == .page ? "completed_at" : "date_completed" }

  var lifecycleFields: Set<String> {
    switch self {
    case .project, .book: ["status", "date_started", "date_completed"]
    case .page: ["status", "started_at", "completed_at", "revealed_at", "revealed_subject"]
    }
  }

  var subject: String {
    switch self {
    case .project: "project"
    case .book: "book"
    case .page: "page"
    }
  }
}

struct LocalRecordKey: Hashable, Codable, Sendable {
  let kind: LocalRecordKind
  let id: String
}

enum LocalConflict: String, Codable, Sendable {
  case changedOnServer
  case deletedOnServer
  case rejectedByServer
}

struct LocalLibraryEntry: Sendable {
  let item: LibraryItem
  let pending: Bool
  let conflict: LocalConflict?
}

struct LocalLibraryProjection: Sendable {
  let entries: [LocalLibraryEntry]
  let progressNotes: [DiamondProgressNoteRecord]
  let coloringPageProgressNotes: [ColoringProgressNoteRecord]
  let hasSnapshot: Bool
  let pendingCount: Int
}

struct LocalPendingOperation: Codable, Sendable {
  let id: UUID
  let key: LocalRecordKey
  let base: [String: LocalJSONValue]
  let patch: [String: LocalJSONValue]
}

/// Only a fresh mobile receipt tells us which completion date belonged to this edit.
/// A replay can contain another device’s more recent page.
struct PageStatusUndo: Sendable, Equatable {
  let operationID: UUID
  let pageID: String
  let updated: String
  let previousStatus: PageStatus
  let patch: [String: String]

  init?(operation: LocalPendingOperation, record: LibraryItem) {
    guard case .page(let page) = record, operation.key == record.localRecordKey,
      !page.updated.isEmpty, operation.patch == ["status": .string(page.status)],
      case .string(let oldStatus) = operation.base["status"], oldStatus != page.status,
      let previousStatus = PageStatus(rawValue: oldStatus),
      let oldDate = operation.base["completed_at"]
    else { return nil }
    var inverse = ["status": oldStatus]
    switch oldDate {
    case .null, .string(""):
      if page.completedAt?.nonEmpty != nil {
        guard page.status == PageStatus.completed.rawValue else { return nil }
        inverse["completed_at"] = ""
      } else if previousStatus == .completed {
        // A legacy completion might never have had a date. Keep it that way.
        inverse["completed_at"] = ""
      }
    case .string(let date) where date == page.completedAt: break
    default: return nil
    }
    operationID = operation.id
    pageID = page.id
    updated = page.updated
    self.previousStatus = previousStatus
    patch = inverse
  }
}

struct LocalConflictChange: Sendable {
  let field: String
  let local: LocalJSONValue
  let server: LocalJSONValue
  let isComparisonOnly: Bool
}

struct LocalConflictTransition: Sendable, Equatable {
  let key: LocalRecordKey
  let fieldCount: Int
}

struct LocalAcknowledgeResult: Sendable {
  let entry: LocalLibraryEntry?
  let conflictTransition: LocalConflictTransition?
}

enum LocalLibraryError: Error, Equatable {
  case missingRecord
  case wrongAccount
  case unsupportedField
  case invalidValue
  case conflict
  case storageUnavailable
}

struct LocalSyncConflict: Error, Sendable {
  let current: LibraryItem
}

extension LibraryItem {
  var completionDate: String? {
    switch self {
    case .diamond(let record): record.dateCompleted
    case .book(let record): record.dateCompleted
    case .page(let record): record.completedAt
    }
  }

  func dateValue(for field: String) -> String? {
    switch (self, field) {
    case (.diamond(let record), "date_purchased"): record.datePurchased
    case (.diamond(let record), "date_received"): record.dateReceived
    case (.diamond(let record), "date_started"): record.dateStarted
    case (.book(let record), "date_purchased"): record.datePurchased
    case (.book(let record), "date_received"): record.dateReceived
    case (.book(let record), "date_started"): record.dateStarted
    case (.page(let record), "started_at"): record.startedAt
    case (.diamond, "date_completed"), (.book, "date_completed"), (.page, "completed_at"): completionDate
    default: nil
    }
  }

  var localRecordKey: LocalRecordKey {
    switch self {
    case .diamond(let record): LocalRecordKey(kind: .project, id: record.id)
    case .book(let record): LocalRecordKey(kind: .book, id: record.id)
    case .page(let record): LocalRecordKey(kind: .page, id: record.id)
    }
  }
}
