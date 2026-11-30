enum CraftScope: String, CaseIterable, Identifiable, Sendable {
  case all, diamond, coloring

  var id: Self { self }

  var title: String {
    switch self {
    case .all: "All crafts"
    case .diamond: "Diamond art"
    case .coloring: "Coloring"
    }
  }

  static func options(for verticals: VerticalPreferences) -> [Self] {
    var options: [Self] = []
    if verticals.diamondPainting && verticals.coloringBooks { options.append(.all) }
    if verticals.diamondPainting { options.append(.diamond) }
    if verticals.coloringBooks { options.append(.coloring) }
    return options
  }

  func available(in verticals: VerticalPreferences) -> Self? {
    let options = Self.options(for: verticals)
    return options.contains(self) ? self : options.first
  }

  func includes(_ section: LibrarySection) -> Bool {
    switch section {
    case .diamonds: self != .coloring
    case .books, .pages: self != .diamond
    }
  }
}
