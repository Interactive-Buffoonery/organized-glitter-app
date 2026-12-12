import Foundation

/// Keep both filenames from the preview, even if a sync finishes before confirmation.
struct ProgressPhotoSelection: Hashable, Sendable {
  struct Payload: Encodable, Hashable, Sendable {
    let noteId: String
    let filename: String
    let expectedPhoto: String
  }

  enum Kind: String, Sendable { case kit, page }
  let kind: Kind
  let parentID: String
  let payload: Payload

  init?(item: LibraryItem, note: ProgressNoteItem, userID: String) {
    guard let filename = note.image?.nonEmpty else { return nil }
    let current: String
    switch (item, note) {
    case (.diamond(let kit), .diamond(let entry)) where kit.id == entry.project && kit.user == userID:
      kind = .kit
      current = kit.image ?? ""
    case (.page(let page), .coloring(let entry)) where page.id == entry.page && entry.user == userID:
      kind = .page
      current = page.photos.first ?? ""
    default: return nil
    }
    parentID = item.recordID
    payload = Payload(noteId: note.recordID, filename: filename, expectedPhoto: current)
  }

  var title: String { kind == .kit ? "Use as cover" : "Use as main photo" }

  var explanation: String {
    if payload.expectedPhoto.isEmpty { return "The original will stay in this progress note." }
    return kind == .kit
      ? "The current cover will move to the album. The original photo will stay in this note."
      : "The current main photo will stay in Photos. The original photo will stay in this note."
  }
}
