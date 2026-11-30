import SwiftUI

struct CraftingStreakView: View {
  let library: LibrarySession
  let timeZone: TimeZone
  let isVisible: Bool
  let onNotesRequest: (() -> Void)?
  let onAddNote: (String) -> Void

  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.locale) private var locale
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.theme) private var theme

  @State private var history: CraftingHistory?
  @State private var selectedDay: String?
  @State private var loadFailed = false
  @State private var isSaving = false
  @State private var saveError: String?
  @State private var refresh = 0

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      let summary = history.map { CraftingStreak.summary($0, now: context.date, timeZone: timeZone) }
      VStack(alignment: .leading, spacing: 8) {
        if let onNotesRequest {
          Button(action: onNotesRequest) {
            indicator(summary?.count)
            Spacer(minLength: 12)
            Image(systemName: "chevron.right")
              .foregroundStyle(theme.pageSecondaryForeground)
              .accessibilityHidden(true)
          }
          .buttonStyle(.plain)
          .accessibilityHint("Opens Notes.")
          .accessibilityIdentifier("home.craftingStreak")
        } else {
          indicator(summary?.count)
            .accessibilityIdentifier("notes.craftingStreak")
        }

        if let summary, summary.hasWeekActivity {
          week(summary.week)
            .confirmationDialog(
              summary.week.first { $0.label == selectedDay }.map(fullDate) ?? "Crafting day",
              isPresented: Binding(
                get: { selectedDay != nil },
                set: { if !$0 { selectedDay = nil } }),
              titleVisibility: .visible,
              presenting: summary.week.first { $0.label == selectedDay }
            ) { day in
              switch day.status {
              case .activity: EmptyView()
              case .marked:
                Button("Unmark this day") { Task { await save(day) } }
              case .none:
                Button("Mark as a crafting day") { Task { await save(day) } }
              }
              Button("Add a note for this day") { onAddNote(day.label) }
            } message: { day in
              Text(description(for: day))
            }
        }
        if isSaving {
          ProgressView("Saving crafting day…")
        }
        if let saveError {
          AccessibleErrorLabel(message: saveError)
        }
      }
    }
    .padding(.vertical, 8)
    .task(id: LoadKey(
      isVisible: isVisible && scenePhase == .active, isOnline: connectionAvailable,
      generation: library.generation, refresh: refresh)
    ) {
      guard isVisible, scenePhase == .active else { return }
      guard connectionAvailable else {
        history = nil
        loadFailed = true
        return
      }
      await load()
    }
  }

  private func indicator(_ count: Int?) -> some View {
    let label = if let count {
      count == 0 ? "Start a crafting streak" : "\(count)-day crafting streak"
    } else {
      loadFailed ? "Crafting streak unavailable" : "Crafting streak loading"
    }
    return Label(label, systemImage: count.map { $0 > 0 ? "flame.fill" : "flame" } ?? "ellipsis")
      .font(.karla(.body).weight(.semibold))
      .foregroundStyle(count == nil ? theme.pageSecondaryForeground : theme.foreground)
      .labelStyle(StreakLabelStyle(iconColor: count == nil ? theme.pageSecondaryForeground : theme.accent))
      .frame(minHeight: 44, alignment: .leading)
      .accessibilityLabel(label)
  }

  private func week(_ days: [CraftingWeekDay]) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 0) {
        ForEach(days, content: dayButton)
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)], spacing: 4) {
        ForEach(days, content: dayButton)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("This week")
    .accessibilityIdentifier("craftingStreak.week")
    .disabled(isSaving)
  }

  private func dayButton(_ day: CraftingWeekDay) -> some View {
    let format = Date.FormatStyle(locale: locale, calendar: utcCalendar, timeZone: .gmt)
    return Button {
      selectedDay = day.label
    } label: {
      VStack(spacing: 4) {
        Image(systemName: day.status == .none
          ? (day.isToday ? "circle" : "circle.fill")
          : "checkmark.circle.fill")
          .font(.body)
          .foregroundStyle(day.status != .none || day.isToday ? theme.accent : theme.pageSecondaryForeground)
        Text(day.date.formatted(format.weekday(.narrow)))
          .font(.karla(.caption).weight(day.isToday ? .bold : .regular))
          .foregroundStyle(theme.foreground)
      }
      .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(fullDate(day)), \(accessibilityStatus(day))")
    .accessibilityHint("Shows options for this day.")
    .accessibilityIdentifier("craftingStreak.day.\(day.label)")
  }

  private var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }

  private func fullDate(_ day: CraftingWeekDay) -> String {
    day.date.formatted(Date.FormatStyle(locale: locale, calendar: utcCalendar, timeZone: .gmt)
      .weekday(.wide).month(.wide).day())
  }

  private func description(for day: CraftingWeekDay) -> String {
    switch day.status {
    case .activity: "Counted from your activity"
    case .marked: "Marked by you"
    case .none: "No activity this day"
    }
  }

  private func accessibilityStatus(_ day: CraftingWeekDay) -> String {
    switch day.status {
    case .activity: "crafted"
    case .marked: "marked by you"
    case .none: day.isToday ? "no activity yet" : "missed"
    }
  }

  private func load() async {
    do {
      let updated = try await library.craftingHistory()
      try Task.checkCancellation()
      guard !isSaving else { return }
      history = updated
      loadFailed = false
    } catch is CancellationError, APIError.cancelled {
    } catch {
      guard !Task.isCancelled, !isSaving else { return }
      history = nil
      loadFailed = true
    }
  }

  private func save(_ day: CraftingWeekDay) async {
    guard !isSaving else { return }
    isSaving = true
    saveError = nil
    defer { isSaving = false }
    do {
      let mark = try await library.setCraftingDayMark(for: day)
      history?.marks.removeAll { $0.day == day.label }
      if let mark { history?.marks.append(mark) }
    } catch is CancellationError, APIError.cancelled {
      return
    } catch {
      saveError = "Couldn’t save this crafting day. Try again."
    }
    refresh += 1
  }

  private struct LoadKey: Equatable {
    let isVisible: Bool
    let isOnline: Bool
    let generation: Int
    let refresh: Int
  }
}

private struct StreakLabelStyle: LabelStyle {
  let iconColor: Color

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 8) {
      configuration.icon.foregroundStyle(iconColor)
      configuration.title
    }
  }
}
