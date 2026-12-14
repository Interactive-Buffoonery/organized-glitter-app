import SwiftUI
import UIKit

struct PageToolRow: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize

  let title: String
  let icon: String
  let action: String
  let identifier: String
  let open: () -> Void

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 12))
    layout {
      Label(title, systemImage: icon)
        .font(.karla(.headline))
        .foregroundStyle(theme.cardForeground)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: open) {
        Text(action)
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(action) \(title.lowercased())")
      .accessibilityIdentifier(identifier)
    }
  }
}

struct ColoringPageColorsSummary: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme

  let keys: ColorKeysModel
  let reference: ColorReferenceModel
  let open: () -> Void

  var body: some View {
    let hasContent = !keys.keys.isEmpty || reference.sheets.records.values.contains {
      !$0.photos.isEmpty || $0.notes.nonEmpty != nil
    }
    let keysFailed = keys.loadState == .failed || keys.loadState == .unavailable
    let referenceFailed = reference.loadError != nil
    VStack(alignment: .leading, spacing: 8) {
      PageToolRow(title: "Colors", icon: "paintpalette",
        action: keys.keys.count > 4 ? "View all" : hasContent ? "Edit" : "Add",
        identifier: "detail.page.colors", open: open)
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
      ForEach(ColorReferenceKind.allCases, id: \.self) { kind in
        if let record = reference.sheets.records[kind], !record.photos.isEmpty || record.notes.nonEmpty != nil {
          referencePreview(kind, record: record)
        }
      }
      if !keys.keys.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145))], spacing: 0) {
          ForEach(keys.keys.prefix(4)) { key in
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
    }
    .task { if keys.loadState == .idle { await keys.load() } }
    .task { if !reference.isLoaded { await reference.load() } }
  }

  private func referencePreview(_ kind: ColorReferenceKind, record: ColorReferenceRecord) -> some View {
    let photos = record.detailPhotos(using: protectedFiles, thumb: "320x320f")
    let title = reference.supportsSwatches ? kind.title : "Swatches"
    let count = record.photos.count
    let description = count == 1 ? "1 photo" : "\(count) photos"
    return Button {
      reference.select(kind)
      open()
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        if reference.supportsSwatches || photos.isEmpty || count > 4 {
          Text(count == 0 ? title : "\(title) · \(description)")
            .font(.karla(.subheadline).weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
        }
        if !photos.isEmpty {
          HStack(spacing: 8) {
            ForEach(photos.prefix(4)) { photo in
              DetailPhotoTile(photo: photo, contentMode: .fill, maxPixelDimension: 320)
                .frame(width: 56, height: 56)
            }
          }
        }
        if let notes = record.notes.nonEmpty {
          Text(notes).font(.karla(.subheadline)).lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(count == 0 ? title : "\(title), \(description)")
    .accessibilityValue(record.notes)
    .accessibilityIdentifier("detail.page.colors.\(kind.rawValue)")
  }
}

struct ColoringPageColors: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme

  let bookLabel: String
  let keys: ColorKeysModel
  let reference: ColorReferenceModel

  @State private var entry: ColorKeyEntryTarget?

  var body: some View {
    let photos = reference.reference?.detailPhotos(using: protectedFiles, thumb: "640x0") ?? []
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          Text(bookLabel)
            .font(.karla(.subheadline))
            .foregroundStyle(theme.pageSecondaryForeground)
          ColorKeysSection(model: keys, entry: $entry, onEdit: { id in
            Task { @MainActor in
              await Task.yield()
              proxy.scrollTo(id, anchor: .top)
            }
          }, bookLabel: bookLabel) {
            ColorReferenceSection(model: reference, photos: photos)
          }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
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
