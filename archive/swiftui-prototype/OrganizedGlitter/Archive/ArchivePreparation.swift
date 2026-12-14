import CryptoKit
import Foundation

final class ArchiveWorkspace: Sendable {
  let url: URL

  init() throws {
    var directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
      attributes: [.protectionKey: FileProtectionType.complete])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do { try directory.setResourceValues(values) }
    catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
    url = directory
  }

  deinit { try? FileManager.default.removeItem(at: url) }

  func stage(_ source: URL, at index: Int, maximum: Int) throws -> URL {
    let accessing = source.startAccessingSecurityScopedResource()
    defer { if accessing { source.stopAccessingSecurityScopedResource() } }
    let destination = url.appending(path: "\(index).zip")
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var operationError: Error?
    coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { file in
      do { try Self.copy(file, to: destination, maximum: maximum) }
      catch { operationError = error }
    }
    if let error = operationError ?? coordinationError { throw error }
    return destination
  }

  private static func copy(_ source: URL, to destination: URL, maximum: Int) throws {
    let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true, let size = values.fileSize, size <= maximum
    else { throw ArchiveError.limit }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    try Data().write(to: destination, options: [.completeFileProtection])
    let output = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    var copied = 0
    while let data = try input.read(upToCount: ArchiveLimits.chunk), !data.isEmpty {
      try Task.checkCancellation()
      copied += data.count
      guard copied <= maximum else { throw ArchiveError.limit }
      try output.write(contentsOf: data)
    }
    guard copied == size else { throw ArchiveError.invalidZIP }
  }
}

struct PreparedArchives: Sendable {
  struct File: Identifiable, Sendable {
    let id: Int
    let name: String
    let zip: ArchiveZIP
    let part: ArchivePart?
  }

  let workspace: ArchiveWorkspace
  let files: [File]
  let legacy: LegacyArchive?

  init(urls: [URL]) throws {
    guard !urls.isEmpty, urls.count <= 10_000 else { throw ArchiveError.limit }
    workspace = try ArchiveWorkspace()
    var files: [File] = []
    var legacy: LegacyArchive?
    var numbers = Set<Int>()
    var bytes = 0
    var manifestBytes = 0
    var totalItems = 0
    var itemDigests: [String: String] = [:]
    // Copy provider files to an immutable, private workspace so review and execution see the same bytes.
    for (index, original) in urls.enumerated() {
      try Task.checkCancellation()
      let staged = try workspace.stage(original, at: index,
        maximum: min(ArchiveLimits.zip, ArchiveLimits.expanded - bytes))
      let zip = try ArchiveZIP(url: staged)
      bytes += zip.size
      let data = try zip.data("manifest.json")
      manifestBytes += data.count
      guard manifestBytes <= ArchiveLimits.entry else { throw ArchiveError.limit }
      guard let manifest = try? JSONDecoder().decode(ArchiveObject.self, from: data),
        manifest.text("source") == "organized-glitter", let version = manifest["schemaVersion"]?.int
      else { throw ArchiveError.invalidManifest }
      let part: ArchivePart?
      if version == 3 {
        let candidate = try ArchivePart(manifest, zip: zip)
        guard numbers.insert(candidate.number).inserted else { throw ArchiveError.invalidManifest }
        if let first = files.first?.part {
          guard candidate.backupID == first.backupID, candidate.count == first.count,
            candidate.exportedAt == first.exportedAt
          else { throw ArchiveError.invalidManifest }
        }
        totalItems += candidate.items.count
        guard totalItems <= 200_000 else { throw ArchiveError.limit }
        for item in candidate.items {
          let digest = item.row.text("digest")
          if let existing = itemDigests[item.id], existing != digest {
            throw ArchiveError.invalidManifest
          }
          itemDigests[item.id] = digest
        }
        part = candidate
      } else {
        guard urls.count == 1 else { throw ArchiveError.invalidManifest }
        // The web fingerprints the exact UTF-8 manifest bytes.
        legacy = try LegacyArchive(manifest, availablePaths: Set(zip.entries.keys), fingerprint: SHA256.hash(data: data).archiveHex)
        part = nil
      }
      files.append(File(id: index, name: original.lastPathComponent, zip: zip, part: part))
    }
    self.files = files.sorted { ($0.part?.number ?? 0) < ($1.part?.number ?? 0) }
    self.legacy = legacy
  }

  static func prepare(urls: [URL]) async throws -> Self {
    try await background { try Self(urls: urls) }
  }

  static func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
    let worker = Task.detached(priority: .userInitiated, operation: operation)
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }
}

struct ArchiveRestoreReport {
  var projects = 0
  var books = 0
  var notes = 0
  var created = 0
  var prepared = 0
  var matched = 0
  var photos = 0
  var alreadyAppliedPhotos = 0
  var warnings = 0
  var issueCount = 0
  var issues: [String] = []
  var stopped = false

  mutating func issue(_ message: String) {
    issueCount += 1
    if issues.count < 20 { issues.append(message) }
  }
}
