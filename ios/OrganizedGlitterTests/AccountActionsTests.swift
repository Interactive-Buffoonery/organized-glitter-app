import Foundation
import Testing
@testable import OrganizedGlitter

@MainActor
@Suite(.serialized)
struct AccountActionsTests {
  @Test(arguments: [200, 401, 503])
  func acceptedPasswordClearsOldSessionAndPreservesPendingEdits(reauthStatus: Int) async throws {
    let (model, client, store, localStore) = try await accountModel()
    defer { try? store.clear() }
    let library = try #require(model.library)
    let project = featureProject("pending-project", title: "Original", user: "account-owner")
    try await localStore.ingest(.diamond(project), scope: library.scope)
    _ = try await localStore.queueEdit(
      scope: library.scope, key: .init(kind: .project, id: project.id),
      patch: ["title": .string("Pending title")])
    try await library.loadLocal()
    let operation = try #require(await localStore.pendingOperations(scope: library.scope).first)
    AccountActionProtocol.reauthStatus = reauthStatus
    var accepted = false

    let outcome = try await model.changePassword(
      oldPassword: "OldExample1", password: "NewExample2", confirmation: "NewExample2",
      library: library, onAccepted: { accepted = true })

    #expect(accepted)
    #expect(AccountActionProtocol.oldSessionWasCleared)
    #expect(try await localStore.pendingOperations(scope: library.scope).first?.id == operation.id)
    #expect(try await localStore.entry(scope: library.scope, key: .init(kind: .project, id: project.id))?.item.title
      == "Pending title")
    if reauthStatus == 200 {
      #expect(outcome == .changed)
      #expect(model.library === library)
      #expect(try store.load()?.token == "new-token")
    } else {
      #expect(outcome == .changedSignInRequired)
      #expect(model.phase == .signedOut)
      #expect(model.library == nil)
      #expect(try store.load() == nil)
    }
    try await model.library?.close(removingData: false)
    await client.signOut()
  }

  @Test
  func rejectedPasswordDoesNotClearSessionOrAnnounceAcceptance() async throws {
    let (model, client, store, _) = try await accountModel()
    defer { try? store.clear() }
    let library = try #require(model.library)
    AccountActionProtocol.patchStatus = 400
    var accepted = false
    await #expect(throws: APIError.validation("Failed to update record.")) {
      _ = try await model.changePassword(
        oldPassword: "WrongExample1", password: "NewExample2", confirmation: "NewExample2",
        library: library, onAccepted: { accepted = true })
    }
    #expect(!accepted)
    #expect(try store.load()?.token == "old-token")
    #expect(AccountActionProtocol.authRequests == 1)
    #expect(model.library === library)
    try await model.library?.close(removingData: false)
    await client.signOut()
  }

  @Test
  func emailRequestKeepsConfirmedIdentity() async throws {
    let (model, client, store, _) = try await accountModel()
    defer { try? store.clear() }
    let before = model.phase
    try await model.requestEmailChange(email: "new@example.test", library: #require(model.library))
    #expect(model.phase == before)
    #expect(try store.load()?.token == "old-token")
    try await model.library?.close(removingData: false)
    await client.signOut()
  }

  @Test
  func passwordReauthenticationRejectsAnotherOwner() async throws {
    let (model, client, store, _) = try await accountModel()
    defer { try? store.clear() }
    AccountActionProtocol.reauthOwner = "another-owner"
    let outcome = try await model.changePassword(
      oldPassword: "OldExample1", password: "NewExample2", confirmation: "NewExample2",
      library: #require(model.library), onAccepted: {})
    #expect(outcome == .changedSignInRequired)
    #expect(model.phase == .signedOut)
    #expect(try store.load() == nil)
    try await model.library?.close(removingData: false)
    await client.signOut()
  }

  @Test
  func latePasswordReauthenticationCannotRestoreExpiredSession() async throws {
    let (model, _, store, _) = try await accountModel()
    defer { try? store.clear() }
    let library = try #require(model.library)
    let gate = TestResponseGate()
    AccountActionProtocol.reauthGate = gate
    defer {
      gate.release()
      AccountActionProtocol.reauthGate = nil
    }
    let task = Task {
      try await model.changePassword(
        oldPassword: "OldExample1", password: "NewExample2", confirmation: "NewExample2",
        library: library, onAccepted: {})
    }
    try #require(await gate.started.arrives(), "The request did not reach the transport")
    await model.expireSession()
    gate.release()
    await #expect(throws: APIError.cancelled) { _ = try await task.value }
    #expect(model.phase == .signedOut)
    #expect(try store.load() == nil)
  }

  @Test
  func emailChangeConfirmationExpiresOnlyTheCurrentSessionAndKeepsPendingEdits() async throws {
    let (model, _, store, localStore) = try await accountModel(
      baseURL: URL(string: "https://data.organizedglitter.app")!)
    defer { try? store.clear() }
    let library = try #require(model.library)
    let project = featureProject("pending-project", title: "Original", user: "account-owner")
    try await localStore.ingest(.diamond(project), scope: library.scope)
    _ = try await localStore.queueEdit(
      scope: library.scope, key: .init(kind: .project, id: project.id),
      patch: ["title": .string("Pending title")])
    try await library.loadLocal()
    let operation = try #require(await localStore.pendingOperations(scope: library.scope).first)
    AccountActionProtocol.refreshStatus = 401

    model.setAccountSheetPresented(true)
    model.open(try #require(URL(string: "https://organizedglitter.app/auth/confirm-email-change/one.two.three")))
    #expect(model.hasPendingAccountEmailLink)
    #expect(model.accountEmailDestination == nil)
    model.setAccountSheetPresented(false)
    let destination = try #require(model.accountEmailDestination)
    let signInRequired = try await model.confirmAccountEmail(destination, password: "FixturePassword")
    #expect(signInRequired)
    #expect(model.phase == .signedOut)
    #expect(try store.load() == nil)
    #expect(AccountActionProtocol.authRequests == 1)
    #expect(try await localStore.pendingOperations(scope: library.scope).first?.id == operation.id)
  }

  @Test
  func verificationWaitsForTheEditorSheetToClose() async throws {
    let (model, _, store, _) = try await accountModel()
    defer { try? store.clear() }

    model.setEditorSheetPresented(true)
    model.open(try #require(URL(string: "https://organizedglitter.app/auth/verify-email/one.two.three")))
    #expect(model.hasPendingAccountEmailLink)
    #expect(model.accountEmailDestination == nil)

    model.setEditorSheetPresented(false)
    let destination = try #require(model.accountEmailDestination)
    #expect(destination.link == AccountEmailLink(kind: .verification, token: "one.two.three"))
    #expect(!model.hasPendingAccountEmailLink)
  }

  @Test
  func verifyingALinkWhileSignedOutDoesNotCreateASession() async throws {
    let (model, _, store, _) = try await accountModel(
      baseURL: URL(string: "https://data.organizedglitter.app")!, signsIn: false)
    defer { try? store.clear() }
    model.open(try #require(URL(string: "https://organizedglitter.app/auth/verify-email/one.two.three")))
    let destination = try #require(model.accountEmailDestination)
    let signInRequired = try await model.confirmAccountEmail(destination, password: nil)
    #expect(!signInRequired)
    #expect(model.phase == .signedOut)
    #expect(try store.load() == nil)
    #expect(AccountActionProtocol.authRequests == 0)
  }

  private func accountModel(
    baseURL: URL = URL(string: "https://example.test")!, signsIn: Bool = true
  ) async throws
    -> (AppModel, PocketBaseClient, KeychainSessionStore, LocalLibraryStore)
  {
    AccountActionProtocol.reset()
    let store = KeychainSessionStore(service: "AccountActions.\(UUID().uuidString)")
    AccountActionProtocol.store = store
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AccountActionProtocol.self]
    let client = PocketBaseClient(
      baseURL: baseURL, sessionStore: store,
      urlSession: URLSession(configuration: configuration))
    let localStore = try LocalLibraryStore.inMemory()
    let model = AppModel(
      client: client, sessionStore: store, themeStore: ThemeStore(), localStore: localStore)
    while model.phase == .restoring { await Task.yield() }
    if signsIn {
      await model.signIn(identity: "account@example.test", password: "OldExample1")
      #expect(model.library != nil)
    }
    return (model, client, store, localStore)
  }
}

private final class AccountActionProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var store: KeychainSessionStore?
  nonisolated(unsafe) static var patchStatus = 200
  nonisolated(unsafe) static var reauthStatus = 200
  nonisolated(unsafe) static var refreshStatus = 503
  nonisolated(unsafe) static var reauthOwner = "account-owner"
  nonisolated(unsafe) static var reauthGate: TestResponseGate?
  nonisolated(unsafe) static var authRequests = 0
  nonisolated(unsafe) static var oldSessionWasCleared = false

  static func reset() {
    store = nil
    patchStatus = 200
    reauthStatus = 200
    refreshStatus = 503
    reauthOwner = "account-owner"
    reauthGate = nil
    authRequests = 0
    oldSessionWasCleared = false
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let path = request.url!.path
    var status = 200
    var body = "{}"
    if path.hasSuffix("auth-with-password") {
      Self.authRequests += 1
      let reauth = Self.authRequests > 1
      if reauth {
        Self.oldSessionWasCleared = (try? Self.store?.load()) == nil
        status = Self.reauthStatus
        Self.reauthGate?.holdResponse()
      }
      let owner = reauth ? Self.reauthOwner : "account-owner"
      let token = reauth ? "new-token" : "old-token"
      body = "{\"token\":\"\(token)\",\"record\":{\"id\":\"\(owner)\",\"email\":\"account@example.test\",\"verified\":true}}"
    } else if request.httpMethod == "PATCH" {
      status = Self.patchStatus
      body = status == 200 ? "accepted response without JSON" : #"{"status":400,"message":"Failed to update record.","data":{"oldPassword":{"code":"validation_invalid_old_password","message":"Missing or invalid old password."}}}"#
    } else if path.hasSuffix("auth-refresh") {
      status = Self.refreshStatus
    } else if path.hasSuffix("request-email-change") || path.hasSuffix("confirm-email-change")
      || path.hasSuffix("confirm-verification") {
      status = 204
    } else {
      status = 503
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: status, httpVersion: nil,
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}
