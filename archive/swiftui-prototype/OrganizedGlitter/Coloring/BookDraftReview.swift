import SwiftUI

/// Start from the server copy and carry over only the fields the person edited.
struct BookDraftReview {
  struct Difference {
    let label: String
    let saved: String
    let proposed: String
  }

  let proposal: ColoringBookDraft
  let differences: [Difference]

  init(
    original: ColoringBookDraft, draft: ColoringBookDraft,
    latest: ColoringBookRecord, accountItems: [LibraryItem],
    publisher: NamedRelationRecord? = nil, illustrator: NamedRelationRecord? = nil
  ) {
    let saved = ColoringBookDraft(book: latest)
    var result = saved
    var rows: [Difference] = []
    let display = ConflictValueDisplay(item: .book(latest), accountItems: accountItems, userID: latest.user)

    func carry<Value: Equatable>(
      _ key: WritableKeyPath<ColoringBookDraft, Value>, _ label: String, render: (Value) -> String
    ) {
      let value = draft[keyPath: key]
      guard value != original[keyPath: key] else { return }
      result[keyPath: key] = value
      guard value != saved[keyPath: key] else { return }
      let current = render(saved[keyPath: key]).nonEmpty ?? "Not set"
      let proposed = render(value).nonEmpty ?? "Not set"
      rows.append(Difference(
        label: label, saved: current,
        proposed: proposed == current ? "\(proposed) (different entry)" : proposed))
    }

    func date(_ date: Date?) -> String {
      date.map { DetailDateOnly.formatted($0, timeZone: .gmt) } ?? ""
    }

    carry(\.title, "Title") { $0 }
    carry(\.totalPages, "Pages") { $0.formatted() }
    carry(\.series, "Series") { $0 }
    carry(\.status, "Status") { display.text(.string($0), field: "status") }
    carry(\.isMystery, "Mystery book") { $0 ? "Yes" : "No" }
    carry(\.publisher, "Publisher") { id in
      if let publisher, publisher.id == id { return publisher.name }
      return display.text(.string(id), field: "publisher")
    }
    carry(\.illustrator, "Illustrator") { id in
      if let illustrator, illustrator.id == id { return illustrator.name }
      return display.text(.string(id), field: "illustrator")
    }
    carry(\.isbn, "ISBN") { $0 }
    carry(\.bookFormat, "Format") { $0 == "pdf" ? "PDF" : $0.replacingOccurrences(of: "_", with: " ").capitalized }
    carry(\.edition, "Edition") { $0 }
    carry(\.publicationYear, "Year") { $0.map(String.init) ?? "" }
    carry(\.language, "Language") { $0.capitalized }
    carry(\.theme, "Theme") { $0 }
    carry(\.sourceURL, "Source link") { $0 }
    carry(\.datePurchased, "Purchased", render: date)
    carry(\.dateReceived, "Received", render: date)
    carry(\.dateStarted, "Started", render: date)
    carry(\.dateCompleted, "Completed", render: date)
    carry(\.notes, "Notes") { $0 }

    result.tags.subtract(original.tags.subtracting(draft.tags))
    result.tags.formUnion(draft.tags.subtracting(original.tags))
    if result.tags != saved.tags {
      var names: [String: String] = [:]
      for case .book(let book) in accountItems + [.book(latest)] where book.user == latest.user {
        for tag in book.tags { names[tag.id] = tag.name }
      }
      func tagNames(_ tags: Set<String>) -> String {
        guard !tags.isEmpty else { return "None" }
        return tags.map { names[$0] ?? "New tag" }.sorted().formatted()
      }
      rows.append(Difference(label: "Tags", saved: tagNames(saved.tags), proposed: tagNames(result.tags)))
    }

    proposal = result
    differences = rows
  }
}
