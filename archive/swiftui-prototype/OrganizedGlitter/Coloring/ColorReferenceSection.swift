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
        accessibilityLabel: kind == "strip" ? "Color strip photo \(index + 1)" : "Swatch photo \(index + 1)")
    }
  }
}

struct ColorReferenceSection: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.dynamicTypeSize) private var typeSize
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
        if model.supportsSwatches || model.selectedKind == .swatch {
          if typeSize.isAccessibilitySize {
            sheetPicker.pickerStyle(.menu)
          } else {
            sheetPicker.pickerStyle(.segmented)
          }
          if !model.supportsSwatches {
            Text("Swatches aren’t available on this server. Your color strip is still available.")
          }
        }
        gallery
        if photoCount < ColorReferenceRecord.maxPhotos {
          Button("Add photos", systemImage: "plus") { isUploading = true }
            .disabled(!canEdit)
            .accessibilityIdentifier("colorReference.addPhotos")
        } else {
          Text(model.isStrip ? "This color strip has 100 photos." : "This page has 100 swatch photos.")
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
    .confirmationDialog(model.isStrip ? "Remove this color strip photo?" : "Remove this swatch photo?",
      isPresented: Binding(
        get: { removing != nil }, set: { if !$0 { removing = nil } }
      ), titleVisibility: .visible, presenting: removing
    ) { photo in
      Button("Remove photo", role: .destructive) {
        guard canEdit else { return }
        Task { _ = await model.save(.remove(filename: photo.id)) }
      }
      .accessibilityIdentifier("colorReference.confirmRemove")
    }
  }

  private var sheetPicker: some View {
    Picker("Color reference", selection: Binding(
      get: { model.selectedKind }, set: { model.select($0) }
    )) {
      ForEach(ColorReferenceKind.allCases, id: \.self) { kind in
        let count = model.sheets.records[kind]?.photos.count ?? 0
        let summary = count == 1 ? "1 photo" : "\(count) photos"
        Text(count == 0 ? kind.title : "\(kind.title) (\(count))")
          .accessibilityLabel("\(kind.title), \(summary)")
          .tag(kind)
      }
    }
    .disabled(isEditing || isUploading || removing != nil || model.isSaving || model.isLoading
      || model.needsRefresh || model.uploadUncertain)
    .accessibilityIdentifier("colorReference.kind")
  }

  private var photoCount: Int { model.reference?.photos.count ?? 0 }

  @ViewBuilder
  private var gallery: some View {
    if photos.isEmpty {
      Text(model.isStrip ? "No color strip photo yet" : "No swatch photo yet")
        .foregroundStyle(theme.pageSecondaryForeground)
    } else {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], spacing: 12) {
        ForEach(photos) { photo in
          VStack(alignment: .leading, spacing: 0) {
            DetailPhotoTile(photo: photo, contentMode: .fit, maxPixelDimension: 1_280)
              .frame(maxWidth: .infinity)
              .frame(height: horizontalSizeClass == .regular ? 288 : 224)
              .photoViewerSource(photo.id, accessibilityLabel: "Open \(photo.accessibilityLabel.lowercased())")
              .accessibilityIdentifier("colorReference.photo.\(photo.id)")
            Button("Remove \(photo.accessibilityLabel.lowercased())", systemImage: "trash", role: .destructive) {
              removing = photo
            }
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            .disabled(!canEdit)
            .accessibilityIdentifier("colorReference.remove.\(photo.id)")
          }
        }
      }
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
      .navigationTitle(model.isStrip ? "Add color strip photos" : "Add swatch photos")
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
