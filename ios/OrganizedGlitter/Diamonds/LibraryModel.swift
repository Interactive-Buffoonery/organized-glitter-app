import Foundation
import Observation

enum LibrarySection: String, CaseIterable, Identifiable {
  case diamonds = "Diamond projects"
  case books = "Coloring books"
  case pages = "Coloring pages"

  var id: Self { self }

  static func available(for verticals: VerticalPreferences) -> [Self] {
    [Self.diamonds, .books].filter { section in
      switch section {
      case .diamonds:
        verticals.diamondPainting
      case .books, .pages:
        verticals.coloringBooks
      }
    }
  }

  var systemImage: String {
    switch self {
    case .diamonds: "sparkles.rectangle.stack"
    case .books: "books.vertical"
    case .pages: "pencil.and.scribble"
    }
  }

  var pickerTitle: String {
    switch self {
    case .diamonds: "Diamond art"
    case .books: "Coloring"
    case .pages: "Pages"
    }
  }

  var statusOptions: [String] {
    switch self {
    case .diamonds: DiamondStatus.allCases.map(\.rawValue)
    case .books: BookStatus.allCases.map(\.rawValue)
    case .pages: PageStatus.allCases.map(\.rawValue)
    }
  }

  func statusSystemImage(_ rawValue: String) -> String {
    switch self {
    case .diamonds: DiamondStatus.systemImage(for: rawValue)
    case .books: BookStatus.systemImage(for: rawValue)
    case .pages: PageStatus.systemImage(for: rawValue)
    }
  }

  /// Pages are created from their book, so they have no create target.
  var createTarget: CreateTarget? {
    switch self {
    case .diamonds: .diamond
    case .books: .book
    case .pages: nil
    }
  }

  func statusLabel(_ rawValue: String) -> String {
    switch self {
    case .diamonds: DiamondStatus.label(for: rawValue)
    case .books: BookStatus.label(for: rawValue)
    case .pages: PageStatus.label(for: rawValue)
    }
  }

  /// Shelf order when browsing everything: active work first, then what's
  /// waiting, then finished or gone.
  var shelfOrder: [String] {
    switch self {
    case .diamonds:
      [DiamondStatus.progress, .onhold, .kitted, .stash, .purchased, .wishlist,
       .completed, .archived, .destashed].map(\.rawValue)
    case .books:
      [BookStatus.inProgress, .inStash, .purchased, .wishlist, .completed, .archived,
       .destashed].map(\.rawValue)
    case .pages:
      [PageStatus.inProgress, .onHold, .paletteChosen, .notStarted, .completed].map(\.rawValue)
    }
  }

  var defaultSort: LibrarySort {
    self == .books ? .addedNewest : .recentlyUpdated
  }

  var sortOptions: [LibrarySort] {
    switch self {
    case .diamonds:
      [.recentlyUpdated, .leastRecentlyUpdated, .titleAscending, .titleDescending,
       .purchasedNewest, .purchasedOldest, .receivedNewest, .receivedOldest,
       .startedNewest, .startedOldest, .finishedNewest, .finishedOldest,
       .companyAscending, .companyDescending, .artistAscending, .artistDescending,
       .statusAscending, .statusDescending, .widthAscending, .widthDescending]
    case .books:
      [.addedNewest, .addedOldest, .titleAscending, .titleDescending,
       .publisherAscending, .publisherDescending, .completionDescending, .completionAscending,
       .activityNewest, .activityOldest, .recentlyUpdated]
    case .pages:
      [.recentlyUpdated, .pageAscending, .pageDescending]
    }
  }
}

extension LibraryItem {
  var section: LibrarySection {
    switch self {
    case .diamond: .diamonds
    case .book: .books
    case .page: .pages
    }
  }

  /// Owned by the user in that craft; pages belong through an owned book.
  func belongs(
    to section: LibrarySection, userID: String, bookTitles: [String: String]
  ) -> Bool {
    switch (section, self) {
    case (.diamonds, .diamond(let project)): project.user == userID
    case (.books, .book(let book)): book.user == userID
    case (.pages, .page(let page)): bookTitles[page.book] != nil
    default: false
    }
  }
}

/// How a Library screen is reached. iPhone and the collapsed iPad tab bar
/// browse every craft; iPad sidebar rows pin one craft or one of its shelves;
/// Search has its own tab.
enum LibraryPresentation: Hashable {
  case browse
  case craft(LibrarySection)
  case shelf(LibrarySection, status: String)
  case search

