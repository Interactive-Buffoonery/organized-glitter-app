import SwiftUI

/// Mirrors the web app's `mediumCopy.ts` so both apps read the same.
enum MediumCopy {
  static let title = "Coloring mediums"
  static let done = "Done"
  static let close = "Close"
  static let loading = "Loading your coloring mediums…"
  static let empty = "No coloring mediums yet. You can add them on this page."
  static let newMedium = "New coloring medium"
  static let manage = "Manage coloring mediums"
  static let onThisPage = "On this page"
  static let searchLabel = "Search coloring mediums"
  static let noMatch = "Nothing called that yet. Add it here."
  static let addFailed = "Could not add coloring medium"
  static let saveFailed = "Coloring mediums did not save"
  static let name = "Name"
  static let namePlaceholder = "Prismacolor Premier 150"
  static let type = "Type"
  static let missingType = "Don't see the coloring medium you need?"
  static let askForType = "Ask for it"
  static let askForTypeTitle = "Ask for a coloring medium type"
  static let askForTypeSubtitle = "Tell me which coloring medium you use and I will add it."
  static let brand = "Brand"
  static let colorCount = "Colors"
  static let notes = "Notes"
  static let notesPlaceholder = "Anything worth remembering"
  static let addAndUse = "Add and use"
  static let cancel = "Cancel"

  static func allMediums(_ count: Int) -> String { "All coloring mediums (\(count))" }
  static func countOnThisPage(_ count: Int) -> String { "\(count) on this page" }
  static func searchPlaceholder(_ count: Int) -> String { "Search \(count) coloring mediums" }
  static func addNamed(_ name: String) -> String { "Add \"\(name)\"" }
}

struct MediumPickerSection: Identifiable {
  let type: ColoringMediumType?
  let items: [ManagedListEntry]
  var id: ColoringMediumType? { type }
  var title: String { type.map { "\($0.label) · \(items.count)" } ?? MediumCopy.onThisPage }
}

enum MediumPickerLogic {
  static let suggestionCount = 5

  static func normalize(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  static func sorted(_ entries: [ManagedListEntry]) -> [ManagedListEntry] {
    entries.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
  }

  /// How many downloaded pages use each medium.
  static func usage(in items: [LibraryItem]) -> [String: Int] {
    var counts: [String: Int] = [:]
    for case .page(let page) in items {
      for id in page.selectedMediumIDs { counts[id, default: 0] += 1 }
    }
    return counts
  }

  /// Chosen mediums plus the most used ones. Once shown, a suggestion keeps its
  /// place in `shown` so chips do not jump as they are ticked.
  static func suggestions(
    shown: inout [String], selection: [String], usage: [String: Int], sorted: [ManagedListEntry]
  ) -> [ManagedListEntry] {
    let mostUsed = sorted.enumerated()
      .filter { !selection.contains($0.element.id) }
      .sorted {
        let (left, right) = (usage[$0.element.id] ?? 0, usage[$1.element.id] ?? 0)
        return left == right ? $0.offset < $1.offset : left > right
      }
      .prefix(suggestionCount).map(\.element.id)
    for id in selection + mostUsed where !shown.contains(id) { shown.append(id) }
    return shown.compactMap { id in sorted.first { $0.id == id } }
  }

  static func matches(_ sorted: [ManagedListEntry], query: String) -> [ManagedListEntry] {
    let query = normalize(query)
    guard !query.isEmpty else { return sorted }
    return sorted.filter {
      normalize($0.name).contains(query) || normalize($0.brand ?? "").contains(query)
    }
  }

  static func hasExactMatch(_ sorted: [ManagedListEntry], query: String) -> Bool {
    sorted.contains { normalize($0.name) == normalize(query) }
  }

  /// "On this page" first, then one group per type in the web app's order.
  static func sections(_ matches: [ManagedListEntry], selection: [String]) -> [MediumPickerSection] {
    let chosen = matches.filter { selection.contains($0.id) }
    let rest = matches.filter { !selection.contains($0.id) }
    let byType = ColoringMediumType.allCases.map { type in
      let items = rest.filter { ($0.mediumType ?? .other) == type }
      return MediumPickerSection(type: type, items: items)
    }
    return ([MediumPickerSection(type: nil, items: chosen)] + byType)
      .filter { !$0.items.isEmpty }
  }
}

@MainActor @Observable
final class MediumPickerModel {
  static let selectionLimit = 99

  let pageID: String
  let detail: LibraryItemDetailModel
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  private(set) var entries: [ManagedListEntry] = []
  private(set) var selection: [String] = []
  private(set) var suggestions: [ManagedListEntry] = []
  private(set) var loading = true
  private(set) var saving = false
  private(set) var adding = false
  var errorMessage: String?
  var search = ""

  private var baseline: [String]?
  private var shown: [String] = []
  private var refreshing = false
  private var hasLoadedEntries = false

  init(
    pageID: String, detail: LibraryItemDetailModel,
    onCollectionChanged: @escaping @MainActor @Sendable () async -> Void
  ) {
    self.pageID = pageID
    self.detail = detail
    self.onCollectionChanged = onCollectionChanged
  }

  var library: LibrarySession { detail.library }
  var attempt: PageMediumAttempt? { library.mediumAttempts.first { $0.pageID == pageID } }
  var loadFailed: Bool { !loading && (baseline == nil || (entries.isEmpty && !hasLoadedEntries)) }
  var matches: [ManagedListEntry] { MediumPickerLogic.matches(entries, query: search) }
  var sections: [MediumPickerSection] { MediumPickerLogic.sections(matches, selection: selection) }
  var hasExactMatch: Bool { MediumPickerLogic.hasExactMatch(entries, query: search) }

