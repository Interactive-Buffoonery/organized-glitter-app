import Foundation
import Observation

/// Remember the tags this editor tried to change until every join write succeeds.
/// A retry may also need to undo part of the previous attempt.
@MainActor
@Observable
final class TagEdits {
  private var confirmed: Set<String>
  private var attempted = Set<String>()

  init(_ confirmed: Set<String>) {
    self.confirmed = confirmed
  }

  func hasChanges(_ selection: Set<String>) -> Bool {
    selection != confirmed || !attempted.isEmpty
  }

  func save(_ selection: Set<String>, kind: ListKind, recordID: String, library: LibrarySession) async throws {
    attempted.formUnion(selection.symmetricDifference(confirmed))
    guard !attempted.isEmpty else { return }
    try await TagLinks.sync(
      kind: kind, recordID: recordID, from: attempted,
      to: selection.intersection(attempted), library: library)
    confirmed = selection
    attempted.removeAll()
  }
}

/// Tag links are join records, so changes are online-only. The session
/// refreshes the library after each write.
enum TagLinks {
  @MainActor
  static func sync(
    kind: ListKind, recordID: String, from old: Set<String>, to new: Set<String>,
    library: LibrarySession
  ) async throws {
    precondition(kind.isTag)
    let parent: PocketBaseFilter.Field = kind == .diamondTag ? .project : .book
    let links: [Link] = try await library.client.allRecords(
      collection: kind.usageCollection,
      filter: PocketBaseFilter.equals(parent, recordID))
    let existingTags = Set(links.map(\.tag))
    for tag in new.subtracting(existingTags).sorted() {
      let _: Link = try await library.create(
        collection: kind.usageCollection, body: [parent.rawValue: recordID, "tag": tag])
    }
    for link in links where old.subtracting(new).contains(link.tag) {
      try await library.delete(collection: kind.usageCollection, id: link.id)
    }
  }

  private struct Link: Decodable, Sendable {
    let id: String
    let tag: String
  }
}