  var title: String {
    switch self {
    case .browse: "Library"
    case .craft(let section): section.pickerTitle
    case .shelf(let section, let status): section.statusLabel(status)
    case .search: "Search"
    }
  }

  var pinnedSection: LibrarySection? {
    switch self {
    case .craft(let section), .shelf(let section, _): section
    case .browse, .search: nil
    }
  }

  var showsCraftPicker: Bool {
    pinnedSection == nil
  }

  var showsStatusFilter: Bool {
    switch self {
    case .browse, .craft: true
    case .shelf, .search: false
    }
  }

  var isSearchable: Bool {
    self == .search
  }

  func accepts(_ request: LibraryRequest) -> Bool {
    switch self {
    case .browse: request.section != .pages
    case .craft(let section): section == request.section
    case .shelf(let section, let status): section == request.section && status == request.status
    case .search: request.section == .pages
    }
  }
}

enum DiamondQuickView: String, CaseIterable {
  case waiting = "Waiting to arrive"
  case ready = "Ready to start"
  case inProgress = "In progress"
  case finished = "Finished this year"
}

enum LibrarySort: String, CaseIterable, Identifiable {
  case recentlyUpdated, leastRecentlyUpdated
  case titleAscending, titleDescending
  case purchasedOldest, purchasedNewest
  case receivedOldest, receivedNewest
  case startedOldest, startedNewest
  case finishedOldest, finishedNewest
  case companyAscending, companyDescending
  case artistAscending, artistDescending
  case statusAscending, statusDescending
  case widthAscending, widthDescending
  case addedOldest, addedNewest
  case publisherAscending, publisherDescending
  case completionAscending, completionDescending
  case activityOldest, activityNewest
  case pageAscending, pageDescending

  enum Field: String {
    case updated, title, purchase, received, started, finished, company, artist, status, width
    case added, publisher, completion, activity, page

    var label: String {
      switch self {
      case .purchase: "Purchased"
      case .completion: "Progress"
      default: rawValue.capitalized
      }
    }

    var missingDateLabel: String? {
      switch self {
      case .purchase: "purchase date"
      case .received: "received date"
      case .started: "start date"
      case .finished: "finish date"
      default: nil
      }
    }
  }

  var id: Self { self }

  var field: Field {
    switch self {
    case .recentlyUpdated, .leastRecentlyUpdated: .updated
    case .titleAscending, .titleDescending: .title
    case .purchasedOldest, .purchasedNewest: .purchase
    case .receivedOldest, .receivedNewest: .received
    case .startedOldest, .startedNewest: .started
    case .finishedOldest, .finishedNewest: .finished
    case .companyAscending, .companyDescending: .company
    case .artistAscending, .artistDescending: .artist
    case .statusAscending, .statusDescending: .status
    case .widthAscending, .widthDescending: .width
    case .addedOldest, .addedNewest: .added
    case .publisherAscending, .publisherDescending: .publisher
    case .completionAscending, .completionDescending: .completion
    case .activityOldest, .activityNewest: .activity
    case .pageAscending, .pageDescending: .page
    }
  }

  var ascending: Bool {
    switch self {
    case .leastRecentlyUpdated, .titleAscending, .purchasedOldest, .receivedOldest,
      .startedOldest, .finishedOldest, .companyAscending, .artistAscending,
      .statusAscending, .widthAscending, .addedOldest, .publisherAscending,
      .completionAscending, .activityOldest, .pageAscending: true
    default: false
    }
  }

  var title: String {
    switch self {
    case .recentlyUpdated: "Recently updated"
    case .leastRecentlyUpdated: "Oldest update first"
    case .titleAscending: "Title A to Z"
    case .titleDescending: "Title Z to A"
    case .purchasedOldest: "Oldest purchase first"
    case .purchasedNewest: "Latest purchase first"
    case .receivedOldest: "Oldest delivery first"
    case .receivedNewest: "Latest delivery first"
    case .startedOldest: "Oldest start first"
    case .startedNewest: "Latest start first"
    case .finishedOldest: "Oldest finish first"
    case .finishedNewest: "Latest finish first"
    case .companyAscending: "Company A to Z"
    case .companyDescending: "Company Z to A"
    case .artistAscending: "Artist A to Z"
    case .artistDescending: "Artist Z to A"
    case .statusAscending: "Status, wishlist first"
    case .statusDescending: "Status, destashed first"
    case .widthAscending: "Width, narrowest first"
    case .widthDescending: "Width, widest first"
    case .addedOldest: "Oldest added first"
    case .addedNewest: "Latest added first"
    case .publisherAscending: "Publisher ascending"
    case .publisherDescending: "Publisher descending"
    case .completionAscending: "Least complete first"
    case .completionDescending: "Most complete first"
    case .activityOldest: "Oldest activity first"
    case .activityNewest: "Latest activity first"
    case .pageAscending: "Page number ascending"
    case .pageDescending: "Page number descending"
    }
  }

