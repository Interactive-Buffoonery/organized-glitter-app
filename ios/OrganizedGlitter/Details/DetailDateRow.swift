import SwiftUI

/// A date-only field edited in place, committed only after the picker closes.
struct DetailDateRow: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.theme) private var theme
  @State private var isEditingDate = false
  @State private var draftDate = Date.now

  let label: String
  let value: String?
  let today: Date
  let isDisabled: Bool
  var minimumDate: Date? = nil
  var maximumDate: Date? = nil
  let onChange: (Date?) -> Void

  var body: some View {
    let storedDate = value.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    let formattedDate = storedDate.map { DetailDateOnly.formatted($0, timeZone: .gmt) }
    let storedDateString = storedDate.map { DetailDateOnly.string(from: $0, timeZone: .gmt) }
    let upperBound = maximumDate ?? .distantFuture
    let lowerBound = minimumDate ?? .distantPast
    let pickerRange = min(lowerBound, upperBound)...upperBound
    DetailMetadataRow(label: label, combinesChildren: false) {
      HStack(spacing: 6) {
        Button {
          draftDate = min(max(storedDate ?? maximumDate ?? .now, pickerRange.lowerBound), pickerRange.upperBound)
          isEditingDate = true
        } label: {
          if let summary = DetailDateOnly.summary(value, today: today) {
            Text(summary)
              .frame(minHeight: 44)
              .contentShape(.rect)
          } else {
            Label("Add date", systemImage: "plus")
              .frame(minHeight: 44)
              .contentShape(.rect)
          }
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.pageAction)
        .accessibilityLabel(storedDate == nil
          ? "Add \(label.lowercased()) date" : "Change \(label.lowercased()) date")
        .accessibilityValue(formattedDate ?? "No date")
        if storedDate != nil {
          Button {
            onChange(nil)
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(theme.pageSecondaryForeground)
              .frame(minWidth: 44, minHeight: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear \(label.lowercased()) date")
        }
      }
    }
    .disabledWhileFormPresented(formDrawer, or: isDisabled)
    .accessibilityIdentifier("detail.date.\(label.lowercased())")
    .onChange(of: formDrawer.isPresenting) { _, isPresenting in
      if isPresenting { isEditingDate = false }
    }
    .popover(isPresented: $isEditingDate) {
      VStack(alignment: .leading, spacing: 16) {
        Text("\(storedDate == nil ? "Add" : "Change") \(label.lowercased()) date")
          .font(.karla(.headline))
          .foregroundStyle(theme.foreground)
        DatePicker(label, selection: $draftDate, in: pickerRange, displayedComponents: .date)
          .datePickerStyle(.graphical)
          .environment(\.timeZone, .gmt)
          .environment(\.calendar, Calendar(identifier: .gregorian))
        HStack {
          Button("Cancel") { isEditingDate = false }
          Spacer()
          Button("Save") {
            guard !formDrawer.isPresenting, !isDisabled else { return }
            isEditingDate = false
            if storedDateString
              != DetailDateOnly.string(from: draftDate, timeZone: .gmt)
            {
              onChange(draftDate)
            }
          }
          .buttonStyle(.borderedProminent)
          .disabledWhileFormPresented(formDrawer, or: isDisabled)
        }
      }
      .padding()
      .frame(maxWidth: 380)
      .background(theme.card)
      .presentationCompactAdaptation(.sheet)
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
  }
}

struct LifecycleDatesSection: View {
  var purchased: Binding<Date?>?
  var received: Binding<Date?>?
  @Binding var started: Date?
  @Binding var completed: Date?
  let today: Date
  var receivesAfterPurchase = false

  var body: some View {
    Section("Dates") {
      if let purchased, let received {
        let firstUse = min(started ?? today, receivesAfterPurchase ? received.wrappedValue ?? today : today)
        row("Purchased", selection: purchased, maximum: min(firstUse, today))
        row("Received", selection: received, minimum: receivesAfterPurchase ? purchased.wrappedValue : nil,
          maximum: today)
      }
      row("Started", selection: $started, minimum: purchased?.wrappedValue, maximum: min(completed ?? today, today))
      row("Completed", selection: $completed, minimum: started, maximum: today)
    }
  }

  @ViewBuilder
  private func row(
    _ label: String, selection: Binding<Date?>, minimum: Date? = nil, maximum: Date
  ) -> some View {
    let lower = min(minimum ?? .distantPast, maximum)
    if let selected = selection.wrappedValue {
      HStack {
        DatePicker(label, selection: Binding(
          get: { selection.wrappedValue ?? selected },
          set: { selection.wrappedValue = min(max($0, lower), maximum) }),
          in: min(lower, selected)...max(maximum, selected), displayedComponents: .date)
          .environment(\.timeZone, .gmt)
          .environment(\.calendar, Calendar(identifier: .gregorian))
        Button {
          selection.wrappedValue = nil
        } label: {
          Image(systemName: "xmark.circle.fill")
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Clear \(label.lowercased()) date")
        .accessibilityIdentifier("editor.date.\(label.lowercased()).clear")
      }
    } else {
      Button {
        selection.wrappedValue = min(today, maximum)
      } label: {
        HStack {
          Text(label)
          Spacer()
          Text("Add")
            .foregroundStyle(.tint)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Add \(label.lowercased()) date")
      .accessibilityIdentifier("editor.date.\(label.lowercased()).add")
    }
  }
}
