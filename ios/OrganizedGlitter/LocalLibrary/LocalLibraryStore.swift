import Foundation
import SwiftData

@Model
final class LocalStoredRecord {
  @Attribute(.unique) var key: String
  var scope: String
  var kind: String
  var recordID: String
  var parentID: String?
  var serverData: Data
  var activeData: Data?
  var nextData: Data?
  var nextBaseData: Data?
  var conflictValue: String?

  init(
    key: String, scope: String, kind: String, recordID: String, serverData: Data,
    parentID: String? = nil
  ) {
    self.key = key
    self.scope = scope
    self.kind = kind
    self.recordID = recordID
    self.parentID = parentID
    self.serverData = serverData
  }
}

@Model
final class LocalStoredAccount {
  @Attribute(.unique) var scope: String
  var userData: Data
  var hasSnapshot: Bool

  init(scope: String, userData: Data, hasSnapshot: Bool = false) {
    self.scope = scope
    self.userData = userData
    self.hasSnapshot = hasSnapshot
  }
}

@Model
final class LocalStoredNote {
  @Attribute(.unique) var key: String
  var scope: String
  var kind: String
  var parentID: String
  var recordData: Data

  init(key: String, scope: String, kind: String, recordData: Data, parentID: String) {
    self.key = key
    self.scope = scope
    self.kind = kind
    self.parentID = parentID
    self.recordData = recordData
  }
}

enum LocalNoteKind: String, Sendable {
  case diamond
  case coloring
}

@Model
final class LocalPhotoReview {
  @Attribute(.unique) var key: String
  var scope: String
  var pageID: String

  init(scope: String, pageID: String) {
    self.key = "\(scope)|\(pageID)"
    self.scope = scope
    self.pageID = pageID
  }
}

@Model
final class LocalPendingRemoval {
  @Attribute(.unique) var scope: String
  var backendURL: String
  var userID: String

  init(scope: LocalAccountScope) {
    self.scope = scope.storageKey
    backendURL = scope.backendURL.absoluteString
    userID = scope.userID
  }
}

struct LocalFullSnapshot: Decodable, Sendable {
  let version: Int
  let projects: [DiamondProjectRecord]
  let coloringBooks: [ColoringBookRecord]
  let coloringPages: [ColoringPageRecord]
  let progressNotes: [DiamondProgressNoteRecord]
  let coloringPageProgressNotes: [ColoringProgressNoteRecord]
}

private struct QueuedLibraryEdit: Codable {
  var operationID: UUID? = nil
  var base: [String: LocalJSONValue]
  var patch: [String: LocalJSONValue]
}

