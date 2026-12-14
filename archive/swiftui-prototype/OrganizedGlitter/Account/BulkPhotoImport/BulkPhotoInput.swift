import Foundation
import UniformTypeIdentifiers

struct BulkPhotoInputError: LocalizedError {
  let message: String

  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct BulkPhotoSource: Identifiable, Sendable {
  let id: Int
  let path: String
  let url: URL?
  let modified: Date
  let inputIssue: String?

  var filename: String { String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "photo") }
}

final class BulkPhotoInput: Sendable {
  enum Selection: Sendable {
    case folder(URL)
    case zip(URL)

    var url: URL {
      switch self {
      case .folder(let url), .zip(let url): url
      }
    }
  }

  let sources: [BulkPhotoSource]
  let manifests: [String: BulkPhotoManifestEntry]
  private let scratch: URL

  private init(sources: [BulkPhotoSource], manifests: [String: BulkPhotoManifestEntry], scratch: URL) {
    self.sources = sources
    self.manifests = manifests
    self.scratch = scratch
  }

  deinit { try? FileManager.default.removeItem(at: scratch) }

  static func load(_ selection: Selection) throws -> BulkPhotoInput {
    let input = selection.url
    let accessed = input.startAccessingSecurityScopedResource()
    defer { if accessed { input.stopAccessingSecurityScopedResource() } }

    let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
      attributes: [.protectionKey: FileProtectionType.complete])
    do {
      var coordinationError: NSError?
      var result: Result<BulkPhotoInput, Error>?
      NSFileCoordinator().coordinate(readingItemAt: input, options: [], error: &coordinationError) { url in
        result = Result {
          switch selection {
          case .folder: try loadFolder(url, scratch: scratch)
          case .zip: try loadZIP(url, scratch: scratch)
          }
        }
      }
      if let result { return try result.get() }
      throw coordinationError ?? BulkPhotoInputError("Could not open the selected item.")
    } catch {
      try? FileManager.default.removeItem(at: scratch)
      throw error
    }
  }

  private static let manifestLimit = 64 * 1_024 * 1_024
  private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif"]
  private static let imageMIMEs: Set<String> = [
    "image/jpeg", "image/png", "image/gif", "image/webp", "image/heic", "image/heif",
  ]

  private static func isManifest(_ path: String) -> Bool {
    let name = BulkPhotoManifestEntry.basename(path)
    return name == "photo-import.json" || name == "photo-import.csv"
  }

  private static func isImage(_ path: String) -> Bool {
    imageExtensions.contains((path as NSString).pathExtension.lowercased())
  }

  private static func loadZIP(_ url: URL, scratch: URL) throws -> BulkPhotoInput {
    let zip = try BulkPhotoZIP(url: url, isManifest: isManifest)
    var sources: [BulkPhotoSource] = []
    var entries: [BulkPhotoManifestEntry] = []
    let modified = Date()
    for entry in zip.entries where !entry.isDirectory {
      try Task.checkCancellation()
      if isManifest(entry.path) {
        let data = try zip.data(for: entry, limit: manifestLimit)
        entries += try BulkPhotoManifestEntry.parse(data, filename: BulkPhotoManifestEntry.basename(entry.path))
      } else if isImage(entry.path) {
        let data = try zip.data(for: entry, limit: DetailPhotoProcessor.maximumInputBytes)
        sources.append(try stage(data, id: sources.count, path: entry.path, modified: modified, scratch: scratch))
      }
    }
    return try finish(sources, entries: entries, scratch: scratch)
  }

  private static func loadFolder(_ url: URL, scratch: URL) throws -> BulkPhotoInput {
    let manager = FileManager.default
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey, .contentModificationDateKey]
    var scanError: Error?
    guard let files = manager.enumerator(at: url, includingPropertiesForKeys: Array(keys),
      options: [.skipsHiddenFiles], errorHandler: { _, error in
        scanError = error
        return false
      })
    else { throw BulkPhotoInputError("Could not read the selected folder.") }

    let root = url.standardizedFileURL.pathComponents
    var candidates: [(url: URL, path: String, values: URLResourceValues)] = []
    for case let file as URL in files {
      try Task.checkCancellation()
      let values = try file.resourceValues(forKeys: keys)
      if values.isSymbolicLink == true {
        files.skipDescendants()
        continue
      }
      guard values.isRegularFile == true else { continue }
      let components = file.standardizedFileURL.pathComponents
      guard components.starts(with: root) else { continue }
      let path = ([url.lastPathComponent] + components.dropFirst(root.count)).joined(separator: "/")
      if isManifest(path) || isImage(path) || imageMIMEs.contains(values.contentType?.preferredMIMEType ?? "") {
        candidates.append((file, path, values))
      }
    }
    if let scanError { throw scanError }

    var sources: [BulkPhotoSource] = []
    var entries: [BulkPhotoManifestEntry] = []
    let now = Date()
    for candidate in candidates.sorted(by: { $0.path < $1.path }) {
      try Task.checkCancellation()
      if isManifest(candidate.path) {
        let data = try read(candidate.url, limit: manifestLimit,
          limitMessage: "A photo manifest is larger than 64 MiB.")
        entries += try BulkPhotoManifestEntry.parse(data, filename: BulkPhotoManifestEntry.basename(candidate.path))
        continue
      }
      let modified = candidate.values.contentModificationDate ?? now
      let id = sources.count
      do {
        let data = try read(candidate.url, limit: DetailPhotoProcessor.maximumInputBytes,
          limitMessage: DetailPhotoProcessingError.inputTooLarge.message)
        sources.append(try stage(data, id: id, path: candidate.path, modified: modified, scratch: scratch))
      } catch {
        let message = (error as? BulkPhotoInputError)?.message ?? "Could not read or stage this photo."
        sources.append(BulkPhotoSource(id: id, path: candidate.path, url: nil, modified: modified, inputIssue: message))
      }
    }
    return try finish(sources, entries: entries, scratch: scratch)
  }

  private static func read(_ url: URL, limit: Int, limitMessage: String) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    guard try handle.seekToEnd() <= limit else { throw BulkPhotoInputError(limitMessage) }
    try handle.seek(toOffset: 0)
    let data = try handle.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw BulkPhotoInputError(limitMessage) }
    return data
  }

  private static func stage(_ data: Data, id: Int, path: String, modified: Date, scratch: URL) throws -> BulkPhotoSource {
    let destination = scratch.appending(path: String(id))
    try data.write(to: destination, options: [.atomic, .completeFileProtection])
    return BulkPhotoSource(id: id, path: path, url: destination, modified: modified, inputIssue: nil)
  }

  private static func finish(
    _ sources: [BulkPhotoSource], entries: [BulkPhotoManifestEntry], scratch: URL
  ) throws -> BulkPhotoInput {
    let indexed = try BulkPhotoManifestEntry.index(entries, name: "Photo manifest")
    guard !sources.isEmpty else { throw BulkPhotoInputError("No supported photos were found.") }
    return BulkPhotoInput(sources: sources, manifests: indexed, scratch: scratch)
  }
}
