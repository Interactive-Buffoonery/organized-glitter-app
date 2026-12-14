import Foundation
import Observation

enum RandomizerMode: String, CaseIterable, Identifiable, Sendable {
  case diamond, book, page

  var id: Self { self }

  func recordKey(_ id: String) -> LocalRecordKey {
    switch self {
    case .diamond: LocalRecordKey(kind: .project, id: id)
    case .book: LocalRecordKey(kind: .book, id: id)
    case .page: LocalRecordKey(kind: .page, id: id)
    }
  }

  var section: LibrarySection {
    switch self {
    case .diamond: .diamonds
    case .book: .books
    case .page: .pages
    }
  }

  var defaultStatuses: Set<String> {
    switch self {
    case .diamond: [DiamondStatus.progress.rawValue]
    case .book: [BookStatus.inProgress.rawValue]
    case .page: [PageStatus.paletteChosen.rawValue, PageStatus.inProgress.rawValue]
    }
  }

  var eligibleStatuses: [String] {
    switch self {
    case .diamond: [DiamondStatus.progress, .kitted, .onhold].map(\.rawValue)
    case .book: [BookStatus.purchased, .inStash, .inProgress].map(\.rawValue)
    case .page: [PageStatus.notStarted, .paletteChosen, .inProgress, .onHold].map(\.rawValue)
    }
  }

  func isEnabled(for verticals: VerticalPreferences) -> Bool {
    switch self {
    case .diamond: verticals.diamondPainting
    case .book, .page: verticals.coloringBooks
    }
  }
}

struct RandomizerCandidate: Identifiable, Equatable, Sendable {
  let item: LibraryItem
  let bookTitle: String?

  var id: LocalRecordKey { item.localRecordKey }
  var title: String { item.title }
}

struct RandomizerSelection: Identifiable, Equatable, Sendable {
  let id: UUID
  let scope: LocalAccountScope
  let mode: RandomizerMode
  let statuses: Set<String>
  let eligibility: RandomizerEligibility
  let candidates: [RandomizerCandidate]
  let winner: RandomizerCandidate
}

@MainActor
extension LibrarySession {
  func randomizerCandidates(
    mode: RandomizerMode, statuses: Set<String>? = nil,
    selectedIDs: Set<LocalRecordKey>? = nil, verticals: VerticalPreferences
  ) -> [RandomizerCandidate] {
    guard isActive, mode.isEnabled(for: verticals) else { return [] }
    let statuses = (statuses ?? mode.defaultStatuses).intersection(mode.eligibleStatuses)
    return ownedRandomizerCandidates(mode: mode).filter {
      statuses.contains($0.item.status) && (selectedIDs?.contains($0.id) ?? true)
    }
  }

  func randomizerPageCandidates(bookID: String, verticals: VerticalPreferences) -> [RandomizerCandidate] {
    guard randomizerTarget(id: RandomizerMode.book.recordKey(bookID), mode: .book,
      verticals: verticals) != nil else { return [] }
    return randomizerCandidates(mode: .page, statuses: Set(RandomizerMode.page.eligibleStatuses),
      verticals: verticals).filter {
        if case .page(let page) = $0.item { return page.book == bookID }
        return false
      }
  }

  func randomizerTarget(
    id: LocalRecordKey, mode: RandomizerMode, verticals: VerticalPreferences
  ) -> LibraryItem? {
    guard isActive, mode.isEnabled(for: verticals) else { return nil }
    return ownedRandomizerItem(id: id, mode: mode)
  }
}

extension RandomizerCandidate {
  static func owned(
    entries: [LocalLibraryEntry], userID: String, mode: RandomizerMode
  ) -> [Self] {
    ownedByMode(entries: entries, userID: userID)[mode] ?? []
  }

  static func ownedByMode(
    entries: [LocalLibraryEntry], userID: String
  ) -> [RandomizerMode: [Self]] {
    let accessibleItems = entries.filter { $0.conflict != .deletedOnServer }.map(\.item)
    var titles: [String: String] = [:]
    for item in accessibleItems {
      if case .book(let book) = item, book.user == userID {
        titles[book.id] = book.title
      }
    }
    var seen: Set<LocalRecordKey> = []
    var candidatesByMode: [RandomizerMode: [Self]] = [:]
    for item in accessibleItems {
      guard item.belongs(to: item.section, userID: userID, bookTitles: titles),
        seen.insert(item.localRecordKey).inserted else { continue }
      let mode: RandomizerMode
      switch item {
      case .diamond: mode = .diamond
      case .book: mode = .book
      case .page: mode = .page
      }
      let bookTitle: String?
      if case .page(let page) = item { bookTitle = titles[page.book] }
      else { bookTitle = nil }
      candidatesByMode[mode, default: []].append(
        RandomizerCandidate(item: item, bookTitle: bookTitle))
    }
    return candidatesByMode.mapValues { candidates in
      candidates.sorted { lhs, rhs in
        if case .book(let left) = lhs.item, case .book(let right) = rhs.item {
          let leftActivity = left.lastActivityAt?.nonEmpty ?? ""
          let rightActivity = right.lastActivityAt?.nonEmpty ?? ""
          if leftActivity != rightActivity { return leftActivity > rightActivity }
        }
        if lhs.item.updated != rhs.item.updated { return lhs.item.updated > rhs.item.updated }
        return lhs.item.id < rhs.item.id
      }
    }
  }
}

