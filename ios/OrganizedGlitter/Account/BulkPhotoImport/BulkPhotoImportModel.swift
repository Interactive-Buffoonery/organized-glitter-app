import Foundation
import Observation

@MainActor
@Observable
final class BulkPhotoImportModel {
  private let library: LibrarySession
  private var input: BulkPhotoInput?
  private(set) var rows: [BulkPhotoReviewRow] = []
  private(set) var busy = false
  private(set) var hasResult = false
  private(set) var issue: String?
  private(set) var attempted = 0
  private(set) var total = 0
  private(set) var targets: [BulkPhotoTargetKind: [BulkPhotoTarget]] = [:]
  private var labels: [BulkPhotoTargetKind: [String: String]] = [:]

  init(library: LibrarySession) { self.library = library }

  var isConnected: Bool { library.isActive && library.connectionAvailable != false }
  var hasUnconfirmed: Bool { rows.contains { $0.outcome == .unconfirmed } }

  private var unconfirmedTargets: Set<LocalRecordKey> {
    Set(rows.filter { $0.outcome == .unconfirmed }.compactMap { row in
      guard let type = row.type, let id = row.targetID else { return nil }
      return LocalRecordKey(kind: type.kind.localKind, id: id)
    })
  }

  var selectedCount: Int { importableIndices.count }
  var importedCount: Int { rows.filter { $0.outcome == .imported }.count }
  var failedCount: Int {
    rows.filter {
      if case .failed = $0.outcome { return true }
      return $0.source.inputIssue != nil
    }.count
  }
  var skippedCount: Int {
    rows.filter {
      if case .skipped = $0.outcome { return true }
      return $0.outcome == .pending && !$0.included && $0.source.inputIssue == nil
    }.count
  }
  var unconfirmedCount: Int { rows.filter { $0.outcome == .unconfirmed }.count }
  var remainingCount: Int { rows.filter { $0.outcome == .pending && $0.included }.count }

  private var importableIndices: [Int] {
    let blocked = unconfirmedTargets
    return rows.indices.filter { index in
      let row = rows[index]
      guard row.canImport, let type = row.type, let id = row.targetID else { return false }
      return !blocked.contains(LocalRecordKey(kind: type.kind.localKind, id: id))
    }
  }

  func label(kind: BulkPhotoTargetKind, id: String) -> String {
    labels[kind]?[id] ?? "Choose a record"
  }

  func setIssue(_ message: String) { issue = message }

