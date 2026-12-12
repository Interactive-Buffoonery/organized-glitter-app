import SwiftUI

struct BookChangeReviewSheet: View {
  let library: LibrarySession
  let bookID: String
  let original: ColoringBookDraft
  let draft: ColoringBookDraft
  let coverChange: CoverChange
  let onResume: (BookVersion, ColoringBookDraft) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.dynamicTypeSize) private var typeSize

  @State private var latest: BookVersion?
  @State private var errorMessage: String?
  @State private var changedAgain = false
  @State private var loading = false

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
          Button("Back") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          if loading {
            ProgressView()
          } else if latest != nil && errorMessage == nil {
            Button("Keep editing") { Task { await load(confirming: true) } }
              .accessibilityIdentifier("bookReview.keepEditing")
          }
        }
      }
      .interactiveDismissDisabled(loading)
      .task { await load() }
    }
  }

  private func review(_ book: ColoringBookRecord) -> BookDraftReview {
    BookDraftReview(original: original, draft: draft, latest: book, accountItems: library.items)
  }

  @ViewBuilder
  private func comparison(_ book: ColoringBookRecord) -> some View {
    let rows = review(book).differences
    Section {
      VStack(alignment: .leading, spacing: 6) {
        Text(changedAgain ? "This book changed again." : "This book changed on another device.")
          .font(.karla(.headline))
        Text(rows.isEmpty && coverChange == .unchanged
          ? "Your edits already match the saved book."
          : "Keep editing to bring your changes into the latest version. You can review them before saving.")
          .font(.karla(.subheadline))
          .foregroundStyle(theme.mutedForeground)
      }
    }
    if coverChange != .unchanged {
      Section("Cover") {
        columns {
          VStack(alignment: .leading, spacing: 6) {
            caption("Latest saved")
            if let filename = book.coverImage?.nonEmpty {
              let url = protectedFiles?.url(collection: "coloring_books", recordID: book.id, filename: filename)
              RemoteArtwork(url: url, maxPixelDimension: 360) { phase in
                switch phase {
                case .success(let image):
                  image.resizable().scaledToFit().frame(maxHeight: 148)
                    .accessibilityLabel("Saved cover")
                case .empty where url != nil: ProgressView()
                default: Text("Preview unavailable")
                }
              }
            } else { Text("No cover") }
          }
          VStack(alignment: .leading, spacing: 6) {
            caption("Your draft")
            if case .replace(let photo) = coverChange, let image = UIImage(data: photo.data) {
              Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 148)
                .accessibilityLabel("New cover")
            } else { Text("No cover") }
          }
        }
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
