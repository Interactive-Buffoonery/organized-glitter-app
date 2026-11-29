import Foundation

enum TagNames {
  // Match the JavaScript trim and NFC/lowercase operations used by the web and PocketBase.
  private static let whitespace = CharacterSet(charactersIn:
    "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}"
    + "\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}"
    + "\u{202F}\u{205F}\u{3000}\u{FEFF}")

  static func trimmed(_ name: String) -> String {
    name.trimmingCharacters(in: whitespace)
  }

  static func key(_ name: String) -> String {
    trimmed(name.precomposedStringWithCanonicalMapping)
      .lowercased(with: Locale(identifier: "en_US_POSIX"))
  }

  static func match(_ name: String, in tags: [NamedRelationRecord]) -> NamedRelationRecord? {
    let raw = trimmed(name)
    // Swift String equality is canonically equivalent. Compare code units first
    // to preserve the identity of legacy records with an exact raw spelling.
    if let exact = tags.first(where: { trimmed($0.name).utf16.elementsEqual(raw.utf16) }) {
      return exact
    }
    if let sameSpelling = tags.first(where: { trimmed($0.name) == raw }) {
      return sameSpelling
    }
    let normalized = key(raw)
    return tags.filter { key($0.name) == normalized }.min {
      if $0.name.utf16.elementsEqual($1.name.utf16) { return $0.id < $1.id }
      return $0.name.utf16.lexicographicallyPrecedes($1.name.utf16)
    }
  }
}
