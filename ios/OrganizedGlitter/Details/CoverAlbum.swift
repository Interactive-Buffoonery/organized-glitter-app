import Foundation
import UniformTypeIdentifiers

/// A project's cover and album as the server last reported them.
/// `album` is nil when the backend predates the album field.
struct CoverAlbumState: Decodable, Equatable, Sendable {
  var image: String
  var album: [String]?
  var revision: Int

  init(image: String, album: [String]?, revision: Int) {
    self.image = image
    self.album = album
    self.revision = revision
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    image = try container.decodeIfPresent(String.self, forKey: .image) ?? ""
    album = try container.decodeIfPresent([String].self, forKey: .album)
    revision = try container.decode(Int.self, forKey: .revision)
  }

  private enum CodingKeys: String, CodingKey {
    case image, album, revision
  }
}

enum CoverAlbumError: Error, Equatable {
  case full
  case unavailable

  var message: String {
    switch self {
    case .full: "This album is full. Remove a photo before adding another."
    case .unavailable: "The current cover couldn’t be saved to the album. Your photos haven’t changed."
    }
  }
}

enum CoverAlbumCommand: Equatable, Sendable {
  case replaceCover(ProcessedDetailPhoto)
  case setCover(String)
  case deletePhoto(String)
  case addPhoto(ProcessedDetailPhoto)
  case removeCover(keepInAlbum: Bool)

  static let albumLimit = 20

  /// Builds one partial update. `fetch` downloads an existing project file so it can be
  /// re-uploaded into the other field.
  func update(
    current: CoverAlbumState,
    fetch: @Sendable (String) async throws -> Data
  ) async throws -> CoverAlbumUpdate {
    switch self {
    case .replaceCover(let photo):
      var update = try await Self.archive(current, fetch: fetch)
      update.cover = PocketBaseMultipartFile(
        fieldName: "image", fileName: photo.fileName, contentType: photo.contentType, data: photo.data)
      return update
    case .setCover(let name):
      guard current.album?.contains(name) == true else { throw APIError.conflict }
      var update = try await Self.archive(current, removing: [name], fetch: fetch)
      update.cover = try await Self.file("image", name, fetch: fetch)
      return update
    case .deletePhoto(let name):
      guard current.album?.contains(name) == true else { throw APIError.conflict }
      return CoverAlbumUpdate(removed: [name])
    case .addPhoto(let photo):
      guard let album = current.album else { throw APIError.conflict }
      guard album.count < Self.albumLimit else { throw CoverAlbumError.full }
      return CoverAlbumUpdate(added: [PocketBaseMultipartFile(
        fieldName: "album+", fileName: photo.fileName, contentType: photo.contentType, data: photo.data)])
    case .removeCover(let keepInAlbum):
      if keepInAlbum && current.album == nil { throw APIError.conflict }
      var update = keepInAlbum ? try await Self.archive(current, fetch: fetch) : CoverAlbumUpdate()
      update.clearsCover = true
      return update
    }
  }

  private static func archive(
    _ current: CoverAlbumState,
    removing: [String] = [],
    fetch: @Sendable (String) async throws -> Data
  ) async throws -> CoverAlbumUpdate {
    guard let album = current.album, !current.image.isEmpty else {
      return CoverAlbumUpdate(removed: removing)
    }
    guard album.filter({ !removing.contains($0) }).count < albumLimit else { throw CoverAlbumError.full }
    return CoverAlbumUpdate(added: [try await file("album+", current.image, fetch: fetch)], removed: removing)
  }

  private static func file(
    _ field: String, _ name: String, fetch: @Sendable (String) async throws -> Data
  ) async throws -> PocketBaseMultipartFile {
    let type = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType
    return PocketBaseMultipartFile(
      fieldName: field, fileName: name, contentType: type ?? "image/jpeg", data: try await fetch(name))
  }
}

struct CoverAlbumUpdate: Equatable, Sendable {
  var cover: PocketBaseMultipartFile?
  var clearsCover = false
  var added: [PocketBaseMultipartFile] = []
  var removed: [String] = []

  /// Files go as parts; other fields go in `@jsonPayload` because form fields cannot repeat.
  func form() throws -> PocketBaseMultipartForm {
    var payload: [String: Any] = [:]
    if clearsCover { payload["image"] = "" }
    if !removed.isEmpty { payload["album-"] = removed }
    var fields: [String: String] = [:]
    if !payload.isEmpty {
      let json = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
      fields["@jsonPayload"] = String(decoding: json, as: UTF8.self)
    }
    return PocketBaseMultipartForm(fields: fields, files: [cover].compactMap { $0 } + added)
  }
}

/// The PATCH response read both as the library record and as the new album state.
struct CoverAlbumSave: Decodable, Sendable {
  let project: DiamondProjectRecord
  let state: CoverAlbumState

  init(from decoder: Decoder) throws {
    project = try DiamondProjectRecord(from: decoder)
    state = try CoverAlbumState(from: decoder)
  }
}
