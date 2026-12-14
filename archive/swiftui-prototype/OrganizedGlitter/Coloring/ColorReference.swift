import Foundation
import Observation

enum ColorReferenceKind: String, CaseIterable, Sendable {
  case strip, swatch

  var title: String { self == .strip ? "Color strip" : "Swatches" }
}

struct PageColorReferences {
  let supportsSwatches: Bool
  var records: [ColorReferenceKind: ColorReferenceRecord] = [:]

  init(legacyStrip: ColorReferenceRecord?) {
    supportsSwatches = false
    records[.strip] = legacyStrip
  }

  init(rows: [ColorReferenceRecord]) throws {
    supportsSwatches = rows.isEmpty || rows.contains { $0.kind?.nonEmpty != nil }
    for record in rows {
      guard let kind = ColorReferenceKind(rawValue: record.kind?.nonEmpty ?? "strip"),
        records[kind] == nil else { throw APIError.decoding }
      records[kind] = record
    }
  }
}

struct ColorReferenceRecord: Decodable, Sendable {
  static let collection = "coloring_page_color_references"
  static let maxPhotos = 100
  static let maxNoteLength = 100_000
  static let maxUploadBytes = 190 * 1024 * 1024

  let id: String
  let page: String
  let user: String
  let notes: String
  let photos: [String]
  /// Missing on records saved before swatch photos; those are the strip.
  let kind: String?
}

enum ColorReferenceChange: Sendable {
  case notes(String, baseline: String)
  case upload([ProcessedDetailPhoto], requestID: UUID)
  case remove(filename: String)

  var form: PocketBaseMultipartForm {
    switch self {
    case .notes(let notes, let baseline):
      PocketBaseMultipartForm(
        fields: ["action": "notes", "notes": notes, "baselineNotes": baseline], files: [])
    case .upload(let photos, let requestID):
      PocketBaseMultipartForm(
        fields: ["action": "photos", "requestId": requestID.uuidString],
        files: photos.map { photo in
          PocketBaseMultipartFile(fieldName: "photos", fileName: photo.fileName,
            contentType: photo.contentType, data: photo.data)
        })
    case .remove(let filename):
      PocketBaseMultipartForm(fields: ["action": "remove", "filename": filename], files: [])
    }
  }
}

struct ColorReferenceResponse: Decodable, Sendable {
  let reference: ColorReferenceRecord?

  private enum CodingKeys: String, CodingKey { case reference }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    reference = try values.decode(ColorReferenceRecord?.self, forKey: .reference)
  }
}

@MainActor
@Observable
final class ColorReferenceModel {
  let library: LibrarySession
  let pageID: String
  private(set) var sheets = PageColorReferences(legacyStrip: nil)
  private(set) var selectedKind = ColorReferenceKind.strip
  var reference: ColorReferenceRecord? { sheets.records[selectedKind] }
  var supportsSwatches: Bool { sheets.supportsSwatches }
  var isStrip: Bool { supportsSwatches && selectedKind == .strip }

  private(set) var isLoaded = false
  private(set) var isLoading = false
  private(set) var isSaving = false
  private(set) var needsRefresh = false
  private(set) var uploadUncertain = false
  private(set) var loadError: String?
  private(set) var saveError: String?

  init(library: LibrarySession, pageID: String) {
    self.library = library
    self.pageID = pageID
  }

  var canEdit: Bool {
    isLoaded && !isLoading && !isSaving && !needsRefresh && loadError == nil
      && (selectedKind == .strip || supportsSwatches)
  }

  func select(_ kind: ColorReferenceKind) {
    guard !isLoading, !isSaving, !needsRefresh, !uploadUncertain,
      kind == .strip || supportsSwatches else { return }
    selectedKind = kind
    saveError = nil
  }

  func load() async {
    guard !isLoading, !isSaving else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      let loaded = try await library.colorReferences(pageID: pageID)
      if !isLoaded, loaded.records[.swatch]?.photos.isEmpty == false {
        selectedKind = .swatch
      }
      sheets = loaded
      isLoaded = true
      loadError = nil
      if needsRefresh {
        needsRefresh = false
        saveError = "Review the refreshed color reference before making another change."
      }
    } catch {
      guard !Task.isCancelled else { return }
      loadError = error.userMessage(
        permission: "This account cannot view the color reference.",
        offline: APIError.needsConnection("Loading color references"),
        fallback: "Couldn’t load the color reference. Try again.")
    }
  }

  func discardUpload() {
    if uploadUncertain { needsRefresh = true }
    uploadUncertain = false
    saveError = nil
  }

  func save(_ change: ColorReferenceChange) async -> Bool {
    guard canEdit else { return false }
    isSaving = true
    saveError = nil
    defer { isSaving = false }
    do {
      let saved = try await library.saveColorReference(pageID: pageID, kind: selectedKind, change: change)
      sheets.records[selectedKind] = saved
      uploadUncertain = false
      return true
    } catch {
      if let error = error as? APIError {
        if case .upload = change {
          uploadUncertain = uploadUncertain || error.leavesWriteUncertain
        } else if error.leavesWriteUncertain || error == .conflict {
          needsRefresh = true
        }
      }
      saveError = error as? APIError == .conflict
        ? "The notes changed. Refresh, then reopen the editor to see the saved notes."
        : error.userMessage(
          permission: "Your account does not have permission to edit this color reference.",
          offline: APIError.needsConnection("Saving a color reference"),
          fallback: "Couldn’t save the color reference. Try again.")
      return false
    }
  }
}
