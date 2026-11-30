import PhotosUI
import SwiftUI

struct AccountAvatarView: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme
  let appModel: AppModel
  let library: LibrarySession
  let preferences: AccountPreferencesModel

  @State private var item: PhotosPickerItem?
  @State private var photo: ProcessedDetailPhoto?
  @State private var preview: UIImage?
  @State private var isPreparing = false
  @State private var errorMessage: String?

  private var hasAvatar: Bool { preferences.user.avatar?.nonEmpty != nil }
  private var canSave: Bool {
    connectionAvailable && !preferences.isBusy && !isPreparing && !appModel.isSigningOut
  }

  var body: some View {
    Form {
      Section {
        avatar
          .task(id: item) { await preparePhoto() }
        PhotosPicker(selection: $item, matching: .images) {
          Label("Choose photo", systemImage: "photo")
        }
        .disabled(!connectionAvailable || preferences.isSaving || isPreparing)

        if photo != nil {
          Button("Save photo") { Task { await savePhoto() } }
            .disabled(!canSave)
          Button("Discard selection") { clearSelection() }
            .disabled(preferences.isSaving || isPreparing)
        } else if hasAvatar {
          Button("Reset to initials", role: .destructive) { Task { await savePhoto() } }
            .disabled(!canSave)
        }

        if isPreparing { ProgressView("Preparing photo") }
        if preferences.isSaving { ProgressView("Saving profile photo") }
        if !connectionAvailable { NeedsConnectionHint() }
        if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
      }
      .listRowBackground(theme.card)
    }
    .themedScrollBackground()
    .navigationTitle("Profile Photo")
  }

  private var avatar: some View {
    Color.clear
      .frame(width: 96, height: 96)
      .overlay {
        if let preview {
          Image(uiImage: preview).resizable().scaledToFill()
        } else {
          RemoteArtwork(url: avatarURL, maxPixelDimension: 288) { phase in
            if case .success(let image) = phase {
              image.resizable().scaledToFill()
            } else {
              Circle().fill(theme.card)
                .overlay {
                  Text(initials)
                    .font(.karla(.largeTitle).weight(.semibold))
                    .foregroundStyle(theme.foreground)
                }
            }
          }
        }
      }
      .clipShape(Circle())
      .frame(maxWidth: .infinity)
      .accessibilityLabel(photo == nil ? "Current profile photo" : "Selected profile photo")
  }

  private var initials: String {
    let user = preferences.user
    let words = (user.username?.nonEmpty ?? user.name ?? "").split(whereSeparator: { $0.isWhitespace })
    if let first = words.first?.first {
      let last = words.count > 1 ? words.last?.first : nil
      return (String(first) + (last.map { String($0) } ?? "")).uppercased()
    }
    let localPart = (user.email ?? "").prefix { $0 != "@" }
    return localPart.isEmpty ? "U" : localPart.prefix(2).uppercased()
  }

  private var avatarURL: URL? {
    guard let filename = preferences.user.avatar?.nonEmpty else { return nil }
    return protectedFiles?.url(collection: "users", recordID: library.userID, filename: filename)
  }

  private func preparePhoto() async {
    guard let item else { return }
    isPreparing = true
    errorMessage = nil
    defer {
      if self.item == item {
        self.item = nil
        isPreparing = false
      }
    }
    do {
      let processed = try await DetailPhotoProcessor.process(item: item)
      try Task.checkCancellation()
      guard let image = UIImage(data: processed.data) else {
        throw DetailPhotoProcessingError.unsupportedImage
      }
      photo = processed
      preview = image
    } catch {
      guard !Task.isCancelled else { return }
      errorMessage = DetailPhotoProcessingError.message(for: error)
    }
  }

  private func savePhoto() async {
    guard canSave, photo != nil || hasAvatar else { return }
    errorMessage = nil
    if await preferences.updateAvatar(photo, appModel: appModel, library: library) {
      clearSelection()
      AccessibilityNotification.Announcement("Profile photo updated").post()
    } else {
      errorMessage = preferences.errorMessage
    }
  }

  private func clearSelection() {
    photo = nil
    preview = nil
    errorMessage = nil
  }
}
