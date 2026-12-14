import SwiftUI

struct StatsView: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.horizontalSizeClass) private var sizeClass

  let library: LibrarySession
  let verticals: VerticalPreferences
  let openFinish: (LibraryItem) -> Void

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
    .task(id: LoadID(library: ObjectIdentifier(library), selection: selection, refresh: refreshID)) {
      if let selection {
        await model.load(library: library, selection: selection)
      } else {
        model.clear()
      }
    }
    .refreshable {
      if let selection { await model.load(library: library, selection: selection) }
    }
  }

  @ViewBuilder
  private func reportContent(_ selection: StatsSelection) -> some View {
    let filters = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 12))
    filters {
      if CraftScope.options(for: verticals).count > 1 {
        Picker("Craft", selection: $craft) {
          ForEach(CraftScope.options(for: verticals)) { scope in
            Text(scope.title).tag(scope)
          }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("stats.craft")
      }
      if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
      Menu {
        Picker("Completion period", selection: $time) {
          Text("All time").tag(StatsTimeScope.allTime)
          ForEach(availableYears, id: \.self) { year in
            Text(String(year)).tag(StatsTimeScope.year(year))
          }
        }
      } label: {
        Label(selection.time.title, systemImage: "calendar")
          .font(.karla(.body).weight(.semibold))
          .frame(minHeight: 44)
      }
      .disabled(model.needsConnection)
      .accessibilityLabel("Stats year, \(selection.time.title)")
      .accessibilityIdentifier("stats.year")
    }
    .tint(theme.pageAction)
    if let reports = model.reports(for: library, selection: selection) {
      if let error = model.errorMessage {
        AccessibleErrorLabel(message: error)
        retryButton
      }
      if model.isStale {
        Label("Showing the last server result", systemImage: "clock")
          .font(.karla(.footnote))
      }
      StatsCompletionChart(
        reports: reports, selection: selection, library: library, reportRevision: model.reportRevision,
        selectYear: { time = .year($0) }, openFinish: openFinish)
        .id(selection)
      Text("Library now")
        .font(.karla(.title2).weight(.bold))
        .accessibilityAddTraits(.isHeader)
      let layout = sizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
      layout {
        ForEach(reports) { report in
          VStack(alignment: .leading, spacing: 8) {
            Label(report.craft.title, systemImage: report.craft == .diamond ? "diamond" : "paintpalette")
              .font(.karla(.headline))
              .accessibilityAddTraits(.isHeader)
            ForEach(report.summary) { tile in
              StatsValueRow(label: tile.title, value: tile.value.formatted())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tile.title)
                .accessibilityValue(tile.value.formatted())
            }
            Divider()
            DisclosureGroup("All-time averages") {
              ForEach(report.timing.rows(for: report.craft)) { row in
                StatsValueRow(label: row.title, value: StatsValueRow.duration(row.days))
              }
            }
            .frame(minHeight: 44)
            collection(report)
          }
          .tint(theme.pageAction)
          .statsPanel()
        }
      }
      if let date = reports.compactMap({ StatsGeneratedTime.date(from: $0.generatedAt) }).min() {
        Text("Updated \(date.formatted(.relative(presentation: .numeric)))")
          .font(.karla(.footnote))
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

  private func collection(_ report: StatsReport) -> some View {
    DisclosureGroup("Collection breakdown") {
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
    .frame(minHeight: 44)
  }
}
