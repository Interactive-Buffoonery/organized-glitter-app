import Charts
import SwiftUI

struct StatsCompletionChart: View {
  @Environment(\.theme) private var theme

  let report: StatsReport

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      Text(report.monthly == nil ? "Completions by year" : "Completions by month")
        .font(.karla(.headline))
        .accessibilityAddTraits(.isHeader)

      if let monthly = report.monthly {
        monthlyChart(monthly)
      } else if report.yearly.years.isEmpty {
        emptyMessage
      } else {
        Text("\(report.yearly.total) completed across all years")
          .font(.karla(.subheadline))
        let years = report.yearly.years.sorted { $0.year < $1.year }
        Chart(years) { year in
          BarMark(
            x: .value("Year", String(year.year)),
            y: .value("Completed", year.count)
          )
          .foregroundStyle(theme.primary)
          .accessibilityLabel(String(year.year))
          .accessibilityValue("\(year.count) completed, \(year.cumulativeCount) cumulative")
        }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
        .frame(height: 190)

        DisclosureGroup("Yearly totals") {
          ForEach(years) { year in
            StatsValueRow(label: String(year.year),
              value: "\(year.count) completed · \(year.cumulativeCount) cumulative")
          }
        }
      }
    }
    .font(.karla(.body))
    .statsPanel()
  }

  private var emptyMessage: some View {
    Text("No completions yet")
      .foregroundStyle(theme.mutedForeground)
  }

  @ViewBuilder
  private func monthlyChart(_ monthly: StatsCompletions) -> some View {
    let current = String(monthly.year)
    let previous = String(monthly.year - 1)
    Text("\(monthly.total) completed in \(current)")
      .font(.karla(.subheadline))

    if monthly.months.contains(where: { $0.count > 0 || $0.previousYearCount > 0 }) {
      Chart(monthly.months) { month in
        BarMark(x: .value("Month", month.label), y: .value("Completed", month.count))
          .position(by: .value("Year", current))
          .foregroundStyle(by: .value("Year", current))
          .accessibilityLabel("\(month.label) \(current)")
          .accessibilityValue("\(month.count) completed")
        BarMark(x: .value("Month", month.label), y: .value("Completed", month.previousYearCount))
          .position(by: .value("Year", previous))
          .foregroundStyle(by: .value("Year", previous))
          .accessibilityLabel("\(month.label) \(previous)")
          .accessibilityValue("\(month.previousYearCount) completed")
      }
      .chartForegroundStyleScale(domain: [current, previous], range: [theme.primary, theme.mutedForeground])
      .chartXAxis {
        AxisMarks(values: monthly.months.filter { $0.month.isMultiple(of: 2) == false }.map(\.label))
      }
      .frame(height: 190)
    } else {
      emptyMessage
    }

    if !monthly.months.isEmpty {
      DisclosureGroup("Monthly comparisons") {
        ForEach(monthly.months) { month in
          VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(month.label).font(.karla(.subheadline).weight(.semibold))
            Text("\(current) · \(month.count) completed")
            Text("\(previous) · \(month.previousYearCount) completed")
            Text("Change · \(month.previousYearDelta.formatted(.number.sign(strategy: .always())))")
            if let days = month.averageCompletionDays {
              Text("Average time to finish · \(StatsValueRow.duration(days))")
            }
          }
          .font(.karla(.subheadline))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, Theme.Spacing.xs)
          .accessibilityElement(children: .combine)
        }
      }
    }

    let prior = report.yearly.years.filter { $0.year < monthly.year && $0.count > 0 }
      .sorted { $0.year > $1.year }.prefix(3)
    if !prior.isEmpty {
      DisclosureGroup("Prior year totals") {
        ForEach(prior) { year in
          StatsValueRow(label: String(year.year), value: year.count.formatted())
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
