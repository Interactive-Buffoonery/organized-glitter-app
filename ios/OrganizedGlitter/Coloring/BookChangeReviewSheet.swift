import SwiftUI

struct BookChangeReviewSheet: View {
  let library: LibrarySession
  let bookID: String
  var publisher: NamedRelationRecord? = nil
  var illustrator: NamedRelationRecord? = nil
  let original: ColoringBookDraft
  let draft: ColoringBookDraft
  let coverChange: CoverChange
  let onResume: (BookVersion, ColoringBookDraft) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize

  @State private var latest: BookVersion?
  @State private var errorMessage: String?
  @State private var changedAgain = false
  @State private var loading = false
  @State private var confirmation: Task<Void, Never>?

  var body: some View {
    NavigationStack {
      List {
        Group {
          if let errorMessage {
            Section {
              AccessibleErrorLabel(message: errorMessage)
              Button("Try Again") { Task { await load() } }
            }
          } else if let latest {
            comparison(latest.book)
          } else {
            ProgressView("Checking the saved book…")
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .navigationTitle("Review changes")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Back") {
            confirmation?.cancel()
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          if loading {
            ProgressView()
          } else if latest != nil && errorMessage == nil {
            Button("Keep editing") {
              confirmation = Task { await load(confirming: true) }
            }
            .accessibilityIdentifier("bookReview.keepEditing")
          }
        }
      }
      .interactiveDismissDisabled(loading)
      .task { await load() }
      .onDisappear { confirmation?.cancel() }
    }
  }

  private func review(_ book: ColoringBookRecord) -> BookDraftReview {
    BookDraftReview(
      original: original, draft: draft, latest: book, accountItems: library.items,
      publisher: publisher, illustrator: illustrator)
  }

  @ViewBuilder
  private func comparison(_ book: ColoringBookRecord) -> some View {
    let rows = review(book).differences
    Section {
      VStack(alignment: .leading, spacing: 14) {
        Text(changedAgain ? "This book changed again." : "This book was updated while you were editing.")
          .font(.karla(.headline))
        Text(rows.isEmpty && coverChange == .unchanged
          ? "Your edits already match the saved book."
          : "Your edits are still here. Tap Keep editing to review them alongside your latest changes before you save.")
          .font(.karla(.subheadline))
          .foregroundStyle(theme.mutedForeground)
      }
    }
    if let coverProposal {
      Section("Cover") {
        CoverComparison(
          collection: "coloring_books", recordID: book.id,
          filename: book.coverImage, proposal: coverProposal)
      }
    }
    ForEach(rows, id: \.label) { row in
      Section(row.label) {
        columns {
          value(row.saved, label: "Latest saved")
          value(row.proposed, label: "Your draft")
        }
      }
    }
  }

  private var coverProposal: CoverComparison.Proposal? {
    switch coverChange {
    case .unchanged: nil
    case .remove: .remove
    case .replace(let photo): .photo(photo)
    }
  }

  private func columns(@ViewBuilder content: () -> some View) -> some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
      : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
    return layout {
      content()
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private func caption(_ label: String) -> some View {
    Text(label).font(.karla(.caption)).foregroundStyle(theme.mutedForeground)
  }

  private func value(_ text: String, label: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      caption(label)
      Text(text).font(.karla(.body))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func load(confirming: Bool = false) async {
    guard !loading else { return }
    loading = true
    errorMessage = nil
    defer { loading = false }
    do {
      let current = try await library.bookForReview(id: bookID)
      try Task.checkCancellation()
      if confirming, let latest, current.revision == latest.revision, current.book == latest.book {
        onResume(current, review(current.book).proposal)
        dismiss()
      } else {
        changedAgain = confirming
        latest = current
      }
    } catch APIError.cancelled {
    } catch is CancellationError {
    } catch {
      latest = nil
      errorMessage = "Couldn’t check the latest version. Your draft is still here."
    }
  }
}
