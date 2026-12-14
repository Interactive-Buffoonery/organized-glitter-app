import Foundation
import UniformTypeIdentifiers

final class ArchiveNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

@MainActor
struct ArchiveTransport {
  enum EndPoint {
    static let capabilities = "/api/archive/capabilities"
    static let item = "/api/archive/v3/restore-item"
    static let projects = "/api/archive/restore-diamond-project"
    static let books = "/api/archive/restore-coloring-book"
    static let pageMetadata = "/api/archive/restore-coloring-page-metadata"
    static let bookMetrics = "/api/archive/reconcile-coloring-book-metrics"
    static let keys = "/api/archive/restore-color-keys"
  }

  let library: LibrarySession

  func get(_ path: String, query: [URLQueryItem] = []) async throws -> ArchiveObject {
    try library.checkArchiveAccess(writing: false)
    let response: ArchiveObject = try await library.client.archiveRequest(
      scope: library.scope, path: path, query: query)
    try library.checkArchiveAccess(writing: false)
    return response
  }

  func mutate(
    _ path: String, method: String = "POST", body: ArchiveObject = [:],
    multipart: PocketBaseMultipartForm? = nil, expectedRevision: Int? = nil
  ) async throws -> ArchiveObject {
    try library.checkArchiveAccess(writing: true)
    let response: ArchiveObject = try await library.client.archiveRequest(
      scope: library.scope, path: path, method: method,
      json: multipart == nil ? body : nil, multipart: multipart, expectedRevision: expectedRevision)
    try library.checkArchiveAccess(writing: true)
    return response
  }

  func rows(
    _ collection: String, filter: String, expand: String? = nil, fields: String? = nil,
    limit: Int = 10_000, byteLimit: Int = ArchiveLimits.entry
  ) async throws -> [ArchiveObject] {
    var page = 1
    var records: [ArchiveObject] = []
    var bytes = 0
    let path = Self.records(collection)
    while true {
      var query = [
        URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "perPage", value: "100"),
        URLQueryItem(name: "filter", value: filter), URLQueryItem(name: "sort", value: "id"),
      ]
      if let expand { query.append(URLQueryItem(name: "expand", value: expand)) }
      if let fields { query.append(URLQueryItem(name: "fields", value: fields)) }
      let result = try await get(path, query: query)
      guard let total = result["totalItems"]?.int, total >= 0, total <= limit,
        let totalPages = result["totalPages"]?.int, totalPages >= 0,
        totalPages <= (limit + 99) / 100, let values = result["items"]?.array,
        values.count <= 100, records.count <= limit - values.count
      else { throw ArchiveError.limit }
      let rows = values.compactMap(\.object)
      guard rows.count == values.count else { throw ArchiveError.invalidResponse }
      for row in rows { bytes += row.canonical.utf8.count }
      guard bytes <= byteLimit else { throw ArchiveError.limit }
      records.append(contentsOf: rows)
      if page >= totalPages { break }
      page += 1
    }
    return records
  }

  func requireSeparateSwatches() async throws {
    // Older servers accept the same route but put everything in the color strip.
    do {
      _ = try await rows(ColorReferenceRecord.collection, filter: "\(owner) && id = '' && kind = 'swatch'",
        fields: "id")
    } catch APIError.validation {
      throw ArchiveError.serverUpdate
    }
  }

  var owner: String { PocketBaseFilter.equals(.user, library.userID) }

  static func records(_ collection: String, _ id: String? = nil) -> String {
    "/api/collections/\(collection)/records" + (id.map { "/\($0)" } ?? "")
  }

  static func form(_ row: ArchiveObject, files: [PocketBaseMultipartFile] = []) -> PocketBaseMultipartForm {
    PocketBaseMultipartForm(fields: row.compactMapValues {
      switch $0 {
      case .string(let text): return text
      case .number, .bool: return $0.canonical
      default: return nil
      }
    }, files: files)
  }
}

extension ArchiveZIP {
  func upload(
    _ path: String, field: String, originalFilename: String? = nil, type: String? = nil,
    maximum: Int = ArchiveLimits.entry
  ) throws -> PocketBaseMultipartFile {
    let extensionSource = originalFilename ?? path
    let ext = URL(fileURLWithPath: extensionSource).pathExtension.lowercased()
    let validExtension = !ext.isEmpty && ext.count <= 10
      && ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
    let safeExtension = validExtension ? ext : "jpg"
    let contentType = UTType(filenameExtension: safeExtension)?.preferredMIMEType
      ?? (type?.hasPrefix("image/") == true ? type : nil) ?? "application/octet-stream"
    return PocketBaseMultipartFile(
      fieldName: field, fileName: "archive-photo.\(safeExtension)", contentType: contentType,
      data: try data(path, maximum: maximum))
  }
}
