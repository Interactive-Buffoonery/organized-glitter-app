import Foundation

struct AccountEmailLink: Equatable {
  enum Kind: String {
    case verification = "verify-email"
    case change = "confirm-email-change"
  }

  let kind: Kind
  let token: String?

  static func parse(_ url: URL) -> Self? {
    guard url.absoluteString.lowercased().hasPrefix("https://organizedglitter.app/"),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      components.percentEncodedHost?.lowercased() == "organizedglitter.app",
      components.port == nil, components.user == nil, components.password == nil
    else { return nil }

    let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
    guard segments.count >= 3, segments[0].isEmpty, segments[1] == "auth",
      let kind = Kind(rawValue: String(segments[2]))
    else { return nil }

    guard segments.count == 4, components.percentEncodedQuery == nil,
      components.percentEncodedFragment == nil,
      segments[3].utf8.count <= 4096,
      segments[3].range(of: #"\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z"#,
        options: .regularExpression) != nil
    else { return Self(kind: kind, token: nil) }

    return Self(kind: kind, token: String(segments[3]))
  }

  func isForBackend(_ url: URL) -> Bool {
    url.absoluteString == "https://data.organizedglitter.app"
      || url.absoluteString == "https://data.organizedglitter.app/"
  }
}

struct AccountEmailDestination: Identifiable {
  let id = UUID()
  let link: AccountEmailLink
}
