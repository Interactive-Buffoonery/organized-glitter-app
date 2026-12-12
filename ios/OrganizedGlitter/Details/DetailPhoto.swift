import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct DetailPhoto: Identifiable, Hashable, Sendable {
  let id: String
  let url: URL
  let fullSizeURL: URL
  let accessibilityLabel: String
  var date: String? = nil
  var caption: String? = nil
}

struct DetailPhotoActions {
  let mainID: DetailPhoto.ID?
  let isEnabled: Bool
  let setMain: @MainActor (DetailPhoto.ID) -> Void
  let delete: @MainActor (DetailPhoto.ID) -> Void
  var setMainTitle = "Set as main photo"
}

struct DetailPhotoGallery: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let photos: [DetailPhoto]
  var actions: DetailPhotoActions? = nil

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(alignment: .top, spacing: 12) {
        ForEach(photos) { photo in
          VStack(alignment: .leading, spacing: 6) {
            DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: thumbnailSize * 3)
              .frame(width: thumbnailSize, height: thumbnailSize)
            if actions?.mainID == photo.id {
              Label("Main", systemImage: "star.fill")
                .font(.karla(.caption).weight(.semibold))
                .padding(6)
                .foregroundStyle(theme.cardForeground)
                .background(theme.card, in: .capsule)
                .accessibilityHidden(true)
            }
          }
            .photoViewerSource(
              photo.id, accessibilityLabel: "Open \(photo.accessibilityLabel) full screen"
                + (actions?.mainID == photo.id ? ", Main photo" : ""))
            .accessibilityIdentifier("detail.photo.\(photo.id)")
            .photoActions(actions, for: photo.id)
        }
      }
    }
    .scrollIndicators(.hidden)
    .accessibilityIdentifier("detail.photos")
  }

  private var thumbnailSize: CGFloat {
    dynamicTypeSize.isAccessibilitySize ? 160 : 104
  }
}

/// Square progress photos in a grid, like the web's contact sheet.
struct DetailPhotoContactSheet: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  let photos: [DetailPhoto]
  var actions: DetailPhotoActions?
  var pendingID: String?
  var highlightedID: String?

  var body: some View {
    LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columnCount),
      spacing: 6
    ) {
      ForEach(photos) { photo in
        DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: 480)
          .aspectRatio(1, contentMode: .fit)
          .photoViewerSource(photo.id, accessibilityLabel: "Open \(photo.accessibilityLabel) full screen")
          .photoActions(actions, for: photo.id)
          .savedEntryReveal(isPending: photo.id == pendingID, isHighlighted: photo.id == highlightedID)
          .id("photo-\(photo.id)")
      }
    }
    .accessibilityIdentifier("detail.photos")
  }

  private var columnCount: Int {
    if dynamicTypeSize.isAccessibilitySize { return 2 }
    return horizontalSizeClass == .regular ? 4 : 3
  }
}

extension View {
  @ViewBuilder
  fileprivate func photoActions(_ actions: DetailPhotoActions?, for id: DetailPhoto.ID) -> some View {
    if let actions {
      self
        .contextMenu {
          if actions.mainID != id {
            Button(actions.setMainTitle, systemImage: "star") { actions.setMain(id) }
              .disabled(!actions.isEnabled)
          }
          Button("Delete photo", systemImage: "trash", role: .destructive) { actions.delete(id) }
            .disabled(!actions.isEnabled)
        }
        .accessibilityActions {
          if actions.isEnabled {
            if actions.mainID != id {
              Button(actions.setMainTitle) { actions.setMain(id) }
            }
            Button("Delete photo") { actions.delete(id) }
          }
        }
    } else {
      self
    }
  }

  /// Asks before deleting the photo held in `photo`, clearing it when the alert closes.
  func photoDeleteConfirmation(
    _ photo: Binding<DetailPhoto.ID?>, isEnabled: Bool,
    onDelete: @escaping @MainActor (DetailPhoto.ID) -> Void
  ) -> some View {
    alert("Delete this photo?", isPresented: Binding(
      get: { photo.wrappedValue != nil }, set: { if !$0 { photo.wrappedValue = nil } }
    ), presenting: photo.wrappedValue) { id in
      Button("Delete photo", role: .destructive) { onDelete(id) }
        .disabled(!isEnabled)
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This can’t be undone.")
    }
  }

