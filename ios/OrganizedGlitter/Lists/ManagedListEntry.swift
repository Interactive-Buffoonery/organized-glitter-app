import Foundation

struct ManagedListEntry: Decodable, Identifiable, Sendable {
  let id: String
  let name: String
  var type: String? = nil
  var brand: String? = nil
  var colorCount: Int? = nil
  var notes: String? = nil

  enum CodingKeys: String, CodingKey {
    case id, name, type, brand, notes
    case colorCount = "color_count"
  }

  var relation: NamedRelationRecord { NamedRelationRecord(id: id, name: name) }

  var mediumType: ColoringMediumType? {
    type.flatMap(ColoringMediumType.init(rawValue:))
  }

  static func artistCounts(in items: [LibraryItem], userID: String) -> [String: Int] {
    var counts: [String: Int] = [:]
    for case .diamond(let project) in items where project.user == userID {
      if let artist = project.artist, !artist.isEmpty {
        counts[artist, default: 0] += 1
      }
    }
    return counts
  }
}

enum ColoringMediumType: String, CaseIterable, Identifiable, Sendable {
  case coloredPencil = "colored_pencil"
  case alcoholMarker = "alcohol_marker"
  case waterBasedMarker = "water_based_marker"
  case gelPen = "gel_pen"
  case watercolor, pastel, other
  case acrylicPaintPen = "acrylic_paint_pen"
  case acrylicGelPen = "acrylic_gel_pen"

  var id: Self { self }

  var label: String {
    switch self {
    case .coloredPencil: "Colored pencil"
    case .alcoholMarker: "Alcohol marker"
    case .waterBasedMarker: "Water based marker"
    case .gelPen: "Gel pen"
    case .watercolor: "Watercolor"
    case .pastel: "Pastel"
    case .other: "Other"
    case .acrylicPaintPen: "Acrylic paint pen"
    case .acrylicGelPen: "Acrylic gel pen"
    }
  }
}

struct ColoringMediumDraft: Sendable {
  var name: String
  var type: ColoringMediumType
  var brand: String
  var colorCount: String
  var notes: String

  init(entry: ManagedListEntry? = nil) {
    name = entry?.name ?? ""
    type = entry?.mediumType ?? (entry == nil ? .coloredPencil : .other)
    brand = entry?.brand ?? ""
    colorCount = (entry?.colorCount).flatMap { $0 > 0 ? String($0) : nil } ?? ""
    notes = entry?.notes ?? ""
  }

  var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var count: Int? {
    let trimmed = colorCount.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return 0 }
    guard let number = Int(trimmed), number >= 0 else { return nil }
    return number
  }

  var isColorCountValid: Bool { count != nil }

  func changes(from entry: ManagedListEntry?, userID: String) -> ColoringMediumPayload? {
    guard !trimmedName.isEmpty, let count else { return nil }
    let brand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
    let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let entry else {
      return ColoringMediumPayload(user: userID, name: trimmedName, type: type.rawValue,
        brand: brand, colorCount: count, notes: notes)
    }
    let previous = Self(entry: entry)
    return ColoringMediumPayload(
      name: name == previous.name ? nil : trimmedName,
      type: type == previous.type ? nil : type.rawValue,
      brand: self.brand == previous.brand ? nil : brand,
      colorCount: count == (previous.count ?? 0) ? nil : count,
      notes: self.notes == previous.notes ? nil : notes)
  }
}

struct ColoringMediumPayload: Encodable, Sendable {
  var user: String? = nil
  var name: String? = nil
  var type: String? = nil
  var brand: String? = nil
  var colorCount: Int? = nil
  var notes: String? = nil

  enum CodingKeys: String, CodingKey {
    case user, name, type, brand, notes
    case colorCount = "color_count"
  }

  var isEmpty: Bool {
    user == nil && name == nil && type == nil && brand == nil && colorCount == nil && notes == nil
  }
}
