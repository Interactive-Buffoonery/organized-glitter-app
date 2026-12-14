import Foundation
import SwiftUI
import Testing
@testable import OrganizedGlitter

struct LibraryItemMetadataTests {
  private let locale = Locale(identifier: "en_US")
  private let timeZone = TimeZone(secondsFromGMT: 0)!

  private func metadata(_ project: DiamondProjectRecord) -> LibraryItemMetadata {
    LibraryItemMetadata(item: .diamond(project), locale: locale, timeZone: timeZone)
  }

  private func project(_ status: String, purchased: String? = "2026-01-02",
    received: String? = "2026-02-03", started: String? = "2026-03-04",
    finished: String? = "2026-04-05") -> DiamondProjectRecord
  {
    DiamondProjectRecord(
      id: "example", title: "Moon Garden", user: "example", company: nil, artist: nil,
      status: status, kitCategory: "full", drillShape: "round", generalNotes: nil,
      width: 50, height: 70.5, image: nil, dateStarted: started, dateCompleted: finished,
      created: "2025-12-01 12:30:00.000Z", updated: "2026-04-05", expand: nil,
      datePurchased: purchased, dateReceived: received)
  }

  @Test(arguments: [
    ("wishlist", "Added 12/1/25"), ("purchased", "Purchased 1/2/26"),
    ("stash", "Received 2/3/26"), ("kitted", "Received 2/3/26"),
    ("progress", "Started 3/4/26"), ("onhold", "Started 3/4/26"),
    ("completed", "Finished 4/5/26"), ("archived", "Finished 4/5/26"),
    ("destashed", "Purchased 1/2/26"), ("future", "Purchased 1/2/26")
  ])
  func lifecycleMatchesWeb(status: String, expected: String) {
    #expect(metadata(project(status)).lifecycle == expected)
  }