actor LocalLibraryStore: ModelActor {
  private static let schema = Schema([
    LocalStoredRecord.self, LocalStoredAccount.self, LocalStoredNote.self,
    LocalPendingRemoval.self, LocalPhotoReview.self,
    LocalOnlineMediumAttempt.self,
  ])
  nonisolated let modelContainer: ModelContainer
  nonisolated let modelExecutor: any ModelExecutor
  private var context: ModelContext { modelContext }
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(databaseURL: URL) throws {
    let directory = databaseURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try directory.setResourceValues(excludedFromBackup: true)
    try FileManager.default.setAttributes(
      [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
      ofItemAtPath: directory.path)
    let configuration = ModelConfiguration(
      "LocalLibrary", schema: Self.schema, url: databaseURL, cloudKitDatabase: .none)
    let container = try ModelContainer(for: Self.schema, configurations: [configuration])
    self.init(container: container)
  }

  static func inMemory() throws -> LocalLibraryStore {
    let configuration = ModelConfiguration(
      "LocalLibraryTests", schema: Self.schema, isStoredInMemoryOnly: true,
      cloudKitDatabase: .none)
    let container = try ModelContainer(for: Self.schema, configurations: [configuration])
    return LocalLibraryStore(container: container)
  }

  private init(container: ModelContainer) {
    let context = ModelContext(container)
    context.autosaveEnabled = false
    modelContainer = container
    modelExecutor = DefaultSerialModelExecutor(modelContext: context)
  }

  func saveUser(_ user: UserRecord, scope: LocalAccountScope) throws {
    guard try !hasPendingRemoval(scope: scope) else { throw LocalLibraryError.storageUnavailable }
    guard user.id == scope.userID else { throw LocalLibraryError.wrongAccount }
    let data = try encoder.encode(user)
    let scopeKey = scope.storageKey
    if let stored = try account(scopeKey) {
      stored.userData = data
    } else {
      context.insert(LocalStoredAccount(scope: scopeKey, userData: data))
    }
    try commit()
  }

  func retainedScopes(backendURL: URL) throws -> [LocalAccountScope] {
    try context.fetch(FetchDescriptor<LocalStoredAccount>()).compactMap { account in
      guard !account.userData.isEmpty else { return nil }
      let user = try decoder.decode(UserRecord.self, from: account.userData)
      let scope = LocalAccountScope(backendURL: backendURL, userID: user.id)
      return account.scope == scope.storageKey ? scope : nil
    }
  }

  func loadUser(scope: LocalAccountScope) throws -> UserRecord? {
    guard let stored = try account(scope.storageKey) else { return nil }
    guard !stored.userData.isEmpty else { return nil }
    let user = try decoder.decode(UserRecord.self, from: stored.userData)
    guard user.id == scope.userID else { throw LocalLibraryError.wrongAccount }
    return user
  }

  func hasSnapshot(scope: LocalAccountScope) throws -> Bool {
    try account(scope.storageKey)?.hasSnapshot == true
  }

  @discardableResult
  func ingestSnapshot(
    _ snapshot: LocalFullSnapshot, scope: LocalAccountScope
  ) throws -> [LocalConflictTransition] {
    guard snapshot.version == 1 else { throw LocalLibraryError.invalidValue }
    var incoming: [(LocalRecordKey, Data, String?)] = []
    for record in snapshot.projects {
      guard record.user == scope.userID else { throw LocalLibraryError.wrongAccount }
      incoming.append((
        LocalRecordKey(kind: .project, id: record.id), try encoder.encode(record), nil))
    }
    for record in snapshot.coloringBooks {
      guard record.user == scope.userID else { throw LocalLibraryError.wrongAccount }
      incoming.append((
        LocalRecordKey(kind: .book, id: record.id), try encoder.encode(record), nil))
    }
    let bookIDs = Set(snapshot.coloringBooks.map(\.id))
    for record in snapshot.coloringPages {
      guard bookIDs.contains(record.book) else { throw LocalLibraryError.wrongAccount }
      incoming.append((
        LocalRecordKey(kind: .page, id: record.id), try encoder.encode(record), record.book))
    }
    let projectIDs = Set(snapshot.projects.map(\.id))
    let pageIDs = Set(snapshot.coloringPages.map(\.id))
    var notes: [(String, String, Data, String)] = []
    for note in snapshot.progressNotes {
      guard projectIDs.contains(note.project) else { throw LocalLibraryError.wrongAccount }
      notes.append(("diamond:\(note.id)", "diamond", try encoder.encode(note), note.project))
    }
    for note in snapshot.coloringPageProgressNotes {
      guard note.user == scope.userID, pageIDs.contains(note.page) else {
        throw LocalLibraryError.wrongAccount
      }
      notes.append(("coloring:\(note.id)", "coloring", try encoder.encode(note), note.page))
    }

    let scopeKey = scope.storageKey
    let existing = try storedRecords(scopeKey)
    let byKey = Dictionary(uniqueKeysWithValues: existing.map { ($0.key, $0) })
    let incomingKeys = Set(incoming.map { storageKey(scope: scopeKey, key: $0.0) })
    let existingNotes = try storedNotes(scopeKey)
    let notesByKey = Dictionary(uniqueKeysWithValues: existingNotes.map { ($0.key, $0) })
    let noteKeys = Set(notes.map { "\(scopeKey)|\($0.0)" })
    var conflictTransitions: [LocalConflictTransition] = []
    do {
      try context.transaction {
        if let account = try account(scopeKey) {
          account.hasSnapshot = true
        } else {
          context.insert(LocalStoredAccount(
            scope: scopeKey, userData: Data(), hasSnapshot: true))
        }
        for (recordKey, data, parentID) in incoming {
          let key = storageKey(scope: scopeKey, key: recordKey)
          if let stored = byKey[key] {
            stored.serverData = data
            stored.parentID = parentID
            if stored.activeData == nil { stored.conflictValue = nil }
          } else {
            context.insert(LocalStoredRecord(
              key: key, scope: scopeKey, kind: recordKey.kind.rawValue,
              recordID: recordKey.id, serverData: data, parentID: parentID))
          }
        }
        for stored in existing where !incomingKeys.contains(stored.key) {
          if stored.activeData != nil {
            if stored.conflictValue == nil,
              let activeData = stored.activeData,
              let active = try? decoder.decode(LocalPendingOperation.self, from: activeData)
            {
              let fieldCount = (try? pendingPatch(stored, active: active).count)
                ?? active.patch.count
              conflictTransitions.append(LocalConflictTransition(
                key: active.key, fieldCount: fieldCount))
            }
            stored.conflictValue = LocalConflict.deletedOnServer.rawValue
          } else {
            context.delete(stored)
          }
        }
        for (noteKey, kind, data, parentID) in notes {
          let key = "\(scopeKey)|\(noteKey)"
          if let stored = notesByKey[key] {
            stored.recordData = data
            stored.parentID = parentID
          }
          else {
            context.insert(LocalStoredNote(
              key: key, scope: scopeKey, kind: kind, recordData: data,
              parentID: parentID))
          }
        }
        for stored in existingNotes where !noteKeys.contains(stored.key) {
          context.delete(stored)
        }
        try context.save()
      }
    } catch {
      context.rollback()
      throw error
    }
    return conflictTransitions
  }

  func ingest(_ item: LibraryItem, scope: LocalAccountScope) throws {
    try verify(item, scope: scope)
    let key = item.localRecordKey
    let scopeKey = scope.storageKey
    let data = try data(for: item)
    let parentID: String?
    if case .page(let page) = item { parentID = page.book }
    else { parentID = nil }
    if let stored = try record(scopeKey, key) {
      stored.serverData = data
      stored.parentID = parentID
    } else {
      context.insert(LocalStoredRecord(
        key: storageKey(scope: scopeKey, key: key), scope: scopeKey,
        kind: key.kind.rawValue, recordID: key.id, serverData: data,
        parentID: parentID))
    }
    try commit()
  }

  func entries(scope: LocalAccountScope, kind: LocalRecordKind? = nil) throws
    -> [LocalLibraryEntry]
  {
    let scopeKey = scope.storageKey
    let records: [LocalStoredRecord]
    if let kind {
      let kindValue = kind.rawValue
      records = try context.fetch(FetchDescriptor<LocalStoredRecord>(
        predicate: #Predicate { $0.scope == scopeKey && $0.kind == kindValue }))
    } else {
      records = try storedRecords(scopeKey)
    }
    return try records.map(entry)
  }

  func projection(scope: LocalAccountScope) throws -> LocalLibraryProjection {
    let records = try storedRecords(scope.storageKey)
    let notes = try decodedNotes(storedNotes(scope.storageKey))
    return try LocalLibraryProjection(
      entries: records.map(entry), progressNotes: notes.diamonds,
      coloringPageProgressNotes: notes.coloring,
      hasSnapshot: account(scope.storageKey)?.hasSnapshot == true,
      pendingCount: records.reduce(0) { $0 + ($1.activeData == nil ? 0 : 1) }
        + mediumAttempts(scope: scope).count)
  }

  func mediumAttempts(scope: LocalAccountScope) throws -> [PageMediumAttempt] {
    try storedMediumAttempts(scope.storageKey).map {
      try decoder.decode(PageMediumAttempt.self, from: $0.attemptData)
    }.sorted { $0.pageID < $1.pageID }
  }

  func saveMediumAttempt(
    _ attempt: PageMediumAttempt, scope: LocalAccountScope, replacing: UUID? = nil
  ) throws {
    guard try !hasPendingRemoval(scope: scope) else { throw LocalLibraryError.storageUnavailable }
    let key = LocalRecordKey(kind: .page, id: attempt.pageID)
    guard let page = try record(scope.storageKey, key), page.activeData == nil,
      page.conflictValue == nil else { throw LocalLibraryError.conflict }
    try verify(try entry(page).item, scope: scope)
    let existing = try storedMediumAttempts(scope.storageKey).first { $0.pageID == attempt.pageID }
    if let existing {
      let previous = try decoder.decode(PageMediumAttempt.self, from: existing.attemptData)
      guard previous.id == replacing, previous.state == .conflict,
        attempt.base.mediums == previous.current?.mediumIDs else {
        throw PageMediumSaveError.recoveryRequired
      }
      existing.attemptData = try encoder.encode(attempt)
    } else {
      guard replacing == nil else { throw PageMediumSaveError.recoveryRequired }
      context.insert(LocalOnlineMediumAttempt(
        scope: scope, attempt: attempt, data: try encoder.encode(attempt)))
    }
    try commit()
  }

  func recordMediumOutcome(_ attempt: PageMediumAttempt, scope: LocalAccountScope) throws {
    guard let stored = try storedMediumAttempts(scope.storageKey).first(where: {
      $0.pageID == attempt.pageID
    }), try decoder.decode(PageMediumAttempt.self, from: stored.attemptData).id == attempt.id else {
      throw PageMediumSaveError.recoveryRequired
    }
    let encodedAttempt = try encoder.encode(attempt)
    let currentRecord: LocalStoredRecord?
    let currentData: Data?
    if let current = attempt.current {
      guard current.id == attempt.pageID else { throw LocalLibraryError.invalidValue }
      try verify(.page(current), scope: scope)
      currentRecord = try record(scope.storageKey, LocalRecordKey(kind: .page, id: current.id))
      guard currentRecord?.activeData == nil else { throw LocalLibraryError.conflict }
      currentData = try encoder.encode(current)
    } else {
      currentRecord = nil
      currentData = nil
    }
    do {
      try context.transaction {
        stored.attemptData = encodedAttempt
        if let currentRecord, let currentData { currentRecord.serverData = currentData }
        try context.save()
      }
    } catch {
      context.rollback()
      throw error
    }
  }

  func acceptMediumAttempt(
    _ attempt: PageMediumAttempt, record page: ColoringPageRecord, scope: LocalAccountScope
  ) throws {
    guard page.id == attempt.pageID else { throw LocalLibraryError.invalidValue }
    try verify(.page(page), scope: scope)
    guard let journal = try storedMediumAttempts(scope.storageKey).first(where: {
      $0.pageID == attempt.pageID
    }), try decoder.decode(PageMediumAttempt.self, from: journal.attemptData).id == attempt.id else {
      throw PageMediumSaveError.recoveryRequired
    }
    let key = LocalRecordKey(kind: .page, id: page.id)
    guard let stored = try record(scope.storageKey, key), stored.activeData == nil else {
      throw LocalLibraryError.conflict
    }
    let data = try encoder.encode(page)
    do {
      try context.transaction {
        stored.serverData = data
        stored.parentID = page.book
        stored.conflictValue = nil
        context.delete(journal)
        try context.save()
      }
    } catch {
      context.rollback()
      throw error
    }
  }

  func discardMediumAttempt(_ attempt: PageMediumAttempt, scope: LocalAccountScope) throws {
    guard let stored = try storedMediumAttempts(scope.storageKey).first(where: {
      $0.pageID == attempt.pageID
    }) else { throw PageMediumSaveError.recoveryRequired }
    let saved = try decoder.decode(PageMediumAttempt.self, from: stored.attemptData)
    guard saved.id == attempt.id, saved.state != .awaitingReceipt else {
      throw PageMediumSaveError.recoveryRequired
    }
    context.delete(stored)
    try commit()
  }

  private func storedMediumAttempts(_ scopeKey: String) throws -> [LocalOnlineMediumAttempt] {
    try context.fetch(FetchDescriptor<LocalOnlineMediumAttempt>(
      predicate: #Predicate { $0.scope == scopeKey }))
  }

  func entry(scope: LocalAccountScope, key: LocalRecordKey) throws -> LocalLibraryEntry? {
    guard let stored = try record(scope.storageKey, key) else { return nil }
    return try entry(stored)
  }

  func notes(scope: LocalAccountScope) throws
    -> (diamonds: [DiamondProgressNoteRecord], coloring: [ColoringProgressNoteRecord])
  {
    try decodedNotes(storedNotes(scope.storageKey))
  }

  func ingestNote(_ note: DiamondProgressNoteRecord, scope: LocalAccountScope) throws {
    guard try record(scope.storageKey, LocalRecordKey(kind: .project, id: note.project)) != nil
    else { throw LocalLibraryError.wrongAccount }
    try upsertNote(
      key: "diamond:\(note.id)", kind: "diamond", parentID: note.project,
      data: encoder.encode(note), scope: scope)
  }

  func ingestNote(_ note: ColoringProgressNoteRecord, scope: LocalAccountScope) throws {
    guard note.user == scope.userID,
      try record(scope.storageKey, LocalRecordKey(kind: .page, id: note.page)) != nil
    else { throw LocalLibraryError.wrongAccount }
    try upsertNote(
      key: "coloring:\(note.id)", kind: "coloring", parentID: note.page,
      data: encoder.encode(note), scope: scope)
  }

  func removeNote(kind: LocalNoteKind, id: String, scope: LocalAccountScope) throws {
    let key = "\(scope.storageKey)|\(kind.rawValue):\(id)"
    var descriptor = FetchDescriptor<LocalStoredNote>(predicate: #Predicate { $0.key == key })
    descriptor.fetchLimit = 1
    if let note = try context.fetch(descriptor).first {
      context.delete(note)
      try commit()
    }
  }

  private func upsertNote(
    key: String, kind: String, parentID: String, data: Data, scope: LocalAccountScope
  ) throws {
    let scopeKey = scope.storageKey
    let storageKey = "\(scopeKey)|\(key)"
    var descriptor = FetchDescriptor<LocalStoredNote>(
      predicate: #Predicate { $0.key == storageKey })
    descriptor.fetchLimit = 1
    if let stored = try context.fetch(descriptor).first {
      stored.recordData = data
      stored.parentID = parentID
    } else {
      context.insert(LocalStoredNote(
        key: storageKey, scope: scopeKey, kind: kind, recordData: data,
        parentID: parentID))
    }
    try commit()
  }

  @discardableResult
  func queueEdit(
    scope: LocalAccountScope, key: LocalRecordKey,
    patch: [String: LocalJSONValue], operationID: UUID = UUID(), expectedPageUpdate: String? = nil
  ) throws -> LocalLibraryEntry {
    guard try !hasPendingRemoval(scope: scope) else { throw LocalLibraryError.storageUnavailable }
    guard !patch.isEmpty else { throw LocalLibraryError.invalidValue }
    guard patch.keys.allSatisfy({ Self.allowedFields[key.kind]?.contains($0) == true }) else {
      throw LocalLibraryError.unsupportedField
    }
    guard let stored = try record(scope.storageKey, key) else {
      throw LocalLibraryError.missingRecord
    }
    let onlineAttempts = try mediumAttempts(scope: scope)
    guard key.kind != .page || !onlineAttempts.contains(where: {
      $0.pageID == key.id
    }) else { throw PageMediumSaveError.recoveryRequired }
    guard stored.conflictValue == nil else { throw LocalLibraryError.conflict }
    let visible = try visibleObject(stored)
    if let expectedPageUpdate {
      guard key.kind == .page, stored.activeData == nil,
        visible["updated"] as? String == expectedPageUpdate else { throw LocalLibraryError.conflict }
    }
    _ = try overlay(visible, with: patch, kind: key.kind).validated(as: key.kind, decoder: decoder)
    let fields = baselineFields(for: key.kind, patch: patch)
    let base = try values(for: fields, in: visible)

    if stored.activeData == nil {
      let operation = LocalPendingOperation(id: operationID, key: key, base: base, patch: patch)
      stored.activeData = try encoder.encode(operation)
    } else {
      var queued = try queuedEdits(stored)
      let lifecycle = key.kind.lifecycleFields
      let statusOperationID = key.kind == .page && patch["status"] != nil ? operationID : nil
      if let last = queued.last,
        Set(last.patch.keys).isDisjoint(with: lifecycle)
          || Set(patch.keys).isDisjoint(with: lifecycle)
      {
        let merged = QueuedLibraryEdit(
          operationID: statusOperationID ?? last.operationID,
          base: last.base.merging(base) { first, _ in first },
          patch: last.patch.merging(patch) { _, newest in newest })
        queued[queued.count - 1] = merged
      } else {
        queued.append(QueuedLibraryEdit(operationID: statusOperationID, base: base, patch: patch))
      }
      try saveQueuedEdits(queued, in: stored)
    }
    try commit()
    return try entry(stored)
  }

  func pendingOperations(scope: LocalAccountScope) throws -> [LocalPendingOperation] {
    try fetchPendingOperations(scope: scope.storageKey)
  }

  func nextPendingOperation(scope: LocalAccountScope) throws -> LocalPendingOperation? {
    try fetchPendingOperations(scope: scope.storageKey, limit: 1).first
  }

  private func fetchPendingOperations(
    scope: String, limit: Int? = nil
  ) throws -> [LocalPendingOperation] {
    var descriptor = FetchDescriptor<LocalStoredRecord>(
      predicate: #Predicate {
        $0.scope == scope && $0.activeData != nil && $0.conflictValue == nil
      },
      sortBy: [SortDescriptor(\.key)])
    if let limit { descriptor.fetchLimit = limit }
    return try context.fetch(descriptor).compactMap { stored in
      guard let data = stored.activeData else { return nil }
      return try decoder.decode(LocalPendingOperation.self, from: data)
    }
  }

  func pendingCount(scope: LocalAccountScope) throws -> Int {
    let scopeKey = scope.storageKey
    return try context.fetchCount(FetchDescriptor<LocalStoredRecord>(
      predicate: #Predicate { $0.scope == scopeKey && $0.activeData != nil }))
      + mediumAttempts(scope: scope).count
  }

  func conflictChanges(scope: LocalAccountScope, key: LocalRecordKey) throws
    -> [LocalConflictChange]
  {
    guard let stored = try record(scope.storageKey, key),
      stored.conflictValue == LocalConflict.changedOnServer.rawValue,
      let activeData = stored.activeData
    else { return [] }
    let active = try decoder.decode(LocalPendingOperation.self, from: activeData)
    let desired = try pendingPatch(stored, active: active)
    let baseline = try queuedEdits(stored).reduce(into: [String: LocalJSONValue]()) {
      $0.merge($1.base) { _, newer in newer }
    }
    let fields = Set(desired.keys).union(active.base.keys).union(baseline.keys)
    let server = try jsonObject(stored.serverData)
    let current = try values(for: Array(fields), in: server)
    return fields.sorted().compactMap { field in
      guard let local = desired[field] ?? baseline[field] ?? active.base[field],
        let server = current[field], local != server
      else {
        return nil
      }
      return LocalConflictChange(
        field: field, local: local, server: server,
        isComparisonOnly: desired[field] == nil)
    }
  }

  @discardableResult
  func acknowledge(
    scope: LocalAccountScope, operationID: UUID, record item: LibraryItem
  ) throws -> LocalAcknowledgeResult {
    try verify(item, scope: scope)
    guard let stored = try record(scope.storageKey, item.localRecordKey),
      let activeData = stored.activeData
    else { return LocalAcknowledgeResult(entry: nil, conflictTransition: nil) }
    let active = try decoder.decode(LocalPendingOperation.self, from: activeData)
    guard active.id == operationID else {
      return LocalAcknowledgeResult(entry: try entry(stored), conflictTransition: nil)
    }
    let serverData = try data(for: item)
    let queued = try queuedEdits(stored)
    let server = try jsonObject(serverData)
    var promoted: LocalPendingOperation?
    var conflictTransition: LocalConflictTransition?
    var consumed = 0
    for edit in queued {
      consumed += 1
      let fields = baselineFields(for: active.key.kind, patch: edit.patch)
      let serverValues = try values(for: fields, in: server)
      let remaining = edit.patch.filter { field, value in
        serverValues[field] != value && serverValues[field] != storedDateValue(value, field: field)
      }
      if remaining.isEmpty { continue }

      let changedFields = fields.filter { field in
        guard let expected = edit.base[field], let actual = serverValues[field] else { return true }
        if expected == actual { return false }
        // Legacy overlays used the unexpanded request string after a date write.
        return actual != storedDateValue(expected, field: field)
      }
      // Only the server knows whether a follow-up status edit can cross a generated finish date.
      let checkGeneratedDateOnServer = active.key.kind == .page && changedFields == ["completed_at"]
        && remaining.count == 1 && remaining["status"] != nil
        && edit.base["status"] == .string("completed")
        && (edit.base["completed_at"] == .null || edit.base["completed_at"] == .string(""))
      if !changedFields.isEmpty && !checkGeneratedDateOnServer {
        conflictTransition = LocalConflictTransition(key: active.key, fieldCount: remaining.count)
      }
      promoted = LocalPendingOperation(
        id: edit.operationID ?? UUID(), key: active.key,
        base: changedFields.isEmpty ? serverValues : edit.base, patch: remaining)
      break
    }

    let promotedData = try promoted.map { try encoder.encode($0) }
    try saveQueuedEdits(Array(queued.dropFirst(consumed)), in: stored)
    stored.serverData = serverData
    stored.activeData = promotedData
    stored.conflictValue = conflictTransition == nil ? nil : LocalConflict.changedOnServer.rawValue
    try commit()
    return LocalAcknowledgeResult(
      entry: try entry(stored), conflictTransition: conflictTransition)
  }

  @discardableResult
  func recordConflict(
    scope: LocalAccountScope, operationID: UUID, server item: LibraryItem
  ) throws -> LocalLibraryEntry? {
    try verify(item, scope: scope)
    guard let stored = try record(scope.storageKey, item.localRecordKey),
      let activeData = stored.activeData
    else { return nil }
    let active = try decoder.decode(LocalPendingOperation.self, from: activeData)
    guard active.id == operationID else { return try entry(stored) }
    stored.serverData = try data(for: item)
    stored.conflictValue = LocalConflict.changedOnServer.rawValue
    try commit()
    return try entry(stored)
  }

  func markRejected(scope: LocalAccountScope, operationID: UUID, key: LocalRecordKey) throws {
    guard let stored = try record(scope.storageKey, key),
      let activeData = stored.activeData,
      try decoder.decode(LocalPendingOperation.self, from: activeData).id == operationID
    else { return }
    stored.conflictValue = LocalConflict.rejectedByServer.rawValue
    try commit()
  }

  @discardableResult
  func resolveConflict(
    scope: LocalAccountScope, key: LocalRecordKey, retainLocal: Bool
  ) throws -> LocalLibraryEntry? {
    guard let stored = try record(scope.storageKey, key), stored.conflictValue != nil else {
      return nil
    }
    if stored.conflictValue == LocalConflict.deletedOnServer.rawValue {
      guard !retainLocal else { throw LocalLibraryError.missingRecord }
      context.delete(stored)
      try commit()
      return nil
    }
    if stored.conflictValue == LocalConflict.rejectedByServer.rawValue, retainLocal {
      throw LocalLibraryError.conflict
    }
    var rebased: [QueuedLibraryEdit] = []
    if retainLocal, let activeData = stored.activeData {
      let active = try decoder.decode(LocalPendingOperation.self, from: activeData)
      let queued = try queuedEdits(stored)
      var visible = try jsonObject(stored.serverData)
      for patch in [active.patch] + queued.map(\.patch) {
        let current = try values(for: Array(patch.keys), in: visible)
        let desired = patch.filter { field, value in
          current[field] != value && current[field] != storedDateValue(value, field: field)
        }
        guard !desired.isEmpty else { continue }
        let base = try values(for: baselineFields(for: key.kind, patch: desired), in: visible)
        rebased.append(QueuedLibraryEdit(base: base, patch: desired))
        visible = try overlay(visible, with: desired, kind: key.kind)
      }
    }
    let replacement = try rebased.first.map { edit in
      try encoder.encode(LocalPendingOperation(id: UUID(), key: key, base: edit.base, patch: edit.patch))
    }
    try saveQueuedEdits(Array(rebased.dropFirst()), in: stored)
    stored.activeData = replacement
    stored.conflictValue = nil
    try commit()
    return try entry(stored)
  }

  func photoReviews(scope: LocalAccountScope) throws -> Set<LocalRecordKey> {
    let scopeKey = scope.storageKey
    return Set(try context.fetch(FetchDescriptor<LocalPhotoReview>(
      predicate: #Predicate { $0.scope == scopeKey }
    )).map { LocalRecordKey(kind: .page, id: $0.pageID) })
  }

  func setPhotoReview(id: String, required: Bool, scope: LocalAccountScope) throws {
    guard try !hasPendingRemoval(scope: scope) else { throw LocalLibraryError.storageUnavailable }
    let key = "\(scope.storageKey)|\(id)"
    let reviews = try context.fetch(FetchDescriptor<LocalPhotoReview>(
      predicate: #Predicate { $0.key == key }))
    if required, reviews.isEmpty {
      context.insert(LocalPhotoReview(scope: scope.storageKey, pageID: id))
    } else if !required {
      for review in reviews { context.delete(review) }
    }
    try commit()
  }

  func removeScope(_ scope: LocalAccountScope) throws {
    let key = scope.storageKey
    do {
      try context.transaction {
        for record in try storedRecords(key) { context.delete(record) }
        for note in try storedNotes(key) { context.delete(note) }
        for attempt in try storedMediumAttempts(key) { context.delete(attempt) }
        for review in try context.fetch(FetchDescriptor<LocalPhotoReview>(
          predicate: #Predicate { $0.scope == key })) { context.delete(review) }
        if let account = try account(key) { context.delete(account) }
        try context.save()
      }
    } catch {
      context.rollback()
      throw error
    }
  }

  func beginRemoval(scope: LocalAccountScope) throws {
    if try pendingRemoval(scope: scope) == nil {
      context.insert(LocalPendingRemoval(scope: scope))
      try commit()
    }
  }

  func pendingRemovals() throws -> [LocalAccountScope] {
    try context.fetch(FetchDescriptor<LocalPendingRemoval>()).map { marker in
      guard let backendURL = URL(string: marker.backendURL) else {
        throw LocalLibraryError.invalidValue
      }
      let scope = LocalAccountScope(backendURL: backendURL, userID: marker.userID)
      guard scope.storageKey == marker.scope else { throw LocalLibraryError.invalidValue }
      return scope
    }
  }

  func finishRemoval(scope: LocalAccountScope) throws {
    if let marker = try pendingRemoval(scope: scope) {
      context.delete(marker)
      try commit()
    }
  }

  private func hasPendingRemoval(scope: LocalAccountScope) throws -> Bool {
    try pendingRemoval(scope: scope) != nil
  }

  private func pendingRemoval(scope: LocalAccountScope) throws -> LocalPendingRemoval? {
    let scopeKey = scope.storageKey
    var descriptor = FetchDescriptor<LocalPendingRemoval>(
      predicate: #Predicate { $0.scope == scopeKey })
    descriptor.fetchLimit = 1
    return try context.fetch(descriptor).first
  }

  func removeConfirmed(scope: LocalAccountScope, key: LocalRecordKey) throws {
    let scopeKey = scope.storageKey
    let matching = try record(scopeKey, key)
    var children: [LocalStoredRecord] = []
    if key.kind == .book {
      let pageKind = LocalRecordKind.page.rawValue
      let bookID = key.id
      children = try context.fetch(FetchDescriptor<LocalStoredRecord>(
        predicate: #Predicate {
          $0.scope == scopeKey && $0.kind == pageKind && $0.parentID == bookID
        }))
    }
    let recordsToDelete = [matching].compactMap { $0 } + children
    guard recordsToDelete.allSatisfy({ $0.activeData == nil }) else {
      throw LocalLibraryError.conflict
    }
    let noteKind = key.kind == .project ? "diamond" : "coloring"
    let affectedIDs = key.kind == .book ? children.map(\.recordID) : [key.id]
    let matchingNotes = try context.fetch(FetchDescriptor<LocalStoredNote>(
      predicate: #Predicate {
        $0.scope == scopeKey && $0.kind == noteKind && affectedIDs.contains($0.parentID)
      }))
    do {
      try context.transaction {
        for record in recordsToDelete { context.delete(record) }
        for note in matchingNotes { context.delete(note) }
        try context.save()
      }
    } catch {
      context.rollback()
      throw error
    }
  }

  private static let allowedFields: [LocalRecordKind: Set<String>] = [
    .project: [
      "title", "status", "kit_category", "drill_shape", "source_url", "general_notes",
      "date_purchased", "date_received", "date_started", "date_completed",
      "width", "height", "total_diamonds", "color_count", "company", "artist",
    ],
    .book: [
      "title", "series", "status", "date_started", "date_completed",
      "publisher", "illustrator",
      "notes", "is_mystery", "isbn", "book_format", "edition", "publication_year",
      "language", "theme", "source_url", "date_purchased", "date_received",
    ],
    .page: ["status", "revealed_subject", "revealed_at", "started_at", "completed_at"],
  ]

  private func baselineFields(
    for kind: LocalRecordKind, patch: [String: LocalJSONValue]
  ) -> [String] {
    let lifecycle = kind.lifecycleFields
    var fields = Set(patch.keys)
    if !fields.isDisjoint(with: lifecycle) { fields.formUnion(lifecycle) }
    return Array(fields)
  }

  private func entry(_ stored: LocalStoredRecord) throws -> LocalLibraryEntry {
    let object = try visibleObject(stored)
    guard let kind = LocalRecordKind(rawValue: stored.kind) else {
      throw LocalLibraryError.invalidValue
    }
    let item = try object.validated(as: kind, decoder: decoder)
    return LocalLibraryEntry(
      item: item, pending: stored.activeData != nil,
      conflict: stored.conflictValue.flatMap(LocalConflict.init(rawValue:)))
  }

  private func visibleObject(_ stored: LocalStoredRecord) throws -> [String: Any] {
    var object = try jsonObject(stored.serverData)
    guard let activeData = stored.activeData else { return object }
    let active = try decoder.decode(LocalPendingOperation.self, from: activeData)
    for patch in [active.patch] + (try queuedEdits(stored)).map(\.patch) {
      object = try overlay(object, with: patch, kind: active.key.kind)
    }
    return object
  }

  private func queuedEdits(_ stored: LocalStoredRecord) throws -> [QueuedLibraryEdit] {
    guard let data = stored.nextData else { return [] }
    if let edits = try? decoder.decode([QueuedLibraryEdit].self, from: data) { return edits }
    // Earlier builds stored one follow-up patch and its baseline separately.
    let patch = try decoder.decode([String: LocalJSONValue].self, from: data)
    var base = try stored.nextBaseData.map {
      try decoder.decode([String: LocalJSONValue].self, from: $0)
    } ?? [:]
    if let activeData = stored.activeData {
      let active = try decoder.decode(LocalPendingOperation.self, from: activeData)
      let field = active.key.kind.completionDateField
      // Older project and book date overlays omitted the status their own save would derive.
      if active.patch["status"] == nil,
        case .string(let day) = active.patch[field],
        base[field] == .string(day),
        case .string(let status) = active.base["status"], base["status"] == .string(status),
        DetailDateOnly.day(day) != nil
      {
        let previousDay: String?
        if case .string(let saved) = active.base[field] { previousDay = DetailDateOnly.day(saved) }
        else { previousDay = nil }
        base["status"] = .string(CompletionLifecycle.status(
          status, hasNewDate: DetailDateOnly.day(day) != previousDay))
      }
    }
    return [QueuedLibraryEdit(base: base, patch: patch)]
  }

  private func saveQueuedEdits(_ edits: [QueuedLibraryEdit], in stored: LocalStoredRecord) throws {
    stored.nextData = edits.isEmpty ? nil : try encoder.encode(edits)
    stored.nextBaseData = nil
  }

  private func pendingPatch(
    _ stored: LocalStoredRecord, active: LocalPendingOperation?
  ) throws -> [String: LocalJSONValue] {
    try queuedEdits(stored).reduce(into: active?.patch ?? [:]) {
      $0.merge($1.patch) { _, newest in newest }
    }
  }

  private func decodedNotes(_ notes: [LocalStoredNote]) throws
    -> (diamonds: [DiamondProgressNoteRecord], coloring: [ColoringProgressNoteRecord])
  {
    var diamonds: [DiamondProgressNoteRecord] = []
    var coloring: [ColoringProgressNoteRecord] = []
    for note in notes {
      if note.kind == "diamond" {
        diamonds.append(try decoder.decode(DiamondProgressNoteRecord.self, from: note.recordData))
      } else {
        coloring.append(try decoder.decode(ColoringProgressNoteRecord.self, from: note.recordData))
      }
    }
    return (diamonds, coloring)
  }

  private func verify(_ item: LibraryItem, scope: LocalAccountScope) throws {
    switch item {
    case .diamond(let record):
      guard record.user == scope.userID else { throw LocalLibraryError.wrongAccount }
    case .book(let record):
      guard record.user == scope.userID else { throw LocalLibraryError.wrongAccount }
    case .page(let page):
      let parentKey = LocalRecordKey(kind: .book, id: page.book)
      guard let parent = try record(scope.storageKey, parentKey),
        try decoder.decode(ColoringBookRecord.self, from: parent.serverData).user == scope.userID
      else { throw LocalLibraryError.wrongAccount }
    }
  }

  private func data(for item: LibraryItem) throws -> Data {
    switch item {
    case .diamond(let record): try encoder.encode(record)
    case .book(let record): try encoder.encode(record)
    case .page(let record): try encoder.encode(record)
    }
  }

  private func jsonObject(_ data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw LocalLibraryError.invalidValue
    }
    return object
  }

  private func overlay(
    _ object: [String: Any], with patch: [String: LocalJSONValue], kind: LocalRecordKind
  ) throws -> [String: Any] {
    let projectedPatch = Dictionary(uniqueKeysWithValues: patch.map { field, value in
      (field, storedDateValue(value, field: field))
    })
    let data = try encoder.encode(projectedPatch)
    guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw LocalLibraryError.invalidValue
    }
    var projected = object.merging(values) { _, new in new }
    let field = kind.completionDateField
    if let day = DetailDateOnly.day(values[field] as? String), let status = projected["status"] as? String {
      projected["status"] = CompletionLifecycle.status(
        status, hasNewDate: day != DetailDateOnly.day(object[field] as? String))
    }
    return projected
  }

  private func storedDateValue(_ value: LocalJSONValue, field: String) -> LocalJSONValue {
    guard field.hasPrefix("date_") || ["started_at", "completed_at", "revealed_at"].contains(field),
      case .string(let day) = value, day.count == 10, DetailDateOnly.day(day) != nil
    else { return value }
    return .string(day + " 00:00:00.000Z")
  }

  private func values(
    for fields: [String], in object: [String: Any]
  ) throws -> [String: LocalJSONValue] {
    var result: [String: LocalJSONValue] = [:]
    for field in fields {
      let data = try JSONSerialization.data(withJSONObject: [field: object[field] ?? NSNull()])
      result[field] = try decoder.decode([String: LocalJSONValue].self, from: data)[field]
    }
    return result
  }

  private func storageKey(scope: String, key: LocalRecordKey) -> String {
    "\(scope)|\(key.kind.rawValue)|\(key.id)"
  }

  private func record(_ scope: String, _ key: LocalRecordKey) throws -> LocalStoredRecord? {
    let storageKey = storageKey(scope: scope, key: key)
    var descriptor = FetchDescriptor<LocalStoredRecord>(
      predicate: #Predicate { $0.key == storageKey })
    descriptor.fetchLimit = 1
    return try context.fetch(descriptor).first
  }

  private func storedRecords(_ scope: String) throws -> [LocalStoredRecord] {
    try context.fetch(FetchDescriptor<LocalStoredRecord>(
      predicate: #Predicate { $0.scope == scope }))
  }

  private func storedNotes(_ scope: String) throws -> [LocalStoredNote] {
    try context.fetch(FetchDescriptor<LocalStoredNote>(
      predicate: #Predicate { $0.scope == scope }))
  }

  private func account(_ scope: String) throws -> LocalStoredAccount? {
    var descriptor = FetchDescriptor<LocalStoredAccount>(
      predicate: #Predicate { $0.scope == scope })
    descriptor.fetchLimit = 1
    return try context.fetch(descriptor).first
  }

  private func commit() throws {
    do { try context.save() }
    catch {
      context.rollback()
      throw error
    }
  }
}

private extension URL {
  func setResourceValues(excludedFromBackup: Bool) throws {
    var mutable = self
    var values = URLResourceValues()
    values.isExcludedFromBackup = excludedFromBackup
    try mutable.setResourceValues(values)
  }
}

private extension Dictionary where Key == String, Value == Any {
  func validated(as kind: LocalRecordKind, decoder: JSONDecoder) throws -> LibraryItem {
    let data = try JSONSerialization.data(withJSONObject: self)
    switch kind {
    case .project: return .diamond(try decoder.decode(DiamondProjectRecord.self, from: data))
    case .book: return .book(try decoder.decode(ColoringBookRecord.self, from: data))
    case .page: return .page(try decoder.decode(ColoringPageRecord.self, from: data))
    }
  }
}
