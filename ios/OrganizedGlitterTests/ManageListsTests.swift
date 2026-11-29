import Foundation
import Testing

@testable import OrganizedGlitter

struct ManageListsTests {
  @Test func namesRejectEmptyAndCaseInsensitiveDuplicates() {
    let entries = [NamedRelationRecord(id: "one", name: "Florals")]
    #expect(ListEntryNames.validation(" \n", entries: entries) == "Enter a name.")
    #expect(ListEntryNames.validation(" FLORALS ", entries: entries) != nil)
    #expect(ListEntryNames.validation("Florals", entries: entries, excluding: "one") == nil)
    #expect(ListEntryNames.validation("Animals", entries: entries) == nil)
  }

  @Test func tagMatchingPreservesRawLegacySpellingAndNormalizesCaseAndWhitespace() {
    let composed = NamedRelationRecord(id: "nfc", name: "Caf\u{00E9}")
    let decomposed = NamedRelationRecord(id: "nfd", name: "Cafe\u{0301}")
    let lower = NamedRelationRecord(id: "lower", name: "café")
    let tags = [composed, decomposed, lower]

    #expect(TagNames.match("\u{FEFF}Cafe\u{0301}\n", in: tags)?.id == "nfd")
    #expect(TagNames.match("Café", in: Array(tags.reversed()))?.id == "nfc")
    #expect(TagNames.match("café", in: tags)?.id == "lower")
    #expect(TagNames.match("CAFE\u{0301}", in: [lower])?.id == "lower")
    #expect(TagNames.match("CAFÉ", in: tags)?.id == "nfd")
    #expect(TagNames.match("CAFÉ", in: Array(tags.reversed()))?.id == "nfd")
    #expect(TagNames.match("Cafe", in: tags) == nil)
    #expect(TagNames.key("ΟΣ") == "ος")
    #expect(TagNames.key("\u{0085}Cats") == "\u{0085}cats")
  }

