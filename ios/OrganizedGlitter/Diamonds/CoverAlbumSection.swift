import PhotosUI
import SwiftUI

struct CoverAlbumLink: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme
  let projectID: String
  let model: LibraryItemDetailModel
  let onCollectionChanged: @MainActor @Sendable () async -> Void
  private var library: LibrarySession { model.library }

  @State private var album: [String]?
  @State private var showingAlbum = false

  var body: some View {
    Group {
      if !model.albumUnavailable {
        Button {
          showingAlbum = true
        } label: {
          Label {
            Text(title)
              .fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: isFull ? "exclamationmark.circle" : "photo.stack")
          }
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
          .frame(minHeight: 44)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(model.isMutating)
        .accessibilityIdentifier("album.open")
      }
    }
    .task(id: connectionAvailable ? library.generation : nil) {
      guard connectionAvailable, !showingAlbum else { return }
      do {
        let state = try await library.coverAlbum(projectID: projectID)
        try Task.checkCancellation()
        guard !showingAlbum else { return }
        album = state.album
        model.albumUnavailable = state.album == nil
      } catch {
        // Opening the sheet retries a failed preload and offers recovery.
      }
    }
    .onChange(of: model.unresolvedCoverWrite) {
      if model.unresolvedCoverWrite { showingAlbum = false }
    }
    .sheet(isPresented: $showingAlbum) {
      CoverAlbumSheet(projectID: projectID, library: library, album: $album,
        detail: model, onCollectionChanged: onCollectionChanged)
    }
  }

  private var isFull: Bool { (album?.count ?? 0) >= CoverAlbumCommand.albumLimit }

  private var title: String {
    guard let count = album?.count else { return "Album" }
    if isFull { return "Album full · \(count) of \(CoverAlbumCommand.albumLimit) photos" }
    return count == 0 ? "Add to album" : "Album · \(count) \(count == 1 ? "photo" : "photos")"
  }
}

struct CoverAlbumSheet: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  let projectID: String
  let library: LibrarySession
  @Binding var album: [String]?
  var managingSpace = false
  var detail: LibraryItemDetailModel?
  var onCollectionChanged: (@MainActor @Sendable () async -> Void)?

  @State private var request = 0
  @State private var isSaving = false
  @State private var isPreparing = false
  @State private var loadError: String?
  @State private var reviewMessage: String?
  @State private var isLoading = true
  @State private var editing = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if !connectionAvailable {
            NeedsConnectionHint()
          } else if isLoading {
            ProgressView("Loading album…")
          } else if let loadError {
            AccessibleErrorLabel(message: loadError)
            Button("Try again") { request += 1 }
              .buttonStyle(.bordered)
          } else if album != nil {
            CoverAlbumSection(
              projectID: projectID, library: library, album: $album,
              managingSpace: managingSpace || editing, isSaving: $isSaving, isPreparing: $isPreparing,
              reviewMessage: $reviewMessage, reviewingCover: detail?.unresolvedCoverWrite == true,
              reload: { request += 1 })
            if let detail, !managingSpace, !editing {
              ProgressPhotoPicker(model: detail, enabled: !isSaving && !isPreparing) {
                request += 1
                await onCollectionChanged?()
              }
            }
          } else {
            Text("Albums aren’t available for this project yet.")
          }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .padding(20)
        .frame(maxWidth: .infinity)
      }
      .background { theme.themedBackground.ignoresSafeArea() }
      .navigationTitle(managingSpace ? "Manage photos" : "Kit album")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !managingSpace, connectionAvailable, !isLoading, loadError == nil, album?.isEmpty == false,
          detail?.unresolvedCoverWrite != true {
          ToolbarItem(placement: .topBarLeading) {
            Button(editing ? "View grid" : "Manage") { editing.toggle() }
              .disabled(isSaving || isPreparing)
              .accessibilityIdentifier("album.manage")
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.disabled(isSaving || isPreparing)
        }
      }
      .onChange(of: album?.isEmpty) {
        if album?.isEmpty == true { editing = false }
      }
      .task(id: connectionAvailable ? request : nil) {
        guard connectionAvailable else { return }
        isLoading = true
        defer { isLoading = false }
        do {
          let state = try await library.coverAlbum(projectID: projectID)
          try Task.checkCancellation()
          album = state.album
          detail?.albumUnavailable = state.album == nil
          loadError = nil
        } catch {
          guard !Task.isCancelled else { return }
          loadError = "Couldn’t load your album. Check your connection and try again."
        }
      }
    }
    .interactiveDismissDisabled(isSaving || isPreparing)
  }
}

