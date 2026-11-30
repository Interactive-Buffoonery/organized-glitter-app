import Foundation

enum OverviewSort: String, CaseIterable, Identifiable {
  case recentActivity, oldestActivity, nameAscending, nameDescending

  var id: Self { self }

  var title: String {
    switch self {
    case .recentActivity: "Recent activity"
    case .oldestActivity: "Oldest activity"
    case .nameAscending: "Name A to Z"
    case .nameDescending: "Name Z to A"
    }
  }
}

struct OverviewSnapshot: Equatable {
  var activeDiamonds = 0
  var activePages = 0
  var completedDiamonds = 0
  var completedPages = 0

  init() {}

  init(items: [LibraryItem], now: Date = .now, timeZone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let month = calendar.dateComponents([.year, .month], from: now)
    let prefix = String(format: "%04d-%02d-", month.year ?? 0, month.month ?? 0)

    for item in items {
      switch item {
      case .diamond(let project):
        if project.status == "progress" { activeDiamonds += 1 }
        if project.status == "completed", project.dateCompleted?.hasPrefix(prefix) == true {
          completedDiamonds += 1
        }
      case .page(let page):
        if page.status == "in_progress" { activePages += 1 }
        if page.status == "completed", page.completedAt?.hasPrefix(prefix) == true {
          completedPages += 1
        }
      case .book:
        break
      }
    }
  }

  func completed(in scope: CraftScope) -> Int {
    switch scope {
    case .all: completedDiamonds + completedPages
    case .diamond: completedDiamonds
    case .coloring: completedPages
    }
  }
}