  func analyze(_ selection: BulkPhotoInput.Selection) async {
    guard !busy, !hasUnconfirmed else { return }
    busy = true
    issue = nil
    input = nil
    rows = []
    hasResult = false
    defer { busy = false }

    do {
      let task = Task.detached(priority: .userInitiated) { try BulkPhotoInput.load(selection) }
      let input = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      try Task.checkCancellation()
      try await library.refreshLibrarySnapshot(schedulePendingSync: false)
      try Task.checkCancellation()
      guard library.isActive else { return }
      let targets = BulkPhotoTarget.ownedTargets(library.items, userID: library.userID,
        books: library.ownedBookTitles())
      let matchTask = Task.detached(priority: .userInitiated) {
        try BulkPhotoMatcher(targets: targets).rows(for: input)
      }
      let matched = try await withTaskCancellationHandler {
        try await matchTask.value
      } onCancel: {
        matchTask.cancel()
      }
      try Task.checkCancellation()
      guard library.isActive else { return }

      self.targets = Dictionary(grouping: targets, by: \.kind).mapValues {
        $0.sorted { first, second in
          let order = first.label.localizedStandardCompare(second.label)
          return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
      }
      labels = self.targets.mapValues { records in
        let counts = records.reduce(into: [String: Int]()) { $0[$1.label, default: 0] += 1 }
        return Dictionary(uniqueKeysWithValues: records.map { record in
          (record.id, counts[record.label] == 1 ? record.label : "\(record.label) (\(record.id))")
        })
      }
      rows = matched
      self.input = input
    } catch {
      if Task.isCancelled || error as? APIError == .cancelled { return }
      issue = (error as? BulkPhotoInputError)?.message ?? error.userMessage(
        permission: "You don’t have access to this library.", fallback: "Could not prepare the selected photos.")
    }
  }

  func changeType(_ id: Int, to type: BulkPhotoTargetType?) {
    guard !busy, rows.indices.contains(id), rows[id].type != type else { return }
    let keepsTarget = rows[id].type?.kind == type?.kind
    rows[id].type = type
    if !keepsTarget { rows[id].targetID = nil }
    resetReview(id)
  }

  func changeTarget(_ id: Int, to target: String) {
    guard !busy, rows.indices.contains(id) else { return }
    rows[id].targetID = target
    resetReview(id)
  }

  func include(_ id: Int, _ included: Bool) {
    guard !busy, rows.indices.contains(id) else { return }
    rows[id].included = included
  }

  func approveCover(_ id: Int, filename: String?) {
    guard !busy, rows.indices.contains(id) else { return }
    rows[id].approvedCover = filename?.nonEmpty
    rows[id].included = rows[id].overwrite
  }

  func savedCover(_ row: BulkPhotoReviewRow) -> String? {
    guard let type = row.type, type.isCover, let id = row.targetID else { return nil }
    if let approved = row.approvedCover { return approved }
    let key = LocalRecordKey(kind: type.kind.localKind, id: id)
    switch library.items.first(where: { $0.localRecordKey == key }) {
    case .diamond(let project) where project.user == library.userID: return project.image?.nonEmpty
    case .book(let book) where book.user == library.userID: return book.coverImage?.nonEmpty
    default: return nil
    }
  }

  private func resetReview(_ id: Int) {
    rows[id].included = false
    rows[id].approvedCover = nil
    rows[id].reason = "Manually selected"
    rows[id].outcome = .pending
  }

  func importSelected() async {
    guard !busy, isConnected, let input else { return }
    let selected = importableIndices
    guard !selected.isEmpty else { return }
    busy = true
    issue = nil
    attempted = 0
    total = selected.count
    defer {
      withExtendedLifetime(input) {}
      busy = false
    }

    do {
      try await library.withBulkPhotoWriteBatch {
        for index in selected {
          guard !Task.isCancelled, isConnected else { break }
          attempted += 1
          let attempt = try await importRow(at: index)
          rows[index].outcome = attempt.outcome
          if attempt.stop { break }
        }
      }
      hasResult = true
    } catch {
      if Task.isCancelled || error as? APIError == .cancelled { return }
      issue = message(for: error)
    }
  }

  private func importRow(at index: Int) async throws -> (outcome: BulkPhotoReviewRow.Outcome, stop: Bool) {
    let row = rows[index]
    guard let url = row.source.url, let type = row.type, let id = row.targetID else {
      return (.skipped("Choose a photo and record to include."), false)
    }

    let photo: ProcessedDetailPhoto
    do {
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      photo = try await DetailPhotoProcessor.process(data: data, contentTypeIdentifier: nil,
        originalFileName: row.source.filename)
      try await library.checkBulkPhotoTarget(type: type, id: id, overwrite: row.overwrite)
    } catch let skip as BulkPhotoSkip {
      return (.skipped(skip.message), false)
    } catch is CancellationError {
      return (.pending, true)
    } catch APIError.cancelled {
      return (.pending, true)
    } catch {
      let apiError = error as? APIError
      return (.failed((error as? DetailPhotoProcessingError)?.message ?? message(for: error)),
        shouldStop(apiError) || apiError?.leavesWriteUncertain == true)
    }

    do {
      try await library.writeBulkPhoto(
        photo, type: type, id: id, date: row.date, note: row.note, expectedCover: row.approvedCover ?? "")
      return (.imported, false)
    } catch let error as CoverAlbumError {
      return (.failed(error.message), false)
    } catch APIError.conflict where type.isCover {
      rows[index].approvedCover = nil
      rows[index].included = false
      return (.failed("The cover changed. Review the current photo before importing again."), false)
    } catch let error as APIError {
      if error == .unauthenticated || ((type == .pagePhoto || type == .projectCover) && error == .forbidden) {
        rows[index].outcome = .failed(message(for: error))
        throw error
      }
      if error.leavesWriteUncertain { return (.unconfirmed, true) }
      return (.failed(message(for: error)), shouldStop(error))
    } catch let error as LibrarySessionError {
      return (.failed(message(for: error)), false)
    } catch let error as PageMediumSaveError {
      return (.failed(message(for: error)), false)
    } catch {
      return (.unconfirmed, true)
    }
  }

  private func shouldStop(_ error: APIError?) -> Bool {
    error == .unauthenticated || error == .emailUnverified
  }

  private func message(for error: Error) -> String {
    error.userMessage(permission: "This record can’t be changed in your account.",
      fallback: "The photo could not be imported.")
  }
}

private extension BulkPhotoTargetKind {
  var localKind: LocalRecordKind {
    switch self {
    case .project: .project
    case .book: .book
    case .page: .page
    }
  }
}

struct BulkPhotoSkip: Error {
  let message: String

