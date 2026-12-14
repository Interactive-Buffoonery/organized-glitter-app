import Foundation

actor LocalSyncCoordinator {
  private let analytics: NativeAnalytics?
  private let store: LocalLibraryStore
  private let client: PocketBaseClient
  let scope: LocalAccountScope
  private var generation = 0
  private(set) var reconciliationOwed = false
  private var latestPageUndo: PageStatusUndo?

  init(store: LocalLibraryStore, client: PocketBaseClient, scope: LocalAccountScope, analytics: NativeAnalytics? = nil) {
    self.analytics = analytics
    self.store = store
    self.client = client
    self.scope = scope
  }

  func refresh() async throws {
    try await refresh(expectedGeneration: generation)
  }

  func cancel() {
    generation &+= 1
  }

  private func refresh(expectedGeneration: Int) async throws {
    let phase: LibraryRefreshFailure.Phase = reconciliationOwed ? .reconciliation : .snapshot
    let snapshot: LocalFullSnapshot
    do {
      snapshot = try await client.mobileSnapshot(userID: scope.userID, tracksFailure: true)
    } catch {
      throw LibraryRefreshFailure(phase, error)
    }
    try checkActive(expectedGeneration)
    let transitions: [LocalConflictTransition]
    do {
      transitions = try await store.ingestSnapshot(snapshot, scope: scope)
    } catch {
      throw LibraryRefreshFailure(.ingest, error)
    }
    for transition in transitions {
      await captureConflict(transition)
    }
  }

  func syncPending() async throws {
    do { _ = try await syncPending(expectedGeneration: generation) }
    catch let failure as LibraryRequestFailure { throw failure.error }
  }

  private func syncPending(expectedGeneration: Int) async throws -> Bool {
    // A promoted follow-up edit gets its own baseline and operation ID. The
    // bound also prevents a stream of new UI edits from keeping one call alive.
    var attempted = false
    for _ in 0..<1_000 {
      try checkActive(expectedGeneration)
      guard let operation = try await store.nextPendingOperation(scope: scope) else {
        return attempted
      }
      attempted = true
      do {
        let (record, undo) = try await client.applyLocalOperationWithReceipt(operation, tracksFailure: true)
        try checkActive(expectedGeneration)
        reconciliationOwed = true
        guard record.localRecordKey == operation.key else {
          throw LocalLibraryError.invalidValue
        }
        let result = try await store.acknowledge(
          scope: scope, operationID: operation.id, record: record)
        if operation.key.kind == .page {
          latestPageUndo = result.entry?.pending == false ? undo : nil
        }
        await analytics?.synchronized(operation, accountID: scope.userID)
        if let transition = result.conflictTransition {
          await captureConflict(transition)
        }
      } catch let conflict as LocalSyncConflict {
        try checkActive(expectedGeneration)
        guard conflict.current.localRecordKey == operation.key else {
          throw LocalLibraryError.invalidValue
        }
        try await store.recordConflict(
          scope: scope, operationID: operation.id, server: conflict.current)
        await analytics?.capture(.syncConflict, properties: [
          "record_type": operation.key.kind.rawValue, "field_count": operation.patch.count,
        ], accountID: scope.userID)
      } catch where isRejectedOperation(error) {
        try checkActive(expectedGeneration)
        try await store.markRejected(
          scope: scope, operationID: operation.id, key: operation.key)
        await analytics?.capture(.syncRejected, properties: [
          "record_type": operation.key.kind.rawValue, "field_count": operation.patch.count,
        ], accountID: scope.userID)
      }
    }
    return attempted
  }

  func refreshAndSync() async throws {
    let expectedGeneration = generation
    try await refresh(expectedGeneration: expectedGeneration)
    try checkActive(expectedGeneration)
    let attempted: Bool
    do {
      attempted = try await syncPending(expectedGeneration: expectedGeneration)
    } catch {
      throw LibraryRefreshFailure(.apply, error)
    }
    try checkActive(expectedGeneration)
    if attempted {
      reconciliationOwed = true
      try await refresh(expectedGeneration: expectedGeneration)
    }
  }

  func confirmProjection() -> PageStatusUndo? {
    reconciliationOwed = false
    return latestPageUndo
  }

  private func isRejectedOperation(_ error: Error) -> Bool {
    let request = error as? LibraryRequestFailure
    guard request == nil || request?.request == .apply else { return false }
    if case .validation = request?.error ?? (error as? APIError) { return true }
    return false
  }

  private func checkActive(_ expectedGeneration: Int) throws {
    try Task.checkCancellation()
    guard generation == expectedGeneration else { throw CancellationError() }
  }

  private func captureConflict(_ transition: LocalConflictTransition) async {
    await analytics?.capture(.syncConflict, properties: [
      "record_type": transition.key.kind.rawValue,
      "field_count": min(10_000, transition.fieldCount),
    ], accountID: scope.userID)
  }
}
