import Foundation
import Testing

@testable import OrganizedGlitter

@MainActor
struct LibraryFilterTests {
  @Test func diamondDimensionsIntersectAndTagsMatchAnyID() async throws {
    let library = try localFeatureLibrary()
    let first = project("first", company: "company-a", tags: ["tag-a"])
    let second = project("second", company: "company-b", tags: ["tag-b"])
    for record in [first, second] {
      try await library.store.ingest(.diamond(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    model.filters = LibraryFilters(companyID: "company-a", artistID: "artist-a",
      drillShape: "round", completionYear: 2025, tagIDs: ["tag-a", "tag-b"])
    await model.load()
    #expect(model.items.map(\.recordID) == ["first"])
    #expect(model.shelves.map(\.status) == ["wishlist"])
    #expect(model.library.shelfCounts(for: .diamonds) == ["wishlist": 2])
    #expect(model.statusCounts == ["wishlist": 1])
    model.filters.artistID = "missing"
    await model.load()
    #expect(model.items.isEmpty)
    #expect(model.statusCounts.isEmpty)
    #expect(model.filters.artistID == "missing")
    model.resetFilters()
    await model.load()
    #expect(model.items.count == 2)
  }

  @Test func richerFiltersPreserveStatusSearchAndSort() async throws {
    let library = try localFeatureLibrary()
    for record in [project("alpha", company: "company-a"),
      project("zeta", company: "company-a"), project("other", company: "company-b")]
    {
      try await library.store.ingest(.diamond(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    model.filters.companyID = "company-a"
    model.sort = .titleDescending
    model.statusFilter = "wishlist"
    await model.load()
    #expect(model.items.map(\.recordID) == ["zeta", "alpha"])
    model.searchText = "alpha"
    await model.load()
    #expect(model.items.map(\.recordID) == ["alpha"])
    model.statusFilter = "progress"
    await model.load()
    #expect(model.items.isEmpty)
    model.resetFilters()
    #expect(model.searchText == "alpha")
    #expect(model.statusFilter == "progress")
    #expect(model.sort == .titleDescending)
  }

  @Test func quickViewsReplacePreviousFilters() throws {
    let model = LibraryModel(library: try localFeatureLibrary())
    model.filters.companyID = "company-a"
    model.searchText = "flowers"
    model.searchesNotesAndSource = true
    model.apply(.finished, today: Date(timeIntervalSince1970: 1_750_000_000))
    #expect(model.statusFilter == "completed")
    #expect(model.filters == LibraryFilters(completionYear: 2025))
    #expect(model.sort == .finishedNewest)
    #expect(model.searchText.isEmpty)
    #expect(!model.searchesNotesAndSource)
    model.apply(.waiting)
    #expect(model.filters.isEmpty)
    #expect(model.statusFilter == "purchased")
    #expect(model.sort == .purchasedOldest)
  }

  @Test func extendedSearchIncludesTheProjectSource() async throws {
    let library = try localFeatureLibrary()
    var record = project("one", company: "company-a")
    record.sourceURL = "https://example.com/waterlilies"
    try await library.store.ingest(.diamond(record), scope: library.scope)
    let model = LibraryModel(library: library)
    model.searchText = "waterlilies"
    await model.load()
    #expect(model.items.isEmpty)
    model.searchesNotesAndSource = true
    await model.load()
    #expect(model.items.map(\.recordID) == ["one"])
  }

  @Test func missingLabelsDoNotPreventFilteringByRelationID() {
    let record = project("one", company: "company-a").withExpand(nil)
    let options = LibraryFilterOptions(items: [.diamond(record)], section: .diamonds,
      userID: "feature-user")
    #expect(options.companies == [LibraryFilterOption(id: "company-a", name: "Unavailable company")])
    #expect(LibraryFilters(companyID: "company-a").matches(.diamond(record)))
    #expect(LibraryFilterOptions(items: [.diamond(record)], section: .books,
      userID: "feature-user").companies.isEmpty)
    #expect(LibraryFilters(tagIDs: ["missing"]).identity != LibraryFilters().identity)
    #expect(LibraryFilters(tagIDs: ["a", "b"]).identity == LibraryFilters(tagIDs: ["b", "a"]).identity)
  }

  @Test func eachDiamondDimensionRequiresItsOwnMatch() {
    let item = LibraryItem.diamond(project("one", company: "company-a", tags: ["tag-a"]))
    #expect(LibraryFilters(companyID: "company-a").matches(item))
    #expect(!LibraryFilters(companyID: "company-b").matches(item))
    #expect(!LibraryFilters(artistID: "artist-b").matches(item))
    #expect(!LibraryFilters(drillShape: "square").matches(item))
    #expect(!LibraryFilters(completionYear: 2026).matches(item))
    #expect(!LibraryFilters(tagIDs: ["tag-b"]).matches(item))
    #expect(LibraryFilters(completionYear: 2025).matches(item))
    #expect(LibraryFilters.year(in: "invalid") == nil)
    #expect(LibraryFilters.year(in: nil) == nil)
  }

  @Test func coloringMatchesAnyIDWithinEachDimension() async throws {
    let library = try localFeatureLibrary()
    for record in [book("first", publisher: "publisher-a", illustrator: "illustrator-a", tags: ["tag-a"]),
      book("second", publisher: "publisher-b", illustrator: "illustrator-b", tags: ["tag-b"])]
    {
      try await library.store.ingest(.book(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    model.select(.books)
    model.filters = LibraryFilters(publisherIDs: ["publisher-a", "publisher-b"],
      illustratorIDs: ["illustrator-a"], tagIDs: ["tag-a", "tag-b"])
    await model.load()
    #expect(model.items.map(\.recordID) == ["first"])
    model.filters.illustratorIDs = ["illustrator-b"]
    await model.load()
    #expect(model.items.map(\.recordID) == ["second"])
    model.filters.tagIDs = ["tag-a"]
    await model.load()
    #expect(model.items.isEmpty)
  }

  @Test func mysteryFilterUsesOnlyExplicitlyMarkedBooks() {
    var record = book("one", publisher: "publisher", illustrator: "artist", tags: [])
    let filters = LibraryFilters(mysteryOnly: true)
    #expect(filters.identity != LibraryFilters().identity)
    #expect(filters.activeFacets == ["Mystery books only"])
    #expect(!filters.matches(.book(record)))
    record.isMystery = false
    #expect(!filters.matches(.book(record)))
    record.isMystery = true
    #expect(filters.matches(.book(record)))
    #expect(!LibraryFilters(mysteryOnly: true, publisherIDs: ["other"]).matches(.book(record)))
  }

  @Test func badgeCountsFacetsInsteadOfSelectedIDs() {
    let filters = LibraryFilters(companyID: "company", completionYear: 2026,
      publisherIDs: ["one", "two"], tagIDs: ["one", "two"])
    #expect(filters.activeFacets == ["Company", "Finished in", "Publisher", "Tags"])
    #expect(filters.activeFacets.count == 4)
    #expect(LibraryFilters().activeFacets.isEmpty)
  }

  @Test func craftSwitchAndShelfHandoffResetFilters() throws {
    let model = LibraryModel(library: try localFeatureLibrary())
    model.filters.companyID = "company-a"
    let identity = model.listingIdentity
    model.select(.books)
    #expect(model.filters.isEmpty)
    #expect(model.listingIdentity != identity)
    model.filters.publisherIDs = ["publisher-a"]
    model.select(.books)
    #expect(!model.filters.isEmpty)
    model.apply(LibraryRequest(section: .books, status: "completed"))
    #expect(model.filters.isEmpty)
    #expect(model.statusFilter == "completed")
  }

  @Test func optionsUseOwnedIDsAndKeepEqualNamesDistinct() {
    let items: [LibraryItem] = [
      .diamond(project("one", company: "company-a", tags: ["tag-a"])),
      .diamond(project("two", company: "company-b", tags: ["tag-b"])),
      .diamond(project("foreign", company: "private-company", tags: ["private-tag"], user: "other-user"))]
    let options = LibraryFilterOptions(items: items, section: .diamonds, userID: "feature-user")
    #expect(options.companies.map(\.id) == ["company-a", "company-b"])
    #expect(options.tags.map(\.id) == ["tag-a", "tag-b"])
    #expect(!LibraryFilters(companyID: "company-a").matches(items[1]))
  }

  @Test func staleExpandedNamesDoNotLabelAnotherRelation() {
    let named = project("one", company: "company-b")
    let pendingEdit = project("two", company: "company-b").withExpand(DiamondProjectExpand(
      company: NamedRelationRecord(id: "company-a", name: "Previous company"),
      artist: nil, projectTags: []))
    let options = LibraryFilterOptions(items: [.diamond(named), .diamond(pendingEdit)],
      section: .diamonds, userID: "feature-user")
    #expect(options.companies == [LibraryFilterOption(id: "company-b", name: "Same company")])
    let reversed = LibraryFilterOptions(items: [.diamond(pendingEdit), .diamond(named)],
      section: .diamonds, userID: "feature-user")
    #expect(reversed.companies == options.companies)
    #expect(reversed.artists == [LibraryFilterOption(id: "artist-a", name: "Same artist")])
  }

  @Test func accountModelsDoNotCarrySelectionsOrOptions() async throws {
    let library = try localFeatureLibrary()
    try await library.store.ingest(.diamond(project("one", company: "company-a")), scope: library.scope)
    let first = LibraryModel(library: library)
    first.filters.companyID = "company-a"
    await first.load()
    let second = LibraryModel(library: try localFeatureLibrary(userID: "other-user"))
    await second.load()
    #expect(second.filters.isEmpty)
    #expect(second.filterOptions.companies.isEmpty)
    #expect(second.items.isEmpty)
    #expect(first.filterOptions.companies.map(\.id) == ["company-a"])
  }

  @Test func staleSelectionsRemainClearableAfterRemoval() async throws {
    let library = try localFeatureLibrary()
    let record = project("one", company: "company-a")
    try await library.store.ingest(.diamond(record), scope: library.scope)
    let model = LibraryModel(library: library)
    model.filters.companyID = "company-a"
    await model.load()
    try await library.store.removeConfirmed(scope: library.scope, key: LibraryItem.diamond(record).localRecordKey)
    await model.load()
    #expect(model.filterOptions.companies.isEmpty)
    #expect(model.filters.companyID == "company-a")
    #expect(model.items.isEmpty)
    model.resetFilters()
    #expect(model.filters.isEmpty)
  }

  @Test func diamondVisibilityDefaultsAndExplicitShelves() async throws {
    let library = try localFeatureLibrary()
    for record in [
      project("full", company: "company-a"),
      project("mini", company: "company-a", kitCategory: "mini"),
      project("archived", company: "company-a", status: "archived"),
      project("destashed", company: "company-a", status: "destashed"),
    ] {
      try await library.store.ingest(.diamond(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    await model.load()
    #expect(model.items.map(\.recordID) == ["mini", "full"])
    #expect(model.allStatusCount == 2)
    #expect(model.statusCounts["archived"] == 1)
    #expect(model.statusCounts["destashed"] == 1)

    model.filters.includeArchived = true
    model.filters.includeDestashed = true
    model.filters.includeMiniKits = false
    await model.load()
    #expect(model.items.map(\.recordID) == ["full", "archived", "destashed"])
    #expect(model.allStatusCount == 3)
    #expect(model.statusCounts["wishlist"] == 1)

    model.apply(LibraryRequest(section: .diamonds, status: "archived"))
    await model.load()
    #expect(model.items.map(\.recordID) == ["archived"])
    #expect(model.filters.isEmpty)
    #expect(model.library.shelfCounts(for: .diamonds)["destashed"] == 1)
  }

  @Test func bookStatusSelectionCombinesStatusesAndRetainsShelfHandoffs() async throws {
    let library = try localFeatureLibrary()
    for status in ["purchased", "in_progress", "completed", "archived", "destashed"] {
      try await library.store.ingest(.book(featureBook(status, title: status, status: status)),
        scope: library.scope)
    }
    let model = LibraryModel(library: library)
    model.select(.books)
    await model.load()
    #expect(model.sort == .addedNewest)
    #expect(model.shelves.map(\.status) == ["in_progress", "purchased", "completed"])
    #expect(model.allStatusCount == 3)

    model.filters.includeArchived = true
    model.filters.includeDestashed = true
    await model.load()
    #expect(model.allStatusCount == 5)
    let includeAll = model.listingIdentity
    model.selectedStatuses = ["purchased", "completed"]
    await model.load()
    #expect(model.listingIdentity != includeAll)
    #expect(model.filters.includeArchived)
    #expect(model.filters.includeDestashed)
    #expect(!model.isShelved)
    #expect(model.items.map(\.recordID) == ["completed", "purchased"])

    model.selectedStatuses = []
    await model.load()
    #expect(model.shelves.map(\.status) == ["in_progress", "purchased", "completed", "archived", "destashed"])

    model.apply(LibraryRequest(section: .books, status: "destashed"))
    await model.load()
    #expect(model.selectedStatuses == ["destashed"])
    #expect(model.items.map(\.recordID) == ["destashed"])
  }

  @Test func dateSortKeepsUndatedLastAcrossPagesInEitherDirection() async throws {
    let library = try localFeatureLibrary()
    for index in 0..<31 {
      let record = project("missing-\(index)", company: "company-a",
        status: index.isMultiple(of: 2) ? "wishlist" : "purchased")
      try await library.store.ingest(.diamond(record), scope: library.scope)
    }
    let dated = [
      ("old", "2025-01-10"),
      ("'alpha", "2026-01-10"),
      ("zulu", "2026-01-10"),
    ]
    for (id, date) in dated {
      var record = project(id, company: "company-a", status: "stash")
      record.dateReceived = date
      try await library.store.ingest(.diamond(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    for (sort, titleOrder) in [
      (LibrarySort.receivedNewest, ["zulu", "'alpha", "old"]),
      (.receivedOldest, ["old", "'alpha", "zulu"]),
    ] {
      model.sort = sort
      await model.load()
      #expect(model.datedItemCount == 3)
      #expect(model.undatedCount == 31)
      #expect(model.items.prefix(3).map(\.recordID) == titleOrder)
      #expect(model.items.count == 30)
      #expect(model.canLoadMore)
      await model.load(reset: false)
      #expect(model.datedItemCount == 3)
      #expect(model.items.dropFirst(3).count == 31)
      #expect(!model.canLoadMore)
    }
  }

  @Test func diamondAttributesUseStatusOrderAndKeepMissingValuesLast() async throws {
    let library = try localFeatureLibrary()
    let records = [
      project("without", company: "company-a", status: "purchased", width: 0).withExpand(nil),
      project("alpha", company: "company-a", status: "wishlist", width: 32),
      project("beta", company: "company-b", status: "progress", width: 18),
    ]
    for record in records {
      try await library.store.ingest(.diamond(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    for (sort, expected) in [
      (LibrarySort.statusAscending, ["alpha", "without", "beta"]),
      (.statusDescending, ["beta", "without", "alpha"]),
      (.widthAscending, ["beta", "alpha", "without"]),
      (.widthDescending, ["alpha", "beta", "without"]),
      (.companyDescending, ["beta", "alpha", "without"]),
      (.artistAscending, ["alpha", "beta", "without"]),
    ] {
      model.sort = sort
      await model.load()
      #expect(model.items.map(\.recordID) == expected)
    }

    model.sort = .recentlyUpdated
    await model.load()
    #expect(model.isShelved)
    #expect(model.items.map(\.recordID) == ["beta", "without", "alpha"])
    model.usesTableLayout = true
    await model.load()
    #expect(!model.isShelved)
    #expect(model.items.map(\.recordID) == ["without", "beta", "alpha"])
  }

  @Test func bookSortsUseCreatedPublisherIDCompletionAndActivity() async throws {
    let library = try localFeatureLibrary()
    var first = book("alpha", publisher: "publisher-z", illustrator: "artist", tags: [],
      created: "2026-02-01", completion: 75)
    first.lastActivityAt = "2026-04-01"
    var second = book("beta", publisher: "publisher-a", illustrator: "artist", tags: [],
      created: "2026-03-01", completion: 20)
    second.lastActivityAt = "2026-05-01"
    let missing = book("gamma", publisher: "", illustrator: "artist", tags: [],
      created: "2026-01-01")
    for record in [first, second, missing] {
      try await library.store.ingest(.book(record), scope: library.scope)
    }
    let model = LibraryModel(library: library)
    model.select(.books)
    for (sort, expected) in [
      (LibrarySort.addedNewest, ["beta", "alpha", "gamma"]),
      (.addedOldest, ["gamma", "alpha", "beta"]),
      (.publisherAscending, ["gamma", "beta", "alpha"]),
      (.publisherDescending, ["alpha", "beta", "gamma"]),
      (.completionDescending, ["alpha", "beta", "gamma"]),
      (.completionAscending, ["gamma", "beta", "alpha"]),
      (.activityNewest, ["beta", "alpha", "gamma"]),
      (.activityOldest, ["gamma", "alpha", "beta"]),
    ] {
      model.sort = sort
      await model.load()
      #expect(model.items.map(\.recordID) == expected)
    }
  }

  @Test func managedTagCountsOpenTheSameLibraryEvenWithReusedIDs() async throws {
    let library = try localFeatureLibrary()
    let items: [LibraryItem] = [
      .diamond(project("kit", company: "maker", tags: ["shared"], status: "archived")),
      .book(book("one", publisher: "publisher", illustrator: "artist", tags: ["shared"])),
      .book(book("two", publisher: "publisher", illustrator: "artist", tags: ["elsewhere"])),
    ]
    for item in items { try await library.store.ingest(item, scope: library.scope) }
    let foreign = project("foreign", company: "maker", tags: ["shared"], user: "other")
    let model = LibraryModel(library: library)
    for (kind, expected) in [(ListKind.diamondTag, "kit"), (.coloringTag, "one")] {
      let counts = kind.usageCounts(in: items + [.diamond(foreign)], userID: library.userID)
      #expect(counts?["shared"] == 1)
      let request = try #require(kind.libraryRequest(for: "shared"))
      model.apply(request)
      await model.load()
      #expect(model.items.map(\.recordID) == [expected])
    }
  }

  private func project(_ id: String, company: String, tags: [String] = [],
    user: String = "feature-user", status: String = "wishlist", kitCategory: String = "full",
    width: Double? = nil) -> DiamondProjectRecord
  {
    DiamondProjectRecord(id: id, title: id, user: user, company: company,
      artist: "artist-a", status: status, kitCategory: kitCategory, drillShape: "round",
      generalNotes: nil, width: width, height: nil, image: nil, dateStarted: nil,
      dateCompleted: "2025-12-31 23:59:59.000Z", created: "2026-01-01", updated: "2026-01-01",
      expand: DiamondProjectExpand(company: NamedRelationRecord(id: company, name: "Same company"),
        artist: NamedRelationRecord(id: "artist-a", name: "Same artist"),
        projectTags: tags.map { ProjectTagRecord(id: "link-\($0)",
          expand: .init(tag: TagRecord(id: $0, name: "Same tag"))) }))
  }

  private func book(_ id: String, publisher: String, illustrator: String,
    tags: [String], created: String = "2026-01-01", completion: Double? = nil) -> ColoringBookRecord
  {
    ColoringBookRecord(id: id, user: "feature-user", title: id, series: nil,
      status: "purchased", totalPages: 40, completedPages: nil, completionPercentage: completion,
      coverImage: nil, publisher: publisher, illustrator: illustrator,
      created: created, updated: "2026-01-01",
      expand: ColoringBookExpand(publisher: NamedRelationRecord(id: publisher, name: "Same publisher"),
        illustrator: NamedRelationRecord(id: illustrator, name: "Same illustrator"),
        bookTags: tags.map { ColoringBookTagRecord(id: "link-\($0)",
          expand: .init(tag: TagRecord(id: $0, name: "Same tag"))) }))
  }
}
