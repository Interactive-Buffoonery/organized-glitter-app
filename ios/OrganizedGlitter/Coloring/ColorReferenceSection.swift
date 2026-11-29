import PhotosUI
import SwiftUI
import UIKit

extension ColorReferenceRecord {
  @MainActor
  func detailPhotos(using access: ProtectedFileAccess?, thumb: String) -> [DetailPhoto] {
    guard let access else { return [] }
    return photos.enumerated().compactMap { index, filename in
      guard !filename.isEmpty,
        let thumbnail = access.url(collection: Self.collection, recordID: id, filename: filename, thumb: thumb),
        let original = access.url(collection: Self.collection, recordID: id, filename: filename)
      else { return nil }
      return DetailPhoto(id: filename, url: thumbnail, fullSizeURL: original,
        accessibilityLabel: "Swatch photo \(index + 1)")
    }
  }
}

struct ColorReferenceSection: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme

  let model: ColorReferenceModel
  let photos: [DetailPhoto]

  @State private var isUploading = false
  @State private var isEditing = false
  @State private var notes = ""
  @State private var baseline = ""
  @State private var removing: DetailPhoto?

  private var canEdit: Bool { connectionAvailable && model.canEdit }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Swatch photos and notes")
        .font(.karla(.title3).weight(.semibold))
        .accessibilityAddTraits(.isHeader)

      if !model.isLoaded && model.loadError == nil {
        ProgressView("Loading color reference…")
      }

      if let error = model.loadError {
        AccessibleErrorLabel(message: error)
      }
      if let error = model.saveError, !isUploading {
        AccessibleErrorLabel(message: error)
      }
      if model.loadError != nil || model.needsRefresh {
        Button("Refresh color reference", systemImage: "arrow.clockwise") {
          Task { await model.load() }
        }
        .disabled(model.isLoading || !connectionAvailable)
      }

      if model.isLoaded {
        gallery
        if photoCount < ColorReferenceRecord.maxPhotos {
          Button("Add photos", systemImage: "plus") { isUploading = true }
            .disabled(!canEdit)
            .accessibilityIdentifier("colorReference.addPhotos")
        } else {
          Text("This page has 100 swatch photos.")
            .foregroundStyle(theme.pageSecondaryForeground)
        }
        notesEditor
      }
      NeedsConnectionHint()
    }
    .sheet(isPresented: $isUploading, onDismiss: {
      if model.uploadUncertain {
        model.discardUpload()
        Task { await model.load() }
      }
    }) {
      ColorReferenceUpload(model: model, slots: ColorReferenceRecord.maxPhotos - photoCount)
    }
    .confirmationDialog("Remove this swatch photo?", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }
    ), titleVisibility: .visible, presenting: removing) { photo in
      Button("Remove photo", role: .destructive) {
        guard canEdit else { return }
        Task { _ = await model.save(.remove(filename: photo.id)) }
      }
      .accessibilityIdentifier("colorReference.confirmRemove")
    }
  }

  private var photoCount: Int { model.reference?.photos.count ?? 0 }

  @ViewBuilder
  private var gallery: some View {
    if photos.isEmpty {
      Text("No photo of the strip yet")
        .foregroundStyle(theme.pageSecondaryForeground)
    } else {
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: 12) {
          ForEach(photos) { photo in
            VStack(spacing: 0) {
              DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: 320)
                .frame(width: 104, height: 104)
                .photoViewerSource(photo.id, accessibilityLabel: "Open \(photo.accessibilityLabel)")
              Button("Remove \(photo.accessibilityLabel.lowercased())", systemImage: "trash", role: .destructive) {
                removing = photo
              }
              .labelStyle(.iconOnly)
              .frame(minHeight: 44)
              .disabled(!canEdit)
              .accessibilityIdentifier("colorReference.remove.\(photo.id)")
            }
          }
        }
      }
      .scrollIndicators(.hidden)
    }
  }

  @ViewBuilder
  private var notesEditor: some View {
    if isEditing {
      TextField("Color notes", text: $notes, axis: .vertical)
        .lineLimit(3...10)
        .textFieldStyle(.roundedBorder)
        .disabled(model.isSaving)
        .accessibilityIdentifier("colorReference.notes")
      if notes.utf16.count > ColorReferenceRecord.maxNoteLength {
        AccessibleErrorLabel(message: "Notes are too long.")
      }
      HStack {
        Button("Cancel") { isEditing = false }
          .disabled(model.isSaving)
        Button("Save note") {
          Task {
            if await model.save(.notes(notes, baseline: baseline)) { isEditing = false }
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canEdit || notes == baseline || notes.utf16.count > ColorReferenceRecord.maxNoteLength)
        .accessibilityIdentifier("colorReference.saveNote")
      }
    } else {
      if let saved = model.reference?.notes, !saved.isEmpty {
        Text(saved).fixedSize(horizontal: false, vertical: true)
      }
      Button(model.reference?.notes.isEmpty == false ? "Edit note" : "Add note") {
        baseline = model.reference?.notes ?? ""
        notes = baseline
        isEditing = true
      }
      .disabled(!canEdit)
      .accessibilityIdentifier("colorReference.editNote")
    }
  }
}

