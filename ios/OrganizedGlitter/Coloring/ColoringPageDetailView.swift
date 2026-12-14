import PhotosUI
import SwiftUI
import UIKit

struct ColoringPageDetailView: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let page: ColoringPageRecord
  let model: LibraryItemDetailModel
  let onEdit: () -> Void
  @Binding var logEditor: LibraryItemDetailModel?
  @Binding var showingMediumPicker: Bool
  let fromBook: Bool
  let turnPage: (ColoringPageRecord) -> Void
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  @State private var colorKeys: ColorKeysModel
  @State private var colorReference: ColorReferenceModel
  @State private var showsColors = false
  @State private var mediumPicker: MediumPickerModel

  init(
    page: ColoringPageRecord, model: LibraryItemDetailModel, onEdit: @escaping () -> Void,
    logEditor: Binding<LibraryItemDetailModel?>,
    showingMediumPicker: Binding<Bool>,
    fromBook: Bool, turnPage: @escaping (ColoringPageRecord) -> Void,
    onCollectionChanged: @escaping @MainActor @Sendable () async -> Void
  ) {
    self.page = page
    self.model = model
    self.onEdit = onEdit
    _logEditor = logEditor
    _showingMediumPicker = showingMediumPicker
    self.fromBook = fromBook
    self.turnPage = turnPage
    self.onCollectionChanged = onCollectionChanged
    _colorKeys = State(initialValue: ColorKeysModel(library: model.library, pageID: page.id))
    _colorReference = State(initialValue: ColorReferenceModel(library: model.library, pageID: page.id))
    _mediumPicker = State(initialValue: MediumPickerModel(
      pageID: page.id, detail: model, onCollectionChanged: onCollectionChanged))
  }

  @State private var deletingPhoto: String?
  @State private var isTakingPhoto = false
  @State private var cameraImage: UIImage?
  @State private var selectedItem: PhotosPickerItem?
  @State private var originalPhoto: ProcessedDetailPhoto?
  @State private var pendingPhoto: ProcessedDetailPhoto?
  @State private var pendingPreview: UIImage?
  @State private var isPreparingPhoto = false
  @State private var photoErrorMessage: String?
  @State private var revealDraft = ""
  @State private var showingRevealAlert = false
  @State private var editingReveal = false
  @State private var confirmingHide = false
  @State private var revealErrorMessage: String?

  private var mystery: MysteryPagePresentation {
    MysteryPagePresentation(page: page, isMystery: model.library.isMysteryBook(page.book))
  }

  private var revealControlsDisabled: Bool {
    model.isMutating || model.unresolvedWriteState != nil || isPreparingPhoto || pendingPhoto != nil || hasMediumRecovery
  }

  private var hasMediumRecovery: Bool {
    model.library.mediumAttempts.contains { $0.pageID == page.id }
  }

  var body: some View {
    let toolsFollowPicker = showingMediumPicker || (mystery.isMystery && !mystery.isRevealed)
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          DetailHeader(model: model, photo: coverPhoto, surface: .coloringPageCover, artworkLabel: "Page artwork") {
            if mystery.isMystery {
              mysteryTitle
                .accessibilityAddTraits(.isHeader)
              if mystery.isRevealed, let date = page.revealedAt.flatMap({ DetailDateOnly.formatted($0) }) {
                Text("Revealed \(date)")
                  .font(.karla(.subheadline))
                  .foregroundStyle(theme.pageSecondaryForeground)
                  .fixedSize(horizontal: false, vertical: true)
                  .accessibilityIdentifier("detail.page.revealedDate")
              }
            } else {
              DetailInlineTitle(
                value: page.revealedSubject ?? "",
                placeholder: "Page \(page.pageNumber)",
                field: "revealed_subject",
                label: "Page subject",
                allowsEmpty: true,
                model: model,
                onCollectionChanged: onCollectionChanged)
                .disabled(hasMediumRecovery)
            }
            bookNavigation
            DetailShortcuts(hasArtwork: !page.photos.isEmpty) {
              DetailStatusMenu<PageStatus>(
                current: page.status, model: model, onCollectionChanged: onCollectionChanged)
                .disabled(hasMediumRecovery)
            } photos: {
              if !page.photos.isEmpty {
                Button {
                  proxy.scrollTo("page-photo-gallery", anchor: .top)
                } label: {
                  Label(page.photos.count == 1 ? "1 photo" : "\(page.photos.count) photos", systemImage: "photo.stack")
                    .font(.karla(.subheadline).weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.pageAction)
                .accessibilityIdentifier("detail.page.showPhotos")
              }
            }
          } tools: {
            pageDates
            if !toolsFollowPicker { pageTools }
          }
          if let undo = model.pageStatusUndo {
            PageStatusUndoButton(
              pageNumber: page.pageNumber, model: model, undo: undo, onCollectionChanged: onCollectionChanged)
              .disabled(hasMediumRecovery)
          }
          DetailHeaderRecovery(model: model, onCollectionChanged: onCollectionChanged)

          if mystery.isMystery && !mystery.isRevealed {
            VStack(alignment: .leading, spacing: 12) {
              Label("Still a mystery", systemImage: "questionmark.square.dashed")
                .font(.karla(.headline))
              Button("Reveal") {
                editingReveal = false
                showingRevealAlert = true
              }
              .buttonStyle(.bordered)
              .disabled(revealControlsDisabled)
              .accessibilityIdentifier("detail.page.reveal")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
          }
          if let revealErrorMessage { AccessibleErrorLabel(message: revealErrorMessage) }

          if showingMediumPicker {
            MediumPickerInline(picker: mediumPicker) { showingMediumPicker = false }
              .id("coloring-page-mediums")
          }
          if toolsFollowPicker { pageTools }

          VStack(alignment: .leading, spacing: 12) {
            photoHeader
            if !photos.isEmpty {
              DetailPhotoGallery(photos: photos, actions: galleryPhotoActions)
            }
            if showsProgressPhotoChoice {
              ProgressPhotoPicker(model: model, enabled: photoActionsEnabled, didSave: onCollectionChanged)
            }

            if isPreparingPhoto {
              ProgressView("Preparing photo…")
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if model.isMutating,
              model.isChangingPagePhoto || model.unresolvedPhotoAction || model.unresolvedPagePhotoUpload {
              ProgressView(
                pendingPhoto != nil || model.unresolvedPagePhotoUpload
                  ? (model.unresolvedWriteState == nil ? "Uploading photo…" : "Checking upload status…")
                  : "Saving photo change…"
              )
              .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let message = photoErrorMessage {
              AccessibleErrorLabel(message: message)
            }

            if pendingPhoto == nil, let message = model.photoMutationErrorMessage {
              AccessibleErrorLabel(message: message)
            }
            if model.unresolvedPhotoAction {
              if model.unresolvedWriteState == .needsRefresh {
                Button("Refresh photos", systemImage: "arrow.clockwise") {
                  Task {
                    if await model.refreshUnresolvedWriteStatus() { await onCollectionChanged() }
                  }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.isMutating || !connectionAvailable)
                .accessibilityIdentifier("detail.page.photoActionRefresh")
              } else if model.unresolvedWriteState == .refreshed {
                Button("Back to photos") { Task { await model.clearUnresolvedWriteRecovery() } }
                  .buttonStyle(.bordered)
                  .controlSize(.large)
                  .disabled(model.isMutating)
                  .accessibilityIdentifier("detail.page.photoActionReview")
              }
            }

            if let pendingPhoto {
              if let preview = pendingPreview {
                Image(uiImage: preview)
                  .resizable()
                  .scaledToFit()
                  .frame(maxWidth: .infinity, maxHeight: 240)
                  .clipShape(.rect(cornerRadius: Theme.Radius.medium))
                  .accessibilityLabel("Selected page photo")
                  .accessibilityIdentifier("detail.page.photoPreview")
              }
              if let originalPhoto, model.unresolvedWriteState == nil {
                DraftPhotoCropMenu(original: originalPhoto, isPage: true) { photo in
                  self.pendingPhoto = photo
                  pendingPreview = UIImage(data: photo.data)
                }
                .disabled(isPreparingPhoto || model.isMutating)
              }
              switch model.unresolvedWriteState {
              case .needsRefresh:
                if let message = model.mutationErrorMessage {
                  AccessibleErrorLabel(message: message)
                }
                Button {
                  Task { await refreshUploadStatus() }
                } label: {
                  Label("Refresh status", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isMutating)
                .accessibilityIdentifier("detail.page.photoRefresh")

              case .refreshed:
                if let message = model.mutationErrorMessage {
                  Label(message, systemImage: "checkmark.circle")
                    .foregroundStyle(theme.foreground)
                }
                Button("Back to photos") {
                  clearPendingPhoto(clearRecovery: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("detail.page.photoReview")

              case nil:
                if let message = model.mutationErrorMessage {
                  AccessibleErrorLabel(message: message)
                }
                Button {
                  Task { await upload(pendingPhoto) }
                } label: {
                  Label(
                    model.mutationErrorMessage == nil ? "Add photo" : "Try upload again",
                    systemImage: model.mutationErrorMessage == nil ? "plus" : "arrow.clockwise"
                  )
                  .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isPreparingPhoto || model.isMutating || !connectionAvailable)
                .accessibilityIdentifier(
                  model.mutationErrorMessage == nil
                    ? "detail.page.photoSubmit" : "detail.page.photoRetry"
                )

                Button("Discard pending upload", role: .cancel) {
                  clearPendingPhoto()
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: 44)
                .disabled(model.isMutating)
              }
            }
          }
          .detailSectionBreak()
          .id("page-photo-gallery")

          ProgressNotesSection(
            model: model, onCollectionChanged: onCollectionChanged,
            logEditor: $logEditor,
            onReveal: { proxy.scrollTo($0, anchor: .center) },
            canUseProgressPhoto: showsProgressPhotoChoice && photoActionsEnabled)
            .detailSectionBreak()

          DetailLoadError(model: model)
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
      }
      .background {
        theme.themedBackground.ignoresSafeArea()
      }
      .refreshable {
        async let detail: Void = model.refresh()
        async let keys: Void = colorKeys.load()
        async let reference: Void = colorReference.load()
        _ = await (detail, keys, reference)
      }
      .photoViewer(photos, library: model.library, surface: .coloringPageGallery,
        actions: viewerPhotoActions)
      .photoDeleteConfirmation($deletingPhoto, isEnabled: photoActionsEnabled) { id in
        Task { await changePhoto(id, setMain: false) }
      }
      .fullScreenCover(isPresented: $isTakingPhoto, onDismiss: {
        guard let image = cameraImage else { return }
        cameraImage = nil
        Task { await preparePhoto { try await DetailPhotoProcessor.process(image: image) } }
      }) {
        CameraPicker { image in
          cameraImage = image
          isTakingPhoto = false
        }
      }
      .onChange(of: showingMediumPicker) { _, showing in
        if showing { proxy.scrollTo("coloring-page-mediums", anchor: .top) }
      }
      .task(id: selectedItem) {
        await prepareSelection()
      }
    }
    .navigationDestination(isPresented: $showsColors) {
      ColoringPageColors(
        bookLabel: "\(page.expand?.book?.title ?? "Coloring book") · Page \(page.pageNumber)",
        keys: colorKeys, reference: colorReference)
    }
    .alert(editingReveal ? "Edit answer" : "Reveal page", isPresented: $showingRevealAlert) {
      TextField("Subject", text: $revealDraft)
        .accessibilityIdentifier("mystery.subject")
      Button("Cancel", role: .cancel) {}
      Button(editingReveal ? "Save" : "Reveal") { saveReveal() }
        .disabled(revealDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || revealControlsDisabled)
    }
    .confirmationDialog("Hide the answer?", isPresented: $confirmingHide, titleVisibility: .visible) {
      Button("Hide again", role: .destructive) { hideReveal() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The page goes back to being a mystery.")
    }
  }

  @ViewBuilder
  private var bookNavigation: some View {
    if let location = model.pageLocation {
      let layout = dynamicTypeSize >= .xxLarge
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
      layout {
        if fromBook {
          bookLabel(location.book)
        } else {
          NavigationLink {
            LibraryItemDetailDestination(
              item: .book(location.book), library: model.library, logEditor: $logEditor,
              onCollectionChanged: onCollectionChanged,
              onEditPageCount: { book in
                formDrawer.presentPageCountEditor(book: book, library: model.library)
              })
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "book")
              bookLabel(location.book)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .foregroundStyle(theme.pageAction)
          .accessibilityHint("Opens this coloring book")
          .accessibilityIdentifier("detail.page.book")
        }
        if location.previous != nil || location.next != nil {
          HStack(spacing: 4) {
            turnButton(location.previous, forward: false)
            turnButton(location.next, forward: true)
          }
        }
      }
      .disabledWhileFormPresented(formDrawer, or: revealControlsDisabled || showingMediumPicker
        || model.isEditingTitle || selectedItem != nil
        || logEditor != nil || model.errorMessage != nil)
    } else {
      Text(subtitle)
        .accessibilityIdentifier("detail.page.subtitle")
    }
  }

  private func bookLabel(_ book: ColoringBookRecord) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(subtitle)
        .accessibilityIdentifier("detail.page.subtitle")
      if let illustrator = book.expand?.illustrator?.name.nonEmpty {
        Text(illustrator)
      }
    }
    .multilineTextAlignment(.leading)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func turnButton(_ target: ColoringPageRecord?, forward: Bool) -> some View {
    let title = forward ? "Next page" : "Previous page"
    return Button {
      guard let target else { return }
      turnPage(target)
      AccessibilityNotification.Announcement("Page \(target.pageNumber)").post()
    } label: {
      Image(systemName: forward ? "chevron.forward" : "chevron.backward")
        .font(.karla(.body).weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(theme.pageAction)
    .disabled(target == nil)
    .accessibilityLabel(target.map { "\(title), page \($0.pageNumber)" } ?? title)
    .accessibilityIdentifier(forward ? "detail.page.next" : "detail.page.previous")
  }

  private var subtitle: String {
    let book = model.pageLocation?.book
    let title = book?.title ?? page.expand?.book?.title ?? "Coloring book"
    if !mystery.isMystery, let count = book?.totalPages, count >= page.pageNumber {
      return "\(title) · \(page.pageNumber) of \(count)"
    }
    return mystery.isRevealed ? "\(title) · Page \(page.pageNumber)" : title
  }

  @ViewBuilder
  private var mysteryTitle: some View {
    if mystery.isRevealed {
      Menu {
        Button("Edit answer") {
          editingReveal = true
          revealDraft = page.revealedSubject ?? ""
          showingRevealAlert = true
        }
        .accessibilityIdentifier("detail.page.editAnswer")
        Button("Hide again", role: .destructive) { confirmingHide = true }
          .accessibilityIdentifier("detail.page.hide")
      } label: {
        HStack(alignment: .firstTextBaseline) {
          Text(mystery.title)
            .fixedSize(horizontal: false, vertical: true)
          Image(systemName: "chevron.down").font(.karla(.caption))
            .accessibilityHidden(true)
        }
        .font(.karla(.title3).weight(.semibold))
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(.rect)
      }
      .disabled(revealControlsDisabled)
      .accessibilityIdentifier("detail.page.answerMenu")
    } else {
      Text(mystery.title)
        .font(.karla(.title3).weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func saveReveal() {
    guard !revealControlsDisabled else { return }
    revealErrorMessage = nil
    let isEditing = editingReveal
    let today = DetailDateOnly.string(from: .now, timeZone: model.library.dateTimeZone)
    do {
      let patch = try isEditing
        ? MysteryRevealWrite.editAnswer(revealDraft)
        : MysteryRevealWrite.reveal(subject: revealDraft, day: today, today: today)
      Task {
        if await model.updateFields(patch) {
          await onCollectionChanged()
          AccessibilityNotification.Announcement(isEditing ? "Answer saved" : "Revealed").post()
          revealDraft = ""
        }
      }
    } catch {
      revealErrorMessage = "Enter a subject and a valid reveal date."
    }
  }

  private func hideReveal() {
    guard !revealControlsDisabled else { return }
    Task {
      if await model.updateFields(MysteryRevealWrite.hide) {
        await onCollectionChanged()
        revealDraft = ""
        AccessibilityNotification.Announcement("Answer hidden").post()
      }
    }
  }

  private var showsProgressPhotoChoice: Bool {
    pendingPhoto == nil && !hasMediumRecovery && (!mystery.isMystery || mystery.isRevealed)
  }

  private var photoActionsEnabled: Bool {
    connectionAvailable && !model.isMutating && model.unresolvedWriteState == nil
      && pendingPhoto == nil && selectedItem == nil && !isPreparingPhoto
  }

  private var galleryPhotoActions: DetailPhotoActions {
    DetailPhotoActions(mainID: page.photos.first, isEnabled: photoActionsEnabled,
      setMain: { filename in Task { await changePhoto(filename, setMain: true) } },
      delete: { deletingPhoto = $0 })
  }

  private var viewerPhotoActions: DetailPhotoActions {
    DetailPhotoActions(mainID: page.photos.first, isEnabled: photoActionsEnabled,
      setMain: { filename in Task { await changePhoto(filename, setMain: true) } },
      delete: { filename in Task { await changePhoto(filename, setMain: false) } })
  }

  private func changePhoto(_ filename: String, setMain: Bool) async {
    guard photoActionsEnabled else { return }
    deletingPhoto = nil
    let saved = setMain ? await model.setMainPagePhoto(filename) : await model.deletePagePhoto(filename)
    if saved {
      await onCollectionChanged()
      AccessibilityNotification.Announcement(setMain ? "Main photo updated" : "Photo deleted").post()
    } else if model.unresolvedWriteState != nil {
      AccessibilityNotification.Announcement("Review photo action status before changing photos again").post()
    }
  }

  private var photos: [DetailPhoto] {
    page.photos.enumerated().compactMap { index, filename in
      guard !filename.isEmpty,
        let url = protectedFiles?.url(
          collection: "coloring_pages", recordID: page.id, filename: filename,
          thumb: ArtworkThumb.gallery),
        let fullSizeURL = protectedFiles?.url(
          collection: "coloring_pages", recordID: page.id, filename: filename)
      else { return nil }
      return DetailPhoto(
        id: filename,
        url: url,
        fullSizeURL: fullSizeURL,
        accessibilityLabel: "Page photo \(index + 1)"
          + pagePhotoSubjectSuffix
      )
    }
  }

  private var coverPhoto: DetailPhoto? {
    guard let url = protectedFiles?.artworkURL(for: .page(page)) else { return nil }
    return DetailPhoto(
      id: "page-cover", url: url, fullSizeURL: url,
      accessibilityLabel: "Page artwork"
    )
  }

  @ViewBuilder private var pageDates: some View {
    let status = PageStatus(rawValue: page.status)
    let startedDate = page.startedAt.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    let completedDate = page.completedAt.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    let today = DetailDateOnly.pickerToday(in: model.library.dateTimeZone)
    if startedDate != nil || completedDate != nil || status == .completed || status == .inProgress || status == .onHold {
      DetailDateRow(
        label: "Started",
        value: page.startedAt, today: today,
        isDisabled: model.isMutating || model.unresolvedWriteState != nil || hasMediumRecovery,
        maximumDate: min(completedDate ?? today, today)
      ) { date in
        saveDetailChange(
          { await model.setDate("started_at", to: date) },
          onCollectionChanged: onCollectionChanged)
      }
    }
    if completedDate != nil || status == .completed {
      DetailDateRow(
        label: "Completed",
        value: page.completedAt, today: today,
        isDisabled: model.isMutating || model.unresolvedWriteState != nil || hasMediumRecovery,
        minimumDate: startedDate,
        maximumDate: today
      ) { date in
        saveDetailChange(
          { await model.setDate("completed_at", to: date) },
          onCollectionChanged: onCollectionChanged)
      }
    }
  }

  private var pageTools: some View {
    DetailAboutSection(item: "page", isDisabled: model.isMutating || hasMediumRecovery, edit: onEdit) {
      if !showingMediumPicker {
        mediumSummary
        Divider()
      }
      ColoringPageColorsSummary(keys: colorKeys, reference: colorReference) { showsColors = true }
        .padding(.vertical, 6)
    }
  }

  private var mediumSummary: some View {
    let isEmpty = page.selectedMediumIDs.isEmpty
    let action = hasMediumRecovery ? "Review" : isEmpty ? "Add" : "Choose"
    return VStack(alignment: .leading, spacing: 4) {
      PageToolRow(title: "Coloring mediums", icon: "pencil.tip", action: action, identifier: "detail.page.mediums") {
        showingMediumPicker = true
      }
      .disabled((!connectionAvailable && !hasMediumRecovery) || model.isMutating
        || model.unresolvedWriteState != nil || pendingPhoto != nil || isPreparingPhoto)
      Text(MediumNames.summary(ids: page.selectedMediumIDs, options: page.expand?.mediums ?? []))
        .font(.karla(.subheadline))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("detail.page.mediumNames")
      if !hasMediumRecovery { NeedsConnectionHint() }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 6)
  }

  private var photoHeader: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout())
    return layout {
      Text("Photos")
        .font(.karla(.title3).weight(.semibold))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
      if !dynamicTypeSize.isAccessibilitySize {
        Spacer()
      }
      if pendingPhoto == nil {
        VStack(alignment: .trailing, spacing: 2) {
          PhotosPicker(selection: $selectedItem, matching: .images) {
            Label("Add photo", systemImage: "plus.circle")
              .frame(minHeight: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
          .disabled(isPreparingPhoto || model.isMutating || model.unresolvedWriteState != nil || !connectionAvailable || hasMediumRecovery)
          .accessibilityIdentifier("detail.page.addPhoto")
          if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button("Take Photo", systemImage: "camera") { isTakingPhoto = true }
              .frame(minHeight: 44)
              .buttonStyle(.plain)
              .font(.karla(.subheadline).weight(.semibold))
              .foregroundStyle(theme.pageAction)
              .accessibilityLabel("Take page photo")
              .disabled(isPreparingPhoto || model.isMutating || model.unresolvedWriteState != nil || !connectionAvailable || hasMediumRecovery)
          }
          NeedsConnectionHint()
        }
      }
    }
  }

  private var pagePhotoSubjectSuffix: String {
    guard let subject = page.revealedSubject?.nonEmpty else { return "" }
    return ": \(subject)"
  }

  private func prepareSelection() async {
    guard let selectedItem else { return }
    await preparePhoto { try await DetailPhotoProcessor.process(item: selectedItem) }
  }

  private func preparePhoto(_ work: () async throws -> ProcessedDetailPhoto) async {
    isPreparingPhoto = true
    photoErrorMessage = nil
    model.clearPhotoError()
    originalPhoto = nil
    pendingPhoto = nil
    pendingPreview = nil
    AccessibilityNotification.Announcement("Preparing photo").post()
    defer { isPreparingPhoto = false }
    do {
      let photo = try await work()
      try Task.checkCancellation()
      originalPhoto = photo
      pendingPhoto = photo
      pendingPreview = await Task.detached(priority: .userInitiated) {
        UIImage(data: photo.data)
      }.value
    } catch {
      guard let message = DetailPhotoProcessingError.message(for: error) else { return }
      photoErrorMessage = message
      self.selectedItem = nil
    }
  }

  private func upload(_ photo: ProcessedDetailPhoto) async {
    photoErrorMessage = nil
    AccessibilityNotification.Announcement("Uploading photo").post()
    if await model.appendPagePhoto(photo) {
      clearPendingPhoto()
      await onCollectionChanged()
      AccessibilityNotification.Announcement("Photo added").post()
    } else if model.unresolvedWriteState == .refreshed {
      AccessibilityNotification.Announcement(
        "Photos refreshed. Review them before starting another upload."
      ).post()
    }
  }

  private func refreshUploadStatus() async {
    AccessibilityNotification.Announcement("Refreshing upload status").post()
    if await model.refreshUnresolvedWriteStatus() {
      await onCollectionChanged()
      AccessibilityNotification.Announcement("Photos refreshed").post()
    }
  }

  private func clearPendingPhoto(clearRecovery: Bool = false) {
    originalPhoto = nil
    pendingPhoto = nil
    pendingPreview = nil
    selectedItem = nil
    photoErrorMessage = nil
    if clearRecovery {
      Task { await model.clearUnresolvedWriteRecovery() }
    } else {
      model.clearPhotoError()
    }
  }
}

struct PageStatusUndoButton: View {
  @Environment(\.theme) private var theme
  let pageNumber: Int
  let model: LibraryItemDetailModel
  let undo: PageStatusUndo
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  var body: some View {
    Button {
      Task {
        if await model.undoPageStatus(undo) { await onCollectionChanged() }
      }
    } label: {
      Label("Undo page \(pageNumber) status change", systemImage: "arrow.uturn.backward")
        .font(.karla(.subheadline).weight(.semibold))
        .frame(minHeight: 44)
    }
    .foregroundStyle(theme.pageAction)
    .disabled(model.isMutating || model.unresolvedWriteState != nil)
    .accessibilityHint("Restore \(undo.previousStatus.label)")
    .accessibilityIdentifier("detail.page.undoStatus")
  }
}
