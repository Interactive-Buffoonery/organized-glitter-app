import SwiftUI
import UIKit

struct ColoringPageColorsSummary: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme

  let keys: ColorKeysModel
  let reference: ColorReferenceModel
  let open: () -> Void

  var body: some View {
    let count = reference.reference?.photos.count ?? 0
    let photos = reference.reference?.detailPhotos(using: protectedFiles, thumb: "320x320f") ?? []
    let hasContent = !keys.keys.isEmpty || count > 0 || reference.reference?.notes.nonEmpty != nil
    let keysFailed = keys.loadState == .failed || keys.loadState == .unavailable
    let referenceFailed = reference.loadError != nil
    VStack(alignment: .leading, spacing: 8) {
      Text("Colors")
        .font(.karla(.title3).weight(.semibold))
        .accessibilityAddTraits(.isHeader)
      if keysFailed || referenceFailed {
        AccessibleErrorLabel(message: "Couldn’t load the colors for this page.")
        Button("Try again") {
          Task {
            if keysFailed { await keys.load() }
            if referenceFailed { await reference.load() }
          }
        }
        .frame(minHeight: 44)
      } else if !hasContent, keys.loadState != .loaded || !reference.isLoaded {
        ProgressView("Loading colors…")
      }
      if !photos.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(photos.prefix(4)) { photo in
              DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: 320)
                .frame(width: 62, height: 62)
            }
            if count > 4 {
              Text("+\(count - 4)")
                .accessibilityLabel("\(count - 4) more swatch photos")
            }
          }
        }
        .scrollIndicators(.hidden)
      }
      if !keys.keys.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145))], spacing: 0) {
          ForEach(keys.keys) { key in
            Button(action: open) {
              ColorKeyRow(key: key, symbolSize: 25)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Open Colors")
          }
        }
        .environment(\.symbolRequestThumbnails, keys.requestThumbnails(using: protectedFiles))
        Text("\(keys.keys.filter { !$0.code.isEmpty }.count) of \(keys.keys.count) filled in")
          .font(.karla(.subheadline))
          .foregroundStyle(theme.pageSecondaryForeground)
        Button("Copy colors", systemImage: "doc.on.doc") {
          UIPasteboard.general.string = keys.copyText()
          AccessibilityNotification.Announcement("Copied colors").post()
        }
        .frame(minHeight: 44)
      }
      let isEmpty = !hasContent && keys.loadState == .loaded && reference.isLoaded && !referenceFailed
      Button(isEmpty ? "Track the colors used for this page" : "Edit colors",
        systemImage: "paintpalette", action: open)
        .frame(minHeight: 44)
        .accessibilityIdentifier("detail.page.colors")
    }
    .task { if keys.loadState == .idle { await keys.load() } }
    .task { if !reference.isLoaded { await reference.load() } }
  }
}

struct ColoringPageColors: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme

  let bookLabel: String
  let keys: ColorKeysModel
  let reference: ColorReferenceModel

  @State private var entry: ColorKeyEntryTarget?
  @State private var stripIndex = 0

  var body: some View {
    let photos = reference.reference?.detailPhotos(using: protectedFiles, thumb: "320x320f") ?? []
    let stripPhotos = reference.reference?.detailPhotos(using: protectedFiles, thumb: "0x240") ?? []
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          Text(bookLabel)
            .font(.karla(.subheadline))
            .foregroundStyle(theme.pageSecondaryForeground)
          ColorReferenceSection(model: reference, photos: photos)
          ColorKeysSection(model: keys, entry: $entry, onEdit: { id in
            Task { @MainActor in
              await Task.yield()
              proxy.scrollTo(id, anchor: .top)
            }
          }, bookLabel: bookLabel)
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
      }
      .safeAreaInset(edge: .top, spacing: 0) {
        if entry != nil {
          PinnedColorStrip(photos: stripPhotos, index: $stripIndex)
        }
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .background { theme.themedBackground.ignoresSafeArea() }
    .navigationTitle("Colors")
    .navigationBarTitleDisplayMode(.inline)
    .photoViewer(photos, library: reference.library, surface: .coloringPageColorReference)
    .task { await reference.load() }
    .task { await keys.load() }
    .refreshable {
      async let loadReference: Void = reference.load()
      async let loadKeys: Void = keys.load()
      _ = await (loadReference, loadKeys)
    }
  }
}

extension ColorKeysModel {
  func requestThumbnails(using access: ProtectedFileAccess?) -> [String: URL] {
    requests.compactMapValues { request in
      access?.url(collection: SymbolRequestRecord.collection, recordID: request.id,
        filename: request.photo, thumb: "96x96f")
    }
  }
}
