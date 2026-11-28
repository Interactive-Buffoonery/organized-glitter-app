import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import OrganizedGlitter

@MainActor
@Suite(.serialized)
struct LibraryRefreshTests {
  private let snapshotPath = "/api/mobile/sync/snapshot"
  private let applyPath = "/api/mobile/sync/apply"
  private let authPath = "/api/collections/users/auth-refresh"
  private let emailPath = "/api/collections/users/request-email-change"

  @Test func transientReadRecoversOnceWhilePassiveTriggersCoalesce() async throws {
    let library = try await makeLibrary([.lost, .snapshot])
    await library.requestPassiveRefresh(.initial)
    #expect(library.syncNotice == nil)
    for _ in 0..<12 {
      library.connectivityChanged(true)
      await library.requestPassiveRefresh(.activation)
    }
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    await library.requestPassiveRefresh(.activation)
    #expect(library.syncNotice == nil)
    #expect(library.generation == 1)
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func failedRetryShowsAStaleLibraryAndStops() async throws {
    let library = try await makeLibrary([.lost, .lost])
    await library.requestPassiveRefresh(.initial)
    try await waitFor { library.refreshReceipt?.outcome == .recoveryFailed && !library.isSyncing }
    #expect(library.syncNotice == "Couldn’t check for library updates. Showing your downloaded library.")
    #expect(library.refreshReceipt?.trigger == .initial)
    await library.requestPassiveRefresh(.activation)
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func aSlowSuccessfulRetryDoesNotFlashTheFailureNotice() async throws {
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let library = try await makeLibrary([.lost, .gatedSnapshot(gate)])
    await library.requestPassiveRefresh(.initial)
    try await waitFor { RefreshProtocol.paths.count == 2 }
    try await Task.sleep(for: .milliseconds(4_100))
    #expect(library.isSyncing)
    #expect(library.syncNotice == nil)
    gate.signal()
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(library.syncNotice == nil)
    try await library.close(removingData: false)
  }

  @Test func retryDoesNotHideAnExistingFailureNotice() async throws {
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let library = try await makeLibrary([.init(500), .lost, .gatedSnapshot(gate)])
    await library.requestPassiveRefresh(.initial)
    let notice = try #require(library.syncNotice)
    library.connectivityChanged(false)
    library.connectivityChanged(true)
    try await waitFor { library.refreshReceipt?.outcome == .waiting }
    #expect(library.syncNotice == notice)
    gate.signal()
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(library.syncNotice == nil)
    try await library.close(removingData: false)
  }

  @Test func onlineWriteCanCompleteDuringBackoffWithoutLosingTheRead() async throws {
    let library = try await makeLibrary([.lost, .init(204), .snapshot], retryDelay: .milliseconds(600))
    await library.requestPassiveRefresh(.initial)
    try await library.requestEmailChange(email: "fixture@example.invalid")
    #expect(library.refreshReceipt?.outcome == .waiting)
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(RefreshProtocol.paths == [snapshotPath, emailPath, snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func manualRefreshJoiningPassiveReadShowsFailureImmediately() async throws {
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let library = try await makeLibrary([.gatedLoss(gate), .snapshot], retryDelay: .seconds(1))
    let automatic = Task { await library.requestPassiveRefresh(.initial) }
    try await waitFor { RefreshProtocol.paths == [snapshotPath] }
    let manual = Task { try await library.refreshFromServer() }
    try await waitFor { library.showsSyncProgress }
    gate.signal()
    await automatic.value
    await #expect(throws: APIError.offline) { try await manual.value }
    #expect(library.syncNotice != nil)
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(library.syncNotice == nil)
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func failedWriteAdmissionDoesNotStrandReadRecovery() async throws {
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let library = try await makeLibrary([.gatedLoss(gate), .snapshot])
    let automatic = Task { await library.requestPassiveRefresh(.initial) }
    try await waitFor { RefreshProtocol.paths == [snapshotPath] }
    var writeStarted = false
    let write = Task {
      writeStarted = true
      try await library.requestEmailChange(email: "fixture@example.invalid")
    }
    try await waitFor { writeStarted }
    gate.signal()
    await automatic.value
    await #expect(throws: APIError.offline) { try await write.value }
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func acknowledgedApplyRetriesOnlyItsFailedReconciliation() async throws {
    let original = featureProject("one", title: "Original")
    let updated = featureProject("one", title: "Updated")
    let before = try Reply.snapshot(projects: [original])
    let after = try Reply.snapshot(projects: [updated])
    let library = try await makeLibrary(
      [before, try Reply.applied(updated), .lost, after], seed: [original])
    try await library.store.queueEdit(
      scope: library.scope, key: LocalRecordKey(kind: .project, id: original.id),
      patch: ["title": .string(updated.title)])
    try await library.loadLocal()

    await #expect(throws: APIError.offline) { try await library.refreshFromServer() }
    #expect(library.pendingCount == 0)
    #expect(library.refreshReceipt?.phase == .reconciliation)
    #expect(library.syncNotice != nil)
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(RefreshProtocol.paths == [snapshotPath, applyPath, snapshotPath, snapshotPath])
    #expect(library.items.first?.title == "Updated")
    try await library.close(removingData: false)
  }

  @Test func reconciliationRetryHonorsTheNewerServiceDeadline() async throws {
    let original = featureProject("one", title: "Original")
    let updated = featureProject("one", title: "Updated")
    let before = try Reply.snapshot(projects: [original])
    let after = try Reply.snapshot(projects: [updated])
    let library = try await makeLibrary([
      .http(429, Data(), headers: ["Retry-After": "1"]), before, try Reply.applied(updated),
      .http(503, Data(), headers: ["Retry-After": " 3 "]), after,
    ], seed: [original])
    await library.requestPassiveRefresh(.initial)
    try await library.store.queueEdit(
      scope: library.scope, key: LocalRecordKey(kind: .project, id: original.id),
      patch: ["title": .string(updated.title)])
    try await library.loadLocal()
    await #expect(throws: APIError.tryLater) { try await library.refreshFromServer() }
    #expect(library.refreshReceipt?.phase == .reconciliation)
    try await Task.sleep(for: .milliseconds(1_250))
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath, applyPath, snapshotPath])
    try await waitFor { library.refreshReceipt?.outcome == .recovered }
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath, applyPath, snapshotPath, snapshotPath])
    #expect(library.items.first?.title == "Updated")
    try await library.close(removingData: false)
  }

  @Test func failedAuthRefreshKeepsTheAuthPhaseWithoutRetryingTheSnapshot() async throws {
    let library = try await makeLibrary([.init(401), .lost])
    await library.requestPassiveRefresh(.initial)
    #expect(library.refreshReceipt?.request == .authentication)
    #expect(library.refreshReceipt?.transportCode == URLError.networkConnectionLost.rawValue)
    #expect(library.refreshReceipt?.outcome == .failed)
    #expect(RefreshProtocol.paths == [snapshotPath, authPath])
    #expect(library.syncNotice != nil)
    try await library.close(removingData: false)
  }

  @Test func successfulHTTPWithRejectedSnapshotDoesNotAdvanceFreshness() async throws {
    let other = featureProject("one", title: "Other account", user: "other")
    let library = try await makeLibrary([try Reply.snapshot(projects: [other]), .snapshot])
    await library.requestPassiveRefresh(.initial)
    #expect(library.refreshReceipt?.phase == .ingest)
    #expect(library.refreshReceipt?.outcome == .failed)
    #expect(library.items.isEmpty)
    #expect(library.generation == 0)
    library.connectivityChanged(false)
    library.connectivityChanged(true)
    try await waitFor { library.generation == 1 }
    #expect(library.generation == 1)
    #expect(library.syncNotice == nil)
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func failedArtworkMaintenanceKeepsTheSuccessfulProjection() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await makeLibrary([.snapshot], artwork: PrivateArtworkStore(root: root))
    let digest = SHA256.hash(data: Data(library.scope.storageKey.utf8))
      .map { String(format: "%02x", $0) }.joined()
    // A file in place of the cache directory fails enumeration.
    try Data().write(to: root.appending(path: digest))
    await library.requestPassiveRefresh(.initial)
    #expect(library.refreshReceipt?.phase == .artwork)
    #expect(library.hasSnapshot)
    #expect(library.generation == 1)
    #expect(library.syncNotice == nil)
    await library.requestPassiveRefresh(.activation)
    #expect(RefreshProtocol.paths == [snapshotPath])
    try await library.close(removingData: false)
  }

  @Test func offlinePauseAndCloseCancelOwedRead() async throws {
    let library = try await makeLibrary([.lost], retryDelay: .milliseconds(30))
    await library.requestPassiveRefresh(.initial)
    library.connectivityChanged(false)
    #expect(library.syncNotice != nil)
    try await library.close(removingData: false)
    try await Task.sleep(for: .milliseconds(60))
    #expect(RefreshProtocol.paths == [snapshotPath])
    #expect(library.refreshReceipt == nil)
  }

  @Test func offlineFirstDownloadOffersRetryInsteadOfWaitingIndefinitely() async throws {
    let library = try await makeLibrary([.lost, .snapshot], seed: nil, connectionAvailable: false)
    await library.requestPassiveRefresh(.initial)
    #expect(!library.hasSnapshot)
    #expect(library.syncNotice == "Couldn’t check for library updates.")
    #expect(!library.showsSyncProgress)
    #expect(RefreshProtocol.paths == [snapshotPath])
    library.connectivityChanged(true)
    try await waitFor { library.hasSnapshot && !library.isSyncing }
    #expect(library.syncNotice == nil)
    #expect(RefreshProtocol.paths == [snapshotPath, snapshotPath])
    try await library.close(removingData: false)
  }

  private func makeLibrary(
    _ responses: [Reply], retryDelay: Duration = .milliseconds(170),
    seed: [DiamondProjectRecord]? = [], artwork: PrivateArtworkStore = PrivateArtworkStore(),
    connectionAvailable: Bool = true
  ) async throws -> LibrarySession {
    RefreshProtocol.reset(responses)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RefreshProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://library-refresh.example.invalid")!,
      sessionStore: KeychainSessionStore(service: "LibraryRefreshTests.\(UUID())"),
      urlSession: URLSession(configuration: configuration), artworkStore: artwork)
    await client.prepareOfflineSession(StoredSession(token: "fictional", userID: "feature-user"))
    let store = try LocalLibraryStore.inMemory()
    let library = LibrarySession(
      client: client, userID: "feature-user", store: store, connectionAvailable: connectionAvailable,
      readRetryDelay: retryDelay)
    if let seed { try await store.ingestSnapshot(Reply.library(projects: seed), scope: library.scope) }
    try await library.loadLocal()
    return library
  }

  private func waitFor(_ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(predicate())
  }
}

private enum Reply: Sendable {
  case http(Int, Data, headers: [String: String] = [:])
  case lost
  case gatedLoss(DispatchSemaphore)
  case gatedSnapshot(DispatchSemaphore)

  init(_ status: Int) { self = .http(status, Data()) }

  static let emptySnapshotData = Data("""
    {"version":1,"projects":[],"coloringBooks":[],"coloringPages":[],
    "progressNotes":[],"coloringPageProgressNotes":[]}
    """.utf8)
  static let snapshot = Reply.http(200, emptySnapshotData)

  static func library(projects: [DiamondProjectRecord]) -> LocalFullSnapshot {
    LocalFullSnapshot(version: 1, projects: projects, coloringBooks: [], coloringPages: [],
      progressNotes: [], coloringPageProgressNotes: [])
  }

  static func snapshot(projects: [DiamondProjectRecord]) throws -> Reply {
    struct Snapshot: Encodable {
      let version = 1
      let projects: [DiamondProjectRecord]
      let coloringBooks: [Int] = []
      let coloringPages: [Int] = []
      let progressNotes: [Int] = []
      let coloringPageProgressNotes: [Int] = []
    }
    return try .http(200, JSONEncoder().encode(Snapshot(projects: projects)))
  }

  static func applied(_ project: DiamondProjectRecord) throws -> Reply {
    struct Applied: Encodable { let record: DiamondProjectRecord }
    return try .http(200, JSONEncoder().encode(Applied(record: project)))
  }
}

private final class RefreshProtocol: URLProtocol, @unchecked Sendable {
  private struct State: Sendable {
    var replies: [Reply] = []
    var paths: [String] = []
  }
  private static let state = Mutex(State())

  static func reset(_ replies: [Reply]) { state.withLock { $0 = State(replies: replies) } }
  static var paths: [String] { state.withLock { $0.paths } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let reply = Self.state.withLock {
      $0.paths.append(request.url?.path ?? "")
      return $0.replies.isEmpty ? .http(500, Data()) : $0.replies.removeFirst()
    }
    switch reply {
    case .lost:
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    case .gatedLoss(let gate):
      _ = gate.wait(timeout: .now() + 5)
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    case .gatedSnapshot(let gate):
      _ = gate.wait(timeout: .now() + 7)
      respond(status: 200, data: Reply.emptySnapshotData)
    case .http(let status, let data, let headers):
      respond(status: status, data: data, headers: headers)
    }
  }

  private func respond(status: Int, data: Data, headers: [String: String] = [:]) {
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