  @Test func missingAndInvalidDatesFallBackWithTheirOwnLabels() {
    #expect(metadata(project("completed", finished: "invalid")).lifecycle == "Started 3/4/26")
    #expect(metadata(project("onhold", started: nil)).lifecycle == "Received 2/3/26")
    #expect(metadata(project("stash", received: "2026-02-30")).lifecycle == "Purchased 1/2/26")
    #expect(metadata(project("completed", purchased: nil, received: nil, started: nil, finished: nil))
      .lifecycle == "Added 12/1/25")
  }

  @Test func purchaseSortShowsPurchaseDayOrFallsBackToTheStatusDate() {
    func purchaseLabel(_ purchaseDate: String?) -> String {
      LibraryItemMetadata(item: .diamond(project("completed", purchased: purchaseDate)),
        sortField: .purchase, locale: locale, timeZone: timeZone).lifecycle
    }
    #expect(purchaseLabel("2026-01-02") == "Purchased 1/2/26")
    #expect(purchaseLabel(nil) == "Finished 4/5/26")
  }

  @Test func coverDatesUseTheAccountDayForEditsAndTheSavedDayForFinishes() throws {
    let west = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(PocketBaseDate.date(from: "2026-04-05 03:00:00.000Z"))
    let record = try JSONDecoder().decode(DiamondProjectRecord.self, from: Data("""
      {"id":"kit","title":"Garden","user":"example","status":"progress","kit_category":"full",
       "created":"2026-01-01 00:00:00.000Z","updated":"2026-04-05 00:10:00.000Z"}
      """.utf8))
    #expect(LibraryItemMetadata.coverDate(for: record, timeZone: west, now: now, locale: locale)
      == "Last updated today")
    #expect(LibraryItemMetadata.coverDate(for: project("completed", finished: "2025-04-05 00:00:00.000Z"),
      timeZone: west, now: now, locale: locale) == "Finished Apr 5, 2025")
  }

  @Test func creditsAndSpecificationsOmitMissingParts() {
    let full = project("stash").withExpand(DiamondProjectExpand(
      company: NamedRelationRecord(id: "company", name: "Example Kits"),
      artist: NamedRelationRecord(id: "artist", name: "Example Artist")))
    #expect(metadata(full).maker == "Example Kits · Example Artist")
    #expect(metadata(full).specifications == "50×70.5 · Round")
    let artistOnly = full.withExpand(DiamondProjectExpand(company: nil,
      artist: NamedRelationRecord(id: "artist", name: "Example Artist")))
    #expect(metadata(artistOnly).maker == "Example Artist")
    #expect(metadata(featureProject("missing", title: "Missing")).specifications == "Round")
    #expect(metadata(full).accessibilityLabel(for: .diamond(full)) ==
      "Moon Garden, Example Kits · Example Artist, 50×70.5 · Round, Received 2/3/26, In stash")
  }

  @Test func bookCreditsFollowWebOrderAndFallbacks() throws {
    func decodedBook(format: String, relations: String = "") throws -> ColoringBookRecord {
      let fields = """
        {"id":"book","user":"example","title":"Quiet Pages","status":"purchased",
         "series":"Example Series","book_format":"\(format)","total_pages":40,\(relations)
         "created":"2026-09-01","updated":"2026-09-01"}
        """
      return try JSONDecoder().decode(ColoringBookRecord.self, from: Data(fields.utf8))
    }
    let relations = #""publisher":"publisher","illustrator":"illustrator","#
    let book = try decodedBook(format: "paperback", relations: relations)
    let illustrator = NamedRelationRecord(id: "illustrator", name: "Example Illustrator")
    let publisher = NamedRelationRecord(id: "publisher", name: "Example Press")
    let expand = ColoringBookExpand(publisher: publisher, illustrator: illustrator)
    let value = LibraryItemMetadata(item: .book(book.withExpand(expand)))
    #expect(value.maker == "Softcover · Example Press · Example Illustrator")
    #expect(value.detailLine == "0 of 40 pages colored")
    #expect(value.lifecycle.isEmpty)
    #expect(LibraryItemMetadata(item: .book(book.withExpand(
      ColoringBookExpand(publisher: nil, illustrator: illustrator)))).maker
        == "Softcover · Example Series · Example Illustrator")
    #expect(LibraryItemMetadata(item: .book(
      try decodedBook(format: "paperback").withExpand(expand))).maker
        == "Softcover · Example Series")
    #expect(LibraryItemMetadata(item: .book(
      try decodedBook(format: "unknown", relations: #""illustrator":"illustrator","#)
        .withExpand(ColoringBookExpand(publisher: nil, illustrator: illustrator))), mode: .list)
      .maker == "Example Series · Example Illustrator")
    let empty = LibraryItem.book(featureBook("empty", title: "Empty"))
    #expect(LibraryItemMetadata(item: empty, mode: .list).maker == "No publisher")
    #expect(LibraryItemMetadata(item: empty).maker.isEmpty)
  }

  @Test func lifecycleKeepsCalendarDayAcrossTimeZones() {
    let item = LibraryItem.diamond(project("wishlist"))
    let west = LibraryItemMetadata(item: item, locale: locale,
      timeZone: TimeZone(secondsFromGMT: -8 * 3600)!)
    let east = LibraryItemMetadata(item: item, locale: locale,
      timeZone: TimeZone(secondsFromGMT: 14 * 3600)!)
    #expect(west.lifecycle == "Added 12/1/25")
    #expect(east.lifecycle == west.lifecycle)
  }

  @Test func lifecycleUsesEachRequestedLocale() {
    let item = LibraryItem.diamond(project("stash"))
    let british = LibraryItemMetadata(item: item, locale: Locale(identifier: "en_GB"),
      timeZone: timeZone)
    #expect(british.lifecycle == "Received 03/02/26")
    #expect(metadata(project("stash")).lifecycle == "Received 2/3/26")
    #expect(LibraryItemMetadata(item: item, locale: Locale(identifier: "en_GB"),
      timeZone: timeZone) == british)
  }

  @Test func partialDimensionsDoNotInventSizeAndBooksKeepCounts() throws {
    var fields = try #require(JSONSerialization.jsonObject(with:
      JSONEncoder().encode(project("stash"))) as? [String: Any])
    fields.removeValue(forKey: "height")
    let partial = try JSONDecoder().decode(DiamondProjectRecord.self,
      from: JSONSerialization.data(withJSONObject: fields))
    #expect(metadata(partial).specifications == "Round")
    fields["height"] = 70
    fields.removeValue(forKey: "drill_shape")
    let sizeOnly = try JSONDecoder().decode(DiamondProjectRecord.self,
      from: JSONSerialization.data(withJSONObject: fields))
    #expect(metadata(sizeOnly).specifications == "50×70")

    var bookFields = try #require(JSONSerialization.jsonObject(with:
      JSONEncoder().encode(featureBook("book", title: "Quiet Pages"))) as? [String: Any])
    bookFields["completed_pages"] = 7
    let book = try JSONDecoder().decode(ColoringBookRecord.self,
      from: JSONSerialization.data(withJSONObject: bookFields))
    #expect(LibraryItemMetadata(item: .book(book)).specifications == "7 of 40 pages colored")

    bookFields["total_pages"] = 1
    bookFields["completed_pages"] = 0
    let single = try JSONDecoder().decode(ColoringBookRecord.self,
      from: JSONSerialization.data(withJSONObject: bookFields))
    #expect(LibraryItemMetadata(item: .book(single)).specifications == "0 of 1 page colored")
  }

  @Test func noMetadataHasNoSeparators() throws {
    let data = Data("""
      {"id":"empty","title":"Empty","user":"example","status":"wishlist",
      "kit_category":"full","created":"invalid","updated":"invalid","drill_shape":" "}
      """.utf8)
    let empty = try JSONDecoder().decode(DiamondProjectRecord.self, from: data)
    let value = metadata(empty)
    #expect(value.maker.isEmpty)
    #expect(value.specifications.isEmpty)
    #expect(value.detailLine.isEmpty)
    #expect(value.accessibilityLabel(for: .diamond(empty)) == "Empty, Wishlist")
  }
}