  init(_ message: String) { self.message = message }
}

extension LibrarySession {
  func checkBulkPhotoTarget(type: BulkPhotoTargetType, id: String, overwrite: Bool) async throws {
    try await checkBulkPhotoAccount()
    switch type.kind {
    case .project:
      let cached: DiamondProjectRecord = try record(collection: "projects", id: id)
      guard cached.user == userID else { throw APIError.forbidden }
      let current: DiamondProjectRecord = try await client.get(collection: "projects", id: id)
      guard current.id == id, current.user == userID else { throw APIError.forbidden }
      if type.isCover, !overwrite, !(current.image ?? "").isEmpty {
        throw BulkPhotoSkip("This project already has a cover.")
      }
    case .book:
      let cached: ColoringBookRecord = try record(collection: "coloring_books", id: id)
      guard cached.user == userID else { throw APIError.forbidden }
      let current: ColoringBookRecord = try await client.get(collection: "coloring_books", id: id)
      guard current.id == id, current.user == userID else { throw APIError.forbidden }
      if !overwrite, !(current.coverImage ?? "").isEmpty {
        throw BulkPhotoSkip("This book already has a cover.")
      }
    case .page:
      let cached: ColoringPageRecord = try record(collection: "coloring_pages", id: id)
      guard ownedBookTitles()[cached.book] != nil else { throw APIError.forbidden }
      let current: ColoringPageRecord = try await client.get(collection: "coloring_pages", id: id)
      guard current.id == id, cached.book == current.book else { throw APIError.forbidden }
      if type == .pagePhoto, current.photos.count >= 99 {
        throw BulkPhotoSkip("This page already has 99 photos.")
      }
    }
  }

  func writeBulkPhoto(
    _ photo: ProcessedDetailPhoto, type: BulkPhotoTargetType, id: String, date: String, note: String,
    expectedCover: String = ""
  ) async throws {
    let field: String
    switch type {
    case .bookCover: field = "cover_image"
    case .pagePhoto: field = "photos+"
    case .projectCover, .projectNote, .pageNote: field = "image"
    }
    var fields: [String: String] = [:]
    if type.isNote {
      fields = [type == .projectNote ? "project" : "page": id, "date": date, "content": note]
    }
    let form = PocketBaseMultipartForm(fields: fields, files: [
      PocketBaseMultipartFile(fieldName: field, fileName: photo.fileName,
        contentType: photo.contentType, data: photo.data)
    ])
    switch type {
    case .projectCover:
      _ = try await saveCoverAlbum(projectID: id, .replaceCover(photo), expectedCover: expectedCover)
    case .projectNote:
      let _: DiamondProgressNoteRecord = try await create(collection: "progress_notes", multipart: form)
    case .bookCover:
      let _: ColoringBookRecord = try await update(
        collection: "coloring_books", id: id, multipart: form, checkingBook: .cover(expectedCover))
    case .pagePhoto:
      _ = try await uploadPagePhoto(id: id, multipart: form)
    case .pageNote:
      let _: ColoringProgressNoteRecord = try await create(collection: "coloring_page_progress_notes", multipart: form)
    }
  }

  private func checkBulkPhotoAccount() async throws {
    try Task.checkCancellation()
    guard connectionAvailable != false else { throw APIError.offline }
    guard await client.isAuthenticated(as: userID), isActive else { throw APIError.cancelled }
    try Task.checkCancellation()
  }
}