  func projectDate(_ project: DiamondProjectRecord) -> String? {
    let value: String? = switch field {
    case .purchase: project.datePurchased
    case .received: project.dateReceived
    case .started: project.dateStarted
    case .finished: project.dateCompleted
    default: nil
    }
    guard let value, !value.isEmpty else { return nil }
    return value
  }

  func isUndated(_ item: LibraryItem) -> Bool {
    guard field.missingDateLabel != nil, case .diamond(let project) = item else { return false }
    return projectDate(project) == nil
  }
}

struct LibraryShelf: Identifiable {
  let status: String
  var items: [LibraryItem]

  var id: String { status }
}

struct LibraryRequest: Equatable {
  let id = UUID()
  let section: LibrarySection
  let selection: Selection

  enum Selection: Equatable {
    case status(String)
    case filters(LibraryFilters)
  }

  init(section: LibrarySection, status: String) {
    self.section = section
    selection = .status(status)
  }

  init(artistID: String) {
    self.init(section: .diamonds, filters: LibraryFilters(artistID: artistID))
  }

  init(section: LibrarySection, filters: LibraryFilters) {
    self.section = section
    selection = .filters(filters)
  }

  var status: String? {
    guard case .status(let status) = selection else { return nil }
    return status
  }
}

@MainActor
@Observable
final class LibraryModel {
  let library: LibrarySession
  let searchesColoringPages: Bool
  var client: PocketBaseClient { library.client }
  var userID: String { library.userID }

  var section = LibrarySection.diamonds
  var searchText = ""
  private(set) var committedSearch = ""
  var searchesNotesAndSource = false
  var filters = LibraryFilters()
  var selectedStatuses: Set<String> = [] {
    didSet {
      guard oldValue != selectedStatuses else { return }
      guard hasLoaded, !adjustingListing else { return }
      library.captureAnalytics(section.filterAnalyticsEvent,
        properties: ["record_type": section.analyticsCollection, "filter_active": !selectedStatuses.isEmpty])
    }
  }
  var statusFilter: String? {
    get { selectedStatuses.count == 1 ? selectedStatuses.first : nil }
    set { selectedStatuses = Set([newValue].compactMap { $0 }) }
  }
  var usesTableLayout = false
  var sort = LibrarySort.recentlyUpdated {
    didSet {
      guard hasLoaded, !adjustingListing, oldValue != sort else { return }
      library.captureAnalytics(section.sortAnalyticsEvent,
        properties: ["record_type": section.analyticsCollection, "sort": sort.rawValue])
    }
  }
  var isLoading = false
  var hasLoaded = false
  var errorMessage: String?
  var isMutating = false
  var mutationError: String?

  private(set) var displayedItems: [LibraryItem] = []
  private(set) var shelfCounts: [String: Int] = [:]
  /// Matches for every status under the current filters and search.
  private(set) var statusCounts: [String: Int] = [:]
  private(set) var displayedSort = LibrarySort.recentlyUpdated
  private(set) var undatedCount = 0
  private var currentPage = 0
  private var totalPages = 0
  private var generation = 0
  private var listingEpoch = 0
  private var adjustingListing = false
  private var pendingSearch: PendingSearch?
  @ObservationIgnored private let loadLocal: @MainActor () async throws -> Void
  var onSessionExpired: (@MainActor @Sendable () async -> Void)?

  init(
    library: LibrarySession,
    searchesColoringPages: Bool = false,
    loadLocal: (@MainActor () async throws -> Void)? = nil
  ) {
    self.library = library
    self.searchesColoringPages = searchesColoringPages
    self.loadLocal = loadLocal ?? { try await library.loadLocal() }
  }

  private(set) var filterOptions = LibraryFilterOptions(items: [], section: .diamonds, userID: "")

