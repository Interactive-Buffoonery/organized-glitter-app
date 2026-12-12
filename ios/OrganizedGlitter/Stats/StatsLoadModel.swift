import Foundation
import Observation

@MainActor
@Observable
final class StatsLoadModel {
  private(set) var reports: [StatsReport]?
  private(set) var reportRevision = 0
  private(set) var isLoading = false
  private(set) var isStale = false
  private(set) var errorMessage: String?
  private(set) var needsConnection = false
  private var libraryIdentity: ObjectIdentifier?
  private var loadedSelection: StatsSelection?
  private var requestGeneration = 0

  func load(
    library: LibrarySession,
    selection: StatsSelection,
    fetch: @MainActor (LibrarySession, StatsSelection) async throws -> [StatsReport] = {
      try await $0.statsReports(selection: $1)
    }
  ) async {
    guard library.isActive, !Task.isCancelled else { return }
    requestGeneration &+= 1
    let generation = requestGeneration
    let identity = ObjectIdentifier(library)
    if libraryIdentity != identity || loadedSelection != selection {
      reports = nil
      isStale = false
    }
    libraryIdentity = identity
    loadedSelection = selection
    isLoading = true
    errorMessage = nil
    needsConnection = false
    defer { if generation == requestGeneration { isLoading = false } }

    do {
      let result = try await fetch(library, selection)
      guard generation == requestGeneration, library.isActive, !Task.isCancelled else { return }
      reports = result
      reportRevision &+= 1
      isStale = false
    } catch {
      guard generation == requestGeneration, !Task.isCancelled else { return }
      if error is CancellationError || error as? APIError == .cancelled { return }
      isStale = reports != nil
      needsConnection = error as? APIError == .offline
      errorMessage = error.userMessage(
        permission: "Stats are unavailable for this account.",
        offline: "Stats need a connection. Reconnect and try again.",
        fallback: "Stats couldn’t load. Try again.")
    }
  }

  func reports(for library: LibrarySession, selection: StatsSelection) -> [StatsReport]? {
    guard library.isActive, libraryIdentity == ObjectIdentifier(library), loadedSelection == selection else { return nil }
    return reports
  }

  func clear() {
    requestGeneration &+= 1
    libraryIdentity = nil
    loadedSelection = nil
    reports = nil
    isStale = false
    isLoading = false
    errorMessage = nil
    needsConnection = false
  }
}
