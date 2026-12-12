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

  @State private var selectedItem: PhotosPickerItem?
  @State private var deletingPhoto: DetailPhoto.ID?
  @State private var isSaving = false
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Album")
        .font(.karla(.title3).weight(.semibold))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
      if photos.isEmpty {
        Text("Past covers are saved here.")
          .foregroundStyle(theme.pageSecondaryForeground)
      } else {
        DetailPhotoGallery(photos: photos, actions: actions(delete: { deletingPhoto = $0 }))
      }
      PhotosPicker(selection: $selectedItem, matching: .images) {
        Label("Add photo to album", systemImage: "plus")
          .frame(minHeight: 44)
          .foregroundStyle(theme.primary)
      }
      .disabled(!isEnabled)
      if isSaving { ProgressView() }
      if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
    }
    .photoViewer(
      photos, library: library, surface: .projectCover,
      actions: actions(delete: { run(.deletePhoto($0), done: "Photo deleted") }))
    .photoDeleteConfirmation($deletingPhoto, isEnabled: isEnabled) { name in
      run(.deletePhoto(name), done: "Photo deleted")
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
    (album ?? []).reversed().compactMap { name in
      guard let url = protectedFiles?.url(collection: "projects", recordID: projectID, filename: name)
      else { return nil }
      return DetailPhoto(
        id: name, url: url, fullSizeURL: url, accessibilityLabel: "Previous cover",
        caption: "Previous cover")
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

  private func apply(_ command: CoverAlbumCommand, done: String) async {
    guard !isSaving else { return }
    isSaving = true
    errorMessage = nil
    defer { isSaving = false }
    do {
      album = try await library.updateCoverAlbum(projectID: projectID, command).album
      AccessibilityNotification.Announcement(done).post()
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