@MainActor
@Observable
final class LibraryRandomizer {
  let library: LibrarySession
  private(set) var selection: RandomizerSelection?
  private(set) var isSelecting = false
  private(set) var wheelSpin: RandomizerWheelSpin?
  private(set) var wheelRotation: Double = 0

  init(library: LibrarySession) {
    self.library = library
  }

  @discardableResult
  func beginSelection(
    mode: RandomizerMode, statuses: Set<String>? = nil,
    selectedIDs: Set<LocalRecordKey>? = nil, verticals: VerticalPreferences,
    eligibility: [RandomizerMode: Set<String>]? = nil
  ) -> UUID? {
    var generator = SystemRandomNumberGenerator()
    return beginSelection(mode: mode, statuses: statuses, selectedIDs: selectedIDs,
      verticals: verticals, eligibility: eligibility, using: &generator)
  }

  @discardableResult
  func beginSelection(
    mode: RandomizerMode, statuses: Set<String>? = nil,
    selectedIDs: Set<LocalRecordKey>? = nil, verticals: VerticalPreferences,
    eligibility: [RandomizerMode: Set<String>]? = nil, using generator: inout some RandomNumberGenerator
  ) -> UUID? {
    guard library.isActive, !isSelecting, !Task.isCancelled else { return nil }
    let statuses = (statuses ?? mode.defaultStatuses).intersection(mode.eligibleStatuses)
    let candidates = library.randomizerCandidates(mode: mode, statuses: statuses,
      selectedIDs: selectedIDs, verticals: verticals)
    guard let winner = candidates.randomElement(using: &generator),
      let winnerIndex = candidates.firstIndex(where: { $0.id == winner.id }),
      let endRotation = RandomizerWheelGeometry.targetRotation(from: wheelRotation,
        winnerIndex: winnerIndex, count: candidates.count) else {
      reset()
      return nil
    }
    let selection = RandomizerSelection(id: UUID(), scope: library.scope, mode: mode,
      statuses: statuses, eligibility: RandomizerEligibility(mode: mode, statuses: statuses, configured: eligibility),
      candidates: candidates, winner: winner)
    self.selection = selection
    wheelSpin = RandomizerWheelSpin(selectionID: selection.id, startRotation: wheelRotation,
      endRotation: endRotation, winnerIndex: winnerIndex, count: candidates.count)
    wheelRotation = endRotation
    isSelecting = true
    return selection.id
  }

  @discardableResult
  func finishSelection(id: UUID) -> RandomizerSelection? {
    guard isSelecting, let selection, selection.id == id,
      library.isActive, !Task.isCancelled else { return nil }
    isSelecting = false
    return selection
  }

  func pickPageFromBook(verticals: VerticalPreferences) -> RandomizerSelection? {
    guard !isSelecting, let selection, selection.mode == .book,
      selection.scope == library.scope else { return nil }
    let candidates = library.randomizerPageCandidates(bookID: selection.winner.item.recordID, verticals: verticals)
    guard let winner = candidates.randomElement() else { return nil }
    let statuses = Set(RandomizerMode.page.eligibleStatuses)
    return RandomizerSelection(id: UUID(), scope: library.scope, mode: .page,
      statuses: statuses, eligibility: RandomizerEligibility(mode: .page, statuses: statuses,
        configured: selection.eligibility.included), candidates: candidates, winner: winner)
  }

  func reset() {
    selection = nil
    isSelecting = false
    wheelSpin = nil
    wheelRotation = 0
  }

  func currentWinner(verticals: VerticalPreferences) -> LibraryItem? {
    guard !isSelecting, library.isActive, let selection, selection.scope == library.scope else { return nil }
    return library.randomizerTarget(id: selection.winner.id,
      mode: selection.mode, verticals: verticals)
  }
}
