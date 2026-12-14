import Foundation
import Observation
import Network

@MainActor
@Observable
final class LibrarySession {
  let analytics: NativeAnalytics?
  let client: PocketBaseClient
  let scope: LocalAccountScope
  let store: LocalLibraryStore
  private let coordinator: LocalSyncCoordinator
  private var latestPageUndo: PageStatusUndo?
  private var syncTask: Task<Void, Error>?
  private var isReadRetry = false
  private var retryTask: Task<Void, Never>?
  private var retryAttempt = 0
  private let clock = ContinuousClock()
  private var lastLibraryCheck: ContinuousClock.Instant?
  private var readRetryNotBefore: ContinuousClock.Instant?
  private var passiveNotBefore: ContinuousClock.Instant?
  private var readRetryTask: Task<Void, Never>?
  private var refreshGraceTask: Task<Void, Never>?
  private var manualRefreshRequested = false
  private var refreshFailureMessage: String?
  private var mutationSyncMessage: String?
  private let readRetryDelay: Duration
  private var loadGeneration = 0
  private var appliedLoadGeneration = 0
  private var historyLoadGeneration = 0
  private var historyRevision = 0
  private var nextUpLoadGeneration = 0
  private var sectionWrites: Set<UUID> = []
  private var acknowledgedSpins: [(revision: Int, record: SpinHistoryRecord)] = []
  private var active = true
  private var acceptsChanges = true
  private var onlineWrites = 0
  private var restoringArchive = false
  private var localWrites = 0
  private var writeWaiters: [CheckedContinuation<Void, Never>] = []
  private var onlineRecords: Set<LocalRecordKey> = []
  private var tagResolutions: [ListKind: [String: Task<NamedRelationRecord, Error>]] = [:]
  private var photoRecoveryRecords: Set<LocalRecordKey> = []

  private(set) var spinHistory: [SpinHistoryRecord] = []
  private(set) var spinHistoryLoadState = SpinHistoryLoadState.idle
  private var spinHistoryDraws: [(id: UUID, title: String)] = []
  private(set) var spinHistorySaveStates: [UUID: SpinHistorySaveState] = [:]
  private(set) var spinHistoryLimit = 8
  private(set) var spinHistoryTotal = 0
  private(set) var randomizerNextUp: RandomizerNextUp?
  private(set) var isLoadingRandomizerNextUp = false
  private(set) var isSavingRandomizerNextUp = false
  private(set) var randomizerNextUpError: String?
  private(set) var connectionAvailable: Bool?

  private(set) var items: [LibraryItem] = [] {
    didSet { rebuildShelfCounts() }
  }
  private var randomizerItemsByID: [LocalRecordKey: LibraryItem] = [:]
  private var randomizerCandidatesByMode: [RandomizerMode: [RandomizerCandidate]] = [:]
  private var bookTitles: [String: String] = [:]
  private var mysteryBookIDs: Set<String> = []
  private var countsBySection: [LibrarySection: [String: Int]] = [:]
  private(set) var progressNotes: [DiamondProgressNoteRecord] = []
  private(set) var coloringPageProgressNotes: [ColoringProgressNoteRecord] = []
  private(set) var entries: [LocalLibraryEntry] = []
  private(set) var hasSnapshot = false
  private(set) var isSyncing = false
  private(set) var pendingCount = 0
  private(set) var mediumAttempts: [PageMediumAttempt] = []
  private(set) var generation = 0
  private(set) var refreshReceipt: LibraryRefreshReceipt?
  var syncMessage: String? {
    mutationSyncMessage ?? (refreshGraceTask != nil && pendingCount == 0 ? nil : refreshFailureMessage)
  }

  var showingStaleSnapshot: Bool {
    hasSnapshot && refreshFailureMessage != nil && refreshGraceTask == nil
  }

  var syncNotice: String? { syncNotice(includesPendingCount: true) }
  var syncAnnouncement: String? { syncNotice(includesPendingCount: false) }

  private func syncNotice(includesPendingCount: Bool) -> String? {
    if !mediumAttempts.isEmpty {
      return "A coloring medium save needs review. Its recovery request is kept on this device."
    }
    if !conflicts.isEmpty {
      return "\(conflicts.count) saved item\(conflicts.count == 1 ? "" : "s") need review. Your edits are still on this device."
    }
    if pendingCount > 0 {
      let pending = includesPendingCount
        ? "\(pendingCount) item\(pendingCount == 1 ? "" : "s") saved on this device and waiting to sync."
        : "Saved on this device. Waiting to sync."
      return pending + (syncMessage.map { " \($0)" } ?? "")
    }
    return syncMessage
  }

  var showsSyncProgress: Bool {
    isSyncing && (!hasSnapshot || pendingCount > 0 || manualRefreshRequested)
  }
  var onAuthenticationFailure: (@MainActor () async -> Void)?

  var userID: String { scope.userID }
  private(set) var dateTimeZone = TimeZone.gmt

  func updateDateTimeZone(from user: UserRecord) {
    guard user.id == userID else { return }
    dateTimeZone = user.timezone.flatMap(TimeZone.init(identifier:)) ?? .gmt
  }
  var isActive: Bool { active }
  var conflicts: [LocalLibraryEntry] { entries.filter { $0.conflict != nil } }

  init(client: PocketBaseClient, userID: String, store: LocalLibraryStore,
    analytics: NativeAnalytics? = nil, connectionAvailable: Bool? = nil,
    readRetryDelay: Duration = .seconds(1)) {
    self.analytics = analytics
    self.readRetryDelay = readRetryDelay
    self.connectionAvailable = connectionAvailable
    self.client = client
    self.scope = LocalAccountScope(backendURL: client.baseURL, userID: userID)
    self.store = store
    self.coordinator = LocalSyncCoordinator(store: store, client: client, scope: scope, analytics: analytics)
  }

  func captureAnalytics(_ event: AnalyticsEvent, properties: [String: Any] = [:]) {
    guard active else { return }
    analytics?.capture(event, properties: properties, accountID: userID)
  }

