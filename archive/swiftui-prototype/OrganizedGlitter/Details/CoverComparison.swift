import SwiftUI

/// Keep both photos in view before someone replaces a saved cover.
struct CoverComparison: View {
  enum Proposal: Equatable, Sendable {
    case file(URL)
    case photo(ProcessedDetailPhoto)
    case remove
  }

  let collection: String
  let recordID: String
  let filename: String?
  let proposal: Proposal

  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var thumbnail: RemoteArtworkImage?
  @State private var previewFailed = false

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
    layout {
      column("Saved cover") {
        if let filename = filename?.nonEmpty {
          let url = protectedFiles?.url(collection: collection, recordID: recordID, filename: filename)
          RemoteArtwork(url: url, maxPixelDimension: 480) { phase in
            switch phase {
            case .success(let image): image.resizable().scaledToFit().accessibilityHidden(true)
            case .empty where url != nil: ProgressView()
            default: Text("Preview unavailable")
            }
          }
        } else { Text("No cover") }
      }
      column("Your draft") {
        if proposal == .remove {
          Text("No cover")
        } else if let thumbnail {
          Image(decorative: thumbnail.cgImage, scale: 1).resizable().scaledToFit()
        } else if previewFailed {
          Text("Preview unavailable")
        } else { ProgressView() }
      }
    }
    .task(id: proposal) {
      thumbnail = nil
      previewFailed = false
      guard proposal != .remove else { return }
      let image = await Task.detached(priority: .userInitiated) { [proposal] in
        try? proposal.preview()
      }.value
      guard !Task.isCancelled else { return }
      thumbnail = image
      previewFailed = image == nil
    }
  }

  private func column(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(spacing: 6) {
      Text(title).font(.karla(.subheadline))
      content().frame(maxWidth: .infinity, maxHeight: 160)
    }
    .accessibilityElement(children: .combine)
  }
}

private extension CoverComparison.Proposal {
  nonisolated func preview() throws -> RemoteArtworkImage? {
    let data: Data
    switch self {
    case .file(let url): data = try Data(contentsOf: url, options: .mappedIfSafe)
    case .photo(let photo): data = photo.data
    case .remove: return nil
    }
    return try RemoteArtworkLoader.downsample(data: data, maxPixelDimension: 480)
  }
}
