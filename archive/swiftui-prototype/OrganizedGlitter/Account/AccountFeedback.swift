import Foundation

struct AccountFeedback: Encodable, Sendable {
  enum Kind: String, Encodable, CaseIterable, Identifiable, Sendable {
    case general, bug, feature, improvement

    var id: Self { self }

    var title: String {
      switch self {
      case .general: "General feedback"
      case .bug: "Bug report"
      case .feature: "Feature request"
      case .improvement: "Improvement"
      }
    }
  }

  let feedback: String
  let email: String?
  let type: Kind

  init(message: String, replyEmail: String, type: Kind) throws {
    let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedEmail = replyEmail.trimmingCharacters(in: .whitespacesAndNewlines)
    // PocketBase's JavaScript hook measures length in UTF-16 code units.
    guard (10...5000).contains(trimmedMessage.utf16.count) else {
      throw APIError.validation("Enter 10 to 5,000 characters of feedback.")
    }
    guard trimmedEmail.isEmpty || (trimmedEmail.utf16.count <= 320
      && trimmedEmail.range(of: #"\A[^\s@]+@[^\s@]+\.[^\s@]+\z"#, options: .regularExpression) != nil)
    else { throw APIError.validation("Enter a valid reply email or leave it blank.") }
    feedback = trimmedMessage
    email = trimmedEmail.isEmpty ? nil : trimmedEmail
    self.type = type
  }
}