  @Test func tagRenameRejectsAChangedDuplicateKeyAndRetainsLegacyIdentity() {
    let legacy = NamedRelationRecord(id: "legacy", name: "Étoiles")
    let duplicate = NamedRelationRecord(id: "duplicate", name: "étoiles")
    let other = NamedRelationRecord(id: "other", name: "Florals")
    let tags = [legacy, duplicate, other]
    #expect(ListEntryNames.tagRenameValidation("E\u{0301}TOILES",
      entry: legacy, entries: tags, kind: .coloringTag) == nil)
    #expect(ListEntryNames.tagRenameValidation("E\u{0301}TOILES",
      entry: other, entries: tags, kind: .coloringTag) != nil)
  }

  @Test func mediumCreateUsesWebFieldsAndNumericCount() throws {
    var draft = ColoringMediumDraft()
    #expect(draft.type == .coloredPencil)
    draft.name = " Studio set "
    draft.type = .alcoholMarker
    draft.brand = " Example "
    draft.colorCount = "48"
    draft.notes = " Refillable "
    let payload = try #require(draft.changes(from: nil, userID: "owner"))
    let fields = try JSONDecoder().decode([String: LocalJSONValue].self, from: JSONEncoder().encode(payload))
    #expect(fields == [
      "user": .string("owner"), "name": .string("Studio set"), "type": .string("alcohol_marker"),
      "brand": .string("Example"), "color_count": .number(48), "notes": .string("Refillable"),
    ])
    draft.colorCount = "-1"
    #expect(draft.changes(from: nil, userID: "owner") == nil)
    draft.colorCount = "1.5"
    #expect(draft.changes(from: nil, userID: "owner") == nil)
  }

  @Test func mediumEditReadsSavedFieldsAndOnlyPatchesChangedValues() throws {
    let entry = try JSONDecoder().decode(ManagedListEntry.self, from: Data(
      #"{"id":"medium","name":"Studio set","type":"gel_pen","brand":"Example","color_count":12,"notes":"Refillable"}"#.utf8))
    var draft = ColoringMediumDraft(entry: entry)
    #expect(draft.type == .gelPen)
    #expect(draft.brand == "Example")
    #expect(draft.colorCount == "12")
    #expect(draft.notes == "Refillable")
    #expect(draft.changes(from: entry, userID: "owner")?.isEmpty == true)
    draft.colorCount = ""
    draft.notes = ""
    let payload = try #require(draft.changes(from: entry, userID: "owner"))
    let fields = try JSONDecoder().decode([String: LocalJSONValue].self, from: JSONEncoder().encode(payload))
    #expect(fields == ["color_count": .number(0), "notes": .string("")])

    let legacy = try JSONDecoder().decode(ManagedListEntry.self, from: Data(
      #"{"id":"legacy","name":"Older set"}"#.utf8))
    #expect(ColoringMediumDraft(entry: legacy).changes(from: legacy, userID: "owner")?.isEmpty == true)
  }

  @Test @MainActor func artistCountAndDrillThroughUseTheSameOwnedProjectsAcrossShelves() async throws {
    let library = try localFeatureLibrary()
    let projects = [
      artistProject("one", artist: "artist-a", status: "wishlist"),
      artistProject("two", artist: "artist-a", status: "progress"),
      artistProject("three", artist: "artist-b", status: "progress"),
      artistProject("archived", artist: "artist-a", status: "archived"),
      artistProject("destashed", artist: "artist-a", status: "destashed"),
    ]
    for project in projects {
      try await library.store.ingest(.diamond(project), scope: library.scope)
    }
    let unowned = artistProject("unowned", artist: "artist-a", status: "progress", user: "other")
    let model = LibraryModel(library: library)
    await model.load()
    let counts = ManagedListEntry.artistCounts(in: library.items + [.diamond(unowned)], userID: library.userID)
    #expect(counts == ["artist-a": 4, "artist-b": 1])

    model.statusFilter = "progress"
    model.filters.companyID = "unrelated"
    model.searchText = "unrelated"
    let request = LibraryRequest(artistID: "artist-a")
    #expect(LibraryPresentation.craft(.diamonds).accepts(request))
    #expect(LibraryPresentation.browse.accepts(request))
    #expect(!LibraryPresentation.shelf(.diamonds, status: "progress").accepts(request))
    #expect(!LibraryPresentation.craft(.books).accepts(request))
    model.apply(request)
    await model.load()
    #expect(model.filters == LibraryFilters(artistID: "artist-a", includeArchived: true, includeDestashed: true))
    #expect(model.statusFilter == nil)
    #expect(model.committedSearch.isEmpty)
    #expect(Set(model.items.map(\.recordID)) == ["one", "two", "archived", "destashed"])
    #expect(model.items.count == counts["artist-a"])
  }

  private func artistProject(
    _ id: String, artist: String, status: String, user: String = "feature-user"
  ) -> DiamondProjectRecord {
    DiamondProjectRecord(id: id, title: id, user: user, company: nil, artist: artist,
      status: status, kitCategory: "full", drillShape: nil, generalNotes: nil,
      width: nil, height: nil, image: nil, dateStarted: nil, dateCompleted: nil,
      created: "2026-09-01", updated: "2026-09-01", expand: nil)
  }

  @Test func usageTitlesFollowParentRelations() throws {
    let record = try JSONDecoder().decode(
      ListUsageRecord.self,
      from: Data(#"{"title":"Direct title","page_number":3,"expand":{"project":{"title":"Kit"},"book":{"title":"Book"}}}"#.utf8))
    #expect(record.displayTitle(kind: .company) == "Direct title")
    #expect(record.displayTitle(kind: .diamondTag) == "Kit")
    #expect(record.displayTitle(kind: .coloringTag) == "Book")
    #expect(record.displayTitle(kind: .medium) == "Page 3 · Book")
    let missing = try JSONDecoder().decode(ListUsageRecord.self, from: Data("{}".utf8))
    #expect(missing.displayTitle(kind: .medium) == "Page ? · Unavailable book")
  }
}
