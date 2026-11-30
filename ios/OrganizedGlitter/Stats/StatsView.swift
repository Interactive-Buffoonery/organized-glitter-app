import SwiftUI

struct StatsView: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.horizontalSizeClass) private var sizeClass

  let library: LibrarySession
  let verticals: VerticalPreferences

  @State private var model = StatsLoadModel()
  @State private var craft = CraftScope.all
  @State private var time = StatsTimeScope.year(StatsTimeScope.currentYear)
  @State private var refreshID = 0

  private struct LoadID: Equatable {
    let library: ObjectIdentifier
    let selection: StatsSelection?
    let refresh: Int
  }

  private var selection: StatsSelection? {
    craft.available(in: verticals).map { StatsSelection(craft: $0, time: time) }
  }

  private var columns: [GridItem] {
    let count = dynamicTypeSize.isAccessibilitySize ? 1 : sizeClass == .regular ? 3 : 2
    return Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: count)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.Spacing.md) {
        if sizeClass == .regular {
          Text("Stats")
            .font(.caveat(size: 44))
            .accessibilityAddTraits(.isHeader)
        }
        if let selection {
          reportContent(selection)
        } else {
          ContentUnavailableView(
            "No crafts enabled", systemImage: "chart.bar",
            description: Text("Enable diamond art or coloring in Account to see stats."))
        }
      }
      .foregroundStyle(theme.foreground)
      .padding()
      .frame(maxWidth: 900, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .background { theme.themedBackground.ignoresSafeArea() }
    .navigationTitle("Stats")
    .toolbar(removing: sizeClass == .regular ? .title : nil)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        if let selection {
          Menu {
            Picker("Time scope", selection: $time) {
              Text("All time").tag(StatsTimeScope.allTime)
              ForEach(availableYears, id: \.self) { year in
                Text(String(year)).tag(StatsTimeScope.year(year))
              }
            }
          } label: {
            Label(selection.time.title, systemImage: "calendar")
          }
          .disabled(model.needsConnection)
          .accessibilityLabel("Stats year, \(selection.time.title)")
          .accessibilityIdentifier("stats.year")
        }
      }
    }
    .task(id: LoadID(library: ObjectIdentifier(library), selection: selection, refresh: refreshID)) {
      if let selection {
        await model.load(library: library, selection: selection)
      } else {
        model.clear()
      }
    }
    .onDisappear { model.clear() }
    .refreshable {
      if let selection { await model.load(library: library, selection: selection) }
    }
  }

  @ViewBuilder
  private func reportContent(_ selection: StatsSelection) -> some View {
    if CraftScope.options(for: verticals).count > 1 {
      Picker("Craft", selection: $craft) {
        ForEach(CraftScope.options(for: verticals)) { scope in
          Text(scope.title).tag(scope)
        }
      }
      .pickerStyle(.menu)
      .accessibilityIdentifier("stats.craft")
    }
    if let reports = model.reports(for: library, selection: selection) {
      if let error = model.errorMessage {
        AccessibleErrorLabel(message: error)
        retryButton
      }
      if model.isStale {
        Label("Showing the last server result", systemImage: "clock")
          .font(.karla(.footnote))
      }
      ForEach(reports) { report in
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
          Label(report.craft.title, systemImage: report.craft == .diamond ? "diamond" : "paintpalette")
            .font(.karla(.title2).weight(.semibold))
            .accessibilityAddTraits(.isHeader)
          tiles(report.summary, generatedAt: report.generatedAt)
          StatsCompletionChart(report: report)
          timing(report.timing.rows(for: report.craft))
          collection(report)
        }
      }
      Text("Stats include synced changes. Changes waiting to sync aren’t included.")
        .font(.karla(.footnote))
        .foregroundStyle(theme.pageSecondaryForeground)
    } else if model.isLoading || model.errorMessage == nil {
      ProgressView("Loading stats")
        .frame(maxWidth: .infinity, minHeight: 280)
    } else {
      ContentUnavailableView {
        Label(model.needsConnection ? "Stats need a connection" : "Couldn’t load stats",
          systemImage: model.needsConnection ? "wifi.slash" : "chart.bar")
          .font(.karla(.title2).weight(.semibold))
      } description: {
        Text(model.errorMessage ?? "Connect to load your server stats.")
      } actions: {
        retryButton
      }
      .frame(maxWidth: .infinity, minHeight: 280)
    }
  }

  private var retryButton: some View {
    Button("Retry") { refreshID &+= 1 }
      .buttonStyle(QuietActionStyle())
  }

  private var availableYears: [Int] {
    let currentYear = StatsTimeScope.currentYear
    let recent = max(1900, currentYear - 9)...currentYear
    let discovered = selection.flatMap { model.reports(for: library, selection: $0) }?
      .flatMap { $0.yearly.years.map(\.year) } ?? []
    return Set(Array(recent) + discovered + [time.year ?? currentYear])
      .filter { (1900...2100).contains($0) }.sorted(by: >)
  }

  private func tiles(_ tiles: [StatsTile], generatedAt: String) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.Spacing.md) {
        ForEach(tiles) { tile in
          VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(tile.title)
              .font(.karla(.subheadline))
              .fixedSize(horizontal: false, vertical: true)
            Text(tile.value, format: .number)
              .font(.karla(.title).weight(.semibold))
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(Theme.Spacing.md)
          .foregroundStyle(theme.cardForeground)
          .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(tile.title)
          .accessibilityValue(tile.value.formatted())
        }
      }
      if let date = StatsGeneratedTime.date(from: generatedAt) {
        Text("Updated \(date.formatted(.relative(presentation: .numeric)))")
          .font(.karla(.footnote))
          .foregroundStyle(theme.pageSecondaryForeground)
      } else {
        Text("Update time unavailable")
          .font(.karla(.footnote))
      }
    }
  }

  private func timing(_ rows: [StatsTimingRow]) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      Text("Average timing (all time)")
        .font(.karla(.headline))
        .accessibilityAddTraits(.isHeader)
      ForEach(rows) { row in
        StatsValueRow(label: row.title, value: StatsValueRow.duration(row.days))
      }
    }
    .statsPanel()
  }

  private func collection(_ report: StatsReport) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      Text("Collection breakdown (all time)")
        .font(.karla(.headline))
        .accessibilityAddTraits(.isHeader)
      if report.craft == .diamond {
        StatsValueRow(label: "Most common size", value: report.mostCommonSize ?? "No data")
      }
      let populated = report.collection.filter { !$0.counts.isEmpty }
      if populated.isEmpty {
        Text("No collection data yet")
          .foregroundStyle(theme.mutedForeground)
      }
      ForEach(populated) { group in
        DisclosureGroup(group.title) {
          ForEach(group.counts.indices, id: \.self) { index in
            let entry = group.counts[index]
            StatsValueRow(label: entry.label, value: entry.count.formatted())
          }
        }
      }
    }
    .font(.karla(.body))
    .statsPanel()
  }
}