  func resetFilters() {
    filters = LibraryFilters()
  }

  var items: [LibraryItem] {
    displayedItems
  }

  /// Default galleries group by status. Tables and explicit sorts order the
  /// complete listing so a shelf boundary cannot split a sort group.
  var isShelved: Bool {
    selectedStatuses.isEmpty && committedSearch.isEmpty && !usesTableLayout
      && sort == section.defaultSort
  }

  /// Loaded items grouped by status. Shelved listings sort by shelf first, so
  /// each shelf is one contiguous run even across pages.
  var shelves: [LibraryShelf] {
    var shelves: [LibraryShelf] = []
    for item in displayedItems {
      if shelves.last?.status == item.status {
        shelves[shelves.count - 1].items.append(item)
      } else {
        shelves.append(LibraryShelf(status: item.status, items: [item]))
      }
    }
    return shelves
  }

  var allStatusCount: Int {
    statusCounts.reduce(into: 0) { count, entry in
      if searchesColoringPages || filters.includesStatus(entry.key) { count += entry.value }
    }
  }

  var datedItemCount: Int {
    displayedItems.firstIndex(where: displayedSort.isUndated) ?? displayedItems.count
  }

  var canLoadMore: Bool {
    currentPage < totalPages
  }

  /// Observed by Library's load task. Section, status, sort, and the committed
  /// search query are included so browsing changes reload; `listingEpoch`
  /// changes when a handoff clears search without changing the other fields.
  var listingIdentity: String {
    "\(section.rawValue)|\(selectedStatuses.sorted().joined(separator: ","))|\(usesTableLayout)|\(sort.rawValue)|\(committedSearch)|\(searchesNotesAndSource)|\(filters.identity)|\(listingEpoch)"
  }

  func apply(_ request: LibraryRequest) {
    let previousAdjustment = adjustingListing
    adjustingListing = true
    defer { adjustingListing = previousAdjustment }
    pendingSearch = nil
    select(request.section)
    resetFilters()
    searchText = ""
    committedSearch = ""
    statusFilter = request.status
    if case .filters(let requested) = request.selection {
      filters = requested
      filters.includeArchived = true
      filters.includeDestashed = true
    }
    sort = defaultSort
    listingEpoch += 1
  }

  func apply(_ view: DiamondQuickView, today: Date = .now) {
    guard section == .diamonds else { return }
    resetFilters()
    pendingSearch = nil
    committedSearch = ""
    searchText = ""
    searchesNotesAndSource = false
    switch view {
    case .waiting:
      statusFilter = DiamondStatus.purchased.rawValue
      sort = .purchasedOldest
    case .ready:
      statusFilter = DiamondStatus.kitted.rawValue
      sort = .recentlyUpdated
    case .inProgress:
      statusFilter = DiamondStatus.progress.rawValue
      sort = .startedNewest
    case .finished:
      filters.completionYear = Calendar(identifier: .gregorian).component(.year, from: today)
      statusFilter = DiamondStatus.completed.rawValue
      sort = .finishedNewest
    }
  }

  func select(_ section: LibrarySection, userInitiated: Bool = false) {
    let previousAdjustment = adjustingListing
    adjustingListing = true
    defer { adjustingListing = previousAdjustment }
    guard self.section != section else {
      return
    }
    pendingSearch = nil
    self.section = section
    if userInitiated {
      library.captureAnalytics(.craftChanged, properties: ["record_type": section.analyticsCollection])
    }
    resetFilters()
    filterOptions = LibraryFilterOptions(items: [], section: section, userID: userID)
    searchText = ""
    committedSearch = ""
    statusFilter = nil
    sort = defaultSort
  }

  private var defaultSort: LibrarySort {
    searchesColoringPages ? .recentlyUpdated : section.defaultSort
  }

  func submitSearch() async {
    let previousAdjustment = adjustingListing
    adjustingListing = true
    if section == .pages {
      section = .books
      sort = .recentlyUpdated
    }
    statusFilter = nil
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    pendingSearch = query.isEmpty ? nil : PendingSearch(section: section, query: query)
    adjustingListing = previousAdjustment
    await load()
  }

  func clearSearch() async {
    guard !searchText.isEmpty || !committedSearch.isEmpty else {
      return
    }
    pendingSearch = nil
    searchText = ""
    committedSearch = ""
    await load()
  }

