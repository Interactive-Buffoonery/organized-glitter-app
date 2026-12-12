import PhotosUI
import SwiftUI

/// Previous covers and extra photos for a kit. The parent shows this only when the
/// backend reports an album.
struct CoverAlbumSection: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme

  let projectID: String
  let library: LibrarySession
  @Binding var album: [String]?
  var managingSpace = false

  @State private var selectedItem: PhotosPickerItem?
  @State private var deletingPhoto: DetailPhoto.ID?
  @State private var isSaving = false
  @State private var errorMessage: String?
  @State private var showsFullAlert = false

  private var count: Int { album?.count ?? 0 }
  private var isFull: Bool { count >= CoverAlbumCommand.albumLimit }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text("Album")
          .font(.karla(.title3).weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        Text("\(count) of \(CoverAlbumCommand.albumLimit) photos")
          .font(.karla(.subheadline).monospacedDigit())
          .foregroundStyle(theme.pageSecondaryForeground)
          .accessibilityIdentifier("album.capacity")
      }
      .foregroundStyle(theme.foreground)
      if managingSpace {
        ForEach(photos) { photo in
          HStack(spacing: 12) {
            DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: 240)
              .frame(width: 74, height: 74)
              .photoViewerSource(photo.id, accessibilityLabel: "Open \(photo.accessibilityLabel)")
            Text(photo.accessibilityLabel)
              .font(.karla(.body))
            Spacer(minLength: 0)
            Button("Delete", systemImage: "trash", role: .destructive) { deletingPhoto = photo.id }
              .labelStyle(.iconOnly)
              .frame(minWidth: 44, minHeight: 44)
              .accessibilityLabel("Delete \(photo.accessibilityLabel)")
              .disabled(!isEnabled)
          }
        }
      } else if !photos.isEmpty {
        DetailPhotoGallery(photos: photos, actions: actions(delete: { deletingPhoto = $0 }))
      }
      if isFull {
        Label(CoverAlbumError.full.message, systemImage: "exclamationmark.circle")
          .font(.karla(.subheadline).weight(.medium))
          .foregroundStyle(theme.foreground)
          .fixedSize(horizontal: false, vertical: true)
      } else if !managingSpace {
        PhotosPicker(selection: $selectedItem, matching: .images) {
          Label("Add photo to album", systemImage: "plus")
            .frame(minHeight: 44)
            .foregroundStyle(theme.primary)
        }
        .disabled(!isEnabled)
      }
      if isSaving { ProgressView() }
      if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
    }
    .photoViewer(
      photos, library: library, surface: .projectCover,
      actions: managingSpace ? nil : actions(delete: { run(.deletePhoto($0), done: "Photo deleted") }))
    .photoDeleteConfirmation($deletingPhoto, isEnabled: isEnabled) { name in
      run(.deletePhoto(name), done: "Photo deleted")
    }
    .interactiveDismissDisabled(isSaving)
    .alert("Album full", isPresented: $showsFullAlert) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(CoverAlbumError.full.message)
    }
    .task(id: selectedItem) {
      guard let item = selectedItem else { return }
      defer { selectedItem = nil }
      do {
        let photo = try await DetailPhotoProcessor.process(item: item)
        await apply(.addPhoto(photo), done: "Photo added to album")
      } catch {
        errorMessage = DetailPhotoProcessingError.message(for: error)
      }
    }
  }

  private var photos: [DetailPhoto] {
    // Newest first, like the web viewer after the cover.
    (album ?? []).reversed().enumerated().compactMap { index, name in
      guard let url = protectedFiles?.url(collection: "projects", recordID: projectID, filename: name)
      else { return nil }
      return DetailPhoto(
        id: name, url: url, fullSizeURL: url, accessibilityLabel: "Album photo \(index + 1) of \(count)")
    }
  }

  private var isEnabled: Bool { connectionAvailable && !isSaving }

  private func actions(delete: @escaping @MainActor (DetailPhoto.ID) -> Void) -> DetailPhotoActions {
    DetailPhotoActions(
      mainID: nil, isEnabled: isEnabled,
      setMain: { run(.setCover($0), done: "Cover updated. The previous cover is in the album.") },
      delete: delete, setMainTitle: "Set as cover")
  }

  private func run(_ command: CoverAlbumCommand, done: String) {
    Task { await apply(command, done: done) }
  }

  private func reload() async {
    if let state = try? await library.coverAlbum(projectID: projectID) { album = state.album }
  }

  private func apply(_ command: CoverAlbumCommand, done: String) async {
    guard !isSaving else { return }
    isSaving = true
    errorMessage = nil
    defer { isSaving = false }
    do {
      album = try await library.updateCoverAlbum(projectID: projectID, command).album
      AccessibilityNotification.Announcement(done).post()
    } catch CoverAlbumError.full {
      showsFullAlert = true
      await reload()
    } catch APIError.conflict {
      await reload()
      errorMessage = "The album changed. Check the photos and try again."
    } catch APIError.cancelled {
      return
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.userMessage(
        permission: "Your account does not have permission to change this album.",
        offline: APIError.needsConnection("Changing the album"),
        fallback: "The album could not be updated. Try again.")
    }
  }
}