  /// Keeps a just-saved entry invisible until its sheet closes, then eases it in with a brief ring.
  func savedEntryReveal(isPending: Bool, isHighlighted: Bool) -> some View {
    modifier(SavedEntryReveal(isPending: isPending, isHighlighted: isHighlighted))
  }
}

private struct SavedEntryReveal: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.theme) private var theme

  let isPending: Bool
  let isHighlighted: Bool

  func body(content: Content) -> some View {
    content
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.medium)
          .strokeBorder(theme.primary, lineWidth: 3)
          .opacity(isHighlighted ? 1 : 0)
      }
      .scaleEffect(isPending && !reduceMotion ? 0.92 : 1)
      .opacity(isPending ? 0 : 1)
      .accessibilityHidden(isPending)
  }
}

struct DetailPhotoTile: View {
  @Environment(\.theme) private var theme

  let photo: DetailPhoto
  let contentMode: ContentMode
  let maxPixelDimension: CGFloat
  var cornerRadius: CGFloat = Theme.Radius.medium

  var body: some View {
    Color.clear
      .overlay {
        RemoteArtwork(url: photo.url, maxPixelDimension: maxPixelDimension) { phase in
          switch phase {
          case .success(let image):
            image
              .resizable()
              .aspectRatio(contentMode: contentMode)
              .accessibilityLabel(photo.accessibilityLabel)
          case .failure:
            placeholder(systemImage: "photo.badge.exclamationmark")
              .accessibilityLabel("Photo unavailable")
          case .empty:
            placeholder(systemImage: "photo")
              .overlay { ProgressView() }
              .accessibilityHidden(true)
          @unknown default:
            placeholder(systemImage: "photo")
              .accessibilityHidden(true)
          }
        }
      }
      .background(theme.muted.opacity(0.45))
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
      .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
  }

  private func placeholder(systemImage: String) -> some View {
    Rectangle()
      .fill(theme.muted)
      .overlay {
        Image(systemName: systemImage)
          .font(.karla(.title2))
          .foregroundStyle(theme.mutedForeground)
      }
  }
}

struct ProcessedDetailPhoto: Equatable, Sendable {
  let data: Data
  let fileName: String
  let contentType: String
}

enum DetailPhotoProcessingError: Error, Equatable {
  case inputTooLarge
  case unsupportedImage
  case outputTooLarge

  var message: String {
    switch self {
    case .inputTooLarge:
      "Choose an image smaller than 50 MB."
    case .unsupportedImage:
      "That image could not be read. Choose another photo."
    case .outputTooLarge:
      "That image could not be reduced below 5 MB."
    }
  }

  /// What to show when preparing a photo throws, or nil when it was cancelled.
  static func message(
    for error: Error, fallback: String = "That photo could not be prepared. Try another image."
  ) -> String? {
    switch error {
    case is CancellationError, APIError.cancelled: nil
    case let error as DetailPhotoProcessingError: error.message
    default: fallback
    }
  }
}

/// A prepared photo waiting in the crop editor.
struct CropSelection: Identifiable {
  let id = UUID()
  let photo: ProcessedDetailPhoto
}

enum DetailPhotoProcessor {
  static let maximumInputBytes = 50 * 1_024 * 1_024
  static let maximumOutputBytes = 5 * 1_024 * 1_024
  static let maximumPixelDimension = 2_048

  static func process(image: UIImage) async throws -> ProcessedDetailPhoto {
    let data = try await Task.detached(priority: .userInitiated) {
      guard let data = image.jpegData(compressionQuality: 0.95) else {
        throw DetailPhotoProcessingError.unsupportedImage
      }
      return data
    }.value
    return try await process(data: data, contentTypeIdentifier: UTType.jpeg.identifier)
  }

  static func process(item: PhotosPickerItem) async throws -> ProcessedDetailPhoto {
    guard let transfer = try await item.loadTransferable(type: SizedImageTransfer.self) else {
      throw DetailPhotoProcessingError.unsupportedImage
    }
    return try await process(
      data: transfer.data,
      contentTypeIdentifier: item.supportedContentTypes.first?.identifier
    )
  }