  /// Keeps Library on an enabled craft when preferences load or change.
  func align(to verticals: VerticalPreferences) {
    let available = LibrarySection.available(for: verticals)
    let isEnabledPageListing = section == .pages && verticals.coloringBooks
    if !available.contains(section), !isEnabledPageListing, let first = available.first {
      select(first)
    }
  }

  /// Reloads the listing after a save, then returns the record that should stay
  /// selected. Filtered-out saves return `nil`; records that still belong but
  /// are absent from page 1 keep the saved snapshot, including any expand the
  /// listing already had. Page writes omit the parent book, and page-number
  /// sort often leaves the edited page off page 1.
  func selection(
    afterSaving item: LibraryItem, previousSelection: LibraryItem? = nil
  ) async -> LibraryItem? {
    let snapshot = item.retainingListingContext(
      from: previousSelection ?? items.first(where: { $0.id == item.id }))
    await load()
    if let refreshed = items.first(where: { $0.id == item.id }) {
      return refreshed
    }
    return matchesCurrentListing(snapshot, bookTitles: ownedBookTitles()) ? snapshot : nil
  }

  func acceptSavedBook(_ book: ColoringBookRecord) {
    let saved = LibraryItem.book(book)
    guard let index = displayedItems.firstIndex(where: { $0.id == saved.id }) else { return }
    let updated = saved
      .retainingListingContext(from: displayedItems[index])
    if matchesCurrentListing(updated, bookTitles: ownedBookTitles()) {
      displayedItems[index] = updated
      displayedItems.sort(by: precedes)
    } else {
      displayedItems.remove(at: index)
    }
  }

  func load(reset: Bool = true) async {
    if !reset, isLoading || !canLoadMore {
      return
    }

    if reset {
      committedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
      generation += 1
    }
    let requestGeneration = generation
    let requestedSection = section
    let requestedSearch = committedSearch
    let requestedPage = reset ? 1 : currentPage + 1

    isLoading = true
    errorMessage = nil
    defer {
      if requestGeneration == generation {
        isLoading = false
        hasLoaded = true
      }
    }

    do {
      if reset { try await loadLocal() }
      guard requestGeneration == generation, section == requestedSection else { return }
      displayedSort = sort
      filterOptions = LibraryFilterOptions(items: library.items, section: section, userID: userID)
      if !library.hasSnapshot && library.items.isEmpty {
        displayedItems = []
        shelfCounts = [:]
        statusCounts = [:]
        undatedCount = 0
        currentPage = 0
        totalPages = 0
        discardPendingSearch(section: requestedSection, query: requestedSearch)
        return
      }
      let bookTitles = ownedBookTitles()
      let matching = library.items.filter { matchesCurrentListing($0, bookTitles: bookTitles) }
        .sorted(by: precedes)
      undatedCount = matching.count { sort.isUndated($0) }
      shelfCounts = matching.reduce(into: [:]) { $0[$1.status, default: 0] += 1 }
      statusCounts = library.items
        .filter { matchesCurrentListing($0, bookTitles: bookTitles, ignoringStatus: true) }
        .reduce(into: [:]) { $0[$1.status, default: 0] += 1 }
      totalPages = (matching.count + Self.pageSize - 1) / Self.pageSize
      currentPage = min(requestedPage, totalPages)
      displayedItems = Array(matching.prefix(requestedPage * Self.pageSize))
      capturePendingSearch(section: requestedSection, query: requestedSearch)
    } catch APIError.cancelled {
      return
    } catch is CancellationError {
      return
    } catch APIError.unauthenticated {
      guard requestGeneration == generation else {
        return
      }
      discardPendingSearch(section: requestedSection, query: requestedSearch)
      errorMessage = APIError.unauthenticated.libraryMessage
      await onSessionExpired?()
    } catch {
      guard requestGeneration == generation else {
        return
      }
      discardPendingSearch(section: requestedSection, query: requestedSearch)
      errorMessage = error.libraryMessage
    }
  }

  func refresh() async {
    do {
      try await library.refresh()
      await load()
    } catch {
      errorMessage = error.libraryMessage
    }
  }

