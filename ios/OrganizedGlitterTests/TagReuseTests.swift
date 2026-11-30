import Foundation
import Synchronization
import Testing

@testable import OrganizedGlitter

@MainActor
struct TagReuseTests {
  @Test(arguments: [ListKind.diamondTag, .coloringTag])
  func existingMatchReusesTheRecordWithoutPosting(kind: ListKind) async throws {
    let (library, host) = try await session(for: kind, scenario: .existing)
    defer { TagReuseProtocol.remove(host) }
    let tag = try await library.createOrReuseTag(kind: kind, name: " E\u{0301}TOILES ")
    #expect(tag.id == "winner")
    #expect(TagReuseProtocol.calls(host) == ["GET"])
    try await library.close(removingData: false)
  }

  @Test(arguments: [ListKind.diamondTag, .coloringTag])
  func rejectedCreateRefetchesTheOwnedWinner(kind: ListKind) async throws {
    let (library, host) = try await session(for: kind, scenario: .race)
    defer { TagReuseProtocol.remove(host) }
    let tag = try await library.createOrReuseTag(kind: kind, name: "Étoiles")
    #expect(tag.id == "winner")
    #expect(TagReuseProtocol.calls(host) == ["GET", "POST", "GET"])
    try await library.close(removingData: false)
  }

  @Test func sameSessionConcurrentCreatesPostOnce() async throws {
    let (library, host) = try await session(for: .coloringTag, scenario: .creation)
    defer { TagReuseProtocol.remove(host) }
    async let first = library.createOrReuseTag(kind: .coloringTag, name: "Étoiles")
    async let second = library.createOrReuseTag(kind: .coloringTag, name: "E\u{0301}TOILES")
    let (firstTag, secondTag) = try await (first, second)
    #expect(firstTag.id == "winner")
    #expect(firstTag == secondTag)
    #expect(TagReuseProtocol.calls(host) == ["GET", "POST", "GET"])
    try await library.close(removingData: false)
  }

  @Test func aMissingWinnerLeavesTheOriginalErrorVisible() async throws {
    let (library, host) = try await session(for: .diamondTag, scenario: .invalid)
    defer { TagReuseProtocol.remove(host) }
    await #expect(throws: APIError.validation("Original validation error")) {
      try await library.createOrReuseTag(kind: .diamondTag, name: "Étoiles")
    }
    #expect(TagReuseProtocol.calls(host) == ["GET", "POST", "GET"])
    try await library.close(removingData: false)
  }

  private func session(
    for kind: ListKind, scenario: TagReuseProtocol.Scenario
  ) async throws -> (LibrarySession, String) {
    let host = "tag-reuse-\(UUID().uuidString.lowercased()).example.test"
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [TagReuseProtocol.self]
    let client = PocketBaseClient(
      baseURL: try #require(URL(string: "https://\(host)")),
      sessionStore: KeychainSessionStore(service: "TagReuseTests.\(host)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "fixture-token", userID: "owner"))
    let library = LibrarySession(client: client, userID: "owner", store: try LocalLibraryStore.inMemory())
    TagReuseProtocol.configure(host, collection: kind.collection, scenario: scenario)
    return (library, host)
  }
}

private final class TagReuseProtocol: URLProtocol, @unchecked Sendable {
  enum Scenario: Sendable {
    case existing, race, creation, invalid
  }

  private struct State {
    let collection: String
    let scenario: Scenario
    var calls: [String] = []
  }

  private static let states = Mutex<[String: State]>([:])

  static func configure(_ host: String, collection: String, scenario: Scenario) {
    states.withLock { $0[host] = State(collection: collection, scenario: scenario) }
  }

  static func calls(_ host: String) -> [String] {
    states.withLock { $0[host]?.calls ?? [] }
  }

  static func remove(_ host: String) {
    states.withLock { $0[host] = nil }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else { return }
    let method = request.httpMethod ?? ""
    let body = method == "POST" ? request.bodyData : Data()
    let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
      .first { $0.name == "filter" }?.value
    let (code, json): (Int, String) = Self.states.withLock { states in
      guard var state = states[host], url.path == "/api/collections/\(state.collection)/records" else {
        return (503, "{}")
      }
      state.calls.append(method)
      states[host] = state
      let tag = #"{"id":"winner","name":"étoiles"}"#
      switch method {
      case "GET":
        guard filter == PocketBaseFilter.equals(.user, "owner") else { return (403, "{}") }
        let exists = state.scenario == .existing
          || (state.scenario != .invalid && state.calls.contains("POST"))
        let count = exists ? 1 : 0
        return (200, """
          {"page":1,"perPage":50,"totalPages":1,"totalItems":\(count),"items":[\(exists ? tag : "")]}
          """)
      case "POST":
        let fields = try? JSONDecoder().decode([String: String].self, from: body)
        guard fields?["user"] == "owner", let name = fields?["name"], TagNames.key(name) == "étoiles"
        else { return (403, "{}") }
        switch state.scenario {
        case .creation: return (200, tag)
        case .invalid: return (400, #"{"message":"Original validation error"}"#)
        case .existing, .race: return (400, #"{"message":"A matching tag already exists."}"#)
        }
      default: return (400, "{}")
      }
    }

    guard let response = HTTPURLResponse(url: url, statusCode: code,
      httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(json.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