  static func process(
    data: Data,
    contentTypeIdentifier: String?,
    originalFileName: String? = nil
  ) async throws -> ProcessedDetailPhoto {
    guard data.count <= maximumInputBytes else {
      throw DetailPhotoProcessingError.inputTooLarge
    }

    let processingTask = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      return try processSynchronously(
        data: data,
        contentTypeIdentifier: contentTypeIdentifier,
        originalFileName: originalFileName
      )
    }
    return try await withTaskCancellationHandler {
      try await processingTask.value
    } onCancel: {
      processingTask.cancel()
    }
  }

  private static func processSynchronously(
    data: Data,
    contentTypeIdentifier: String?,
    originalFileName: String?
  ) throws -> ProcessedDetailPhoto {
    guard let source = CGImageSourceCreateWithData(
      data as CFData,
      [kCGImageSourceShouldCache: false] as CFDictionary
    ),
      CGImageSourceGetCount(source) > 0
    else {
      throw DetailPhotoProcessingError.unsupportedImage
    }

    let sourceType =
      contentTypeIdentifier.flatMap(UTType.init)
      ?? CGImageSourceGetType(source).flatMap { UTType($0 as String) }
    guard sourceType?.conforms(to: .image) == true else {
      throw DetailPhotoProcessingError.unsupportedImage
    }

    let preservePNG = sourceType?.conforms(to: .png) == true
    let dimensions = [2_048, 1_792, 1_536, 1_280, 1_024, 768, 512]

    for dimension in dimensions {
      try Task.checkCancellation()
      guard let image = thumbnail(from: source, maximumDimension: dimension) else {
        throw DetailPhotoProcessingError.unsupportedImage
      }

      if preservePNG,
        let encoded = encode(image: image, type: .png, quality: nil),
        encoded.count <= maximumOutputBytes
      {
        return ProcessedDetailPhoto(
          data: encoded,
          fileName: sanitizedBaseName(originalFileName) + ".png",
          contentType: UTType.png.preferredMIMEType ?? "image/png"
        )
      }

      for quality in stride(from: 0.9, through: 0.45, by: -0.1) {
        try Task.checkCancellation()
        if let encoded = encode(image: image, type: .jpeg, quality: quality),
          encoded.count <= maximumOutputBytes
        {
          return ProcessedDetailPhoto(
            data: encoded,
            fileName: sanitizedBaseName(originalFileName) + ".jpg",
            contentType: UTType.jpeg.preferredMIMEType ?? "image/jpeg"
          )
        }
      }
    }

    throw DetailPhotoProcessingError.outputTooLarge
  }

  private static func thumbnail(
    from source: CGImageSource,
    maximumDimension: Int
  ) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: min(maximumDimension, maximumPixelDimension),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private static func encode(
    image: CGImage,
    type: UTType,
    quality: Double?
  ) -> Data? {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data,
        type.identifier as CFString,
        1,
        nil
      )
    else {
      return nil
    }

    let properties = quality.map {
      [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary
    }
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return data as Data
  }

  private static func sanitizedBaseName(_ originalFileName: String?) -> String {
    let base = originalFileName?
      .split(separator: ".")
      .dropLast()
      .joined(separator: ".")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let sanitized = base?
      .unicodeScalars
      .map { allowed.contains($0) ? Character(String($0)) : "-" }
    let value = sanitized.map { String($0) }?.nonEmpty ?? "artwork"
    return String(value.prefix(60))
  }
}

struct SizedImageTransfer: Transferable {
  let data: Data

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { received in
      let size =
        try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= DetailPhotoProcessor.maximumInputBytes else {
        throw DetailPhotoProcessingError.inputTooLarge
      }
      return SizedImageTransfer(data: try Data(contentsOf: received.file))
    }
    DataRepresentation(importedContentType: .image) { data in
      guard data.count <= DetailPhotoProcessor.maximumInputBytes else {
        throw DetailPhotoProcessingError.inputTooLarge
      }
      return SizedImageTransfer(data: data)
    }
  }
}