  func delete(_ item: LibraryItem) async {
    guard !isMutating else {
      return
    }
    let collection: String
    let recordID: String
    switch item {
    case .diamond(let project):
      collection = "projects"
      recordID = project.id
    case .book(let book):
      collection = "coloring_books"
      recordID = book.id
    case .page:
      // ponytail: pages are deleted through their book, so no detail view wires
      // up onDelete for one. Required for exhaustiveness, not dead weight.
      return
    }

    isMutating = true
    mutationError = nil
    defer { isMutating = false }

    do {
      try await library.delete(collection: collection, id: recordID)
      await load()
    } catch {
      if [.offline, .server, .tryLater].contains(error as? APIError) {
        do {
          try await library.refreshFromServer()
          await load()
          if !library.items.contains(where: { $0.id == item.id }) {
            return
          }
          mutationError = "The item is still in your account. Try deleting it again."
        } catch {
          mutationError =
            "Delete status is unknown. Reconnect and refresh your library before trying again."
        }
      } else {
        mutationError = error.userMessage(
          permission: "Your account does not have permission to delete this item.",
          fallback: "The item could not be deleted. Try again."
        )
      }
    }
  }

  private static let pageSize = 30

  private struct PendingSearch: Equatable {
    let section: LibrarySection
    let query: String
  }

  private func capturePendingSearch(section: LibrarySection, query: String) {
    guard pendingSearch == PendingSearch(section: section, query: query) else { return }
    pendingSearch = nil
    library.captureAnalytics(section == .diamonds ? .searchPerformed : .booksSearchPerformed,
      properties: ["record_type": section.analyticsCollection,
        "result_count": min(10_000, shelfCounts.values.reduce(0, +))])
  }

  private func discardPendingSearch(section: LibrarySection, query: String) {
    if pendingSearch == PendingSearch(section: section, query: query) { pendingSearch = nil }
  }

  private func ownedBookTitles() -> [String: String] {
    section == .pages || searchesColoringPages ? library.ownedBookTitles() : [:]
  }

  private func matchesCurrentListing(
    _ item: LibraryItem, bookTitles: [String: String], ignoringStatus: Bool = false
  ) -> Bool {
    let includesPage = searchesColoringPages && section == .books && !committedSearch.isEmpty
      && item.belongs(to: .pages, userID: userID, bookTitles: bookTitles)
    guard includesPage || item.belongs(to: section, userID: userID, bookTitles: bookTitles) else {
      return false
    }

    guard filters.matches(item) else { return false }

    if !ignoringStatus {
      if !selectedStatuses.isEmpty {
        guard selectedStatuses.contains(item.status) else { return false }
      } else if !searchesColoringPages, !filters.includesStatus(item.status) {
        return false
      }
    }

    let search = committedSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !search.isEmpty else {
      return true
    }

    switch item {
    case .diamond(let project):
      return matchesSearch(
        search,
        [
          project.title,
          searchesNotesAndSource ? project.generalNotes : nil,
          searchesNotesAndSource ? project.sourceURL : nil,
          project.expand?.artist?.name,
          project.expand?.company?.name,
        ])
    case .book(let book):
      return matchesSearch(
        search,
        [
          book.title,
          book.expand?.publisher?.name,
          book.expand?.illustrator?.name,
        ])
    case .page(let page):
      if let pageNumber = Int(search), page.pageNumber == pageNumber {
        return true
      }
      let bookTitle = page.expand?.book?.title ?? bookTitles[page.book] ?? ""
      return matchesSearch(search, [bookTitle, page.revealedSubject])
    }
  }

  private func matchesSearch(_ search: String, _ values: [String?]) -> Bool {
    values.contains { ($0 ?? "").localizedCaseInsensitiveContains(search) }
  }

  private func precedes(_ lhs: LibraryItem, _ rhs: LibraryItem) -> Bool {
    if isShelved, lhs.status != rhs.status {
      let order = section.shelfOrder
      let left = order.firstIndex(of: lhs.status) ?? order.count
      let right = order.firstIndex(of: rhs.status) ?? order.count
      return left == right ? lhs.status < rhs.status : left < right
    }
    switch (lhs, rhs) {
    case (.diamond(let left), .diamond(let right)):
      return projectPrecedes(left, right)
    case (.book(let left), .book(let right)):
      return bookPrecedes(left, right)
    case (.page(let left), .page(let right)) where sort.field == .page:
      return ordered(left.pageNumber, right.pageNumber) ?? (left.id < right.id)
    default:
      // Search can combine books and pages. It uses a single update order.
      return ordered(lhs.updated, rhs.updated) ?? (lhs.id < rhs.id)
    }
  }

