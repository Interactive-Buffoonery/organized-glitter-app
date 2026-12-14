import Foundation
import Testing
@testable import OrganizedGlitter

struct AccountEmailLinkTests {
  @Test(arguments: [AccountEmailLink.Kind.verification, .change])
  func parsesOnlyCanonicalTokenPath(kind: AccountEmailLink.Kind) throws {
    let url = try #require(URL(string: "https://organizedglitter.app/auth/\(kind.rawValue)/header.pay_load.sig-nature"))
    #expect(AccountEmailLink.parse(url) == AccountEmailLink(kind: kind, token: "header.pay_load.sig-nature"))
  }

  @Test(arguments: [
    "http://organizedglitter.app",
    "https://www.organizedglitter.app",
    "https://organizedglitter.app.example.test",
    "https://organizedglitter.app:443",
    "https://organizedglitter.app:",
    "https://example@organizedglitter.app",
    "https://%6Frganizedglitter.app",
    "https://organizedglitter.app@elsewhere.example.test",
  ])
  func rejectsAlternateAuthorities(origin: String) throws {
    let url = try #require(URL(string: "\(origin)/auth/verify-email/one.two.three"))
    #expect(AccountEmailLink.parse(url) == nil)
  }

  @Test(arguments: [
    "", "/", "/one.two.three/", "/one.two.three?other=1", "/one.two.three#fragment",
    "/one.two.three?", "/one.two.three#", "/one%2Etwo.three", "/one.two.%2Fthree",
    "/one.two.%252Fthree", "/one.two.three%00", "/one.two.three%0A", "/one..three",
    "/one.two.three.four",
  ])
  func recognizesMalformedEmailRoutesWithoutAcceptingToken(suffix: String) throws {
    let url = try #require(URL(string: "https://organizedglitter.app/auth/verify-email\(suffix)"))
    #expect(AccountEmailLink.parse(url) == AccountEmailLink(kind: .verification, token: nil))
  }

  @Test
  func leavesPasswordResetToItsExistingRoute() throws {
    let url = try #require(URL(string: "https://organizedglitter.app/auth/confirm-password-reset/one.two.three"))
    #expect(AccountEmailLink.parse(url) == nil)
    #expect(PasswordResetLink.parse(url) == .confirmation(token: "one.two.three"))
  }
}