  /// Selected IDs the account no longer lists, so they have no chip of their own.
  var unavailableCount: Int {
    guard hasLoadedEntries else { return 0 }
    return selection.count { id in !entries.contains { $0.id == id } }
  }

  /// Taps stay live while a save runs; the running save sends them.
  func canToggle(connected: Bool) -> Bool {
    saving ? connected && !adding : canEdit(connected: connected)
  }

  func canEdit(connected: Bool) -> Bool {
    connected && !loading && !refreshing && !saving && !adding && !detail.isMutating
      && detail.unresolvedWriteState == nil && attempt == nil && baseline != nil
  }

  func load() async {
    guard !refreshing, !saving, !adding else { return }
    refreshing = true
    loading = baseline == nil
    errorMessage = nil
    defer { loading = false; refreshing = false }
    do {
      try await library.loadLocal()
      if let attempt {
        baseline = attempt.base.mediums
        selection = attempt.patch.mediums
        refreshSuggestions()
        return
      }
      var current: ColoringPageRecord = try library.record(collection: "coloring_pages", id: pageID)
      if current.mediumIDs == nil {
        try await library.refreshFromServer()
        current = try library.record(collection: "coloring_pages", id: pageID)
      }
      guard let raw = current.mediumIDs else { throw APIError.decoding }
      baseline = raw
      selection = raw
      if entries.isEmpty {
        entries = ListOptions.fromDownloadedLibrary(library.items, kind: .medium, userID: library.userID)
          .map { ManagedListEntry(id: $0.id, name: $0.name) }
      }
      let fetched = try await library.mediumOptions()
      try Task.checkCancellation()
      entries = MediumPickerLogic.sorted(fetched)
      hasLoadedEntries = true
    } catch APIError.cancelled {
      return
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.userMessage(
        permission: "Your account cannot view these coloring mediums.",
        offline: baseline == nil ? "Coloring mediums could not be loaded. Try again."
          : "Reconnect to the internet to see all of your coloring mediums.",
        fallback: "Coloring mediums could not be loaded. Try again.")
    }
    refreshSuggestions()
  }

  func finish() {
    shown = []
    search = ""
    refreshSuggestions()
  }

  /// Starts over after a recovered or discarded save.
  func reload() async {
    baseline = nil
    _ = await detail.load()
    await onCollectionChanged()
    await load()
  }

  func toggle(_ id: String, connected: Bool) async {
    guard canToggle(connected: connected) else { return }
    if !selection.contains(id), selection.count >= Self.selectionLimit {
      errorMessage = "Choose no more than 99 coloring mediums."
      return
    }
    if let index = selection.firstIndex(of: id) {
      selection.remove(at: index)
    } else {
      selection.append(id)
    }
    await save(connected: connected)
  }

  func removeUnavailable(connected: Bool) async {
    guard canToggle(connected: connected), hasLoadedEntries else { return }
    selection.removeAll { id in !entries.contains { $0.id == id } }
    await save(connected: connected)
  }

  /// One write at a time. Taps made while it runs change `selection`, and the
  /// loop sends them next. A failed save goes back to what the account has,
  /// as on the web, unless the attempt was recorded for recovery.
  private func save(connected: Bool) async {
    guard !saving, var confirmed = baseline else { return }
    saving = true
    detail.isMutating = true
    errorMessage = nil
    defer { saving = false; detail.isMutating = false }
    do {
      repeat {
        while Set(selection) != Set(confirmed) {
          let sent = selection
          let saved = try await library.savePageMediums(
            pageID: pageID, baseline: confirmed, selection: Set(sent), connected: connected)
          confirmed = saved.mediumIDs ?? sent.sorted()
          baseline = confirmed
        }
        refreshSuggestions()
        _ = await detail.load()
        await onCollectionChanged()
      } while Set(selection) != Set(confirmed)
      AccessibilityNotification.Announcement("Coloring mediums saved").post()
    } catch {
      guard let attempt else {
        selection = confirmed
        errorMessage = error.userMessage(
          permission: "Your account does not have permission to save this page.",
          fallback: MediumCopy.saveFailed)
        return
      }
      selection = attempt.patch.mediums
      errorMessage = error.userMessage(
        permission: "Sign in again to recover this coloring medium save.",
        offline: "Reconnect to check the coloring medium save. Your selection is kept on this device.",
        fallback: "The coloring medium save needs review. Your selection is kept on this device.")
    }
  }

  /// Creates the coloring medium, then ticks it for this page.
  func add(_ draft: ColoringMediumDraft, connected: Bool) async -> Bool {
    guard canEdit(connected: connected),
      let payload = draft.changes(from: nil, userID: library.userID)
    else { return false }
    if let validation = ListEntryNames.validation(draft.trimmedName, entries: entries.map(\.relation)) {
      errorMessage = validation
      return false
    }
    adding = true
    errorMessage = nil
    do {
      let created: ManagedListEntry = try await library.create(
        collection: ListKind.medium.collection, body: payload)
      entries = MediumPickerLogic.sorted(entries + [created])
      search = ""
      adding = false
      if selection.count < Self.selectionLimit {
        await toggle(created.id, connected: connected)
      } else {
        refreshSuggestions()
        errorMessage = "Coloring medium added. Deselect one before attaching another; a page supports 99 coloring mediums."
      }
      return true
    } catch {
      adding = false
      errorMessage = error.userMessage(
        permission: "Your account cannot add a coloring medium.",
        offline: APIError.needsConnection("Adding a coloring medium"), fallback: MediumCopy.addFailed)
      return false
    }
  }

  private func refreshSuggestions() {
    suggestions = MediumPickerLogic.suggestions(
      shown: &shown, selection: selection, usage: MediumPickerLogic.usage(in: library.items),
      sorted: entries)
  }
}