  private func projectPrecedes(_ lhs: DiamondProjectRecord, _ rhs: DiamondProjectRecord) -> Bool {
    let primary: Bool? = switch sort.field {
    case .updated: ordered(lhs.updated, rhs.updated)
    case .purchase, .received, .started, .finished:
      orderedMissingLast(sort.projectDate(lhs), sort.projectDate(rhs), by: ordered)
    case .company:
      orderedMissingLast(relationName(lhs.company, lhs.expand?.company),
        relationName(rhs.company, rhs.expand?.company), by: ordered)
    case .artist:
      orderedMissingLast(relationName(lhs.artist, lhs.expand?.artist),
        relationName(rhs.artist, rhs.expand?.artist), by: ordered)
    case .status:
      ordered(Self.projectStatusOrder[lhs.status, default: 0],
        Self.projectStatusOrder[rhs.status, default: 0])
    case .width:
      orderedMissingLast(lhs.width.flatMap { $0 > 0 ? $0 : nil },
        rhs.width.flatMap { $0 > 0 ? $0 : nil }, by: ordered)
    default: nil
    }
    let leftTitle = lhs.title.drop(while: { $0 == " " || $0 == "'" }).lowercased()
    let rightTitle = rhs.title.drop(while: { $0 == " " || $0 == "'" }).lowercased()
    return primary ?? ordered(leftTitle, rightTitle) ?? (lhs.id < rhs.id)
  }

  private func bookPrecedes(_ lhs: ColoringBookRecord, _ rhs: ColoringBookRecord) -> Bool {
    let primary: Bool? = switch sort.field {
    case .added: ordered(lhs.created, rhs.created)
    case .title: ordered(lhs.title, rhs.title)
    case .publisher: ordered(lhs.publisher ?? "", rhs.publisher ?? "")
    case .completion: ordered(lhs.completionPercentage ?? 0, rhs.completionPercentage ?? 0)
    case .activity: ordered(lhs.lastActivityAt ?? "", rhs.lastActivityAt ?? "")
    default: ordered(lhs.updated, rhs.updated)
    }
    return primary ?? (lhs.id < rhs.id)
  }

  private static let projectStatusOrder = [
    "wishlist": 1, "purchased": 2, "stash": 3, "kitted": 4, "progress": 5,
    "onhold": 6, "completed": 7, "archived": 8, "destashed": 9,
  ]

  private func relationName(_ id: String?, _ relation: NamedRelationRecord?) -> String? {
    guard let relation, relation.id == id, !relation.name.isEmpty else { return nil }
    return relation.name.lowercased()
  }

  private func orderedMissingLast<Value>(
    _ lhs: Value?, _ rhs: Value?, by compare: (Value, Value) -> Bool?
  ) -> Bool? {
    switch (lhs, rhs) {
    case (.some(let left), .some(let right)): compare(left, right)
    case (.some, .none): true
    case (.none, .some): false
    case (.none, .none): nil
    }
  }

  private func ordered<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> Bool? {
    guard lhs != rhs else { return nil }
    return sort.ascending ? lhs < rhs : rhs < lhs
  }

  // PocketBase's text sort compares bytes. Swift strings equate canonically
  // equivalent values, which can produce a different order from the web.
  private func ordered(_ lhs: String, _ rhs: String) -> Bool? {
    guard !lhs.utf8.elementsEqual(rhs.utf8) else { return nil }
    return sort.ascending
      ? lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
      : rhs.utf8.lexicographicallyPrecedes(lhs.utf8)
  }
}

extension Error {
  fileprivate var libraryMessage: String {
    switch self as? APIError {
    case .offline:
      "You’re offline. Reconnect and try again."
    case .forbidden:
      "Your account does not have permission to view this collection."
    case .unauthenticated:
      "Your session has expired. Sign in again."
    default:
      "Your library is unavailable right now. Try again shortly."
    }
  }
}

extension LibrarySection {
  var filterAnalyticsEvent: AnalyticsEvent {
    switch self {
    case .diamonds: .filterChanged
    case .books: .booksFilterChanged
    case .pages: .pagesFilterChanged
    }
  }

  var sortAnalyticsEvent: AnalyticsEvent {
    switch self {
    case .diamonds: .sortChanged
    case .books: .booksSortChanged
    case .pages: .pagesSortChanged
    }
  }

  var analyticsCollection: String {
    switch self {
    case .diamonds: "projects"
    case .books: "coloring_books"
    case .pages: "coloring_pages"
    }
  }
}
