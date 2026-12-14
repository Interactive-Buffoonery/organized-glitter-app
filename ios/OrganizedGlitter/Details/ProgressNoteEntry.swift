import PhotosUI
import SwiftUI
import UIKit

// Format before creating Text so SwiftUI cannot substitute the device time zone.
private let progressDate = Date.FormatStyle(calendar: Calendar(identifier: .gregorian), timeZone: .gmt)

struct ProgressNoteEntry: View {
  @Environment(\.photoViewer) private var viewer
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.horizontalSizeClass) private var width
  @Environment(\.theme) private var theme

  let note: ProgressNoteItem
  let photoURL: URL?
  var onOpenPhoto: (() -> Void)? = nil
  var onEdit: (() -> Void)?
  var onDelete: (() async -> String?)? = nil
  var onRemovePhoto: ((ProgressNoteItem) async -> String?)? = nil
  var photoChoice: ProgressPhotoSelection?
  var onUsePhoto: ((ProgressPhotoSelection) async -> String?)?
  var actionsDisabled = false
  var embeddedInJournal = false
  var maxPhotoHeight: CGFloat?

  @State private var isSaving = false
  private enum NoteAction: Equatable {
    case copy(ProgressPhotoSelection), removePhoto(ProgressNoteItem), deleteNote
  }
  @State private var confirmation: NoteAction?
  @State private var photoResult: String?
  @State private var errorMessage: String?

  private var confirmationTitle: String {
    switch confirmation {
    case .copy(let choice): return choice.title + "?"
    case .deleteNote: return deleteTitle
    default: return "Remove this photo?"
    }
  }

  @State private var rowHeight: CGFloat = 0
  @State private var expanded = false

  private var wide: Bool { width == .regular && typeSize < .xxLarge }

  var body: some View {
    Group {
      if embeddedInJournal {
        VStack(alignment: .leading, spacing: 10) {
          photoButton
          caption
        }
      } else if wide {
        HStack(alignment: .top, spacing: 16) {
          let height = rowHeight
          stamp
            .frame(width: 64, alignment: .leading)
            .visualEffect { effect, geometry in
              let top = geometry.bounds(of: .scrollView(axis: .vertical))?.minY ?? 0
              return effect.offset(y: max(0, min(top, height - geometry.size.height)))
            }
          content
          actions
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
        .padding(.vertical, 20)
      } else {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            stamp
            Spacer(minLength: 8)
            actions
          }
          content
        }
        .padding(.top, 10)
        .padding(.bottom, 20)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .confirmationDialog(
      confirmationTitle,
      isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
      titleVisibility: .visible, presenting: confirmation
    ) { action in
      switch action {
      case .copy(let selection):
        Button(selection.title) { Task { await copyPhoto(selection) } }
          .disabled(actionsDisabled || isSaving || selection != photoChoice)
          .accessibilityIdentifier("progressNote.confirmUsePhoto")
      case .removePhoto(let selected):
        Button("Remove photo", role: .destructive) { Task { await removePhoto(selected) } }
          .disabled(actionsDisabled || isSaving || !canRemovePhoto)
          .accessibilityIdentifier("progressNote.confirmRemovePhoto")
      case .deleteNote:
        Button(deleteTitle, role: .destructive) { Task { await delete() } }
          .disabled(actionsDisabled || isSaving)
      }
    } message: { action in
      switch action {
      case .copy(let choice): Text(choice.explanation)
      case .removePhoto: Text("The progress note will stay in your journal.")
      case .deleteNote: Text("This progress note will be removed from your account.")
      }
    }
  }

  @ViewBuilder
  private var stamp: some View {
    if let date = DetailDateOnly.date(note.date, timeZone: .gmt) {
      let layout = wide
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
      layout {
        Text(date.formatted(progressDate.day()))
          .font(.karla(wide ? .title : .title2).weight(.bold))
          .monospacedDigit()
          .foregroundStyle(theme.foreground)
        Text(date.formatted(progressDate.weekday(.abbreviated)))
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageSecondaryForeground)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Progress logged \(formattedDate)")
    } else {
      Text("Undated").foregroundStyle(theme.pageSecondaryForeground)
    }
  }

  private var captionSource: String? {
    note.content.projectNoteSource.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
  }

  @ViewBuilder
  private var content: some View {
    if photoURL != nil {
      VStack(alignment: .leading, spacing: 0) {
        photoButton
        if captionSource != nil || photoResult != nil || errorMessage != nil {
          VStack(alignment: .leading, spacing: 8) { caption }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card)
        }
      }
      .clipShape(.rect(cornerRadius: 8))
    } else {
      VStack(alignment: .leading, spacing: 10) {
        caption
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private var actions: some View {
    if onEdit != nil || onDelete != nil || onRemovePhoto != nil {
      Menu {
        if let onEdit {
          Button("Edit note", systemImage: "pencil", action: onEdit)
        }
        if let photoChoice, onUsePhoto != nil {
          Button(photoChoice.title, systemImage: "photo.on.rectangle") {
            confirmation = .copy(photoChoice)
          }
          .accessibilityIdentifier("progressNote.usePhoto")
        }
        if canRemovePhoto {
          Button("Remove photo", systemImage: "photo.badge.minus", role: .destructive) {
            confirmation = .removePhoto(note)
          }
          .accessibilityIdentifier("progressNote.removePhoto")
        }
        if onDelete != nil {
          Button(deleteTitle, systemImage: "trash", role: .destructive) {
            confirmation = .deleteNote
          }
        }
      } label: {
        Image(systemName: "ellipsis")
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .tint(theme.pageAction)
      .accessibilityLabel("Actions for progress note from \(formattedDate)")
      .accessibilityIdentifier("progressNote.actions.\(note.recordID)")
      .disabled(actionsDisabled || isSaving)
    }
  }

  @ViewBuilder
  private var photoButton: some View {
    if let photoURL {
      let photo = notePhoto(url: photoURL)
      if let onOpenPhoto {
        Button(action: onOpenPhoto) { photo }
          .buttonStyle(.plain)
          .accessibilityLabel("Open progress photo from \(formattedDate)")
      } else if let viewer {
        Button { viewer.open(note.id) } label: { photo }
          .buttonStyle(.plain)
          .matchedTransitionSource(id: note.id, in: viewer.namespace)
          .accessibilityLabel("Open progress photo from \(formattedDate)")
      } else {
        photo
      }
    }
  }

  @ViewBuilder
  private var caption: some View {
    if let source = captionSource {
      let text = FormattedNoteField.render(source)
      let textOnly = !embeddedInJournal && photoURL == nil
      let canExpand = textOnly && text.characters.count > 280
      Text(text)
        .font(.karla(textOnly ? .title3 : .body))
        .foregroundStyle(theme.foreground)
        .lineLimit(canExpand && !expanded ? 6 : nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("progressNote.caption")
      if canExpand {
        Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
          .frame(minHeight: 44)
          .accessibilityIdentifier("progressNote.expand.\(note.recordID)")
      }
    } else if photoURL == nil && !embeddedInJournal {
      Text("Logged progress")
        .font(.karla(.subheadline))
        .foregroundStyle(theme.pageSecondaryForeground)
    }

    if let photoResult, errorMessage == nil {
      Label(photoResult, systemImage: "checkmark")
        .font(.karla(.subheadline))
        .foregroundStyle(theme.pageAction)
        .accessibilityIdentifier("progressNote.photoUpdated")
        .task {
          do { try await Task.sleep(for: .seconds(4)) } catch { return }
          self.photoResult = nil
        }
    }

    if let errorMessage {
      AccessibleErrorLabel(message: errorMessage)
    }
  }

  private var formattedDate: String {
    DetailDateOnly.formatted(note.date, timeZone: .gmt) ?? "Undated"
  }

  private var deleteTitle: String {
    note.image?.nonEmpty == nil ? "Delete note" : "Delete note and photo"
  }

  private var canRemovePhoto: Bool {
    onRemovePhoto != nil && note.image?.nonEmpty != nil
  }

  private func notePhoto(url: URL) -> some View {
    let photoOnly = !embeddedInJournal && captionSource == nil
    return RemoteArtwork(url: url, maxPixelDimension: 1_200) { phase in
      switch phase {
      case .success(let image):
        image.resizable().scaledToFit()
          .clipShape(.rect(cornerRadius: photoOnly ? 8 : 0))
          .frame(maxWidth: .infinity)
          .accessibilityLabel("Progress photo from \(formattedDate)")
      case .failure:
        photoPlaceholder("Photo unavailable", systemImage: "photo.badge.exclamationmark")
          .aspectRatio(4 / 5, contentMode: .fit)
      case .empty:
        photoPlaceholder("Loading photo", systemImage: "photo")
          .aspectRatio(4 / 5, contentMode: .fit)
          .overlay { ProgressView().accessibilityHidden(true) }
      @unknown default:
        photoPlaceholder("Photo unavailable", systemImage: "photo")
          .aspectRatio(4 / 5, contentMode: .fit)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: embeddedInJournal ? maxPhotoHeight : (wide ? 620 : 510))
    .background {
      if embeddedInJournal {
        theme.muted.opacity(0.45)
      } else if !photoOnly {
        theme.card
      }
    }
    .clipShape(.rect(cornerRadius: embeddedInJournal ? Theme.Radius.medium : 0))
    .contentShape(.rect)
  }

  private func photoPlaceholder(_ title: String, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
      .foregroundStyle(theme.mutedForeground)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func copyPhoto(_ selection: ProgressPhotoSelection) async {
    guard let onUsePhoto, selection == photoChoice, !actionsDisabled, !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    photoResult = nil
    errorMessage = await onUsePhoto(selection)
    guard errorMessage == nil else { return }
    let result = selection.kind == .kit ? "Cover updated" : "Main photo updated"
    photoResult = result
    UIAccessibility.post(notification: .announcement, argument: result)
  }

  private func removePhoto(_ selected: ProgressNoteItem) async {
    guard let onRemovePhoto, !actionsDisabled, !isSaving, canRemovePhoto else { return }
    isSaving = true
    defer { isSaving = false }
    errorMessage = await onRemovePhoto(selected)
    if errorMessage == nil {
      AccessibilityNotification.Announcement("Photo removed").post()
    }
  }

  private func delete() async {
    guard let onDelete else { return }
    isSaving = true
    defer { isSaving = false }
    errorMessage = await onDelete()
  }
}

struct ProgressNotesSection: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let model: LibraryItemDetailModel
  let onCollectionChanged: @MainActor @Sendable () async -> Void
  @Binding var logEditor: LibraryItemDetailModel?
  var onOpenPhoto: ((ProgressNoteItem) -> Void)? = nil
  var onReveal: ((String) -> Void)? = nil
  var canUseProgressPhoto = true

  @State private var revealedNoteID: String?
  @State private var highlightedNoteID: String?

  var body: some View {
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 12) {
        header
        if model.progressNotes.isEmpty {
          // ponytail: ContentUnavailableView forces the system title font.
          VStack(alignment: .leading, spacing: 4) {
            Text("No progress notes")
              .font(.karla(.headline))
            Text("Log a photo, a caption, or both as your work changes.")
              .font(.karla(.subheadline))
          }
          .foregroundStyle(theme.pageSecondaryForeground)
        } else {
          VStack(alignment: .leading, spacing: 0) {
            let notes = model.progressNotes
            ForEach(notes.enumerated(), id: \.element.id) { index, note in
              if index == 0 || notes[index - 1].date.prefix(7) != note.date.prefix(7) {
                monthHeading(note.date)
              } else {
                Divider().opacity(0.6)
              }
              ProgressNoteEntry(
                note: note,
                photoURL: protectedFiles?.photoURL(for: note, thumb: ArtworkThumb.journal),
                onOpenPhoto: onOpenPhoto.map { open in { open(note) } },
                onEdit: {
                  formDrawer.present(detents: [.large]) {
                    ProgressNoteEditor(model: model, editing: note, onCollectionChanged: onCollectionChanged)
                  }
                },
                onDelete: {
                  let error = await model.deleteProgressNote(note)
                  if error == nil { await onCollectionChanged() }
                  return error
                },
                onRemovePhoto: { selected in
                  let error = await model.removeProgressNotePhoto(selected)
                  if error == nil { await onCollectionChanged() }
                  return error
                },
                photoChoice: canUseProgressPhoto
                  ? ProgressPhotoSelection(item: model.item, note: note, userID: model.userID) : nil,
                onUsePhoto: { selection in
                  let error = await model.useProgressPhoto(selection)
                  if error == nil { await onCollectionChanged() }
                  return error
                },
                actionsDisabled: !connectionAvailable || formDrawer.isPresenting || model.isMutating
                  || model.unresolvedWriteState != nil
              )
              .savedEntryReveal(
                isPending: note.recordID == pendingNoteID,
                isHighlighted: note.recordID == highlightedNoteID)
              .id("note-\(note.recordID)")
            }
          }
        }
        if model.canLoadMoreProgressNotes {
          Button(model.isLoadingMore ? "Loading more progress" : "Load more progress") {
            Task { await model.loadMoreProgressNotes() }
          }
          .buttonStyle(.bordered)
          .frame(maxWidth: .infinity, minHeight: 44)
          .disabled(model.isLoadingMore)
          .accessibilityIdentifier("detail.progress.loadMore")
        }
        if !formDrawer.isPresenting, logEditor !== model, !model.unresolvedStatusWrite,
          !model.unresolvedPhotoAction, !model.unresolvedPagePhotoUpload, !model.unresolvedCoverWrite {
          recovery
        }
      }
      .onChange(of: logEditor === model) { wasOpen, isOpen in
        if wasOpen && !isOpen { revealSavedNote(proxy) }
      }
      .task(id: highlightedNoteID) {
        guard highlightedNoteID != nil else { return }
        do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
        withAnimation(Theme.motion) { highlightedNoteID = nil }
      }
      .photoViewer(progressPhotos, library: model.library, surface: .progressNotes)
    }
  }

  private func monthHeading(_ day: String) -> some View {
    HStack(spacing: 12) {
      if let date = DetailDateOnly.date(day, timeZone: .gmt) {
        Text(date.formatted(progressDate.month(.wide).year()))
      } else {
        Text("Undated")
      }
      Rectangle()
        .fill(theme.border)
        .frame(height: 1)
        .layoutPriority(-1)
        .accessibilityHidden(true)
    }
    .font(.karla(.subheadline).weight(.semibold))
    .foregroundStyle(theme.pageSecondaryForeground)
    .accessibilityAddTraits(.isHeader)
  }

  private var header: some View {
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
    return layout {
      Text("Progress")
        .font(.karla(.title3).weight(.semibold))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
      if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
      if !model.progressNotes.isEmpty {
        NavigationLink {
          ProgressHistory(item: model.item, library: model.library)
        } label: {
          Label("Browse progress", systemImage: "clock.arrow.circlepath")
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.pageAction)
        .accessibilityHint("Search notes and browse photos by month")
        .accessibilityIdentifier("detail.progress.history")
      }
      VStack(alignment: .trailing, spacing: 2) {
        Button {
          logEditor = model
        } label: {
          Label("Log progress", systemImage: "plus.circle")
            .font(.karla(.subheadline))
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.pageAction)
        .disabledWhileFormPresented(
          formDrawer, or: model.isMutating || model.unresolvedWriteState != nil)
        .accessibilityIdentifier("detail.progress.addNote")
        NeedsConnectionHint()
      }
    }
  }

  @ViewBuilder
  private var recovery: some View {
    switch model.unresolvedWriteState {
    case .needsRefresh:
      if let message = model.noteMutationErrorMessage { AccessibleErrorLabel(message: message) }
      Button("Refresh note status") {
        Task {
          if await model.refreshUnresolvedWriteStatus() { await onCollectionChanged() }
        }
      }
      .buttonStyle(.bordered)
      .disabled(model.isMutating)
    case .refreshed:
      if let message = model.noteMutationErrorMessage {
        Label(message, systemImage: "checkmark.circle")
          .foregroundStyle(theme.foreground)
      }
      Button("Done reviewing progress notes") { Task { await model.clearUnresolvedWriteRecovery() } }
        .buttonStyle(.bordered)
    case nil:
      EmptyView()
    }
  }

  private var pendingNoteID: String? {
    model.lastAddedProgressNoteID == revealedNoteID ? nil : model.lastAddedProgressNoteID
  }

  private var progressPhotos: [DetailPhoto] {
    model.progressNotes.compactMap { note in
      guard let thumbnail = protectedFiles?.photoURL(for: note, thumb: ArtworkThumb.gallery),
        let fullSize = protectedFiles?.photoURL(for: note)
      else { return nil }
      return DetailPhoto(
        id: note.id, url: thumbnail, fullSizeURL: fullSize,
        accessibilityLabel: "Progress photo from \(DetailDateOnly.formatted(note.date) ?? note.date)",
        date: DetailDateOnly.formatted(note.date), caption: note.content.nonEmpty)
    }
  }

  private func revealSavedNote(_ proxy: ScrollViewProxy) {
    guard let id = pendingNoteID else { return }
    withAnimation(reduceMotion ? nil : Theme.motion) {
      if let onReveal {
        onReveal("note-\(id)")
      } else {
        proxy.scrollTo("note-\(id)", anchor: .center)
      }
      revealedNoteID = id
      highlightedNoteID = id
    }
  }
}

private struct ProgressHistory: View {
  @Environment(\.dismiss) private var dismiss
  let item: LibraryItem
  let library: LibrarySession

  var body: some View {
    let diamond = item.section == .diamonds
    NotesFeedView(
      library: library, verticals: VerticalPreferences(diamondPainting: diamond, coloringBooks: !diamond),
      history: item, openItem: { _ in dismiss() })
  }
}

private struct NoteDefaultTimeZoneKey: EnvironmentKey {
  static let defaultValue: TimeZone = .autoupdatingCurrent
}

extension EnvironmentValues {
  var noteDefaultTimeZone: TimeZone {
    get { self[NoteDefaultTimeZoneKey.self] }
    set { self[NoteDefaultTimeZoneKey.self] = newValue }
  }
}

struct ProgressNoteEditor: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.noteDefaultTimeZone) private var accountTimeZone
  @Environment(\.timeZone) private var pickerTimeZone
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let model: LibraryItemDetailModel
  let initialDay: String?
  let editing: ProgressNoteItem?
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  @State private var date: String?
  @State private var openedDay: String?
  @State private var content: String
  @State private var isTakingPhoto = false
  @State private var cameraImage: UIImage?
  @State private var selectedItem: PhotosPickerItem?
  @State private var originalPhoto: ProcessedDetailPhoto?
  @State private var processedPhoto: ProcessedDetailPhoto?
  @State private var previewImage: UIImage?
  @State private var isPreparingPhoto = false
  @FocusState private var isEditingCaption: Bool
  @State private var isSubmitting = false
  @State private var photoErrorMessage: String?
  @State private var editErrorMessage: String?
  @State private var confirmsReplacement = false

  init(model: LibraryItemDetailModel, initialDay: String? = nil, editing: ProgressNoteItem? = nil,
    onCollectionChanged: @escaping @MainActor @Sendable () async -> Void
  ) {
    self.model = model
    self.initialDay = editing.map { String($0.date.prefix(10)) } ?? initialDay
    self.editing = editing
    self.onCollectionChanged = onCollectionChanged
    _content = State(initialValue: editing?.content.editableNoteSource ?? model.initialNoteContent)
  }

  private var isSaving: Bool { isSubmitting || model.isMutating }

  private var hasSavedPhoto: Bool { editing?.image?.nonEmpty != nil }

  private var hasUnsavedChanges: Bool {
    let startingDay = openedDay ?? selectedDay
    return content != (editing?.content.editableNoteSource ?? model.initialNoteContent)
      || selectedDay != startingDay || processedPhoto != nil || isPreparingPhoto
  }

  private var saveTitle: String {
    if editing != nil { return isSaving ? "Saving…" : "Save" }
    return model.noteMutationErrorMessage == nil ? "Add" : "Try again"
  }

  var body: some View {
    let photoPickerTitle =
      processedPhoto != nil || hasSavedPhoto ? "Choose a different photo" : "Choose photo"

    NavigationStack {
      Form {
        Group {
          if let editing, model.unresolvedWriteState == .refreshed {
            refreshedNote(for: editing)
          }
          Section("Progress") {
            DatePicker("Date", selection: pickerDate, displayedComponents: .date)
              .environment(\.calendar, Calendar(identifier: .gregorian))
              .accessibilityIdentifier("progressNote.dateEditor")
              .onAppear {
                if openedDay == nil {
                  openedDay = selectedDay
                  date = openedDay
                }
              }
            FormattedNoteField(title: "Caption (optional)", text: $content,
              identifier: editing == nil ? nil : "progressNote.captionEditor")
              .focused($isEditingCaption)
            if editing == nil {
              Text("Add a photo, a caption, or both.")
                .font(.karla(.footnote))
                .foregroundStyle(theme.pageSecondaryForeground)
            }
          }
          .disabled(model.unresolvedWriteState != nil || isSaving)

          Section("Photo") {
            if isPreparingPhoto || previewImage != nil {
              photoPreview
            } else if let editing, let url = protectedFiles?.photoURL(for: editing, thumb: ArtworkThumb.journal) {
              RemoteArtwork(url: url, maxPixelDimension: 960) { phase in
                if case .success(let image) = phase {
                  image.resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 280)
                    .accessibilityLabel("Saved progress photo")
                } else if case .failure = phase {
                  Label("Saved photo unavailable", systemImage: "photo.badge.exclamationmark")
                } else {
                  ProgressView("Loading photo…")
                }
              }
            }

            if let originalPhoto {
              DraftPhotoCropMenu(original: originalPhoto, isPage: false) { photo in
                processedPhoto = photo
                previewImage = UIImage(data: photo.data)
              }
              .disabled(isPreparingPhoto)
            }
            if processedPhoto != nil || photoErrorMessage != nil {
              Button(hasSavedPhoto ? "Keep saved photo" : "Clear selection", systemImage: "arrow.uturn.backward") {
                originalPhoto = nil
                processedPhoto = nil
                previewImage = nil
                selectedItem = nil
                photoErrorMessage = nil
                editErrorMessage = nil
              }
              .disabled(isPreparingPhoto || model.isMutating)
            }
            PhotosPicker(selection: $selectedItem, matching: .images) {
              Label(
                photoPickerTitle,
                systemImage: "photo.on.rectangle"
              )
            }
            .disabled(isPreparingPhoto)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
              Button("Take Photo", systemImage: "camera") { isTakingPhoto = true }
                .accessibilityLabel("Take progress photo")
                .disabled(isPreparingPhoto)
            }
          }
          .disabled(isSaving || model.unresolvedWriteState != nil)

          if isSaving {
            Section {
              ProgressView(
                model.unresolvedWriteState == nil
                  ? (processedPhoto == nil ? "Saving progress note…" : "Uploading photo…")
                  : "Checking save status…"
              )
            }
          }

          if let message = photoErrorMessage ?? editErrorMessage, model.unresolvedWriteState == nil {
            Section {
              AccessibleErrorLabel(message: message)
            }
          } else if let message = model.noteMutationErrorMessage, editing == nil || model.unresolvedWriteState == .needsRefresh {
            Section {
              if model.unresolvedWriteState == .refreshed {
                Label(message, systemImage: "checkmark.circle")
                  .foregroundStyle(theme.foreground)
              } else {
                AccessibleErrorLabel(message: message)
              }
            }
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .navigationTitle(editing == nil ? "Log progress" : "Edit progress note")
      .navigationBarTitleDisplayMode(.inline)
      .editorCancellation(hasChanges: hasUnsavedChanges && (editing != nil || model.unresolvedWriteState == nil),
        isSaving: isSaving, dismiss: dismiss)
      .accessibilityIdentifier("detail.progress.noteEditor")
      .onAppear { if let editing { model.editingNoteIDs.insert(editing.recordID) } }
      .onDisappear { if let editing { model.editingNoteIDs.remove(editing.recordID) } }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          switch model.unresolvedWriteState {
          case .needsRefresh:
            Button("Refresh status") {
              Task { await refreshUploadStatus() }
            }
            .disabled(isSaving)
            .accessibilityIdentifier("detail.progress.noteRefresh")
          case .refreshed:
            Button("Back to notes") {
              Task { await model.clearUnresolvedWriteRecovery() }
              dismiss()
            }
            .disabled(isSaving)
            .accessibilityIdentifier("detail.progress.noteReview")
          case nil:
            Button(saveTitle) {
              isEditingCaption = false
              if hasSavedPhoto && processedPhoto != nil { confirmsReplacement = true }
              else { Task { await submit() } }
            }
            .disabled(!canSubmit || isPreparingPhoto || isSaving)
            .accessibilityIdentifier(editing != nil ? "progressNote.save"
              : model.noteMutationErrorMessage == nil ? "detail.progress.noteSubmit" : "detail.progress.noteRetry")
            .confirmationDialog(
              "Replace this note’s photo?", isPresented: $confirmsReplacement, titleVisibility: .visible
            ) {
              Button("Replace photo", role: .destructive) { Task { await submit() } }
              Button("Cancel", role: .cancel) {}
            } message: {
              Text("Saving will remove the current photo from this note.")
            }
          }
        }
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
      .task(id: selectedItem) {
        await prepareSelectedPhoto()
      }
    }
    .presentationDetents(editing == nil ? [.medium, .large] : [.large])
    .presentationDragIndicator(.visible)
    .task { _ = await model.load() }
    .sensoryFeedback(.success, trigger: model.lastAddedProgressNoteID) { _, saved in saved != nil }
  }

  private func refreshedNote(for original: ProgressNoteItem) -> some View {
    Section("Saved note") {
      if let saved = model.progressNotes.first(where: { $0.id == original.id }) {
        Text("We couldn’t confirm your edit. Compare this saved note with your draft below.")
        ProgressNoteEntry(note: saved, photoURL: protectedFiles?.photoURL(for: saved, thumb: ArtworkThumb.gallery))
        if saved.image?.nonEmpty == original.image?.nonEmpty,
          saved.content == original.content, saved.date.prefix(10) == original.date.prefix(10) {
          Button("Keep editing") {
            Task {
              await model.clearUnresolvedWriteRecovery()
              editErrorMessage = nil
            }
          }
        }
      } else {
        Text("The note is no longer available. You can copy your caption before closing.")
        if !content.isEmpty { Text(verbatim: content) }
      }
    }
    .textSelection(.enabled)
  }

  /// A fixed 4:5 frame, so preparing and the finished preview never move the form.
  private var photoPreview: some View {
    ZStack {
      RoundedRectangle(cornerRadius: Theme.Radius.medium)
        .fill(theme.muted.opacity(0.45))
      if let previewImage {
        Image(uiImage: previewImage)
          .resizable()
          .scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
          .transition(.opacity)
          .accessibilityLabel("Selected progress photo")
          .accessibilityIdentifier("detail.progress.notePhoto")
      } else {
        ProgressView("Preparing photo…")
          .transition(.opacity)
      }
    }
    .aspectRatio(4 / 5, contentMode: .fit)
    .frame(maxHeight: dynamicTypeSize.isAccessibilitySize ? 440 : 320)
    .frame(maxWidth: .infinity)
    .animation(Theme.motion, value: previewImage)
  }

  private var canSubmit: Bool {
    photoErrorMessage == nil && (editing == nil || hasUnsavedChanges)
      && (hasSavedPhoto || processedPhoto != nil || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  private func prepareSelectedPhoto() async {
    guard let selectedItem else { return }
    await preparePhoto { try await DetailPhotoProcessor.process(item: selectedItem) }
  }

  private func preparePhoto(_ work: () async throws -> ProcessedDetailPhoto) async {
    isPreparingPhoto = true
    photoErrorMessage = nil
    editErrorMessage = nil
    model.mutationErrorMessage = nil
    originalPhoto = nil
    processedPhoto = nil
    previewImage = nil
    AccessibilityNotification.Announcement("Preparing photo").post()
    defer { isPreparingPhoto = false }
    do {
      let photo = try await work()
      try Task.checkCancellation()
      originalPhoto = photo
      processedPhoto = photo
      previewImage = await Task.detached(priority: .userInitiated) {
        UIImage(data: photo.data)
      }.value
    } catch {
      guard let message = DetailPhotoProcessingError.message(for: error) else { return }
      photoErrorMessage = message
      self.selectedItem = nil
    }
  }

  private var selectedDay: String {
    date ?? initialDay ?? DetailDateOnly.string(from: .now, timeZone: accountTimeZone)
  }

  private var pickerDate: Binding<Date> {
    Binding(
      get: { DetailDateOnly.date(selectedDay, timeZone: pickerTimeZone) ?? .now },
      set: { date = DetailDateOnly.string(from: $0, timeZone: pickerTimeZone) })
  }

  private func submit() async {
    guard canSubmit, !isPreparingPhoto, !isSaving, model.unresolvedWriteState == nil,
      let savedDate = DetailDateOnly.date(selectedDay)
    else { return }
    isSubmitting = true
    defer { isSubmitting = false }
    if let editing {
      editErrorMessage = await model.updateProgressNote(
        editing, content: content, date: savedDate, photo: processedPhoto)
      guard editErrorMessage == nil else { return }
      await onCollectionChanged()
      AccessibilityNotification.Announcement("Progress note updated").post()
      dismiss()
      return
    }
    AccessibilityNotification.Announcement(
      processedPhoto == nil ? "Adding progress note" : "Uploading photo"
    ).post()
    if await model.addProgressNote(content: content, date: savedDate, photo: processedPhoto) {
      await onCollectionChanged()
      AccessibilityNotification.Announcement(
        processedPhoto == nil ? "Progress note added" : "Photo added"
      ).post()
      dismiss()
    } else if model.unresolvedWriteState == .refreshed {
      AccessibilityNotification.Announcement(
        processedPhoto == nil
          ? "Progress notes refreshed. Review them before adding another note."
          : "Progress notes and photos refreshed. Review them before adding another note."
      ).post()
    }
  }

  private func refreshUploadStatus() async {
    guard !isSaving, model.unresolvedWriteState == .needsRefresh else { return }
    isSubmitting = true
    defer { isSubmitting = false }
    AccessibilityNotification.Announcement("Refreshing progress note status").post()
    if await model.refreshUnresolvedWriteStatus() {
      await onCollectionChanged()
      AccessibilityNotification.Announcement(
        processedPhoto == nil ? "Progress notes refreshed" : "Progress notes and photos refreshed"
      ).post()
    }
  }
}

private struct ProgressNoteDrawer: ViewModifier {
  @Environment(FormDrawer.self) private var formDrawer
  @Binding var editor: LibraryItemDetailModel?
  let onDismiss: () -> Void
  let onCollectionChanged: @MainActor @Sendable (LibraryItemDetailModel) async -> Void

  func body(content: Content) -> some View {
    content.onChange(of: editor.map(ObjectIdentifier.init)) { _, _ in
      guard let editor else { return }
      let accepted = formDrawer.present(detents: [.medium, .large], onDismiss: {
        self.editor = nil
        onDismiss()
      }) {
        ProgressNoteEditor(model: editor, onCollectionChanged: {
          await onCollectionChanged(editor)
        })
      }
      if !accepted { self.editor = nil }
    }
  }
}

extension View {
  func progressNoteDrawer(
    editor: Binding<LibraryItemDetailModel?>,
    onDismiss: @escaping () -> Void = {},
    onCollectionChanged: @escaping @MainActor @Sendable (LibraryItemDetailModel) async -> Void
  ) -> some View {
    modifier(ProgressNoteDrawer(
      editor: editor, onDismiss: onDismiss, onCollectionChanged: onCollectionChanged))
  }
}
