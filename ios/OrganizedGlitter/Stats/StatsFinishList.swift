import SwiftUI

struct StatsFinishList: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize

  let library: LibrarySession
  let month: StatsMonth
  let craft: CraftScope
  let openFinish: (LibraryItem) -> Void

  @State private var finishes: [StatsFinish]?
  @State private var errorMessage: String?
  @State private var attempt = 0
  @State private var limit = 5

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let errorMessage {
        AccessibleErrorLabel(message: errorMessage)
        Button("Retry finishes") { attempt += 1 }
          .buttonStyle(QuietActionStyle())
      } else if let finishes {
        if finishes.isEmpty {
          Text("No finishes to show. Pull down to refresh stats.")
            .font(.karla(.subheadline))
            .foregroundStyle(theme.mutedForeground)
        }
        ForEach(finishes.prefix(limit)) { finish in
          if finish.id != finishes.first?.id { Divider() }
          if let item = library.items.first(where: { $0.localRecordKey == finish.item.localRecordKey }) {
            Button { openFinish(item) } label: {
              HStack(spacing: 6) {
                row(finish)
                Image(systemName: "chevron.right")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(theme.pageAction)
                  .accessibilityHidden(true)
              }
              .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("stats.finish.\(finish.id)")
          } else {
            row(finish)
          }
        }
        if finishes.count > limit {
          Button("Show more finishes") { limit += 10 }
            .buttonStyle(QuietActionStyle())
        }
      } else {
        ProgressView("Loading finishes")
          .frame(maxWidth: .infinity, minHeight: 64)
      }
    }
    .task(id: attempt) {
      errorMessage = nil
      do {
        let results = try await library.statsFinishes(in: month, craft: craft)
        try Task.checkCancellation()
        finishes = results
      } catch APIError.cancelled, is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        errorMessage = error.userMessage(
          permission: "Finishes are unavailable for this account.",
          offline: "Reconnect to see this month’s finishes.",
          fallback: "Couldn’t load this month’s finishes.")
      }
    }
  }

  private func row(_ finish: StatsFinish) -> some View {
    let layout = typeSize >= .xxLarge
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
    return layout {
      LibraryThumbnail(item: finish.item, library: library, maxPixelDimension: 240)
        .frame(width: 48, height: 60)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(finish.item.title).font(.karla(.body).weight(.semibold))
        if !finish.detail.isEmpty {
          Text(finish.detail)
            .foregroundStyle(theme.mutedForeground)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: typeSize >= .xxLarge ? .leading : .trailing, spacing: 3) {
        Text(DetailDateOnly.formatted(finish.day) ?? finish.day)
          .fontWeight(.medium)
        if let days = finish.duration {
          Text(days == 0 ? "Same day" : days == 1 ? "1 day" : "\(days) days")
            .foregroundStyle(theme.mutedForeground)
        }
      }
      .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
    }
    .font(.karla(.subheadline))
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }
}
