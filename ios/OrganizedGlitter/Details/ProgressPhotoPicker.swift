import SwiftUI

/// Preview exactly the note and current artwork that the server will check.
struct ProgressPhotoPicker: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.theme) private var theme

  let model: LibraryItemDetailModel
  let enabled: Bool
  let didSave: @MainActor () async -> Void
  @State private var isPresented = false
  @State private var isSaving = false
  @State private var choice: ProgressPhotoSelection?
  @State private var errorMessage: String?

  private var canSave: Bool {
    enabled && connectionAvailable && !isSaving && !model.isMutating
      && model.unresolvedWriteState == nil && !formDrawer.isPresenting
  }

  var body: some View {
    let notes = model.progressPhotoNotes
    let tileSize: GridItem.Size = typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 144)
    Group {
      if protectedFiles != nil, !notes.isEmpty {
        Button {
          choice = nil
          errorMessage = nil
          isPresented = true
        } label: {
          Label("From progress notes (\(notes.count))", systemImage: "photo.on.rectangle")
            .font(.karla(.subheadline).weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.pageAction)
        .disabled(!canSave)
        .accessibilityIdentifier("progressPhotos.open")
      }
    }
    .sheet(isPresented: $isPresented) {
      NavigationStack {
        ScrollView {
          LazyVGrid(columns: [GridItem(tileSize, spacing: 12, alignment: .topLeading)], spacing: 16) {
            ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
              if let selected = selection(for: note), let thumbnail = photo(for: note) {
                let caption = thumbnail.caption.map { FormattedNoteField.render($0.projectNoteSource) }
                let description = caption.map { String($0.characters) } ?? ""
                Button {
                  errorMessage = nil
                  choice = selected
                } label: {
                  VStack(alignment: .leading, spacing: 6) {
                    DetailPhotoTile(photo: thumbnail, contentMode: .fill, maxPixelDimension: 480)
                      .aspectRatio(1, contentMode: .fit)
                    Text(thumbnail.date ?? note.date)
                      .font(.karla(.subheadline).weight(.semibold))
                    if let caption {
                      Text(caption)
                        .font(.karla(.footnote))
                        .lineLimit(2)
                    }
                  }
                  .multilineTextAlignment(.leading)
                  .foregroundStyle(theme.foreground)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(thumbnail.accessibilityLabel)
                .accessibilityValue("\(index + 1) of \(notes.count). \(description)")
                .accessibilityIdentifier("progressPhotos.note.\(note.recordID)")
              }
            }
          }
          .padding(16)
        }
        .background { theme.themedBackground.ignoresSafeArea() }
        .navigationTitle("Progress photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { isPresented = false }
          }
        }
        .navigationDestination(item: $choice) { selected in
          ScrollView {
            if isSaving {
              ProgressView("Saving photo…").padding()
            } else if let note = notes.first(where: { $0.recordID == selected.payload.noteId }),
              selection(for: note) == selected, let original = photo(for: note) {
              preview(original, selected: selected)
            } else {
              ContentUnavailableView("Photos changed", systemImage: "photo",
                description: Text("Go back and choose the photo again."))
            }
          }
          .background { theme.themedBackground.ignoresSafeArea() }
          .navigationTitle("Preview")
          .navigationBarTitleDisplayMode(.inline)
          .navigationBarBackButtonHidden(isSaving)
        }
      }
      .interactiveDismissDisabled(isSaving)
    }
  }

  private func selection(for note: ProgressNoteItem) -> ProgressPhotoSelection? {
    ProgressPhotoSelection(item: model.item, note: note, userID: model.userID)
  }

  private func photo(for note: ProgressNoteItem) -> DetailPhoto? {
    guard let preview = protectedFiles?.photoURL(for: note, thumb: ArtworkThumb.gallery),
      let original = protectedFiles?.photoURL(for: note) else { return nil }
    let date = DetailDateOnly.formatted(note.date) ?? note.date
    return DetailPhoto(id: note.id, url: preview, fullSizeURL: original,
      accessibilityLabel: "Progress photo from \(date)", date: date, caption: note.content.nonEmpty)
  }

  private func preview(_ photo: DetailPhoto, selected: ProgressPhotoSelection) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      RemoteArtwork(url: photo.fullSizeURL, maxPixelDimension: 1_440) { phase in
        switch phase {
        case .success(let image):
          image.resizable().scaledToFit()
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical) { height, _ in
              // Leave room for the date, a short caption and the confirmation.
              min(440, max(180, height - 248))
            }
            .accessibilityLabel(photo.accessibilityLabel)
          if let date = photo.date {
            Text(date).font(.karla(.headline)).foregroundStyle(theme.foreground)
          }
          if let caption = photo.caption {
            Text(FormattedNoteField.render(caption.projectNoteSource))
              .font(.karla(.body))
              .foregroundStyle(theme.foreground)
          }
          Text(selected.explanation)
            .font(.karla(.subheadline))
            .foregroundStyle(theme.pageSecondaryForeground)
          if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
          Button {
            Task { await save(selected) }
          } label: {
            Text(selected.title)
              .font(.karla(.body).weight(.semibold))
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .tint(theme.primary)
          .foregroundStyle(theme.primaryForeground)
          .disabled(!canSave)
          .accessibilityIdentifier("progressPhotos.confirm")
        case .failure:
          AccessibleErrorLabel(message: "The photo couldn’t be loaded. Go back to try again.")
        default:
          ProgressView("Loading photo…").frame(maxWidth: .infinity)
        }
      }
    }
    .frame(maxWidth: 580, alignment: .leading)
    .padding(20)
    .frame(maxWidth: .infinity)
  }

  private func save(_ selected: ProgressPhotoSelection) async {
    guard canSave else { return }
    isSaving = true
    defer { isSaving = false }
    errorMessage = await model.useProgressPhoto(selected)
    guard errorMessage == nil else {
      if model.unresolvedWriteState != nil { isPresented = false }
      return
    }
    await didSave()
    isPresented = false
    AccessibilityNotification.Announcement(selected.kind == .kit ? "Cover updated" : "Main photo updated").post()
  }
}
