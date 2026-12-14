import SwiftUI

struct JournalSelection: Identifiable {
  let id: String
}

struct JournalSource: Identifiable {
  let source: NotesSourceID
  let item: LibraryItem
  var id: NotesSourceID { source }
}

struct JournalNote: View {
  @Environment(\.theme) private var theme
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let entry: NotesFeedEntry
  var openItem: (() -> Void)?
  var maxPhotoHeight: CGFloat?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Group {
        if let openItem {
          Button(action: openItem) { source }
        } else {
          NavigationLink(value: entry.target) { source }
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Open \(entry.contextTitle)")
      .accessibilityValue(date)
      .accessibilityIdentifier("notes.entry.\(entry.note.recordID)")

      if entry.hidesPhoto {
        Label("Photo hidden until you reveal this page", systemImage: "eye.slash")
          .font(.karla(.subheadline))
          .foregroundStyle(theme.mutedForeground)
      }
      ProgressNoteEntry(
        note: entry.note,
        photoURL: entry.hidesPhoto ? nil : protectedFiles?.photoURL(for: entry.note, thumb: ArtworkThumb.journal),
        embeddedInJournal: true,
        maxPhotoHeight: maxPhotoHeight)
    }
    .padding(14)
    .background(theme.card, in: .rect(cornerRadius: 16))
  }

  private var source: some View {
    HStack(spacing: 12) {
      if !dynamicTypeSize.isAccessibilitySize, let artwork = entry.sourceArtwork {
        CoverArtwork(
          item: artwork,
          url: protectedFiles?.artworkURL(for: artwork, thumb: ArtworkThumb.gallery),
          maxPixelDimension: 180)
          .frame(width: 40, height: 50)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(entry.contextTitle)
          .font(.karla(.headline))
          .foregroundStyle(theme.cardForeground)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        Text(date)
          .font(.karla(.subheadline))
          .foregroundStyle(theme.mutedForeground)
      }
      Spacer(minLength: 0)
      Image(systemName: "chevron.right")
        .font(.karla(.caption).weight(.semibold))
        .foregroundStyle(theme.pageAction)
    }
    .frame(minHeight: 44)
    .contentShape(.rect)
  }

  private var date: String {
    DetailDateOnly.formatted(entry.note.date) ?? String(entry.note.date.prefix(10))
  }
}

struct JournalNoteSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme

  let entry: NotesFeedEntry
  let photo: DetailPhoto?
  let library: LibrarySession
  let openItem: () -> Void

  var body: some View {
    NavigationStack {
      GeometryReader { space in
        ScrollView {
          JournalNote(entry: entry, openItem: openItem, maxPhotoHeight: max(180, space.size.height * 0.55))
            .frame(maxWidth: 610)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
      }
      .background { theme.themedBackground.ignoresSafeArea() }
      .photoViewer([photo].compactMap { $0 }, library: library, surface: .notesFeed)
      .navigationTitle("Progress note")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("notes.reader.done")
        }
      }
    }
    .presentationDragIndicator(.visible)
  }
}
