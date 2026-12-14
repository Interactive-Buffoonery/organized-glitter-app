import Foundation
import Testing

@testable import OrganizedGlitter

@Suite(.serialized)
struct LocalSyncTransportTests {
  @Test
  func applyUsesStableOperationIDAndDecodesUpdatedRecord() async throws {
    LocalSyncURLProtocol.status = 200
    LocalSyncURLProtocol.body = #"{"outcome":"updated","record":{"id":"project-1","user":"user-1","title":"Offline title","status":"wishlist","kit_category":"full","created":"2026-01-01 00:00:00.000Z","updated":"2026-01-01 00:00:00.000Z"}}"#
    let client = makeClient()
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "user-1"))
    let operation = LocalPendingOperation(
      id: UUID(), key: LocalRecordKey(kind: .project, id: "project-1"),
      base: ["title": .string("Server title")],
      patch: ["title": .string("Offline title")])

    let result = try await client.applyLocalOperation(operation)
    #expect(result.title == "Offline title")
    let body = try #require(LocalSyncURLProtocol.requestBody)
    let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(object["operationId"] as? String == operation.id.uuidString)
    #expect(object["collection"] as? String == "projects")
    #expect(object["recordId"] as? String == "project-1")
    #expect((object["base"] as? [String: String])?["title"] == "Server title")
    #expect((object["patch"] as? [String: String])?["title"] == "Offline title")
  }

  @Test
  func directConflictReturnsCurrentRecord() async throws {
    LocalSyncURLProtocol.status = 409
    LocalSyncURLProtocol.body = #"{"reason":"field_conflict","record":{"id":"project-1","user":"user-1","title":"Other title","status":"wishlist","kit_category":"full","created":"2026-01-01 00:00:00.000Z","updated":"2026-01-01 00:00:00.000Z"}}"#
    let client = makeClient()
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "user-1"))
    let operation = LocalPendingOperation(
      id: UUID(), key: LocalRecordKey(kind: .project, id: "project-1"),
      base: ["title": .string("Server title")],
      patch: ["title": .string("Offline title")])

    do {
      _ = try await client.applyLocalOperation(operation)
      Issue.record("Expected a conflict")
    } catch let conflict as LocalSyncConflict {
      #expect(conflict.current.title == "Other title")
    }
  }

  @Test
  func undoOnlyClearsTheFinishDateGeneratedByThisStatusChange() async throws {
    let client = makeClient()
    await client.prepareOfflineSession(StoredSession(token: "example-token", userID: "user-1"))
    let day = "2026-09-01 00:00:00.000Z"
    let page = featurePage("page", book: "book", number: 1, status: "completed", completedAt: day)
    func receipt(outcome: String, priorDate: String) async throws -> PageStatusUndo? {
      let operation = LocalPendingOperation(
        id: UUID(), key: LocalRecordKey(kind: .page, id: page.id),
        base: ["status": .string("in_progress"), "completed_at": .string(priorDate)],
        patch: ["status": .string("completed")])
      let record = String(decoding: try JSONEncoder().encode(page), as: UTF8.self)
      LocalSyncURLProtocol.status = 200
      LocalSyncURLProtocol.body = #"{"outcome":"\#(outcome)","record":\#(record)}"#
      return try await client.applyLocalOperationWithReceipt(operation).undo
    }

    let generated = try await receipt(outcome: "updated", priorDate: "")
    let existing = try await receipt(outcome: "updated", priorDate: day)
    let replayed = try await receipt(outcome: "replayed", priorDate: "")
    #expect(generated?.patch == ["status": "in_progress", "completed_at": ""])
    #expect(existing?.patch == ["status": "in_progress"])
    #expect(replayed == nil)
  }

  private func makeClient() -> PocketBaseClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LocalSyncURLProtocol.self]
    return PocketBaseClient(
      baseURL: URL(string: "https://data.example.test")!,
      sessionStore: KeychainSessionStore(service: "example.local-sync-tests"),
      urlSession: URLSession(configuration: configuration))
  }
}

private final class LocalSyncURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var status = 200
  nonisolated(unsafe) static var body = ""
  nonisolated(unsafe) static var requestBody: Data?

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.requestBody = request.bodyData
    let response = HTTPURLResponse(
      url: request.url!, statusCode: Self.status,
      httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