struct LibraryViewModeColumnTests {
  @Test func compactWidthKeepsFixedCounts() {
    #expect(LibraryViewMode.covers.columns(regularWidth: false, dynamicTypeSize: .large).count == 2)
    #expect(LibraryViewMode.compact.columns(regularWidth: false, dynamicTypeSize: .large).count == 3)
    #expect(LibraryViewMode.list.columns(regularWidth: false, dynamicTypeSize: .large).count == 1)
    for size in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5] {
      for mode in LibraryViewMode.allCases {
        #expect(mode.columns(regularWidth: false, dynamicTypeSize: size).count == 1)
      }
    }
  }

  @Test(arguments: [
    (LibraryViewMode.covers, CGFloat(160), CGFloat(220)),
    (.compact, 100, 140),
    (.list, 360, 530),
  ])
  func regularWidthSizesColumnsByWidth(mode: LibraryViewMode, minimum: CGFloat, maximum: CGFloat) {
    #expect(mode.columns(regularWidth: true, dynamicTypeSize: .large)
      == [GridItem(.adaptive(minimum: minimum, maximum: maximum), spacing: 14, alignment: .top)])
  }

  @Test func regularWidthFitsTwoListRowsButNeverThree() {
    let columns = LibraryViewMode.list.columns(regularWidth: true, dynamicTypeSize: .large)
    guard case .adaptive(let minimum, _) = columns.first?.size, let spacing = columns.first?.spacing
    else { Issue.record("List should be adaptive in regular width"); return }
    #expect(minimum * 3 + spacing * 2 > LibraryViewMode.regularMaxWidth)
    // An 11-inch iPad in portrait, less the 20-point margins.
    #expect(minimum * 2 + spacing <= 834 - 40)
  }

  @Test func accessibilityColumnsGrowWithTextAndKeepListWider() {
    var previousMinimum: CGFloat = 0
    for size in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4] {
      let covers = LibraryViewMode.covers.columns(regularWidth: true, dynamicTypeSize: size)
      let list = LibraryViewMode.list.columns(regularWidth: true, dynamicTypeSize: size)
      guard case .adaptive(let minimum, _) = covers[0].size,
        case .adaptive(let listMinimum, _) = list[0].size
      else { Issue.record("Accessibility columns should adapt to available width"); return }
      #expect(minimum > previousMinimum)
      #expect(listMinimum >= 360)
      #expect(listMinimum > minimum)
      #expect(LibraryViewMode.compact.columns(regularWidth: true, dynamicTypeSize: size) == covers)
      previousMinimum = minimum
    }
  }

  @Test func narrowRegularWidthUsesOneColumnWithoutOverflow() {
    for size in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4] {
      for mode in LibraryViewMode.allCases {
        #expect(mode.columns(regularWidth: true, dynamicTypeSize: size, availableWidth: 280)
          == [GridItem(.flexible(), spacing: 14, alignment: .top)])
      }
    }
  }

  @Test func largestAccessibilitySizeUsesOneFullWidthColumn() {
    for mode in LibraryViewMode.allCases {
      #expect(mode.columns(regularWidth: true, dynamicTypeSize: .accessibility5)
        == [GridItem(.flexible(), spacing: 14, alignment: .top)])
    }
  }
}