private struct ColorReferenceUpload: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.connectionAvailable) private var connectionAvailable

  let model: ColorReferenceModel
  let slots: Int

  private struct SelectedPhoto: Identifiable {
    let id = UUID()
    let file: ProcessedDetailPhoto
  }

  @State private var photos: [SelectedPhoto] = []
  @State private var selection: [PhotosPickerItem] = []
  @State private var cameraImage: UIImage?
  @State private var isTakingPhoto = false
  @State private var isPreparing = false
  @State private var errorMessage: String?
  @State private var requestID = UUID()

  private var selectionDisabled: Bool {
    isPreparing || model.isSaving || model.uploadUncertain || !connectionAvailable
  }

  var body: some View {
    NavigationStack {
      Form {
        if !photos.isEmpty {
          ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
              ForEach(photos) { photo in
                VStack {
                  if let image = UIImage(data: photo.file.data) {
                    Image(uiImage: image)
                      .resizable()
                      .scaledToFit()
                      .frame(width: 128, height: 128)
                      .accessibilityHidden(true)
                  }
                  Button("Remove selected photo", systemImage: "trash", role: .destructive) {
                    photos.removeAll { $0.id == photo.id }
                    requestID = UUID()
                  }
                  .labelStyle(.iconOnly)
                  .frame(minHeight: 44)
                  .disabled(selectionDisabled)
                }
              }
            }
          }
        }
        if photos.count < slots {
          PhotosPicker(selection: $selection, maxSelectionCount: max(1, slots - photos.count), matching: .images) {
            Label("Choose photos", systemImage: "photo.on.rectangle")
          }
          .disabled(selectionDisabled)
          if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button("Take photo", systemImage: "camera") { isTakingPhoto = true }
              .disabled(selectionDisabled)
          }
        }

        if isPreparing { ProgressView("Preparing photos…") }
        if model.isSaving { ProgressView("Saving photos…") }
        if let message = errorMessage ?? model.saveError { AccessibleErrorLabel(message: message) }
        if model.uploadUncertain {
          Text("The upload could not be confirmed. Retry these photos or refresh the saved reference.")
        }
        NeedsConnectionHint()
      }
      .themedScrollBackground()
      .navigationTitle("Add swatch photos")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(model.uploadUncertain ? "Refresh saved photos" : "Cancel") {
            if !model.uploadUncertain { model.discardUpload() }
            dismiss()
          }
          .disabled(model.isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(model.uploadUncertain ? "Retry photos" : "Save photos") {
            errorMessage = nil
            Task {
              if await model.save(.upload(photos.map(\.file), requestID: requestID)) { dismiss() }
            }
          }
          .disabled(photos.isEmpty || isPreparing || !model.canEdit || !connectionAvailable)
        }
      }
      .interactiveDismissDisabled(model.isSaving || model.uploadUncertain)
      .fullScreenCover(isPresented: $isTakingPhoto, onDismiss: {
        guard let image = cameraImage else { return }
        cameraImage = nil
        Task { await prepare([image]) { try await DetailPhotoProcessor.process(image: $0) } }
      }) {
        CameraPicker { image in
          cameraImage = image
          isTakingPhoto = false
        }
      }
      .task(id: selection) {
        guard !selection.isEmpty else { return }
        await prepare(selection) { try await DetailPhotoProcessor.process(item: $0) }
        if !Task.isCancelled { selection = [] }
      }
    }
  }

  private func prepare<Input>(
    _ inputs: [Input], process: @MainActor (Input) async throws -> ProcessedDetailPhoto
  ) async {
    guard !isPreparing else { return }
    isPreparing = true
    defer { isPreparing = false }
    errorMessage = nil
    var bytes = photos.reduce(0) { $0 + $1.file.data.count }
    for input in inputs {
      guard photos.count < slots else { break }
      do {
        let photo = try await process(input)
        try Task.checkCancellation()
        guard bytes + photo.data.count <= ColorReferenceRecord.maxUploadBytes else {
          errorMessage = "Choose fewer photos for this upload, up to 190 MB at a time."
          break
        }
        bytes += photo.data.count
        photos.append(SelectedPhoto(file: photo))
        requestID = UUID()
      } catch {
        guard let message = DetailPhotoProcessingError.message(for: error) else { return }
        errorMessage = message
      }
    }
  }
}

struct PinnedColorStrip: View {
  @Environment(\.photoViewer) private var viewer

  let photos: [DetailPhoto]
  @Binding var index: Int

  var body: some View {
    if !photos.isEmpty {
      let position = min(index, photos.count - 1)
      let photo = photos[position]
      HStack(spacing: 4) {
        if photos.count > 1 {
          step("Previous strip photo", icon: "chevron.left", to: position - 1)
        }
        Button {
          viewer?.open(photo.id)
        } label: {
          DetailPhotoTile(photo: photo, contentMode: .fit, maxPixelDimension: 1_200)
            .frame(height: 78)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open color strip \(position + 1) of \(photos.count)")
        .accessibilityIdentifier("colorReference.pinnedStrip")
        if photos.count > 1 {
          step("Next strip photo", icon: "chevron.right", to: position + 1)
        }
      }
      .frame(maxWidth: 760)
      .padding(.horizontal, 20)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity)
      .background(.regularMaterial)
    }
  }

  private func step(_ title: String, icon: String, to next: Int) -> some View {
    Button(title, systemImage: icon) { index = next }
      .labelStyle(.iconOnly)
      .frame(minWidth: 44, minHeight: 44)
      .disabled(!photos.indices.contains(next))
  }
}
