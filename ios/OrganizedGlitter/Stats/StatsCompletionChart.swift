import Charts
import SwiftUI

struct StatsCompletionChart: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .caption) private var tickWidth: CGFloat = 44
  @State private var availableTicks = 6

  let reports: [StatsReport]
  let selection: StatsSelection
  let library: LibrarySession
  let reportRevision: Int
  let selectYear: (Int) -> Void
  let openFinish: (LibraryItem) -> Void
  @State private var chosenMonth: Int?

  private struct Column: Identifiable {
    let id: Int
    let label: String
    let paintings: Int
    let pages: Int
    var total: Int { paintings + pages }
  }

  private var years: [Column] {
    let years = Set(reports.flatMap { $0.yearly.years.map(\.year) })
    return years.sorted().map { year in
      func count(_ craft: CraftScope) -> Int {
        reports.first { $0.craft == craft }?.yearly.years.first { $0.year == year }?.count ?? 0
      }
      return Column(id: year, label: String(year), paintings: count(.diamond), pages: count(.coloring))
    }
  }

  private var months: [Column] {
    let labels = StatsMonth.calendar.shortStandaloneMonthSymbols
    return (1...12).map { month in
      func count(_ craft: CraftScope) -> Int {
        reports.first { $0.craft == craft }?.monthly?.months.first { $0.month == month }?.count ?? 0
      }
      return Column(id: month, label: labels[month - 1], paintings: count(.diamond), pages: count(.coloring))
    }
  }

  var body: some View {
    let isAnnual = selection.time == .allTime
    let columns = isAnnual ? years : months
    let month = chosenMonth ?? columns.last { $0.total > 0 }?.id ?? fallbackMonth
    VStack(alignment: .leading, spacing: 12) {
      Text(isAnnual ? "Completions by year" : "Completions by month")
        .font(.karla(.title3).weight(.bold))
        .accessibilityAddTraits(.isHeader)
      legend
      if columns.contains(where: { $0.total > 0 }) {
        chart(columns, highlighted: isAnnual ? nil : month)
      } else {
        Text("No completions yet")
          .font(.karla(.subheadline))
          .foregroundStyle(theme.mutedForeground)
      }
      if let year = selection.time.year {
        Divider()
        let period = StatsMonth(year: year, month: month)
        monthPicker(period)
        if let column = columns.first(where: { $0.id == month }) {
          Text(counts(column))
            .font(.karla(.subheadline).weight(.medium))
          if column.total > 0 {
            StatsFinishList(library: library, month: period, craft: selection.craft, openFinish: openFinish)
              .id(period)
              .id(reportRevision)
          } else {
            Text("No finishes this month.")
              .foregroundStyle(theme.mutedForeground)
          }
        }
        comparisons(period)
      }
      if !years.isEmpty {
        DisclosureGroup("Yearly totals") {
          ForEach(years.reversed()) { year in
            Button {
              selectYear(year.id)
            } label: {
              StatsValueRow(label: year.label, value: counts(year))
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .tint(theme.pageAction)
          }
        }
      }
    }
    .font(.karla(.body))
    .tint(theme.pageAction)
    .statsPanel()
  }

  private var fallbackMonth: Int {
    var calendar = StatsMonth.calendar
    calendar.timeZone = library.dateTimeZone
    let now = Date.now
    return selection.time.year == calendar.component(.year, from: now) ? calendar.component(.month, from: now) : 12
  }

  private var legend: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 16))
    return layout {
      ForEach(reports) { report in
        let count = report.monthly?.total ?? report.yearly.total
        Label {
          Text(unit(count, craft: report.craft))
        } icon: {
          Image(systemName: report.craft == .diamond ? "diamond.fill" : "circle.fill")
            .font(.karla(.caption))
            .foregroundStyle(report.craft == .diamond ? theme.primary : theme.accent)
        }
        .font(.karla(.subheadline).weight(.semibold))
      }
    }
  }

  private func unit(_ count: Int, craft: CraftScope) -> String {
    let word = craft == .diamond ? (count == 1 ? "painting" : "paintings") : (count == 1 ? "page" : "pages")
    return "\(count.formatted()) \(word)"
  }

  private func counts(_ column: Column) -> String {
    reports.map { report in
      unit(report.craft == .diamond ? column.paintings : column.pages, craft: report.craft)
    }.joined(separator: " · ")
  }

  private func chart(_ columns: [Column], highlighted: Int?) -> some View {
    let barWidth: MarkDimension = columns.count <= 4 ? .fixed(40) : .automatic
    let interval = max(1, Int(ceil(Double(columns.count) / Double(availableTicks))))
    let labels = columns.enumerated().compactMap { index, value in
      index % interval == (interval - 1) / 2 ? value.label : nil
    }
    let selectionBinding = Binding<String?>(
      get: { columns.first { $0.id == highlighted }?.label },
      set: { label in
        guard let selected = columns.first(where: { $0.label == label }) else { return }
        if selection.time == .allTime { selectYear(selected.id) }
        else { chosenMonth = selected.id }
      })
    return Chart(columns) { column in
      if selection.craft != .coloring {
        BarMark(x: .value("Period", column.label), y: .value("Paintings", column.paintings), width: barWidth)
          .foregroundStyle(theme.primary)
          .accessibilityLabel(column.label)
          .accessibilityValue(unit(column.paintings, craft: .diamond))
      }
      if selection.craft != .diamond {
        BarMark(x: .value("Period", column.label), y: .value("Pages", column.pages), width: barWidth)
          .foregroundStyle(theme.accent)
          .accessibilityLabel(column.label)
          .accessibilityValue(unit(column.pages, craft: .coloring))
      }
    }
    .chartXAxis {
      AxisMarks(values: labels) { axis in
        AxisValueLabel {
          if let label = axis.as(String.self) {
            Text(label).font(.karla(.caption))
          }
        }
      }
    }
    .chartXSelection(value: selectionBinding)
    .chartBackground { proxy in
      if let highlighted, let label = columns.first(where: { $0.id == highlighted })?.label,
        let range = proxy.positionRange(forX: label), let frame = proxy.plotFrame {
        GeometryReader { space in
          let plot = space[frame]
          RoundedRectangle(cornerRadius: 5)
            .fill(theme.primary.opacity(0.12))
            .frame(width: range.upperBound - range.lowerBound, height: plot.height)
            .offset(x: plot.minX + range.lowerBound, y: plot.minY)
            .accessibilityHidden(true)
        }
      }
    }
    .frame(height: typeSize.isAccessibilitySize ? 220 : 170)
    .onGeometryChange(for: Int.self) { [tickWidth] space in
      max(2, Int((space.size.width - 32) / tickWidth))
    } action: { availableTicks = $0 }
    .accessibilityIdentifier("stats.chart")
  }

  private func monthPicker(_ period: StatsMonth) -> some View {
    HStack {
      Menu {
        Picker("Month", selection: Binding(get: { period.month }, set: { chosenMonth = $0 })) {
          ForEach(1...12, id: \.self) { index in
            Text(StatsMonth(year: period.year, month: index).name).tag(index)
          }
        }
      } label: {
        HStack(spacing: 6) {
          Text(period.title).font(.karla(.headline))
          Image(systemName: "chevron.down").font(.karla(.caption).weight(.bold))
        }
        .frame(minHeight: 44)
      }
      .accessibilityLabel("Finishes in \(period.title)")
      .accessibilityIdentifier("stats.month")
      Spacer(minLength: 0)
      if !typeSize.isAccessibilitySize {
        Button { chosenMonth = period.month - 1 } label: {
          Label("Previous month", systemImage: "chevron.left").frame(width: 44, height: 44)
        }
        .disabled(period.month == 1)
        Button { chosenMonth = period.month + 1 } label: {
          Label("Next month", systemImage: "chevron.right").frame(width: 44, height: 44)
        }
        .disabled(period.month == 12)
      }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
  }

  private func comparisons(_ period: StatsMonth) -> some View {
    DisclosureGroup("Monthly comparisons") {
      ForEach(reports) { report in
        if let month = report.monthly?.months.first(where: { $0.month == period.month }) {
          VStack(alignment: .leading, spacing: 4) {
            Text(report.craft.title).font(.karla(.headline))
            StatsValueRow(label: "\(period.name) \(period.year)", value: unit(month.count, craft: report.craft))
            StatsValueRow(label: "\(period.name) \(period.year - 1)", value: unit(month.previousYearCount, craft: report.craft))
            if let days = month.averageCompletionDays {
              StatsValueRow(label: "Average time to finish", value: StatsValueRow.duration(days))
            }
          }
          .padding(.vertical, 8)
        }
      }
    }
  }
}

struct StatsValueRow: View {
  @Environment(\.theme) private var theme

  let label: String
  let value: String

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline) {
        Text(label)
        Spacer(minLength: Theme.Spacing.sm)
        valueText
      }
      VStack(alignment: .leading) {
        Text(label)
        valueText
      }
    }
    .font(.karla(.subheadline))
    .padding(.vertical, Theme.Spacing.xs)
    .accessibilityElement(children: .combine)
  }

  private var valueText: some View {
    Text(value)
      .fontWeight(.semibold)
      .foregroundStyle(theme.cardForeground)
  }

  static func duration(_ days: Double?) -> String {
    guard let days else { return "No data" }
    let rounded = (days * 10).rounded() / 10
    return rounded.formatted(.number.precision(.fractionLength(0...1))) + (rounded == 1 ? " day" : " days")
  }
}

extension View {
  func statsPanel() -> some View {
    modifier(StatsPanel())
  }
}

private struct StatsPanel: ViewModifier {
  @Environment(\.theme) private var theme

  func body(content: Content) -> some View {
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Theme.Spacing.md)
      .foregroundStyle(theme.cardForeground)
      .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
  }
}
