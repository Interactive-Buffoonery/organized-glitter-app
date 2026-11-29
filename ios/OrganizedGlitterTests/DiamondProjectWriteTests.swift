import Foundation
import Testing

@testable import OrganizedGlitter

struct DiamondProjectWriteTests {
  private func encodedObject(_ write: DiamondProjectWrite) throws -> [String: Any] {
    let data = try JSONEncoder().encode(write)
    let object = try JSONSerialization.jsonObject(with: data)
    return try #require(object as? [String: Any])
  }

  private var baseline: DiamondProjectDraft { makeBaseline() }

  private func makeBaseline(generalNotes: String? = nil) -> DiamondProjectDraft {
    DiamondProjectDraft(
      project: DiamondProjectRecord(
        id: "project-1",
        title: "Wolf Lake",
        user: "user-1",
        company: nil,
        artist: nil,
        status: "progress",
        kitCategory: "full",
        drillShape: "round",
        generalNotes: generalNotes,
        width: nil,
        height: nil,
        image: nil,
        dateStarted: nil,
        dateCompleted: nil,
        created: "2026-01-01",
        updated: "2026-01-02",
        expand: nil
      )
    )
  }

  @Test
  func updateWriteIncludesOnlyChangedFields() throws {
    let baseline = makeBaseline(generalNotes: "<p><strong>Original HTML notes</strong></p>")
    var draft = baseline
    draft.title = "Moon Garden"

    let write = DiamondProjectWrite.make(
      userID: "user-1",
      baseline: baseline,
      draft: draft,
      isCreate: false
    )
    let object = try encodedObject(write)

    #expect(Set(object.keys) == ["title"])
    #expect(object["title"] as? String == "Moon Garden")
    #expect(object["status"] == nil)
    #expect(object["kit_category"] == nil)
    #expect(object["drill_shape"] == nil)
    #expect(object["user"] == nil)
  }

  @Test
  func dateDrivenCompletionKeepsExplicitStatusOutOfTheDateWrite() throws {
    let baseline = makeBaseline()
    var draft = baseline
    draft.dateCompleted = try #require(DetailDateOnly.date("2026-09-17", timeZone: .gmt))
    draft.status = "onhold"
    let dateOnly = DiamondProjectWrite.make(
      userID: "user-1", baseline: baseline, draft: draft, isCreate: false)
    #expect(try encodedObject(dateOnly) as? [String: String] == ["date_completed": "2026-09-17"])

    draft.status = "destashed"
    let protected = DiamondProjectWrite.make(
      userID: "user-1", baseline: baseline, draft: draft, isCreate: false)
    #expect(try encodedObject(protected) as? [String: String] ==
      ["date_completed": "2026-09-17", "status": "destashed"])
  }

  @Test
  func updateWriteOmitsUnchangedDrillShape() throws {
    var draft = baseline
    draft.status = "completed"

    let write = DiamondProjectWrite.make(
      userID: "user-1",
      baseline: baseline,
      draft: draft,
      isCreate: false
    )
    let object = try encodedObject(write)

    #expect(object["status"] as? String == "completed")
    #expect(object["drill_shape"] == nil)
  }

  @Test
  func sendsEmptyDrillShapeSoUpdatesCanClearIt() throws {
    var draft = baseline
    draft.drillShape = ""

    let write = DiamondProjectWrite.make(
      userID: "user-1",
      baseline: baseline,
      draft: draft,
      isCreate: false
    )
    let object = try encodedObject(write)

    // PocketBase leaves PATCH fields untouched when the key is missing, so
    // the key must be present with the select field's unset value.
    #expect(object["drill_shape"] as? String == "")
    #expect(object["title"] == nil)
    #expect(object["status"] == nil)
    #expect(object["kit_category"] == nil)
  }

  @Test
  func omitsUserOnUpdate() throws {
    let write = DiamondProjectWrite.make(
      userID: "user-1",
      baseline: baseline,
      draft: baseline,
      isCreate: false
    )

    #expect(try encodedObject(write)["user"] == nil)
  }

  @Test
  func includesUserOnCreate() throws {
    var draft = DiamondProjectDraft()
    draft.title = "Wolf Lake"
    draft.status = "wishlist"
    draft.kitCategory = "mini"
    draft.drillShape = "square"

    let write = DiamondProjectWrite.make(
      userID: "user-id",
      baseline: DiamondProjectDraft(),
      draft: draft,
      isCreate: true
    )
    let object = try encodedObject(write)

    #expect(object["user"] as? String == "user-id")
    #expect(object["title"] as? String == "Wolf Lake")
    #expect(object["status"] as? String == "wishlist")
    #expect(object["kit_category"] as? String == "mini")
    #expect(object["drill_shape"] as? String == "square")
  }

  @Test
  func metadataPartialWritesAndClears() throws {
    var original = baseline
    original.company = "company-1"
    original.artist = "artist-1"
    original.width = "40"
    original.height = "50"
    original.totalDiamonds = "10000"
    original.colorCount = "30"
    original.sourceURL = "https://example.com"
    original.generalNotes = "<p><strong>Notes</strong></p>".plainTextFromHTML
    #expect(try encodedObject(DiamondProjectWrite.make(
      userID: "user-1", baseline: original, draft: original, isCreate: false)).isEmpty)
    var cleared = baseline
    cleared.tagIDs = ["tag-1"]
    let object = try encodedObject(DiamondProjectWrite.make(
      userID: "user-1", baseline: original, draft: cleared, isCreate: false))
    for field in ["company", "artist", "source_url", "general_notes"] {
      #expect(object[field] as? String == "")
    }
    for field in ["width", "height", "total_diamonds", "color_count"] {
      #expect(object[field] as? Double == 0)
    }
    #expect(object["user"] == nil)
    #expect(object["tags"] == nil)
    var edited = original
    edited.title = "Changed"
    #expect(try encodedObject(DiamondProjectWrite.make(
      userID: "user-1", baseline: original, draft: edited, isCreate: false))["general_notes"] == nil)
  }

  @Test
  func createIncludesAllMetadata() throws {
    var draft = baseline
    draft.sourceURL = "example.com/x"
    let object = try encodedObject(DiamondProjectWrite.make(
      userID: "user-1", baseline: baseline, draft: draft, isCreate: true))
    #expect(Set(object.keys) == [
      "user", "title", "status", "kit_category", "drill_shape", "company", "artist",
      "width", "height", "total_diamonds", "color_count", "source_url", "general_notes",
      "date_purchased", "date_received", "date_started", "date_completed",
    ])
    for date in ["date_purchased", "date_received", "date_started", "date_completed"] {
      #expect(object[date] as? String == "")
    }
    #expect(object["source_url"] as? String == "https://example.com/x")
    #expect(object["general_notes"] as? String == "")
    #expect(object["width"] as? Double == 0)
  }
}
