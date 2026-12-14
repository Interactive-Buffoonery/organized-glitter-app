import SwiftUI

struct LibraryGalleryCard: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let item: LibraryItem
  let imageURL: URL?
  var mode: LibraryViewMode = .covers
  var sortField: LibrarySort.Field?
  var timeZone: TimeZone = .current
  /// Shelves and status filters already name the status.
  var showsStatus = true
  var hidesMysteryAnswer = false

  private var displayTitle: String {
    if hidesMysteryAnswer, case .page(let page) = item { return "Page \(page.pageNumber)" }
    return item.title
  }

  var body: some View {
    let metadata = LibraryItemMetadata(item: item, mode: mode, sortField: sortField, timeZone: timeZone)
    let dateLabel = dateLabel(metadata)
    Group {
      if mode == .list {
        if dynamicTypeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: 8) {
            artwork.frame(width: 52)
            listText(metadata)
          }
        } else {
          HStack(alignment: .center, spacing: 10) {
            artwork.frame(width: 52)
            listText(metadata)
          }
        }
      } else {
        VStack(alignment: .leading, spacing: mode == .compact ? 4 : 8) {
          artwork
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 420 : .infinity)
          VStack(alignment: .leading, spacing: 4) {
            Text(displayTitle)
              .font(.karla(mode == .compact ? .footnote : .headline).weight(.semibold))
            if mode == .covers {
              metadataText(metadata.maker)
              if case .book(let book) = item {
                ProgressView(value: Double(max(0, min(book.completedPages ?? 0, book.totalPages))),
                  total: Double(max(1, book.totalPages)))
                  .tint(theme.pageAction)
                  .padding(.top, 4)
              }
              metadataText(metadata.specifications)
              metadataText(dateLabel)
            }
          }
          if showsStatus {
            LibraryItemStatus(item: item, compact: mode == .compact)
          }
          if mode == .compact {
            metadataText(metadata.lifecycle.isEmpty ? metadata.specifications : metadata.lifecycle)
          }
        }
      }
    }
    .foregroundStyle(theme.foreground)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(hidesMysteryAnswer
      ? [displayTitle, "Mystery", metadata.maker, metadata.specifications, item.statusLabel]
        .filter { !$0.isEmpty }.joined(separator: ", ")
      : metadata.accessibilityLabel(for: item, dateLabel: dateLabel))
  }

  private func dateLabel(_ metadata: LibraryItemMetadata) -> String {
    guard mode == .covers, case .diamond(let project) = item,
      sortField?.missingDateLabel == nil, sortField != .added
    else { return metadata.lifecycle }
    return LibraryItemMetadata.coverDate(for: project, timeZone: timeZone)
  }

  @ViewBuilder
  private var artwork: some View {
    if hidesMysteryAnswer, case .page(let page) = item {
      MysteryPagePlaceholder(pageNumber: page.pageNumber)
    } else {
      CoverArtwork(item: item, url: imageURL)
    }
  }

  private func listText(_ metadata: LibraryItemMetadata) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(displayTitle).font(.karla(.subheadline).weight(.semibold))
          Spacer(minLength: 0)
          if showsStatus { LibraryItemStatus(item: item) }
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(displayTitle).font(.karla(.subheadline).weight(.semibold))
          if showsStatus { LibraryItemStatus(item: item) }
        }
      }
      metadataText(metadata.maker)
      metadataText(metadata.detailLine)
    }
  }

  @ViewBuilder
  private func metadataText(_ value: String) -> some View {
    if !value.isEmpty {
      Text(value)
        .font(.karla(mode == .compact ? .caption : .footnote))
        .foregroundStyle(theme.pageSecondaryForeground)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

private struct LibraryItemStatus: View {
  @Environment(\.colorScheme) private var colorScheme
  let item: LibraryItem
  var compact = false

  var body: some View {
    let palette = DetailStatusAppearance.palette(for: item.status, colorScheme: colorScheme)
    Text("\(Text(Image(systemName: compact ? "circle.fill" : item.statusSystemImage))) \(item.statusLabel)")
      .font(.karla(.caption2).weight(.semibold))
      .foregroundStyle(compact
        ? DetailStatusAppearance.hue(for: item.status, colorScheme: colorScheme)
        : palette.foreground)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, compact ? 0 : 6)
      .padding(.vertical, compact ? 0 : 3)
      .background(compact ? Color.clear : palette.background, in: .capsule)
  }
}