private struct CoverAlbumSection: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme

  let projectID: String
  let library: LibrarySession
  @Binding var album: [String]?
  let managingSpace: Bool
  @Binding var isSaving: Bool
  @Binding var isPreparing: Bool
  @Binding var reviewMessage: String?
  let reviewingCover: Bool
  let reload: () -> Void

  @State private var selectedItem: PhotosPickerItem?
  @State private var deletingPhoto: DetailPhoto.ID?
  @State private var errorMessage: String?
  @State private var showsFullAlert = false

  private var count: Int { album?.count ?? 0 }
  private var isFull: Bool { count >= CoverAlbumCommand.albumLimit }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("\(count) of \(CoverAlbumCommand.albumLimit) photos")
        .font(.karla(.title3).weight(.semibold).monospacedDigit())
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("album.capacity")
      if isFull {
        Label(CoverAlbumError.full.message, systemImage: "exclamationmark.circle")
          .font(.karla(.subheadline).weight(.medium))
          .foregroundStyle(theme.foreground)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("album.full")
      } else if !managingSpace, !reviewingCover {
        PhotosPicker(selection: $selectedItem, matching: .images) {
          Label("Add photo to album", systemImage: "plus")
            .frame(minHeight: 44)
        }
        .foregroundStyle(theme.pageAction)
        .accessibilityIdentifier("album.add")
        .disabled(!isEnabled)
      }
      if isPreparing || isSaving { ProgressView() }
      if let message = errorMessage ?? reviewMessage { AccessibleErrorLabel(message: message) }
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
        DetailPhotoContactSheet(photos: photos, actions: actions(delete: { deletingPhoto = $0 }))
      }
    }
    .photoViewer(
      photos, library: library, surface: .projectCover,
      actions: managingSpace ? nil : actions(delete: { run(.deletePhoto($0), done: "Photo deleted") }))
    .photoDeleteConfirmation($deletingPhoto, isEnabled: isEnabled) { name in
      run(.deletePhoto(name), done: "Photo deleted")
    }
    .alert("Album full", isPresented: $showsFullAlert) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(CoverAlbumError.full.message)
    }
    .task(id: selectedItem) {
      guard let item = selectedItem else { return }
      isPreparing = true
      defer { selectedItem = nil; isPreparing = false }
      do {
        let photo = try await DetailPhotoProcessor.process(item: item)
        try Task.checkCancellation()
        await apply(.addPhoto(photo), done: "Photo added to album")
      } catch {
        guard !Task.isCancelled else { return }
        errorMessage = DetailPhotoProcessingError.message(for: error)
      }
    }
  }

  private var photos: [DetailPhoto] {
    // Newest first, like the web viewer after the cover.
    (album ?? []).reversed().enumerated().compactMap { index, name in
      guard let thumbnail = protectedFiles?.url(
        collection: "projects", recordID: projectID, filename: name, thumb: ArtworkThumb.album),
        let original = protectedFiles?.url(collection: "projects", recordID: projectID, filename: name)
      else { return nil }
      return DetailPhoto(
        id: name, url: thumbnail, fullSizeURL: original, accessibilityLabel: "Album photo \(index + 1) of \(count)")
    }
  }

  private var isEnabled: Bool { connectionAvailable && !isSaving && !isPreparing && !reviewingCover }

  private func actions(delete: @escaping @MainActor (DetailPhoto.ID) -> Void) -> DetailPhotoActions {
    DetailPhotoActions(
      mainID: nil, isEnabled: isEnabled,
      setMain: { run(.setCover($0), done: "Cover updated.") },
      delete: delete, setMainTitle: "Set as cover")
  }

  private func run(_ command: CoverAlbumCommand, done: String) {
    Task { await apply(command, done: done) }
  }

  private func apply(_ command: CoverAlbumCommand, done: String) async {
    guard !isSaving else { return }
    isSaving = true
    errorMessage = nil
    reviewMessage = nil
    defer { isSaving = false }
    do {
      album = try await library.updateCoverAlbum(projectID: projectID, command).album
      AccessibilityNotification.Announcement(done).post()
    } catch CoverAlbumError.full {
      showsFullAlert = true
      if let state = try? await library.coverAlbum(projectID: projectID) { album = state.album }
    } catch APIError.conflict {
      reviewMessage = "The album changed. Check the photos and try again."
      reload()
    } catch APIError.cancelled {
      return
    } catch is CancellationError {
      return
    } catch let error as APIError where error.leavesWriteUncertain {
      reviewMessage = "We couldn’t confirm the change. Check the photos before trying again."
      try? await library.refresh()
      reload()
    } catch {
      errorMessage = error.userMessage(
        permission: "Your account does not have permission to change this album.",
        offline: APIError.needsConnection("Changing the album"),
        fallback: "The album could not be updated. Try again.")
    }
  }
}