  func statsFinishes(in month: StatsMonth, craft: CraftScope) async throws -> [StatsFinish] {
    try checkActive()
    do {
      let finishes = try await client.statsFinishes(in: month, craft: craft, userID: userID)
      try checkActive()
      return finishes
    } catch {
      try checkActive()
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func statsReports(selection: StatsSelection) async throws -> [StatsReport] {
    try checkActive()
    do {
      let reports = try await client.statsReports(selection: selection, userID: userID)
      try checkActive()
      return reports
    } catch {
      try checkActive()
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func craftingHistory(now: Date = .now) async throws -> CraftingHistory {
    try checkActive()
    guard connectionAvailable != false else { throw APIError.offline }
    do {
      let history = try await client.craftingHistory(userID: userID, now: now)
      try checkActive()
      return history
    } catch {
      try checkActive()
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  func setCraftingDayMark(for day: CraftingWeekDay) async throws -> CraftingDayMark? {
    guard connectionAvailable != false else { throw APIError.offline }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      let mark: CraftingDayMark?
      switch day.status {
      case .none:
        mark = try await client.markCraftingDay(day.label, userID: userID)
      case .marked(let id):
        try await client.unmarkCraftingDay(id, userID: userID)
        mark = nil
      case .activity:
        throw APIError.cancelled
      }
      try checkActive()
      return mark
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  func ownedBookTitles() -> [String: String] { bookTitles }

  func isMysteryBook(_ id: String) -> Bool { mysteryBookIDs.contains(id) }

  func hidesMysteryThumbnail(for item: LibraryItem) -> Bool {
    guard case .page(let page) = item else { return false }
    return MysteryPagePresentation(page: page, isMystery: isMysteryBook(page.book)).hidesThumbnail
  }

  private func projectedItems() -> [LibraryItem] {
    guard hasSnapshot else { return entries.map(\.item) }
    var completedPageNumbers: [String: [Int]] = [:]
    for entry in entries where entry.conflict != .deletedOnServer {
      if case .page(let page) = entry.item, page.status == "completed" {
        completedPageNumbers[page.book, default: []].append(page.pageNumber)
      }
    }
    return entries.map { entry in
      guard case .book(var book) = entry.item else { return entry.item }
      let completed = completedPageNumbers[book.id, default: []].count { $0 <= book.totalPages }
      book.completedPages = completed
      book.completionPercentage = book.totalPages > 0
        ? min(100, 100 * (Double(completed) / Double(book.totalPages))).rounded()
        : 0
      return .book(book)
    }
  }

  func shelfCounts(for section: LibrarySection) -> [String: Int] {
    countsBySection[section] ?? [:]
  }

  private func rebuildShelfCounts() {
    var titles: [String: String] = [:]
    var mysteryIDs: Set<String> = []
    for item in items {
      if case .book(let book) = item, book.user == userID {
        titles[book.id] = book.title
        if book.isMystery == true { mysteryIDs.insert(book.id) }
      }
    }
    var counts: [LibrarySection: [String: Int]] = [:]
    for item in items {
      let section = item.section
      if item.belongs(to: section, userID: userID, bookTitles: titles) {
        counts[section, default: [:]][item.status, default: 0] += 1
      }
    }
    bookTitles = titles
    mysteryBookIDs = mysteryIDs
    countsBySection = counts
  }

  private func rebuildRandomizerItems() {
    var owned: [LocalRecordKey: LibraryItem] = [:]
    let candidatesByMode = RandomizerCandidate.ownedByMode(entries: entries, userID: userID)
    for candidates in candidatesByMode.values {
      for candidate in candidates { owned[candidate.id] = candidate.item }
    }
    randomizerItemsByID = owned
    randomizerCandidatesByMode = candidatesByMode
  }

  func ownedRandomizerCandidates(mode: RandomizerMode) -> [RandomizerCandidate] {
    randomizerCandidatesByMode[mode] ?? []
  }

  func ownedRandomizerItem(id: LocalRecordKey, mode: RandomizerMode) -> LibraryItem? {
    guard let item = randomizerItemsByID[id], item.section == mode.section else { return nil }
    return item
  }

  func loadLocal() async throws {
    try checkActive()
    loadGeneration &+= 1
    let requestedGeneration = loadGeneration
    let projection = try await store.projection(scope: scope)
    let attempts = try await store.mediumAttempts(scope: scope)
    let photoReviews = try await store.photoReviews(scope: scope)
    try checkActive()
    guard requestedGeneration > appliedLoadGeneration else { return }
    appliedLoadGeneration = requestedGeneration
    photoRecoveryRecords = photoReviews
    entries = projection.entries
    rebuildRandomizerItems()
    hasSnapshot = projection.hasSnapshot
    items = projectedItems()
    progressNotes = projection.progressNotes
    coloringPageProgressNotes = projection.coloringPageProgressNotes
    pendingCount = projection.entries.filter(\.pending).count + attempts.count
    mediumAttempts = attempts
  }

  func refresh(force: Bool = false) async throws {
    do { try await refreshFromServer() }
    catch {
      if force || !hasSnapshot || error as? APIError == .unauthenticated
        || error as? APIError == .forbidden || error as? APIError == .cancelled
        || error is CancellationError { throw error }
    }
  }

  func requestPassiveRefresh(_ trigger: LibraryRefreshTrigger) async {
    guard trigger.isPassive, active, acceptsChanges, onlineWrites == 0,
      connectionAvailable != false || !hasSnapshot, readRetryNotBefore == nil,
      passiveNotBefore.map({ clock.now >= $0 }) ?? true else { return }
    let now = clock.now
    if trigger != .connectivity, hasSnapshot, !hasQueuedChanges,
      let lastCheck = lastLibraryCheck,
      lastCheck.duration(to: now) < .seconds(30) { return }
    if syncTask == nil { lastLibraryCheck = now }
    try? await refreshFromServer(trigger: trigger)
  }

  func refreshFromServer(trigger: LibraryRefreshTrigger = .manual) async throws {
    try checkWritable()
    guard onlineWrites == 0 else { throw LibrarySessionError.onlineWriteInProgress }
    if trigger == .manual {
      manualRefreshRequested = true
      endRefreshGrace()
    }
    if let syncTask {
      if isReadRetry && trigger == .edits {
        try await syncTask.value
        return try await refreshFromServer(trigger: trigger)
      }
      return try await syncTask.value
    }

    isReadRetry = trigger == .recovery
    let task = Task { [weak self] in
      guard let self else { throw APIError.cancelled }
      self.isSyncing = true
      defer {
        self.isSyncing = false
        self.isReadRetry = false
        self.manualRefreshRequested = false
        self.syncTask = nil
        self.resumeReadRetry()
      }
      try await self.performRefresh(trigger)
    }
    syncTask = task
    try await task.value
  }

  private func performRefresh(_ trigger: LibraryRefreshTrigger) async throws {
    let pending = pendingCount
    let alreadyShowingFailure = refreshFailureMessage != nil
    do {
      if trigger == .recovery { try await coordinator.refresh() }
      else { try await coordinator.refreshAndSync() }
      try checkActive()
      do { try await loadLocal() }
      catch { throw LibraryRefreshFailure(.projection, error) }
      latestPageUndo = await coordinator.confirmProjection()
      try checkActive()

      lastLibraryCheck = clock.now
      passiveNotBefore = nil
      refreshFailureMessage = nil
      mutationSyncMessage = nil
      if refreshReceipt?.phase != .artwork { refreshReceipt?.outcome = .recovered }
      clearReadRetry()
      generation &+= 1

      if trigger != .recovery {
        if pending > 0 {
          analytics?.capture(.syncCompleted,
            properties: ["pending_count": min(10_000, pendingCount)], accountID: userID)
        }
        retryAttempt = 0
        retryTask?.cancel()
        retryTask = nil
        if hasQueuedChanges { scheduleSync(after: .seconds(10)) }
      }

      do {
        try await client.retainDownloadedArtwork(
          items: entries.filter { $0.conflict != .deletedOnServer }.map(\.item),
          notes: progressNotes, coloringNotes: coloringPageProgressNotes, scope: scope)
      } catch APIError.unauthenticated {
        throw LibraryRefreshFailure(.artwork, APIError.unauthenticated)
      } catch APIError.cancelled {
        throw APIError.cancelled
      } catch is CancellationError {
        throw APIError.cancelled
      } catch {
        try checkActive()
        // Keep the last refresh failure available for the Debug diagnostic.
        if refreshReceipt == nil || refreshReceipt?.phase == .artwork {
          recordFailure(LibraryRefreshFailure(.artwork, error), trigger: trigger, outcome: .failed)
        }
      }
      try checkActive()
    } catch {
      try checkActive()
      let failure = error as? LibraryRefreshFailure ?? LibraryRefreshFailure(.snapshot, error)
      let cause = failure.underlying
      if cause as? APIError == .cancelled || cause is CancellationError { throw cause }
      let needsSignIn = cause as? APIError == .unauthenticated || cause as? APIError == .forbidden
      recordFailure(failure, trigger: trigger, outcome: trigger == .recovery ? .recoveryFailed : .failed)
      if needsSignIn {
        clearReadRetry()
        retryTask?.cancel()
        retryTask = nil
        refreshFailureMessage = "Sign in again to refresh your library."
        Task { await self.onAuthenticationFailure?() }
        throw cause
      }

      // The original failure remains authoritative even if reloading the local projection also fails.
      if failure.phase != .projection { try? await loadLocal() }
      try checkActive()
      if pending > 0 {
        analytics?.capture(.syncFailed,
          properties: ["pending_count": min(10_000, pendingCount)], accountID: userID)
      }
      refreshFailureMessage = failure.message + (hasSnapshot ? " Showing your downloaded library." : "")
      if hasQueuedChanges {
        clearReadRetry()
        retryAttempt = min(retryAttempt + 1, 5)
        let delay = min(15 * (1 << retryAttempt), 300)
        scheduleSync(after: .seconds(delay))
      } else if let request = failure.request, request.allowsSnapshotRetry {
        let serviceDelay = request.retryAfter.map { max(0, $0.timeIntervalSinceNow) } ?? 0
        if serviceDelay > 0 { passiveNotBefore = clock.now.advanced(by: .seconds(serviceDelay)) }
        if trigger != .recovery, (trigger.isPassive && hasSnapshot || failure.phase == .reconciliation),
          serviceDelay <= 300 {
          let delay = max(readRetryDelay, .seconds(serviceDelay))
          readRetryTask?.cancel()
          readRetryTask = nil
          readRetryNotBefore = clock.now.advanced(by: delay)
          refreshReceipt?.outcome = .waiting
          if trigger.isPassive, hasSnapshot, pendingCount == 0, failure.phase == .snapshot,
            !alreadyShowingFailure, !manualRefreshRequested, connectionAvailable != false,
            delay <= .seconds(2) {
            beginRefreshGrace()
          }
        } else {
          clearReadRetry()
        }
      } else {
        clearReadRetry()
      }
      throw cause
    }
  }

  private func recordFailure(
    _ failure: LibraryRefreshFailure, trigger: LibraryRefreshTrigger, outcome: LibraryRefreshReceipt.Outcome
  ) {
    let origin = trigger == .recovery ? refreshReceipt?.trigger ?? trigger : trigger
    refreshReceipt = LibraryRefreshReceipt(
      trigger: origin, phase: failure.phase, request: failure.request?.request,
      status: failure.request?.status, transportCode: failure.request?.transportCode,
      pathAvailable: connectionAvailable, outcome: outcome)
  }

  private func beginRefreshGrace() {
    endRefreshGrace()
    refreshGraceTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(10)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.refreshGraceTask = nil
    }
  }

  private func endRefreshGrace() {
    refreshGraceTask?.cancel()
    refreshGraceTask = nil
  }

  private func clearReadRetry() {
    readRetryNotBefore = nil
    readRetryTask?.cancel()
    readRetryTask = nil
    endRefreshGrace()
  }

  private func resumeReadRetry() {
    guard active, acceptsChanges, onlineWrites == 0, syncTask == nil,
      connectionAvailable != false, let due = readRetryNotBefore, readRetryTask == nil else { return }
    readRetryTask = Task { [weak self, clock] in
      do { try await clock.sleep(until: due) } catch { return }
      guard !Task.isCancelled, let self else { return }
      self.readRetryTask = nil
      guard self.active, self.acceptsChanges, self.onlineWrites == 0, self.syncTask == nil,
        self.connectionAvailable != false else { return }
      self.readRetryNotBefore = nil
      if self.hasQueuedChanges {
        self.endRefreshGrace()
        self.scheduleSync()
      } else {
        try? await self.refreshFromServer(trigger: .recovery)
      }
    }
  }

  private var hasQueuedChanges: Bool {
    entries.contains { $0.pending && $0.conflict == nil }
  }

  private func scheduleSync(after delay: Duration = .seconds(1)) {
    guard active, retryTask == nil else { return }
    retryTask = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      guard let self, self.active, !Task.isCancelled else { return }
      self.retryTask = nil
      try? await self.refreshFromServer(trigger: .edits)
    }
  }

  func monitorConnectivity() async {
    let monitor = NWPathMonitor()
    let updates = AsyncStream<Bool> { continuation in
      monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
      continuation.onTermination = { _ in monitor.cancel() }
      monitor.start(queue: DispatchQueue(label: "OrganizedGlitter.connectivity"))
    }
    defer { monitor.cancel() }
    var initial = true
    for await connected in updates {
      guard active, !Task.isCancelled else { return }
      connectivityChanged(connected, initial: initial)
      initial = false
    }
  }

  func connectivityChanged(_ connected: Bool, initial: Bool = false) {
    let wasConnected = connectionAvailable
    connectionAvailable = connected
    guard connected else {
      endRefreshGrace()
      return
    }
    if readRetryNotBefore != nil {
      resumeReadRetry()
    } else if wasConnected == false || initial {
      let trigger: LibraryRefreshTrigger = wasConnected == false ? .connectivity : .initial
      Task { await requestPassiveRefresh(trigger) }
    }
  }

  func pageStatusUndo(for operationID: UUID, pageID: String) -> PageStatusUndo? {
    guard let undo = latestPageUndo, undo.operationID == operationID, undo.pageID == pageID,
      let entry = entries.first(where: { $0.item.localRecordKey == LocalRecordKey(kind: .page, id: pageID) }),
      !entry.pending, entry.conflict == nil, entry.item.updated == undo.updated
    else { return nil }
    return undo
  }

  func update<Record: Codable & Sendable>(
    collection: String, id: String, body: some Encodable & Sendable,
    operationID: UUID = UUID(), expectedPageUpdate: String? = nil
  ) async throws -> Record {
    try checkWritable()
    guard let kind = LocalRecordKind(rawValue: collection) else {
      throw LocalLibraryError.unsupportedField
    }
    let key = LocalRecordKey(kind: kind, id: id)
    guard !onlineRecords.contains(key) else { throw LibrarySessionError.pendingChanges }
    guard !photoRecoveryRecords.contains(key) else { throw LibrarySessionError.photoActionNeedsReview }
    let patch = try JSONDecoder().decode(
      [String: LocalJSONValue].self, from: JSONEncoder().encode(body))
    if patch.isEmpty { return try record(collection: collection, id: id) }
    let previousStatus = items.first { $0.localRecordKey == key }?.status
    localWrites += 1
    defer { localWrites -= 1; resumeWriteWaitersIfIdle() }
    let entry = try await store.queueEdit(
      scope: scope, key: key, patch: patch, operationID: operationID, expectedPageUpdate: expectedPageUpdate)
    try checkActive()
    loadGeneration &+= 1
    appliedLoadGeneration = loadGeneration
    if let index = entries.firstIndex(where: { $0.item.localRecordKey == key }) {
      entries[index] = entry
    } else { entries.append(entry) }
    rebuildRandomizerItems()
    items = projectedItems()
    pendingCount = entries.filter(\.pending).count + mediumAttempts.count
    generation &+= 1
    analytics?.capture(.recordSavedLocally, properties: [
      "record_type": collection, "field_count": patch.count,
      "status_changed": previousStatus.map { $0 != entry.item.status } ?? false,
    ], accountID: userID)
    scheduleSync()
    return try Self.decode(entry.item)
  }

  func record<Record: Codable & Sendable>(collection: String, id: String) throws -> Record {
    try checkActive()
    guard let item = items.first(where: {
      $0.localRecordKey.kind.rawValue == collection && $0.recordID == id
    }) else { throw LocalLibraryError.missingRecord }
    return try Self.decode(item)
  }

  func requestEmailChange(email: String) async throws {
    try await beginOnlineWrite()
    defer { endOnlineWrite(refreshLibrary: false) }
    try await client.requestEmailChange(email: email)
    try checkActive()
  }

  func markColoringWalkthroughSeen() async throws -> UserRecord {
    guard connectionAvailable != false else { throw APIError.offline }
    try await beginOnlineWrite()
    defer { endOnlineWrite(refreshLibrary: false) }
    let user: UserRecord = try await client.update(
      collection: "users", id: userID, body: ["coloring_walkthrough_seen": true])
    try checkActive()
    guard user.id == userID, user.coloringWalkthroughSeen == true else { throw APIError.decoding }
    return user
  }

  func updateAvatar(_ photo: ProcessedDetailPhoto?) async throws -> UserRecord {
    guard connectionAvailable != false else { throw APIError.offline }
    try await beginOnlineWrite()
    defer { endOnlineWrite(refreshLibrary: false) }
    let user = try await client.updateAvatar(photo, userID: userID)
    try checkActive()
    return user
  }

  func submitFeedback(_ feedback: AccountFeedback) async throws {
    guard connectionAvailable != false else { throw APIError.offline }
    try await beginOnlineWrite()
    defer { endOnlineWrite(refreshLibrary: false) }
    try await client.submitFeedback(feedback, userID: userID)
    try checkActive()
  }

  func changePassword(
    oldPassword: String,
    password: String,
    passwordConfirmation: String
  ) async throws {
    try await beginOnlineWrite()
    defer { endOnlineWrite(refreshLibrary: false) }
    try await client.changePassword(
      oldPassword: oldPassword,
      password: password,
      passwordConfirmation: passwordConfirmation
    )
    try checkActive()
    pauseWrites()
  }

  func listEntries<Record: Decodable & Sendable>(kind: ListKind) async throws -> [Record] {
    try checkActive()
    let entries: [Record] = try await client.allRecords(
      collection: kind.collection,
      filter: PocketBaseFilter.equals(.user, userID), sort: "+name,+id", requiringUserID: userID)
    try checkActive()
    return entries
  }

  // Mobile sync includes the credit name but leaves the website on its list entry.
  func website(for credit: NamedRelationRecord, kind: ListKind) async -> URL? {
    struct Entry: Decodable, Sendable {
      let id: String
      let user: String
      let name: String
      let websiteURL: String?

      enum CodingKeys: String, CodingKey {
        case id, user, name
        case websiteURL = "website_url"
      }
    }
    guard connectionAvailable != false, kind == .company || kind == .publisher else { return nil }
    do {
      try checkActive()
      let result: RecordList<Entry> = try await client.list(
        collection: kind.collection, perPage: 1,
        filter: PocketBaseFilter.all([PocketBaseFilter.equals(.user, userID), PocketBaseFilter.equals(.id, credit.id)]),
        fields: "id,user,name,website_url", requiringUserID: userID)
      try checkActive()
      guard let saved = result.items.first, saved.id == credit.id,
        saved.user == userID, saved.name == credit.name else { return nil }
      return saved.websiteURL.flatMap(DiamondProjectDraft.websiteLink)
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      return nil
    }
  }

  func createOrReuseTag(kind: ListKind, name: String) async throws -> NamedRelationRecord {
    precondition(kind.isTag)
    let name = TagNames.trimmed(name)
    let key = TagNames.key(name)
    guard !key.isEmpty else { throw APIError.validation("Enter a name.") }
    try checkWritable()
    guard connectionAvailable != false else { throw APIError.offline }

    // Serialize same-name lookups and creates for this session. A later caller
    // rechecks the list so legacy exact spellings still resolve independently.
    while let pending = tagResolutions[kind]?[key] {
      _ = await pending.result
      try checkWritable()
    }
    let resolution = Task {
      defer { tagResolutions[kind]?[key] = nil }
      return try await resolveTag(kind: kind, name: name)
    }
    tagResolutions[kind, default: [:]][key] = resolution
    let result = try await withTaskCancellationHandler {
      try await resolution.value
    } onCancel: {
      resolution.cancel()
    }
    try checkActive()
    return result
  }

  func tagIDForImport(_ name: String, kind: ListKind, known: inout [NamedRelationRecord]?) async throws -> String? {
    try checkWritable()
    let name = TagNames.trimmed(name)
    guard !name.isEmpty else { return nil }
    if known == nil { known = try await listEntries(kind: kind) }
    if let match = TagNames.match(name, in: known ?? []) { return match.id }
    let saved = try await createOrReuseTag(kind: kind, name: name)
    known?.append(saved)
    return saved.id
  }

  private func resolveTag(kind: ListKind, name: String) async throws -> NamedRelationRecord {
    if let match = TagNames.match(name, in: try await listEntries(kind: kind)) {
      return match
    }
    if let message = kind.nameValidationMessage(name) {
      throw APIError.validation(message)
    }
    do {
      return try await create(collection: kind.collection, body: kind.createBody(name: name, userID: userID),
        canRefreshAuthentication: false)
    } catch let error as APIError {
      // Another client may have won the race, or the response may have
      // been lost. Reconcile with a read and never replay the POST.
      switch error {
      case .validation, .conflict, .offline, .server, .tryLater, .decoding:
        if let latest: [NamedRelationRecord] = try? await listEntries(kind: kind),
           let match = TagNames.match(name, in: latest) {
          return match
        }
      default: break
      }
      throw error
    }
  }

  func create<Record: Decodable & Sendable>(
    collection: String, body: some Encodable & Sendable, canRefreshAuthentication: Bool = true
  ) async throws -> Record {
    var beganWrite = false
    defer { if beganWrite { endOnlineWrite() } }
    let saved: Record
    do {
      try await beginOnlineWrite()
      beganWrite = true
      saved = try await client.create(collection: collection, body: body,
        canRefreshAuthentication: canRefreshAuthentication, requiringUserID: userID)
    } catch {
      captureOnlineFailure(error, operation: createOperation(collection), collection: collection)
      throw error
    }
    try checkActive()
    try await acceptOnline(saved)
    analytics?.record(.created, collection: collection, accountID: userID)
    return saved
  }

  func create<Record: Decodable & Sendable>(
    collection: String, multipart: PocketBaseMultipartForm
  ) async throws -> Record {
    var beganWrite = false
    defer { if beganWrite { endOnlineWrite() } }
    let saved: Record
    do {
      try await beginOnlineWrite()
      beganWrite = true
      saved = try await client.create(collection: collection, multipart: multipart)
    } catch {
      captureOnlineFailure(error, operation: createOperation(collection), collection: collection)
      throw error
    }
    try checkActive()
    try await acceptOnline(saved)
    analytics?.record(.created, collection: collection, hasPhoto: !multipart.files.isEmpty, accountID: userID)
    return saved
  }

  private func bookRevision(
    collection: String, id: String, condition: BookWriteCondition?
  ) async throws -> Int? {
    guard let condition else { return nil }
    guard collection == "coloring_books" else { throw APIError.conflict }
    let revision = try await client.bookRevision(id: id, userID: userID, matching: condition)
    try checkWritable()
    return revision
  }

  func updateOnline<Record: Decodable & Sendable>(
    collection: String, id: String, body: some Encodable & Sendable,
    checkingBook condition: BookWriteCondition? = nil
  ) async throws -> Record {
    var beganWrite = false
    defer { if beganWrite { endOnlineWrite() } }
    var reserved: Set<LocalRecordKey> = []
    defer { onlineRecords.subtract(reserved) }
    let previousStatus: String?
    let patch: [String: LocalJSONValue]
    let saved: Record
    do {
      try await beginOnlineWrite()
      beganWrite = true
      reserved = try await reserveOnlineRecord(collection: collection, id: id)
      previousStatus = items.first { $0.localRecordKey.kind.rawValue == collection && $0.recordID == id }?.status
      patch = (try? JSONDecoder().decode([String: LocalJSONValue].self, from: JSONEncoder().encode(body))) ?? [:]
      let revision = try await bookRevision(collection: collection, id: id, condition: condition)
      saved = try await client.update(collection: collection, id: id, body: body, expectedRevision: revision)
    } catch {
      captureOnlineFailure(error, operation: updateOperation(collection), collection: collection)
      throw error
    }
    try checkActive()
    try await acceptOnline(saved)
    analytics?.record(.updated, collection: collection, accountID: userID)
    if case .string(let status) = patch["status"], status != previousStatus {
      analytics?.record(.statusChanged, collection: collection, accountID: userID)
    }
    return saved
  }

  func savePageMediums(
    pageID: String, baseline: [String], selection: Set<String>, connected: Bool,
    replacing conflictID: UUID? = nil
  ) async throws -> ColoringPageRecord {
    do {
      guard connected else { throw APIError.offline }
      guard selection.count <= 99 else {
        throw APIError.validation("Choose no more than 99 coloring mediums.")
      }
      try await beginOnlineWrite()
      defer { endOnlineWrite() }
      let reserved = try await reserveOnlineRecord(
        collection: "coloring_pages", id: pageID, allowingMediumAttempt: conflictID)
      defer { onlineRecords.subtract(reserved) }
      let attempt = PageMediumAttempt(pageID: pageID, baseline: baseline, selection: selection)
      try await store.saveMediumAttempt(attempt, scope: scope, replacing: conflictID)
      try await loadLocal()
      return try await sendPageMediumAttempt(attempt)
    } catch {
      if active, error as? APIError == .unauthenticated || error as? APIError == .forbidden {
        await onAuthenticationFailure?()
      }
      throw error
    }
  }

  func mediumOptions() async throws -> [ManagedListEntry] {
    try checkActive()
    do {
      let options: [ManagedListEntry] = try await listEntries(kind: .medium)
      try checkActive()
      return options
    } catch {
      try checkActive()
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func photoReviewRequired(id: String) -> Bool {
    photoRecoveryRecords.contains(LocalRecordKey(kind: .page, id: id))
  }

  func requirePhotoReview(id: String) async throws {
    try checkActive()
    localWrites += 1
    defer { localWrites -= 1; resumeWriteWaitersIfIdle() }
    try await store.setPhotoReview(id: id, required: true, scope: scope)
    loadGeneration &+= 1
    appliedLoadGeneration = loadGeneration
    photoRecoveryRecords.insert(LocalRecordKey(kind: .page, id: id))
  }

  func finishPhotoReview(id: String) async throws {
    try checkActive()
    localWrites += 1
    defer { localWrites -= 1; resumeWriteWaitersIfIdle() }
    try await store.setPhotoReview(id: id, required: false, scope: scope)
    loadGeneration &+= 1
    appliedLoadGeneration = loadGeneration
    photoRecoveryRecords.remove(LocalRecordKey(kind: .page, id: id))
  }

  func updateNotePhoto(
    _ original: ProgressNoteItem, fields: [String: String], photo: ProcessedDetailPhoto
  ) async throws -> ProgressNoteItem {
    guard onlineWrites == 0 else { throw LibrarySessionError.onlineWriteInProgress }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite() }
      let current: ProgressNoteItem
      do {
        current = try await client.progressNote(matching: original, userID: userID)
      } catch let error as APIError where error.leavesWriteUncertain {
        throw NotePhotoError.checkFailed
      }
      // Notes have no revision field. Compare each value this edit would replace.
      guard current.image?.nonEmpty == original.image?.nonEmpty,
        fields["content"] == nil || current.content == original.content,
        fields["date"] == nil || current.date.prefix(10) == original.date.prefix(10)
      else { throw NotePhotoError.changed }
      let form = PocketBaseMultipartForm(fields: fields, files: [
        PocketBaseMultipartFile(
          fieldName: "image", fileName: photo.fileName, contentType: photo.contentType, data: photo.data)
      ])
      try checkWritable()
      let saved = try await client.progressNote(matching: original, userID: userID, uploading: form)
      try checkActive()
      guard let name = saved.image?.nonEmpty, name != current.image else { throw APIError.decoding }
      switch saved {
      case .diamond(let note): try await acceptOnline(note)
      case .coloring(let note): try await acceptOnline(note)
      }
      analytics?.record(.updated, collection: original.collection, accountID: userID)
      return saved
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func copyProgressPhotoToCover(_ selection: ProgressPhotoSelection) async throws -> DiamondProjectRecord {
    guard selection.kind == .kit else { throw APIError.conflict }
    let id = selection.parentID
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite() }
      let reserved = try await reserveOnlineRecord(collection: "projects", id: id)
      defer { onlineRecords.subtract(reserved) }
      guard localWrites == 0 else { throw LibrarySessionError.pendingChanges }
      let current = try await client.coverAlbum(projectID: id, userID: userID)
      guard let existing = current.album else { throw CoverAlbumError.unavailable }
      guard current.image == selection.payload.expectedPhoto else { throw APIError.conflict }
      guard current.image.isEmpty || existing.count < CoverAlbumCommand.albumLimit else {
        throw CoverAlbumError.full
      }
      try checkWritable()
      let saved: DiamondProjectRecord = try await client.copyProgressPhoto(selection, userID: userID)
      try checkActive()
      guard saved.id == id, saved.user == userID, let name = saved.image?.nonEmpty,
        name != current.image else { throw APIError.decoding }
      try await acceptOnline(saved)
      return saved
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func changePagePhoto(
    id: String, filename: String, setMain: Bool, copy: ProgressPhotoSelection? = nil
  ) async throws -> ColoringPageRecord {
    var markedForReview = false
    var serverAccepted = false
    do {
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      try await beginOnlineWrite()
      defer {
        endOnlineWrite(refreshLibrary: false)
        if hasQueuedChanges { scheduleSync() }
      }
      let reserved = try await reserveOnlineRecord(collection: "coloring_pages", id: id)
      defer { onlineRecords.subtract(reserved) }
      guard localWrites == 0 else { throw LibrarySessionError.pendingChanges }
      let current: ColoringPageRecord = try record(collection: "coloring_pages", id: id)
      if let copy {
        guard setMain, copy.kind == .page, copy.parentID == id, filename == copy.payload.filename,
          copy.payload.expectedPhoto == (current.photos.first ?? "") else { throw APIError.conflict }
      } else if !current.photos.contains(filename) {
        throw APIError.conflict
      }
      try await requirePhotoReview(id: id)
      markedForReview = true
      let saved: ColoringPageRecord
      if let copy {
        saved = try await client.copyProgressPhoto(copy, userID: userID)
        guard let first = saved.photos.first, first != copy.payload.expectedPhoto else {
          throw APIError.decoding
        }
      } else if setMain {
        saved = try await client.setMainPagePhoto(pageID: id, filename: filename, userID: userID)
      } else {
        saved = try await client.removePagePhoto(pageID: id, filename: filename, userID: userID)
      }
      try checkActive()
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      guard saved.id == current.id, saved.book == current.book else { throw APIError.decoding }
      serverAccepted = true
      captureAnalytics(setMain ? .pageMainPhotoChanged : .pagePhotoDeleted,
        properties: ["record_type": "coloring_pages", "save_destination": "server"])
      try await acceptPagePhoto(saved, replacing: current)
      try await finishPhotoReview(id: id)
      return saved
    } catch {
      if markedForReview {
        switch error as? APIError {
        case .validation, .conflict, .forbidden, .unauthenticated, .emailUnverified, .notFound:
          try? await finishPhotoReview(id: id)
        default: break
        }
      }
      if !serverAccepted {
        captureOnlineFailure(error, operation: setMain ? .setMainPhoto : .deletePhoto,
          collection: "coloring_pages")
      }
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func resumePageMediums(_ attemptID: UUID, connected: Bool) async throws -> ColoringPageRecord {
    do {
      guard connected else { throw APIError.offline }
      try await beginOnlineWrite()
      defer { endOnlineWrite() }
      try await loadLocal()
      guard let attempt = mediumAttempts.first(where: { $0.id == attemptID }),
        attempt.state == .awaitingReceipt else { throw PageMediumSaveError.needsReview }
      let reserved = try await reserveOnlineRecord(
        collection: "coloring_pages", id: attempt.pageID, allowingMediumAttempt: attempt.id)
      defer { onlineRecords.subtract(reserved) }
      return try await sendPageMediumAttempt(attempt)
    } catch {
      if active, error as? APIError == .unauthenticated || error as? APIError == .forbidden {
        await onAuthenticationFailure?()
      }
      throw error
    }
  }

  func appendPagePhoto(id: String, multipart: PocketBaseMultipartForm) async throws -> ColoringPageRecord {
    do {
      return try await uploadPagePhoto(id: id, multipart: multipart)
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func uploadPagePhoto(id: String, multipart: PocketBaseMultipartForm) async throws -> ColoringPageRecord {
    var markedForReview = false
    var serverAccepted = false
    do {
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      try await beginOnlineWrite()
      defer {
        endOnlineWrite(refreshLibrary: false)
        if hasQueuedChanges { scheduleSync() }
      }
      let reserved = try await reserveOnlineRecord(collection: "coloring_pages", id: id)
      defer { onlineRecords.subtract(reserved) }
      guard localWrites == 0 else { throw LibrarySessionError.pendingChanges }
      let current: ColoringPageRecord = try record(collection: "coloring_pages", id: id)
      try await requirePhotoReview(id: id)
      markedForReview = true
      let saved: ColoringPageRecord = try await client.update(collection: "coloring_pages", id: id, multipart: multipart)
      try checkActive()
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      guard saved.id == current.id, saved.book == current.book else { throw APIError.decoding }
      serverAccepted = true
      analytics?.record(.updated, collection: "coloring_pages", accountID: userID)
      if !multipart.files.isEmpty {
        analytics?.capture(.pagePhotoAdded,
          properties: ["record_type": "coloring_pages", "save_destination": "server"], accountID: userID)
      }
      try await acceptPagePhoto(saved, replacing: current)
      try await finishPhotoReview(id: id)
      return saved
    } catch {
      if markedForReview {
        switch error as? APIError {
        case .validation, .conflict, .forbidden, .unauthenticated, .emailUnverified, .notFound:
          try? await finishPhotoReview(id: id)
        default: break
        }
      }
      if !serverAccepted {
        captureOnlineFailure(error, operation: .addPhoto, collection: "coloring_pages")
      }
      throw error
    }
  }

  func discardPageMediums(_ attemptID: UUID) async throws {
    try checkWritable()
    guard let attempt = mediumAttempts.first(where: { $0.id == attemptID }),
      !onlineRecords.contains(LocalRecordKey(kind: .page, id: attempt.pageID)) else {
      throw PageMediumSaveError.recoveryRequired
    }
    localWrites += 1
    defer { localWrites -= 1; resumeWriteWaitersIfIdle() }
    try await store.discardMediumAttempt(attempt, scope: scope)
    try await loadLocal()
  }

  private func sendPageMediumAttempt(_ attempt: PageMediumAttempt) async throws -> ColoringPageRecord {
    try checkActive()
    do {
      let page = try await client.applyPageMediums(attempt: attempt)
      try checkActive()
      do { try await store.acceptMediumAttempt(attempt, record: page, scope: scope) }
      catch {
        mutationSyncMessage = "Saved to your account. Recover the coloring medium save to update this device."
        throw PageMediumSaveError.recoveryRequired
      }
      try await loadLocal()
      generation &+= 1
      return page
    } catch let conflict as LocalSyncConflict {
      try checkActive()
      guard case .page(let page) = conflict.current else { throw APIError.decoding }
      var saved = attempt
      saved.state = .conflict
      saved.current = page
      try await store.recordMediumOutcome(saved, scope: scope)
      try await loadLocal()
      throw conflict
    } catch {
      if error as? APIError == .unauthenticated || error as? APIError == .forbidden {
        throw error
      }
      if active {
        var saved = attempt
        if error as? PageMediumSaveError == .integrityFailure { saved.state = .integrityFailure }
        else if error as? APIError == .notFound { saved.state = .missing }
        else if case APIError.validation = error { saved.state = .rejected }
        if saved.state != .awaitingReceipt {
          try await store.recordMediumOutcome(saved, scope: scope)
        }
        try await loadLocal()
      }
      throw error
    }
  }

  private func acceptPagePhoto(_ saved: ColoringPageRecord, replacing current: ColoringPageRecord) async throws {
    try checkActive()
    guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
    guard saved.id == current.id, saved.book == current.book else { throw APIError.decoding }
    do {
      try await store.ingest(.page(saved), scope: scope)
      try checkActive()
      try await loadLocal()
      generation &+= 1
    } catch {
      throw APIError.server
    }
  }

  func refreshPagePhotos() async throws {
    try await refreshLibrarySnapshot(schedulePendingSync: true)
  }

  func refreshLibrarySnapshot(schedulePendingSync: Bool) async throws {
    do {
      try checkActive()
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      try await beginOnlineWrite()
      defer {
        endOnlineWrite(refreshLibrary: false)
        if schedulePendingSync, hasQueuedChanges { scheduleSync() }
      }
      let snapshot = try await client.mobileSnapshot(userID: userID)
      try checkActive()
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      let transitions = try await store.ingestSnapshot(snapshot, scope: scope)
      for transition in transitions {
        analytics?.capture(.syncConflict, properties: [
          "record_type": transition.key.kind.rawValue,
          "field_count": min(10_000, transition.fieldCount),
        ], accountID: userID)
      }
      try checkActive()
      try await loadLocal()
      try await client.retainDownloadedArtwork(
        items: entries.filter { $0.conflict != .deletedOnServer }.map(\.item),
        notes: progressNotes, coloringNotes: coloringPageProgressNotes, scope: scope)
      try checkActive()
      generation &+= 1
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func update<Record: Decodable & Sendable>(
    collection: String, id: String, multipart: PocketBaseMultipartForm,
    checkingBook condition: BookWriteCondition? = nil
  ) async throws -> Record {
    var beganWrite = false
    defer { if beganWrite { endOnlineWrite() } }
    var reserved: Set<LocalRecordKey> = []
    defer { onlineRecords.subtract(reserved) }
    let saved: Record
    do {
      try await beginOnlineWrite()
      beganWrite = true
      reserved = try await reserveOnlineRecord(collection: collection, id: id)
      let revision = try await bookRevision(collection: collection, id: id, condition: condition)
      saved = try await client.update(collection: collection, id: id, multipart: multipart, expectedRevision: revision)
    } catch {
      captureOnlineFailure(error, operation: .addPhoto, collection: collection)
      throw error
    }
    try checkActive()
    try await acceptOnline(saved)
    analytics?.record(.updated, collection: collection, accountID: userID)
    if !multipart.files.isEmpty {
      analytics?.capture(collection == "coloring_pages" ? .pagePhotoAdded : .photoAdded,
        properties: ["record_type": collection, "save_destination": "server"], accountID: userID)
    }
    return saved
  }

  func bookForReview(id: String) async throws -> BookVersion {
    try checkActive()
    do {
      let version = try await client.bookVersion(id: id, userID: userID, includeRelations: true)
      try checkActive()
      return version
    } catch {
      try checkActive()
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func coverAlbum(projectID: String) async throws -> CoverAlbumState {
    try checkActive()
    do {
      let state = try await client.coverAlbum(projectID: projectID, userID: userID)
      try checkActive()
      return state
    } catch {
      try checkActive()
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  /// Online-only. Reads the latest cover and album, then saves one revision-guarded update.
  func updateCoverAlbum(
    projectID: String, _ command: CoverAlbumCommand, expectedCover: String? = nil,
    confirmsUnarchivedReplacement: Bool = false
  ) async throws -> CoverAlbumState {
    do {
      return try await saveCoverAlbum(
        projectID: projectID, command, expectedCover: expectedCover,
        confirmsUnarchivedReplacement: confirmsUnarchivedReplacement)
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  // The batch importer handles authentication after releasing its outer write.
  func saveCoverAlbum(
    projectID: String, _ command: CoverAlbumCommand, expectedCover: String?,
    confirmsUnarchivedReplacement: Bool = false
  ) async throws -> CoverAlbumState {
    try await beginOnlineWrite()
    defer { endOnlineWrite() }
    let reserved = try await reserveOnlineRecord(collection: "projects", id: projectID)
    defer { onlineRecords.subtract(reserved) }
    let saved: CoverAlbumSave
    do {
      let current = try await client.coverAlbum(projectID: projectID, userID: userID)
      if let expectedCover, current.image != expectedCover { throw APIError.conflict }
      if case .replaceCover = command, !current.image.isEmpty, current.album == nil {
        guard confirmsUnarchivedReplacement, expectedCover == current.image else {
          throw CoverAlbumError.unavailable
        }
      }
      let client = client
      let update = try await command.update(current: current) { name in
        let token = try await client.fileToken()
        return try await client.fileData(
          at: client.fileURL(collection: "projects", recordID: projectID, filename: name, token: token),
          maximumByteCount: 10_485_760)
      }
      try checkWritable()
      saved = try await client.updateCoverAlbum(
        projectID: projectID, userID: userID, update: update, revision: current.revision)
    } catch {
      let operation: AnalyticsOperation = switch command {
      case .replaceCover, .addPhoto: .addPhoto
      case .setCover: .setMainPhoto
      case .deletePhoto, .removeCover: .deletePhoto
      }
      captureOnlineFailure(error, operation: operation, collection: "projects")
      throw error
    }
    try checkActive()
    try await acceptOnline(saved.project)
    analytics?.record(.updated, collection: "projects", accountID: userID)
    switch command {
    case .replaceCover, .addPhoto:
      captureAnalytics(.photoAdded, properties: ["record_type": "projects", "save_destination": "server"])
    case .deletePhoto, .removeCover:
      captureAnalytics(.photoDeleted, properties: ["record_type": "projects", "save_destination": "server"])
    case .setCover: break
    }
    return saved.state
  }

  func delete(collection: String, id: String) async throws {
    var beganWrite = false
    defer { if beganWrite { endOnlineWrite() } }
    var reserved: Set<LocalRecordKey> = []
    defer { onlineRecords.subtract(reserved) }
    do {
      try await beginOnlineWrite()
      beganWrite = true
      reserved = try await reserveOnlineRecord(collection: collection, id: id)
      try await client.delete(collection: collection, id: id)
    } catch {
      captureOnlineFailure(error, operation: deleteOperation(collection), collection: collection)
      throw error
    }
    try checkActive()
    analytics?.record(.deleted, collection: collection, accountID: userID)
    let noteKind: LocalNoteKind?
    switch collection {
    case "progress_notes": noteKind = .diamond
    case "coloring_page_progress_notes": noteKind = .coloring
    default: noteKind = nil
    }
    if let kind = LocalRecordKind(rawValue: collection) {
      do {
        try await store.removeConfirmed(scope: scope, key: LocalRecordKey(kind: kind, id: id))
        try await loadLocal()
        generation &+= 1
      } catch { mutationSyncMessage = "Removed from your account. Refresh to update this device." }
    } else if let noteKind {
      do {
        try await store.removeNote(kind: noteKind, id: id, scope: scope)
        try await loadLocal()
        generation &+= 1
      } catch { mutationSyncMessage = "Removed from your account. Refresh to update this device." }
    }
    Task { try? await refreshFromServer(trigger: .afterWrite) }
  }

  func resolve(_ entry: LocalLibraryEntry, retainLocal: Bool) async throws {
    try checkWritable()
    guard try await store.entry(scope: scope, key: entry.item.localRecordKey)?.conflict != nil else { return }
    try checkWritable()
    localWrites += 1
    defer { localWrites -= 1; resumeWriteWaitersIfIdle() }
    _ = try await store.resolveConflict(
      scope: scope, key: entry.item.localRecordKey, retainLocal: retainLocal)
    try await loadLocal()
    generation &+= 1
    analytics?.capture(.conflictResolved, properties: [
      "record_type": entry.item.localRecordKey.kind.rawValue,
      "resolution": retainLocal ? "keep_local" : "use_server",
    ], accountID: userID)
    Task { try? await refreshFromServer(trigger: .afterWrite) }
  }

  private func createOperation(_ collection: String) -> AnalyticsOperation {
    ["progress_notes", "coloring_page_progress_notes"].contains(collection)
      ? .addNote : .createRecord
  }

  private func updateOperation(_ collection: String) -> AnalyticsOperation {
    ["progress_notes", "coloring_page_progress_notes"].contains(collection)
      ? .editNote : .updateRecord
  }

  private func deleteOperation(_ collection: String) -> AnalyticsOperation {
    ["progress_notes", "coloring_page_progress_notes"].contains(collection)
      ? .deleteNote : .deleteRecord
  }

  private func captureOnlineFailure(
    _ error: Error, operation: AnalyticsOperation, collection: String
  ) {
    guard active, !Task.isCancelled else { return }
    analytics?.operationFailed(operation, collection: collection, error: error, accountID: userID)
  }

  func loadRandomizerNextUp() async {
    guard active, !isSavingRandomizerNextUp else { return }
    nextUpLoadGeneration &+= 1
    let generation = nextUpLoadGeneration
    isLoadingRandomizerNextUp = true
    defer {
      if generation == nextUpLoadGeneration { isLoadingRandomizerNextUp = false }
    }
    do {
      guard connectionAvailable != false else { throw APIError.offline }
      let preferences = try await readRandomizerNextUp()?.preferences ?? RandomizerNextUp()
      guard generation == nextUpLoadGeneration else { return }
      randomizerNextUp = preferences
      randomizerNextUpError = nil
    } catch {
      guard active, !Task.isCancelled, generation == nextUpLoadGeneration else { return }
      randomizerNextUpError = "Could not load Next Up."
      await recoverHistoryAuthentication(after: error)
    }
  }

  func setRandomizerNextUp(
    mode: RandomizerMode, candidate: RandomizerCandidate?, clearingID: String?, verticals: VerticalPreferences
  ) async {
    guard active, mode.isEnabled(for: verticals),
      !isLoadingRandomizerNextUp, !isSavingRandomizerNextUp else { return }
    isSavingRandomizerNextUp = true
    randomizerNextUpError = nil
    defer { isSavingRandomizerNextUp = false }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      guard connectionAvailable != false else { throw APIError.offline }
      let existing = try await readRandomizerNextUp()
      try checkWritable()
      let target: RandomizerNextUp.Target?
      if let candidate {
        guard let current = randomizerTarget(id: candidate.id, mode: mode, verticals: verticals),
          mode.eligibleStatuses.contains(current.status) else { throw APIError.notFound }
        let currentCandidate = ownedRandomizerCandidates(mode: mode).first { $0.id == candidate.id }
        guard let currentCandidate else { throw APIError.notFound }
        target = RandomizerNextUp.Target(candidate: currentCandidate, mode: mode, date: Date())
      } else {
        target = nil
      }
      let saved: RandomizerNextUp
      if let existing {
        if let clearingID, existing.preferences[mode]?.id != clearingID {
          saved = existing.preferences
        } else {
          saved = try await patchRandomizerNextUp(existing, mode: mode, target: target)
        }
      } else if target != nil {
        var preferences = RandomizerNextUp()
        preferences[mode] = target
        do {
          let row: RandomizerNextUpSettings = try await client.create(collection: "user_dashboard_settings",
            body: RandomizerNextUpPatch(user: userID, preferences: preferences))
          guard row.user == userID, row.preferences[mode] == target else { throw APIError.decoding }
          saved = row.preferences
        } catch {
          guard let row = try await readRandomizerNextUp() else { throw error }
          try checkWritable()
          saved = try await patchRandomizerNextUp(row, mode: mode, target: target)
        }
      } else {
        saved = RandomizerNextUp()
      }
      try checkActive()
      randomizerNextUp = saved
    } catch {
      guard active, !Task.isCancelled else { return }
      randomizerNextUpError = connectionAvailable == false
        ? "Connect to the internet to change Next Up." : "Could not save Next Up. Try again."
      await recoverHistoryAuthentication(after: error)
    }
  }

  private func readRandomizerNextUp() async throws -> RandomizerNextUpSettings? {
    try checkActive()
    let result: RecordList<RandomizerNextUpSettings> = try await client.list(
      collection: "user_dashboard_settings", perPage: 1, filter: PocketBaseFilter.equals(.user, userID))
    try checkActive()
    if let row = result.items.first {
      guard row.user == userID else { throw APIError.decoding }
      return row
    }
    return nil
  }

  private func patchRandomizerNextUp(
    _ existing: RandomizerNextUpSettings, mode: RandomizerMode, target: RandomizerNextUp.Target?
  ) async throws -> RandomizerNextUp {
    var preferences = existing.preferences
    guard preferences[mode] != target else { return preferences }
    preferences[mode] = target
    let row: RandomizerNextUpSettings = try await client.update(collection: "user_dashboard_settings",
      id: existing.id, body: RandomizerNextUpPatch(user: nil, preferences: preferences))
    guard row.id == existing.id, row.user == userID, row.preferences[mode] == target
    else { throw APIError.decoding }
    return row.preferences
  }

  func loadSpinHistory(limit: Int? = nil) async {
    await refreshSpinHistory(limit: limit)
  }

  private func refreshSpinHistory(limit: Int? = nil, preserving saved: SpinHistoryRecord? = nil) async {
    guard active, !Task.isCancelled else { return }
    historyLoadGeneration &+= 1
    let generation = historyLoadGeneration
    let revision = historyRevision
    spinHistoryLimit = limit == 50 ? 50 : (limit == nil ? spinHistoryLimit : 8)
    let requestedLimit = spinHistoryLimit
    spinHistoryLoadState = .loading
    do {
      let page: RecordList<SpinHistoryRecord> = try await client.list(
        collection: "randomizer_spins", perPage: requestedLimit,
        filter: PocketBaseFilter.equals(.user, userID), sort: "-spun_at")
      try checkActive()
      guard generation == historyLoadGeneration else { return }
      let returned = page.items.filter { $0.user == userID }
      let concurrent = acknowledgedSpins.reversed().filter { $0.revision > revision }.map(\.record)
      spinHistory = Self.sortedSpins(concurrent + returned + (saved.map { [$0] } ?? []), limit: requestedLimit)
      spinHistoryTotal = max(page.totalItems, spinHistory.count)
      spinHistoryLoadState = .loaded
    } catch {
      guard active, generation == historyLoadGeneration else { return }
      if Task.isCancelled { spinHistoryLoadState = .idle }
      else {
        spinHistoryLoadState = .failed
        await recoverHistoryAuthentication(after: error)
      }
    }
  }

  func spinHistoryFailures(excluding selectionID: UUID? = nil) -> [SpinHistoryFailure] {
    spinHistoryDraws.compactMap { draw in
      guard draw.id != selectionID, let state = spinHistorySaveStates[draw.id],
        state.failureAnnouncement != nil else { return nil }
      return SpinHistoryFailure(id: draw.id, title: draw.title, state: state)
    }
  }

  @discardableResult
  func recordSpin(selection: RandomizerSelection, completedAt: Date) async -> SpinHistorySaveState {
    guard selection.scope == scope, active else { return .rejected }
    if let state = spinHistorySaveStates[selection.id] { return state }
    spinHistoryDraws.append((selection.id, selection.winner.title))
    spinHistorySaveStates[selection.id] = .saving
    guard !Task.isCancelled, acceptsChanges else {
      spinHistorySaveStates[selection.id] = .rejected
      return .rejected
    }
    guard connectionAvailable != false else {
      spinHistorySaveStates[selection.id] = .notSent
      return .notSent
    }
    let ownsSnapshot = !selection.candidates.isEmpty
      && selection.candidates.contains(selection.winner)
      && selection.candidates.allSatisfy {
        $0.item.belongs(to: selection.mode.section, userID: userID, bookTitles: ownedBookTitles())
      }
    let body = SpinHistoryCreate(selection: selection, userID: userID, completedAt: completedAt)
    guard ownsSnapshot, !body.projectTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      randomizerTarget(id: selection.winner.id, mode: selection.mode,
        verticals: VerticalPreferences(diamondPainting: true, coloringBooks: true)) != nil else {
      spinHistorySaveStates[selection.id] = .rejected
      return .rejected
    }
    var dispatched = false
    let savedState: SpinHistorySaveState
    let acknowledgement: SpinHistoryRecord
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      guard connectionAvailable != false else {
        spinHistorySaveStates[selection.id] = .notSent
        return .notSent
      }
      dispatched = true
      let saved: SpinHistoryRecord = try await client.create(collection: "randomizer_spins", body: body,
        canRefreshAuthentication: false)
      guard active else { return .unknown }
      guard saved.user == userID else { throw APIError.decoding }
      if !spinHistory.contains(where: { $0.id == saved.id }) { spinHistoryTotal += 1 }
      acknowledgeSpin(saved)
      let state = SpinHistorySaveState.saved(saved.id)
      spinHistorySaveStates[selection.id] = state
      savedState = state
      acknowledgement = saved
    } catch {
      guard active else { return .unknown }
      let state: SpinHistorySaveState
      if !dispatched { state = (error as? APIError) == .offline ? .notSent : .rejected }
      else {
        switch error as? APIError {
        case .unauthenticated, .emailUnverified, .forbidden, .conflict, .validation, .notFound:
          state = .rejected
        default: state = .unknown
        }
      }
      spinHistorySaveStates[selection.id] = state
      await recoverHistoryAuthentication(after: error)
      if active, state == .unknown { Task { await self.loadSpinHistory() } }
      return state
    }
    await refreshSpinHistory(preserving: acknowledgement)
    return savedState
  }

  func colorReferences(pageID: String) async throws -> PageColorReferences {
    do {
      // Sorting by kind checks the field even on pages with no saved photos.
      return try await PageColorReferences(rows: colorReferenceRows(pageID: pageID, sort: "kind"))
    } catch APIError.validation {
      return try await PageColorReferences(legacyStrip: colorReference(pageID: pageID))
    }
  }

  func colorReference(pageID: String) async throws -> ColorReferenceRecord? {
    try await colorReferenceRows(pageID: pageID, sort: nil).first { ($0.kind?.nonEmpty ?? "strip") == "strip" }
  }

  private func colorReferenceRows(pageID: String, sort: String?) async throws -> [ColorReferenceRecord] {
    try checkActive()
    do {
      let records: RecordList<ColorReferenceRecord> = try await client.list(
        collection: ColorReferenceRecord.collection, perPage: 2, filter: PocketBaseFilter.all([
          PocketBaseFilter.equals(.page, pageID), PocketBaseFilter.equals(.user, userID),
        ]), sort: sort, requiringUserID: userID)
      try checkActive()
      guard records.totalItems == records.items.count,
        records.items.allSatisfy({ $0.user == userID && $0.page == pageID })
      else { throw APIError.decoding }
      return records.items
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  func saveColorReference(
    pageID: String, kind: ColorReferenceKind, change: ColorReferenceChange
  ) async throws -> ColorReferenceRecord? {
    guard connectionAvailable != false else { throw APIError.offline }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      if kind == .swatch {
        // A server without kind would silently apply a swatch edit to the printed strip.
        let rows = try await colorReferenceRows(pageID: pageID, sort: "kind")
        guard try PageColorReferences(rows: rows).supportsSwatches else { throw APIError.conflict }
      }
      try checkWritable()
      let saved = try await client.saveColorReference(
        pageID: pageID, userID: userID, kind: kind, change: change)
      try checkActive()
      if let saved {
        guard saved.user == userID, saved.page == pageID,
          (saved.kind?.nonEmpty ?? "strip") == kind.rawValue else { throw APIError.decoding }
      }
      return saved
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  // Color keys have no offline contract, so they are read and written online
  // and held only by the page that shows them. A 403 here means this page,
  // not the session, so only a 401 signs out.
  func colorKeys(pageID: String) async throws -> [ColorKeyRecord] {
    try checkActive()
    do {
      let keys: [ColorKeyRecord] = try await client.allRecords(collection: ColorKeys.collection,
        filter: PocketBaseFilter.all([
          PocketBaseFilter.equals(.user, userID), PocketBaseFilter.equals(.page, pageID),
        ]), sort: "position,created")
      try checkActive()
      return ColorKeys.sorted(keys.filter { $0.user == userID && $0.page == pageID })
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  /// The user's most recently updated keys with a code, across pages, for code
  /// suggestions and recently used symbols.
  func colorKeyHistory() async throws -> [ColorKeyRecord] {
    try checkActive()
    do {
      // ponytail: one page of recent keys; page further if suggestions feel thin.
      let page: RecordList<ColorKeyRecord> = try await client.list(collection: ColorKeys.collection,
        perPage: 200, filter: PocketBaseFilter.all([
          PocketBaseFilter.equals(.user, userID), PocketBaseFilter.notEquals(.code, ""),
        ]), sort: "-updated")
      try checkActive()
      return page.items.filter { $0.user == userID && !$0.code.isEmpty }
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  /// Creates a key, or updates `original` with only the fields that changed,
  /// and returns the stored record. The server may store a different symbol
  /// than the one sent, so callers use the result.
  func saveColorKey(
    _ key: ColorKeyWrite, original: ColorKeyRecord?, baseline: ColorKeyWrite? = nil
  ) async throws -> ColorKeyRecord {
    guard key.user == userID, original.map({ $0.user == userID && $0.page == key.page }) ?? true
    else { throw APIError.forbidden }
    guard connectionAvailable != false else { throw APIError.offline }
    // The write ends before sign-out recovery, which waits for open writes.
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      let saved: ColorKeyRecord = if let original {
        try await client.update(collection: ColorKeys.collection, id: original.id,
          body: ColorKeyPatch(original: baseline ?? original.write, changed: key))
      } else {
        try await client.create(collection: ColorKeys.collection, body: key)
      }
      try checkActive()
      guard saved.user == userID, saved.page == key.page else { throw APIError.decoding }
      return saved
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  func deleteColorKey(id: String) async throws {
    guard connectionAvailable != false else { throw APIError.offline }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      try await client.delete(collection: ColorKeys.collection, id: id)
      try checkActive()
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  /// Sends a symbol request. A lost response isn't retried, so at worst the
  /// same photo arrives twice.
  func createSymbolRequest(_ draft: SymbolRequestDraft, page: String) async throws -> SymbolRequestRecord {
    guard connectionAvailable != false else { throw APIError.offline }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      let saved: SymbolRequestRecord = try await client.create(
        collection: SymbolRequestRecord.collection, multipart: draft.form(user: userID, page: page))
      try checkActive()
      guard saved.user == userID else { throw APIError.decoding }
      return saved
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  /// The user's requests with these IDs, for photo thumbnails and copy text.
  func symbolRequests(ids: [String]) async throws -> [SymbolRequestRecord] {
    try checkActive()
    do {
      let requests: [SymbolRequestRecord] = try await client.allRecords(
        collection: SymbolRequestRecord.collection,
        filter: PocketBaseFilter.all([
          PocketBaseFilter.equals(.user, userID),
          PocketBaseFilter.any(ids.map { PocketBaseFilter.equals(.id, $0) }),
        ]))
      try checkActive()
      return requests.filter { $0.user == userID }
    } catch {
      await recoverSessionIfUnauthenticated(after: error)
      throw error
    }
  }

  private func recoverSessionIfUnauthenticated(after error: Error) async {
    guard !Task.isCancelled, error as? APIError == .unauthenticated else { return }
    await onAuthenticationFailure?()
  }

  func saveRandomizerSection(_ section: RandomizerSection, selection: RandomizerSelection) async throws {
    guard active, selection.scope == scope, selection.mode == .diamond,
      case .saved(let spinID) = spinHistorySaveStates[selection.id],
      ownedRandomizerItem(id: selection.winner.id, mode: .diamond) != nil,
      sectionWrites.insert(selection.id).inserted else { throw APIError.notFound }
    defer { sectionWrites.remove(selection.id) }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite(refreshLibrary: false) }
      guard connectionAvailable != false else { throw APIError.offline }
      let metadata = SpinHistoryCreate.Metadata(selection: selection, section: section)
      let saved: SpinHistoryRecord = try await client.update(collection: "randomizer_spins",
        id: spinID, body: SpinHistoryMetadataPatch(metadata: metadata))
      try checkActive()
      guard saved.id == spinID, saved.user == userID, saved.mode == .diamond,
        saved.target?.id == selection.winner.item.recordID, saved.section == section
      else { throw APIError.decoding }
      acknowledgeSpin(saved)
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  private func acknowledgeSpin(_ saved: SpinHistoryRecord) {
    historyRevision &+= 1
    acknowledgedSpins.append((historyRevision, saved))
    if acknowledgedSpins.count > 50 { acknowledgedSpins.removeFirst(acknowledgedSpins.count - 50) }
    spinHistory = Self.sortedSpins([saved] + spinHistory, limit: spinHistoryLimit)
  }

  private func recoverHistoryAuthentication(after error: Error) async {
    guard !Task.isCancelled, let error = error as? APIError,
      error == .unauthenticated || error == .forbidden else { return }
    await onAuthenticationFailure?()
  }

  func spinHistoryTarget(_ spin: SpinHistoryRecord, verticals: VerticalPreferences) -> LibraryItem? {
    guard spin.user == userID, let target = spin.target else { return nil }
    return randomizerTarget(id: target.mode.recordKey(target.id), mode: target.mode, verticals: verticals)
  }

  private static func sortedSpins(_ records: [SpinHistoryRecord], limit: Int) -> [SpinHistoryRecord] {
    var seen: Set<String> = []
    return records.filter { seen.insert($0.id).inserted }.sorted {
      $0.spunAt == $1.spunAt ? $0.id > $1.id : $0.spunAt > $1.spunAt
    }.prefix(limit).map { $0 }

  }

  func pauseWrites() { acceptsChanges = false }
  func resumeWrites() {
    if active {
      acceptsChanges = true
      resumeReadRetry()
    }
  }

  func waitForWrites() async {
    guard localWrites > 0 || onlineWrites > 0 else { return }
    await withCheckedContinuation { writeWaiters.append($0) }
  }

  private func resumeWriteWaitersIfIdle() {
    guard localWrites == 0, onlineWrites == 0 else { return }
    let waiters = writeWaiters
    writeWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  func close(removingData: Bool) async throws {
    pauseWrites()
    await waitForWrites()
    if removingData { try await store.beginRemoval(scope: scope) }
    active = false
    clearReadRetry()
    refreshReceipt = nil
    loadGeneration &+= 1
    retryTask?.cancel()
    retryTask = nil
    syncTask?.cancel()
    await coordinator.cancel()
    if let task = syncTask { _ = await task.result }
    syncTask = nil
    historyLoadGeneration &+= 1
    spinHistory = []
    spinHistorySaveStates = [:]
    spinHistoryDraws = []
    acknowledgedSpins = []
    spinHistoryLoadState = .idle
    spinHistoryTotal = 0
    randomizerNextUp = nil
    randomizerNextUpError = nil
    items = []
    randomizerItemsByID = [:]
    randomizerCandidatesByMode = [:]
    entries = []
    progressNotes = []
    coloringPageProgressNotes = []
    mediumAttempts = []
    if removingData {
      try await store.removeScope(scope)
      try await client.removeDownloadedArtwork(scope: scope)
      try ArchiveRecovery.remove(scope: scope)
      try await store.finishRemoval(scope: scope)
    }
  }

  func checkArchiveAccess(writing: Bool) throws {
    if writing { try checkWritable() } else { try checkActive() }
  }

  func withArchiveRestore<T>(_ operation: () async throws -> T) async throws -> T {
    guard !restoringArchive else { throw LibrarySessionError.onlineWriteInProgress }
    restoringArchive = true
    defer { restoringArchive = false }
    try await beginOnlineWrite()
    defer { endOnlineWrite() }
    return try await operation()
  }

  private func beginOnlineWrite() async throws {
    try checkWritable()
    onlineWrites += 1
    do {
      if let syncTask { try await syncTask.value }
      try checkWritable()
    } catch {
      onlineWrites -= 1
      resumeWriteWaitersIfIdle()
      resumeReadRetry()
      throw error
    }
  }

  private func endOnlineWrite(refreshLibrary: Bool = true) {
    onlineWrites -= 1
    resumeWriteWaitersIfIdle()
    if refreshLibrary, onlineWrites == 0, active {
      Task { try? await refreshFromServer(trigger: .afterWrite) }
    } else {
      resumeReadRetry()
    }
  }

  func withBulkPhotoWriteBatch(_ operation: () async throws -> Void) async throws {
    guard onlineWrites == 0 else { throw LibrarySessionError.onlineWriteInProgress }
    do {
      try await beginOnlineWrite()
      defer { endOnlineWrite() }
      try await operation()
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  private func reserveOnlineRecord(
    collection: String, id: String, allowingMediumAttempt: UUID? = nil
  ) async throws -> Set<LocalRecordKey> {
    try checkWritable()
    try await loadLocal()
    try checkWritable()
    let affected = entries.filter {
      if $0.item.localRecordKey.kind.rawValue == collection && $0.item.recordID == id { return true }
      if collection == "coloring_books", case .page(let page) = $0.item { return page.book == id }
      return false
    }
    var keys = Set(affected.map { $0.item.localRecordKey })
    if collection == "coloring_pages" { keys.insert(LocalRecordKey(kind: .page, id: id)) }
    guard !mediumAttempts.contains(where: {
      keys.contains(LocalRecordKey(kind: .page, id: $0.pageID)) && $0.id != allowingMediumAttempt
    }) else { throw PageMediumSaveError.recoveryRequired }
    guard affected.allSatisfy({ !$0.pending }), keys.isDisjoint(with: onlineRecords) else {
      throw LibrarySessionError.pendingChanges
    }
    guard keys.isDisjoint(with: photoRecoveryRecords) else { throw LibrarySessionError.photoActionNeedsReview }
    onlineRecords.formUnion(keys)
    return keys
  }

  private func acceptOnline<Record>(_ saved: Record) async throws {
    let item: LibraryItem?
    switch saved {
    case let value as DiamondProjectRecord: item = .diamond(value)
    case let value as ColoringBookRecord: item = .book(value)
    case let value as ColoringPageRecord: item = .page(value)
    default: item = nil
    }
    do {
      if let item { try await store.ingest(item, scope: scope) }
      else if let note = saved as? DiamondProgressNoteRecord {
        try await store.ingestNote(note, scope: scope)
      } else if let note = saved as? ColoringProgressNoteRecord {
        try await store.ingestNote(note, scope: scope)
      }
      try checkActive()
      try await loadLocal()
      generation &+= 1
    } catch {
      // The server accepted the write. Retrying it could duplicate a creation.
      mutationSyncMessage = "Saved to your account. Refresh to update this device."
    }
    Task { try? await refreshFromServer(trigger: .afterWrite) }
  }

  private func checkWritable() throws {
    try checkActive()
    guard acceptsChanges else { throw APIError.cancelled }
  }

  private func checkActive() throws {
    guard active, !Task.isCancelled else { throw APIError.cancelled }
  }

  private static func decode<Record: Decodable>(_ item: LibraryItem) throws -> Record {
    let data: Data
    switch item {
    case .diamond(let record): data = try JSONEncoder().encode(record)
    case .book(let record): data = try JSONEncoder().encode(record)
    case .page(let record): data = try JSONEncoder().encode(record)
    }
    return try JSONDecoder().decode(Record.self, from: data)
  }
}

enum NotePhotoError: Error {
  case checkFailed
  case changed
}

enum LibrarySessionError: LocalizedError {
  case pendingChanges
  case onlineWriteInProgress
  case photoActionNeedsReview

  var errorDescription: String? {
    switch self {
    case .pendingChanges: "Synchronize or resolve this item's pending changes before continuing."
    case .photoActionNeedsReview: "Review the refreshed photos before changing this page again."
    case .onlineWriteInProgress: "Wait for the current save to finish, then try again."
    }
  }
}

extension LibrarySession {
  func exportCSV(_ target: LibraryCSVExport, timeZone: TimeZone) async throws -> Data {
    try checkWritable()
    let owner = PocketBaseFilter.equals(.user, userID)
    do {
      let data: Data
      switch target {
      case .diamondProjects:
        let projects = try await csvProjects(includeTags: true)
        data = try await Task.detached { try LibraryCSVExport.diamondProjects(projects) }.value
      case .coloringBooks, .coloringPages:
        let records: [ColoringBookRecord] = try await client.allRecords(
          collection: "coloring_books", filter: owner, sort: "-updated,id",
          expand: "publisher,illustrator,coloring_book_tags_via_book.tag", requiringUserID: userID)
        let books = records.filter { $0.user == userID }
        if target == .coloringBooks {
          data = try await Task.detached { try LibraryCSVExport.coloringBooks(books) }.value
        } else {
          async let pages: [ColoringPageRecord] = client.allRecords(
            collection: "coloring_pages", filter: PocketBaseFilter.equals(.bookUser, userID),
            sort: "book,page_number,id", expand: "mediums", requiringUserID: userID)
          async let notes: [CSVPageNote] = client.allRecords(
            collection: "coloring_page_progress_notes", filter: owner, sort: "id", requiringUserID: userID)
          let (loadedPages, loadedNotes) = try await (pages, notes)
          let ownedNotes = loadedNotes.filter { $0.user == userID }.map(\.page)
          data = try await Task.detached {
            try LibraryCSVExport.coloringPages(loadedPages, books: books, notePageIDs: ownedNotes, timeZone: timeZone)
          }.value
        }
      }
      try checkWritable()
      guard await client.isAuthenticated(as: userID) else { throw APIError.cancelled }
      try checkWritable()
      return data
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  func importProjectCSV(
    _ plan: ProjectCSVImport,
    onProgress: (Int) -> Void
  ) async throws -> ProjectCSVImportResult {
    do {
      return try await runProjectCSVImport(plan, onProgress: onProgress)
    } catch {
      await recoverHistoryAuthentication(after: error)
      throw error
    }
  }

  private func runProjectCSVImport(
    _ plan: ProjectCSVImport,
    onProgress: (Int) -> Void
  ) async throws -> ProjectCSVImportResult {
    guard onlineWrites == 0 else { throw LibrarySessionError.onlineWriteInProgress }
    try await beginOnlineWrite()
    var needsRefresh = false
    defer { endOnlineWrite(refreshLibrary: needsRefresh) }
    let projects = try await csvProjects(includeTags: false)
    let duplicates = try await Task.detached {
      try Task.checkCancellation()
      return ProjectCSVDuplicates(source: plan.source, projects: projects).matchingIndices(in: plan.projects)
    }.value
    let matchedRows = Set(duplicates.map { plan.projects[$0].row })
    var lists: [ListKind: [String: String]] = [:]
    var knownTags: [NamedRelationRecord]?
    var result = ProjectCSVImportResult(skippedRows: plan.skipped, issues: plan.warnings.filter {
      plan.source != .organizedGlitter || !matchedRows.contains($0.row)
    })
    for (index, row) in plan.projects.enumerated() {
      if Task.isCancelled || !acceptsChanges {
        result.unchecked = plan.projects.count - index
        break
      }
      if duplicates.contains(index) {
        result.duplicates += 1
        result.issues.append(.init(row: row.row, message: "Duplicate skipped: " + (row.originalTitle ?? row.title)))
        onProgress(index + 1)
        continue
      }
      needsRefresh = true
      var sentProject = false
      var savedProject = false
      do {
        let companyID = try await csvListID(row.company, kind: .company, lists: &lists)
        let artistID = try await csvListID(row.artist, kind: .artist, lists: &lists)
        sentProject = true
        let saved: DiamondProjectRecord = try await csvCreate(
          collection: "projects", body: row.createBody(userID: userID, companyID: companyID, artistID: artistID))
        guard saved.user == userID else { throw APIError.decoding }
        savedProject = true
        result.imported += 1
        analytics?.record(.created, collection: "projects", accountID: userID)
        do { try await store.ingest(.diamond(saved), scope: scope) }
        catch {
          result.issues.append(.init(row: row.row, message: "Project saved. Refresh the library to see it on this device."))
        }
        var linked: Set<String> = []
        var rejectedTags = 0
        for tag in row.tags {
          do {
            guard let id = try await tagIDForImport(tag, kind: .diamondTag, known: &knownTags),
              linked.insert(id).inserted else { continue }
            let _: CSVCreatedLink = try await csvCreate(
              collection: ListKind.diamondTag.usageCollection, body: ["project": saved.id, "tag": id])
          } catch APIError.validation(_), APIError.conflict, APIError.notFound {
            rejectedTags += 1
          }
        }
        if rejectedTags > 0 {
          result.issues.append(.init(row: row.row, message: "Project saved. Some tags could not be added."))
        }
      } catch {
        if !savedProject { result.failed += 1 }
        let apiError = error as? APIError
        let uncertain = apiError?.leavesWriteUncertain == true
        let message: String
        if savedProject { message = "Project saved. Some tags may need to be added in the library." }
        else if sentProject && uncertain { message = "Save could not be confirmed. Check your library before retrying." }
        else { message = "Project couldn’t be imported. Check the row and try again." }
        result.issues.append(.init(row: row.row, message: message))
        if uncertain || apiError == .unauthenticated || apiError == .forbidden || error is CancellationError {
          result.unchecked = plan.projects.count - index - 1
          onProgress(index + 1)
          if apiError == .unauthenticated || apiError == .forbidden {
            // Expiration waits for active writes, so recovery runs after the defer.
            Task { await recoverHistoryAuthentication(after: error) }
          }
          break
        }
      }
      onProgress(index + 1)
    }

    if needsRefresh && acceptsChanges && !Task.isCancelled {
      try? await loadLocal()
      generation &+= 1
    }
    return result
  }

  private func csvProjects(includeTags: Bool) async throws -> [DiamondProjectRecord] {
    let projects: [DiamondProjectRecord] = try await client.allRecords(
      collection: "projects", filter: PocketBaseFilter.equals(.user, userID), sort: "-updated,id",
      expand: includeTags ? "company,artist,project_tags_via_project.tag" : "company",
      requiringUserID: userID)
    try checkWritable()
    return projects.filter { $0.user == userID }
  }

  private func csvListID(
    _ name: String, kind: ListKind, lists: inout [ListKind: [String: String]]
  ) async throws -> String? {
    guard !name.isEmpty else { return nil }
    let key = ProjectCSVDuplicates.normalized(name)
    if lists[kind] == nil { lists[kind] = try await csvListIDs(kind) }
    if let existing = lists[kind]?[key] { return existing }

    do {
      let record: NamedRelationRecord = try await csvCreate(
        collection: kind.collection, body: kind.createBody(name: name, userID: userID))
      lists[kind]?[key] = record.id
      return record.id
    } catch let error as APIError {
      // Another client may have added the same name while this import was running.
      switch error {
      case .validation, .conflict:
        lists[kind] = try await csvListIDs(kind)
        if let existing = lists[kind]?[key] { return existing }
      default: break
      }
      throw error
    }
  }

  private func csvListIDs(_ kind: ListKind) async throws -> [String: String] {
    let records: [NamedRelationRecord] = try await client.allRecords(
      collection: kind.collection, filter: PocketBaseFilter.equals(.user, userID),
      sort: "id", requiringUserID: userID)
    return Dictionary(records.map { (ProjectCSVDuplicates.normalized($0.name), $0.id) },
      uniquingKeysWith: { first, _ in first })
  }

  private func csvCreate<Record: Decodable & Sendable>(
    collection: String, body: some Encodable & Sendable
  ) async throws -> Record {
    try checkWritable()
    return try await client.create(
      collection: collection, body: body,
      canRefreshAuthentication: false, requiringUserID: userID)
  }

  private struct CSVCreatedLink: Decodable, Sendable {
    let id: String
  }

  private struct CSVPageNote: Decodable, Sendable {
    let user: String
    let page: String
  }
}
