import Foundation
import Testing

@testable import OrganizedGlitter

@Suite(.serialized)
struct PocketBaseClientTests {
  @Test
  func emailChangeRequestsConfirmationWithoutEditingUser() async throws {
    let client = await accountClient(responses: [(204, "")])
    try await client.requestEmailChange(email: "new@example.test")

    let request = try #require(PocketBaseClientURLProtocol.requests.first)
    #expect(request.url?.path == "/api/collections/users/request-email-change")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "account-token")
    let body = try JSONDecoder().decode(
      [String: String].self, from: PocketBaseClientURLProtocol.requestBodies[0])
    #expect(body == ["newEmail": "new@example.test"])
    #expect(PocketBaseClientURLProtocol.requests.count == 1)
  }

  @Test
  func passwordChangeUsesAuthenticatedOwnerAndExactFields() async throws {
    let client = await accountClient(responses: [(200, #"{"id":"account-owner"}"#)])
    try await client.changePassword(
      oldPassword: "old-example", password: "new-example",
      passwordConfirmation: "confirm-example")

    let request = try #require(PocketBaseClientURLProtocol.requests.first)
    #expect(request.url?.path == "/api/collections/users/records/account-owner")
    #expect(request.httpMethod == "PATCH")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "account-token")
    let body = try JSONDecoder().decode(
      [String: String].self, from: PocketBaseClientURLProtocol.requestBodies[0])
    #expect(body == [
      "oldPassword": "old-example", "password": "new-example",
      "passwordConfirm": "confirm-example",
    ])
  }

  @Test(arguments: [400, 401, 403, 409])
  func accountWritesSurfaceRejectionWithoutReplayingCredentials(status: Int) async throws {
    let expected: APIError = switch status {
    case 400: .validation("Check the information and try again.")
    case 401: .unauthenticated
    case 403: .forbidden
    default: .conflict
    }
    let client = await accountClient(responses: [(status, "{}"), (status, "{}")])
    await #expect(throws: expected) {
      try await client.requestEmailChange(email: "new@example.test")
    }
    await #expect(throws: expected) {
      try await client.changePassword(
        oldPassword: "old-example", password: "new-example",
        passwordConfirmation: "new-example")
    }
    #expect(PocketBaseClientURLProtocol.requests.count == 2)
    #expect(!PocketBaseClientURLProtocol.requests.contains {
      $0.url?.path == "/api/collections/users/auth-refresh"
    })
  }

  @Test(arguments: [false, true], [false, true])
  func accountWritesRejectLateResponseAfterCancellation(
    password: Bool, signOut: Bool
  ) async throws {
    let client = await accountClient(responses: [(200, #"{"id":"account-owner"}"#)])
    let gate = TestResponseGate()
    PocketBaseClientURLProtocol.responseGate = gate
    defer {
      gate.release()
      PocketBaseClientURLProtocol.responseGate = nil
    }
    let task = Task {
      if password {
        try await client.changePassword(
          oldPassword: "old-example", password: "new-example",
          passwordConfirmation: "new-example")
      } else {
        try await client.requestEmailChange(email: "new@example.test")
      }
    }
    try #require(await gate.started.arrives(), "The request did not reach the transport")
    if signOut { await client.signOut() } else { task.cancel() }
    gate.release()
    await #expect(throws: APIError.cancelled) { try await task.value }
  }

  @Test
  func accountWritesRequireAuthenticationBeforeSending() async throws {
    let client = await accountClient(responses: [])
    await client.signOut()
    await #expect(throws: APIError.unauthenticated) {
      try await client.requestEmailChange(email: "new@example.test")
    }
    await #expect(throws: APIError.unauthenticated) {
      try await client.changePassword(
        oldPassword: "old-example", password: "new-example",
        passwordConfirmation: "new-example")
    }
    #expect(PocketBaseClientURLProtocol.requests.isEmpty)
  }

  @Test
  func emailConfirmationUsesExactTokenEndpointAndOmitsSessionCredential() async throws {
    let client = await accountClient(
      responses: [(204, ""), (204, "")], baseURL: URL(string: "https://data.organizedglitter.app")!)
    try await client.confirmAccountEmail(.init(kind: .verification, token: "one.two.three"))
    try await client.confirmAccountEmail(
      .init(kind: .change, token: "four.five.six"), password: "fixture-password")

    #expect(PocketBaseClientURLProtocol.requests.map { $0.url?.path } == [
      "/api/collections/users/confirm-verification",
      "/api/collections/users/confirm-email-change",
    ])
    #expect(PocketBaseClientURLProtocol.requests.allSatisfy {
      $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "Authorization") == nil
    })
    let bodies = try PocketBaseClientURLProtocol.requestBodies.map {
      try JSONDecoder().decode([String: String].self, from: $0)
    }
    #expect(bodies == [["token": "one.two.three"], ["token": "four.five.six", "password": "fixture-password"]])
  }

  @Test
  func confirmationNeverSendsLinkToAnAlternateConfiguredBackend() async {
    let client = await accountClient(responses: [])
    await #expect(throws: APIError.forbidden) {
      try await client.confirmAccountEmail(.init(kind: .verification, token: "one.two.three"))
    }
    #expect(PocketBaseClientURLProtocol.requests.isEmpty)
  }

  @Test
  func avatarUploadAndResetPatchOnlyTheAuthenticatedOwner() async throws {
    let client = await accountClient(responses: [
      (200, #"{"id":"account-owner","avatar":"avatar_file.png"}"#),
      (200, #"{"id":"account-owner","avatar":""}"#),
    ])
    let photo = ProcessedDetailPhoto(
      data: Data([0x01]), fileName: "from-photo-library.png", contentType: "image/png")
    await #expect(throws: APIError.unauthenticated) {
      _ = try await client.updateAvatar(photo, userID: "other-owner")
    }
    #expect(try await client.updateAvatar(photo, userID: "account-owner").avatar == "avatar_file.png")
    #expect(try await client.updateAvatar(nil, userID: "account-owner").avatar == "")
    #expect(PocketBaseClientURLProtocol.requests.count == 2)
    #expect(PocketBaseClientURLProtocol.requests.allSatisfy {
      $0.url?.path == "/api/collections/users/records/account-owner"
        && $0.httpMethod == "PATCH"
        && $0.value(forHTTPHeaderField: "Authorization") == "account-token"
    })
    let upload = String(decoding: PocketBaseClientURLProtocol.requestBodies[0], as: UTF8.self)
    #expect(upload.contains(#"name="avatar"; filename="avatar.png""#))
    #expect(!upload.contains("from-photo-library.png"))
    let reset = try #require(JSONSerialization.jsonObject(
      with: PocketBaseClientURLProtocol.requestBodies[1]) as? [String: Any])
    #expect(reset.count == 1)
    #expect(reset["avatar"] is NSNull)
  }

  @Test(arguments: [200, 401, 429])
  func feedbackSendsOnlyTheFormFieldsAndDoesNotReplay(status: Int) async throws {
    let client = await accountClient(responses: [(status, #"{"success":true}"#)])
    let feedback = try AccountFeedback(message: "  Synthetic feedback  ", replyEmail: "", type: .bug)
    switch status {
    case 200: try await client.submitFeedback(feedback, userID: "account-owner")
    case 401:
      await #expect(throws: APIError.unauthenticated) {
        try await client.submitFeedback(feedback, userID: "account-owner")
      }
    default:
      await #expect(throws: APIError.tryLater) {
        try await client.submitFeedback(feedback, userID: "account-owner")
      }
    }
    #expect(PocketBaseClientURLProtocol.requests.count == 1)
    let request = try #require(PocketBaseClientURLProtocol.requests.first)
    #expect(request.url?.path == "/api/organized-glitter/feedback")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "account-token")
    let body = try JSONDecoder().decode(
      [String: String].self, from: PocketBaseClientURLProtocol.requestBodies[0])
    #expect(body == ["feedback": "Synthetic feedback", "type": "bug"])
  }

  @Test
  func feedbackRequiresASuccessReceipt() async throws {
    let client = await accountClient(responses: [(200, #"{"success":false}"#)])
    let feedback = try AccountFeedback(
      message: "Synthetic feedback", replyEmail: "fixture@example.test", type: .feature)
    await #expect(throws: APIError.decoding) {
      try await client.submitFeedback(feedback, userID: "account-owner")
    }
    #expect(PocketBaseClientURLProtocol.requests.count == 1)
  }

  @Test @MainActor
  func swatchNotesSaveToTheSheetBesideThePrintedStrip() async throws {
    let strip = #"{"id":"printed","kind":"strip","page":"p","user":"account-owner","notes":"Key","photos":["key.jpg"]}"#
    let swatch = #"{"id":"personal","kind":"swatch","page":"p","user":"account-owner","notes":"Ink","photos":["ink.jpg"]}"#
    let rows = #"{"page":1,"perPage":2,"totalItems":2,"totalPages":1,"items":[\#(strip),\#(swatch)]}"#
    let saved = swatch.replacingOccurrences(of: "Ink", with: "Markers")
    let client = await accountClient(responses: [(200, rows), (200, rows), (200, #"{"reference":\#(saved)}"#)])
    let library = LibrarySession(client: client, userID: "account-owner", store: try LocalLibraryStore.inMemory())
    let model = ColorReferenceModel(library: library, pageID: "p")
    await model.load()
    #expect(model.reference?.photos == ["ink.jpg"])
    #expect(await model.save(.notes("Markers", baseline: "Ink")))
    let body = String(decoding: try #require(PocketBaseClientURLProtocol.requestBodies.last), as: UTF8.self)
    #expect(body.contains("name=\"kind\"\r\n\r\nswatch\r\n"))
    #expect(model.reference?.id == "personal")
    #expect(model.reference?.notes == "Markers")
    try await library.close(removingData: true)
  }

  @Test
  func colorReferenceNotesSendBaselineAndDecodeRemovalOfEmptyRecord() async throws {
    let client = await accountClient(responses: [(200, #"{"reference":null}"#)])
    let saved = try await client.saveColorReference(
      pageID: "page-one", userID: "account-owner", change: .notes("", baseline: "Original note"))

    #expect(saved == nil)
    let request = try #require(PocketBaseClientURLProtocol.requests.first)
    #expect(request.url?.path == "/api/coloring/pages/page-one/color-reference")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "account-token")
    let body = String(decoding: PocketBaseClientURLProtocol.requestBodies[0], as: UTF8.self)
    #expect(body.contains("name=\"action\"\r\n\r\nnotes\r\n"))
    #expect(body.contains("name=\"baselineNotes\"\r\n\r\nOriginal note\r\n"))
    #expect(body.contains("name=\"notes\"\r\n\r\n\r\n"))
  }

  @Test
  func colorReferenceUploadRetriesTheSameReceiptAndPhotoFields() async throws {
    let records = #"{"reference":{"id":"reference","page":"page-one","user":"account-owner","notes":"","photos":["strip-a.jpg","strip-b.jpg"]}}"#
    let client = await accountClient(responses: [(503, "{}"), (200, records)])
    let requestID = UUID()
    let change = ColorReferenceChange.upload([
      ProcessedDetailPhoto(data: Data([1]), fileName: "strip-a.jpg", contentType: "image/jpeg"),
      ProcessedDetailPhoto(data: Data([2]), fileName: "strip-b.jpg", contentType: "image/jpeg"),
    ], requestID: requestID)

    await #expect(throws: APIError.tryLater) {
      try await client.saveColorReference(pageID: "page-one", userID: "account-owner", change: change)
    }
    let saved = try await client.saveColorReference(
      pageID: "page-one", userID: "account-owner", change: change)
    #expect(saved?.photos == ["strip-a.jpg", "strip-b.jpg"])

    let bodies = PocketBaseClientURLProtocol.requestBodies.map { String(decoding: $0, as: UTF8.self) }
    #expect(bodies.count == 2)
    for body in bodies {
      #expect(body.contains("name=\"requestId\"\r\n\r\n\(requestID.uuidString)\r\n"))
      #expect(body.contains("name=\"photos\"; filename=\"strip-a.jpg\""))
      #expect(body.contains("name=\"photos\"; filename=\"strip-b.jpg\""))
    }
  }

  private func accountClient(
    responses: [(Int, String)], baseURL: URL = URL(string: "https://example.test")!
  ) async -> PocketBaseClient {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = responses
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: baseURL,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(
      StoredSession(token: "account-token", userID: "account-owner"))
    return client
  }

  @Test
  func appleNonceUsesThirtyTwoRandomBytesAndHashesTheRawValue() throws {
    let nonce = AppleSignInNonce(bytes: [UInt8](repeating: 0, count: 32))
    #expect(nonce.raw == String(repeating: "0", count: 64))
    #expect(nonce.digest == "60e05bd1b195af2f94112fa7197a5c88289058840ce7c6df9693756bc6250f55")
    #expect(try AppleSignInNonce.generate().raw.count == 64)
  }

  @Test
  func appleReadinessIsGuestOnlyAndDecodesAvailability() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [(200, #"{"available":true}"#), (200, #"{"available":false}"#)]
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
      ),
      urlSession: URLSession(configuration: configuration)
    )

    #expect(try await client.appleNativeReadiness())
    #expect(try await !client.appleNativeReadiness())
    #expect(PocketBaseClientURLProtocol.requests.map(\.url?.path) == [
      "/api/auth/apple/native/readiness", "/api/auth/apple/native/readiness",
    ])
    #expect(PocketBaseClientURLProtocol.requests.allSatisfy {
      $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Authorization") == nil
    })
  }

  @Test
  func appleExchangeSendsOnlyCodeNonceAndOptionalName() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (200, #"{"token":"token-1","record":{"id":"user-1","verified":true}}"#),
      (200, #"{"token":"token-2","record":{"id":"user-1","verified":true}}"#),
    ]
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )
    var components = PersonNameComponents()
    components.givenName = " Ada "
    components.familyName = " Lovelace "

    let first = try await client.signInWithApple(
      code: "code-1", nonce: "nonce-1", name: AppleNativeName(fullName: components)
    )
    let second = try await client.signInWithApple(code: "code-2", nonce: "nonce-2", name: nil)

    #expect(first.user.id == "user-1")
    #expect(second.token == "token-2")
    #expect(try store.load()?.token == "token-2")
    #expect(PocketBaseClientURLProtocol.requests.map(\.url?.path) == [
      "/api/auth/apple/native", "/api/auth/apple/native",
    ])
    #expect(PocketBaseClientURLProtocol.requests.allSatisfy {
      $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "Authorization") == nil
    })
    let firstBody = try #require(
      JSONSerialization.jsonObject(with: PocketBaseClientURLProtocol.requestBodies[0]) as? [String: Any]
    )
    #expect(firstBody["code"] as? String == "code-1")
    #expect(firstBody["nonce"] as? String == "nonce-1")
    #expect(firstBody["name"] as? [String: String] == [
      "givenName": "Ada", "familyName": "Lovelace",
    ])
    #expect(firstBody["email"] == nil)
    #expect(firstBody["user"] == nil)
    let secondBody = try #require(
      JSONSerialization.jsonObject(with: PocketBaseClientURLProtocol.requestBodies[1]) as? [String: Any]
    )
    #expect(secondBody["name"] == nil)
  }

  @Test
  func appleExchangeMapsFailuresWithoutSavingASession() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (400, "{}"), (409, "{}"), (429, "{}"), (503, "{}"),
    ]
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: AppleSignInError.invalidCredential) {
      _ = try await client.signInWithApple(code: "", nonce: "nonce", name: nil)
    }
    await #expect(throws: AppleSignInError.invalidAuthorization) {
      _ = try await client.signInWithApple(code: "code", nonce: "nonce", name: nil)
    }
    await #expect(throws: APIError.conflict) {
      _ = try await client.signInWithApple(code: "code", nonce: "nonce", name: nil)
    }
    await #expect(throws: AppleSignInError.rateLimited) {
      _ = try await client.signInWithApple(code: "code", nonce: "nonce", name: nil)
    }
    await #expect(throws: AppleSignInError.unavailable) {
      _ = try await client.signInWithApple(code: "code", nonce: "nonce", name: nil)
    }
    #expect(try store.load() == nil)
    #expect(PocketBaseClientURLProtocol.requests.count == 4)
  }

  @Test
  func appleSignOutDuringExchangeCannotPersistLateResponse() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (200, #"{"token":"token-1","record":{"id":"user-1","verified":true}}"#)
    ]
    let gate = TestResponseGate()
    PocketBaseClientURLProtocol.responseGate = gate
    defer {
      gate.release()
      PocketBaseClientURLProtocol.responseGate = nil
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    let signIn = Task {
      try await client.signInWithApple(code: "code", nonce: "nonce", name: nil)
    }
    try #require(await gate.started.arrives(), "The request did not reach the transport")
    await client.signOut()
    gate.release()

    await #expect(throws: APIError.cancelled) {
      _ = try await signIn.value
    }
    #expect(try store.load() == nil)
  }

  @Test
  func registersAndRequestsVerificationWithoutAuthentication() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (200, #"{"id":"user-1","email":"sarah@example.test","verified":false}"#),
      (204, ""),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    try await client.register(
      email: "sarah@example.test",
      username: "sarah",
      password: "password"
    )
    try await client.requestVerification(email: "sarah@example.test")

    #expect(
      PocketBaseClientURLProtocol.requests.map(\.url?.path) == [
        "/api/collections/users/records",
        "/api/collections/users/request-verification",
      ])
    #expect(
      PocketBaseClientURLProtocol.requests.allSatisfy {
        $0.value(forHTTPHeaderField: "Authorization") == nil
      })
    let body = try #require(
      JSONSerialization.jsonObject(with: PocketBaseClientURLProtocol.requestBodies[0])
        as? [String: Any])
    #expect(body["email"] as? String == "sarah@example.test")
    #expect(body["username"] as? String == "sarah")
    #expect(body["password"] as? String == "password")
    #expect(body["passwordConfirm"] as? String == "password")
    #expect(body["beta_tester"] as? Bool == true)
  }

  @Test
  func rejectsUnverifiedPasswordSessionBeforePersistingIt() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":false}}"#
      )
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: APIError.emailUnverified) {
      _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    }
    #expect(try store.load() == nil)
  }

  @Test
  func rejectsPasswordSessionWithoutVerificationStatus() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (200, #"{"token":"token-1","record":{"id":"user-1"}}"#)
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: APIError.emailUnverified) {
      _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    }
    #expect(try store.load() == nil)
  }

  @Test
  func mapsVerifiedAuthRuleRejectionToEmailVerification() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        403,
        #"{"data":{},"message":"The request doesn't satisfy the collection requirements to authenticate.","status":403}"#
      )
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: APIError.emailUnverified) {
      _ = try await client.signIn(identity: "unverified@example.test", password: "password")
    }
    #expect(try store.load() == nil)
  }

  @Test(arguments: [
    #"{"data":{},"message":"This account is restricted.","status":403}"#,
    #"{"data":{},"message":"Verification service access denied.","status":403}"#,
    #"{"data":{},"status":403}"#,
    "not-json",
    "",
  ])
  func preservesUnrelatedPasswordAuthenticationDenials(body: String) async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [(403, body)]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: APIError.forbidden) {
      _ = try await client.signIn(identity: "restricted@example.test", password: "password")
    }
    #expect(try store.load() == nil)
  }

  @Test
  func preservesAuthRuleMessageOutsidePasswordAuthentication() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        403,
        #"{"data":{},"message":"The request doesn't satisfy the collection requirements to authenticate.","status":403}"#
      )
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
      ),
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: APIError.forbidden) {
      try await client.requestPasswordReset(email: "restricted@example.test")
    }
  }

  @Test
  func requestsPasswordResetWithoutAuthentication() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [(204, "")]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    try await client.requestPasswordReset(email: "sarah@example.test")

    #expect(
      PocketBaseClientURLProtocol.requests.first?.url?.path
        == "/api/collections/users/request-password-reset")
    #expect(
      PocketBaseClientURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(
      try JSONSerialization.jsonObject(with: PocketBaseClientURLProtocol.requestBodies[0])
        as? [String: String] == ["email": "sarah@example.test"])
  }

  @Test
  func confirmsPasswordResetWithoutAuthentication() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [(204, "")]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    try await client.confirmPasswordReset(
      token: "opaque.reset.token",
      password: "ValidPass1",
      passwordConfirmation: "ValidPass1"
    )

    let request = try #require(PocketBaseClientURLProtocol.requests.first)
    #expect(request.httpMethod == "POST")
    #expect(request.url?.path == "/api/collections/users/confirm-password-reset")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(
      try JSONSerialization.jsonObject(with: PocketBaseClientURLProtocol.requestBodies[0])
        as? [String: String] == [
          "token": "opaque.reset.token",
          "password": "ValidPass1",
          "passwordConfirm": "ValidPass1",
        ])
  }

  @Test
  func mapsRejectedPasswordResetTokenWithoutExposingIt() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (400, #"{"message":"Failed to confirm password reset."}"#)
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    await #expect(throws: APIError.validation("Failed to confirm password reset.")) {
      try await client.confirmPasswordReset(
        token: "rejected.reset.token",
        password: "ValidPass1",
        passwordConfirmation: "ValidPass1"
      )
    }
  }

  @Test
  func sendsAuthenticatedPartialUpdateAndDelete() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      ),
      (200, #"{"id":"project-1","title":"Updated"}"#),
      (204, ""),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    let record: TestProject = try await client.update(
      collection: "projects",
      id: "project-1",
      body: TestProjectUpdate(title: "Updated")
    )
    try await client.delete(collection: "projects", id: "project-1")

    #expect(record == TestProject(id: "project-1", title: "Updated"))
    #expect(PocketBaseClientURLProtocol.requests.map(\.httpMethod) == ["POST", "PATCH", "DELETE"])
    #expect(
      PocketBaseClientURLProtocol.requests[1].value(forHTTPHeaderField: "Authorization")
        == "token-1"
    )
    #expect(
      try JSONDecoder().decode(
        TestProjectUpdate.self,
        from: PocketBaseClientURLProtocol.requestBodies[1]
      ) == TestProjectUpdate(title: "Updated")
    )

    await client.signOut()
  }

  @Test
  func sendsMultipartCreateAndUpdateRequests() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      ),
      (200, #"{"id":"note-1","title":"Created"}"#),
      (200, #"{"id":"page-1","title":"Updated"}"#),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    let created: TestProject = try await client.create(
      collection: "progress_notes",
      multipart: PocketBaseMultipartForm(
        fields: ["project": "project-1", "date": "2026-09-19"],
        files: [
          PocketBaseMultipartFile(
            fieldName: "image",
            fileName: "note.png",
            contentType: "image/png",
            data: Data([0x01, 0x02])
          )
        ]
      )
    )
    let updated: TestProject = try await client.update(
      collection: "coloring_pages",
      id: "page-1",
      multipart: PocketBaseMultipartForm(
        files: [
          PocketBaseMultipartFile(
            fieldName: "photos+",
            fileName: "first.png",
            contentType: "image/png",
            data: Data([0x03])
          ),
          PocketBaseMultipartFile(
            fieldName: "photos+",
            fileName: "second.png",
            contentType: "image/png",
            data: Data([0x04])
          ),
        ]
      )
    )

    #expect(created == TestProject(id: "note-1", title: "Created"))
    #expect(updated == TestProject(id: "page-1", title: "Updated"))
    #expect(PocketBaseClientURLProtocol.requests.map(\.httpMethod) == ["POST", "POST", "PATCH"])
    let createContentType = try #require(
      PocketBaseClientURLProtocol.requests[1].value(forHTTPHeaderField: "Content-Type")
    )
    let updateContentType = try #require(
      PocketBaseClientURLProtocol.requests[2].value(forHTTPHeaderField: "Content-Type")
    )
    #expect(createContentType.hasPrefix("multipart/form-data; boundary="))
    #expect(updateContentType.hasPrefix("multipart/form-data; boundary="))
    #expect(
      String(decoding: PocketBaseClientURLProtocol.requestBodies[1], as: UTF8.self)
        .contains("name=\"image\"; filename=\"note.png\""))
    let updateBody = String(
      decoding: PocketBaseClientURLProtocol.requestBodies[2],
      as: UTF8.self
    )
    #expect(updateBody.components(separatedBy: "name=\"photos+\"").count - 1 == 2)

    await client.signOut()
  }

  @Test
  func replaysIdenticalMultipartBytesAfterAuthenticationRefresh() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      ),
      (401, #"{"message":"Unauthenticated."}"#),
      (
        200,
        #"{"token":"token-2","record":{"id":"user-1","email":"sarah@example.test"}}"#
      ),
      (200, #"{"id":"note-1","title":"Created"}"#),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    let _: TestProject = try await client.create(
      collection: "progress_notes",
      multipart: PocketBaseMultipartForm(
        fields: ["project": "project-1", "date": "2026-09-19"],
        files: [
          PocketBaseMultipartFile(
            fieldName: "image",
            fileName: "note.png",
            contentType: "image/png",
            data: Data([0x01, 0x02, 0x03])
          )
        ]
      )
    )

    #expect(
      PocketBaseClientURLProtocol.requests.map(\.url?.path) == [
        "/api/collections/users/auth-with-password",
        "/api/collections/progress_notes/records",
        "/api/collections/users/auth-refresh",
        "/api/collections/progress_notes/records",
      ])
    #expect(
      PocketBaseClientURLProtocol.requests[3].value(forHTTPHeaderField: "Authorization")
        == "token-2"
    )
    #expect(
      PocketBaseClientURLProtocol.requests[1].value(forHTTPHeaderField: "Content-Type")
        == PocketBaseClientURLProtocol.requests[3].value(forHTTPHeaderField: "Content-Type")
    )
    #expect(
      PocketBaseClientURLProtocol.requestBodies[1]
        == PocketBaseClientURLProtocol.requestBodies[3]
    )

    await client.signOut()
  }

  @Test(arguments: ["GET", "POST"])
  func refreshesOnceAndRetriesAnExpiredAuthenticatedRequest(method: String) async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      ),
      (401, #"{"message":"Unauthenticated."}"#),
      (
        200,
        #"{"token":"token-2","record":{"id":"user-1","email":"sarah@example.test"}}"#
      ),
      (
        200,
        method == "GET" ? #"{"page":1,"perPage":50,"totalItems":0,"totalPages":0,"items":[]}"#
          : #"{"id":"project-1","title":"Project"}"#
      ),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    if method == "GET" {
      let records: RecordList<TestProject> = try await client.list(collection: "projects")
      #expect(records.items.isEmpty)
    } else {
      let record: TestProject = try await client.create(collection: "projects",
        body: TestProjectUpdate(title: "Project"))
      #expect(record.id == "project-1")
    }
    #expect(PocketBaseClientURLProtocol.requests.filter { $0.url?.path.hasSuffix("/projects/records") == true }
      .map(\.httpMethod) == [method, method])
    #expect(
      PocketBaseClientURLProtocol.requests.map(\.url?.path) == [
        "/api/collections/users/auth-with-password",
        "/api/collections/projects/records",
        "/api/collections/users/auth-refresh",
        "/api/collections/projects/records",
      ])
    #expect(
      PocketBaseClientURLProtocol.requests.last?.value(forHTTPHeaderField: "Authorization")
        == "token-2"
    )
    #expect(
      PocketBaseClientURLProtocol.requests.allSatisfy {
        $0.cachePolicy == .reloadIgnoringLocalCacheData
      }
    )

    await client.signOut()
  }

  @Test
  func signOutKeepsAnInFlightRefreshFromRestoringKeychain() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      ),
      (
        200,
        #"{"token":"token-2","record":{"id":"user-1","email":"sarah@example.test"}}"#
      ),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    let gate = TestResponseGate()
    PocketBaseClientURLProtocol.responseGate = gate
    defer {
      gate.release()
      PocketBaseClientURLProtocol.responseGate = nil
    }

    let refresh = Task {
      try await client.refreshAuthentication()
    }
    try #require(await gate.started.arrives(), "The request did not reach the transport")
    await client.signOut()
    gate.release()
    await #expect(throws: APIError.cancelled) { _ = try await refresh.value }

    #expect(try store.load() == nil)
  }

  @Test
  func signOutKeepsAnInFlightSignInFromRestoringKeychain() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      )
    ]
    let gate = TestResponseGate()
    PocketBaseClientURLProtocol.responseGate = gate
    defer {
      gate.release()
      PocketBaseClientURLProtocol.responseGate = nil
    }

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    let signIn = Task {
      try await client.signIn(identity: "sarah@example.test", password: "password")
    }
    try #require(await gate.started.arrives(), "The request did not reach the transport")
    await client.signOut()
    gate.release()

    await #expect(throws: APIError.cancelled) {
      _ = try await signIn.value
    }
    #expect(try store.load() == nil)
  }

  @MainActor
  @Test
  func loadsTheFirstServerFilteredLibraryPage() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (
        200,
        #"{"token":"token-1","record":{"id":"user-1","email":"sarah@example.test","verified":true}}"#
      ),
      (
        200,
        #"{"page":1,"perPage":50,"totalItems":1,"totalPages":1,"items":[{"id":"project-1","title":"Moon Garden","user":"user-1","status":"progress","kit_category":"full","created":"2026-01-01 00:00:00.000Z","updated":"2026-01-02 00:00:00.000Z"}]}"#
      ),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: store,
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "sarah@example.test", password: "password")
    let records: RecordList<DiamondProjectRecord> = try await client.list(
      collection: "projects",
      perPage: 50,
      filter: PocketBaseFilter.equals(.user, "user-1"),
      sort: "-updated",
      expand: "company,artist"
    )

    #expect(records.items.map(\.title) == ["Moon Garden"])
    let components = URLComponents(
      url: try #require(PocketBaseClientURLProtocol.requests.last?.url),
      resolvingAgainstBaseURL: false
    )
    #expect(components?.queryItems?.contains(URLQueryItem(name: "perPage", value: "50")) == true)
    #expect(
      components?.queryItems?.contains(
        URLQueryItem(name: "filter", value: #"user = "user-1""#)
      ) == true
    )
    #expect(
      components?.queryItems?.contains(
        URLQueryItem(name: "expand", value: "company,artist")
      ) == true
    )

    await client.signOut()
  }

  @Test
  func buildsFileURLsWithOptionalThumbAndPercentEncoding() throws {
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(
      baseURL: URL(string: "http://127.0.0.1:8090")!,
      sessionStore: store
    )

    let url = client.fileURL(
      collection: "coloring_books",
      recordID: "rec1",
      filename: "cover.jpg",
      token: "file-token"
    )
    #expect(
      url.absoluteString
        == "http://127.0.0.1:8090/api/files/coloring_books/rec1/cover.jpg?token=file-token")
    #expect(url.query() == "token=file-token")

    let thumbURL = client.fileURL(
      collection: "coloring_books",
      recordID: "rec1",
      filename: "cover.jpg",
      thumb: "320x420",
      token: "file-token"
    )
    #expect(
      thumbURL.absoluteString
        == "http://127.0.0.1:8090/api/files/coloring_books/rec1/cover.jpg?token=file-token&thumb=320x420"
    )

    let encodedURL = client.fileURL(
      collection: "coloring_books",
      recordID: "rec1",
      filename: "cover image.jpg",
      token: "file-token"
    )
    #expect(!encodedURL.absoluteString.contains(" "))
    #expect(encodedURL.absoluteString.contains("/cover%20image.jpg?token=file-token"))
  }

  @Test
  func requestsFileTokenWithCurrentAuthentication() async throws {
    PocketBaseClientURLProtocol.requests = []
    PocketBaseClientURLProtocol.requestBodies = []
    PocketBaseClientURLProtocol.responses = [
      (200, #"{"token":"auth-token","record":{"id":"user-1","verified":true}}"#),
      (200, #"{"token":"short-lived-file-token"}"#),
    ]

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PocketBaseClientURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://example.test")!,
      sessionStore: KeychainSessionStore(
        service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"),
      urlSession: URLSession(configuration: configuration)
    )

    _ = try await client.signIn(identity: "user", password: "password")
    #expect(try await client.fileToken() == "short-lived-file-token")
    #expect(PocketBaseClientURLProtocol.requests.last?.url?.path == "/api/files/token")
    #expect(PocketBaseClientURLProtocol.requests.last?.httpMethod == "POST")
    #expect(
      PocketBaseClientURLProtocol.requests.last?.value(forHTTPHeaderField: "Authorization")
        == "auth-token")
    await client.signOut()
  }

  @Test
  func seededBackendRoundTripsDisposableRecordsAndMultipartFiles() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["RUN_SEEDED_POCKETBASE"] == "1" else {
      return
    }

    let identity = try #require(environment["SEEDED_PB_IDENTITY"])
    let password = try #require(environment["SEEDED_PB_PASSWORD"])
    let baseURL = try #require(
      URL(string: environment["SEEDED_PB_URL"] ?? "http://127.0.0.1:8090")
    )
    let store = KeychainSessionStore(
      service: "com.interactivebuffoonery.organizedglitter.tests.\(UUID().uuidString)"
    )
    let client = PocketBaseClient(baseURL: baseURL, sessionStore: store)
    let session = try await client.signIn(identity: identity, password: password)
    var projectID: String?
    var progressNoteID: String?
    var coloringBookID: String?

    do {
      let title = "Native integration \(UUID().uuidString)"
      let created: DiamondProjectRecord = try await client.create(
        collection: "projects",
        body: [
          "user": session.user.id,
          "title": title,
          "status": "wishlist",
          "kit_category": "full",
        ]
      )
      projectID = created.id
      #expect(created.title == title)

      let updated: DiamondProjectRecord = try await client.update(
        collection: "projects",
        id: created.id,
        body: ["title": "\(title) updated"]
      )
      #expect(updated.title.hasSuffix(" updated"))

      let imageData = try #require(
        Data(
          base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )
      )
      let note: DiamondProgressNoteRecord = try await client.create(
        collection: "progress_notes",
        multipart: PocketBaseMultipartForm(
          fields: [
            "project": created.id,
            "date": "2026-09-19",
            "content": "Native integration note",
          ],
          files: [
            PocketBaseMultipartFile(
              fieldName: "image",
              fileName: "native-note.png",
              contentType: "image/png",
              data: imageData
            )
          ]
        )
      )
      progressNoteID = note.id
      #expect(note.project == created.id)
      #expect(note.image?.isEmpty == false)

      let book: ColoringBookRecord = try await client.create(
        collection: "coloring_books",
        body: SeededColoringBookCreate(
          user: session.user.id,
          title: "Native integration coloring \(UUID().uuidString)",
          status: "in_stash",
          totalPages: 1
        )
      )
      coloringBookID = book.id
      let pages: RecordList<ColoringPageRecord> = try await client.list(
        collection: "coloring_pages",
        perPage: 1,
        filter: #"book = "\#(book.id)""#,
        sort: "page_number"
      )
      let page = try #require(pages.items.first)
      #expect(page.pageNumber == 1)

      let firstUpload: ColoringPageRecord = try await client.update(
        collection: "coloring_pages",
        id: page.id,
        multipart: PocketBaseMultipartForm(
          files: [
            PocketBaseMultipartFile(
              fieldName: "photos+",
              fileName: "native-page-first.png",
              contentType: "image/png",
              data: imageData
            )
          ]
        )
      )
      let firstFilename = try #require(firstUpload.photos.first)

      let secondUpload: ColoringPageRecord = try await client.update(
        collection: "coloring_pages",
        id: page.id,
        multipart: PocketBaseMultipartForm(
          files: [
            PocketBaseMultipartFile(
              fieldName: "photos+",
              fileName: "native-page-second.png",
              contentType: "image/png",
              data: imageData
            )
          ]
        )
      )
      #expect(secondUpload.photos.count == 2)
      #expect(secondUpload.photos.contains(firstFilename))

      let refetchedPage: ColoringPageRecord = try await client.get(
        collection: "coloring_pages",
        id: page.id
      )
      #expect(refetchedPage.photos.count == 2)
      #expect(refetchedPage.photos.contains(firstFilename))

      try await client.delete(collection: "progress_notes", id: note.id)
      progressNoteID = nil
      try await client.delete(collection: "projects", id: created.id)
      projectID = nil
      try await client.delete(collection: "coloring_books", id: book.id)
      coloringBookID = nil
    } catch {
      if let progressNoteID {
        try? await client.delete(collection: "progress_notes", id: progressNoteID)
      }
      if let projectID {
        try? await client.delete(collection: "projects", id: projectID)
      }
      if let coloringBookID {
        try? await client.delete(collection: "coloring_books", id: coloringBookID)
      }
      await client.signOut()
      throw error
    }

    await client.signOut()
  }
}

private struct TestProject: Decodable, Equatable {
  let id: String
  let title: String
}

private struct TestProjectUpdate: Codable, Equatable {
  let title: String
}

private struct SeededColoringBookCreate: Encodable {
  let user: String
  let title: String
  let status: String
  let totalPages: Int

  enum CodingKeys: String, CodingKey {
    case user, title, status
    case totalPages = "total_pages"
  }
}

private final class PocketBaseClientURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var requests: [URLRequest] = []
  nonisolated(unsafe) static var requestBodies: [Data] = []
  nonisolated(unsafe) static var responses: [(Int, String)] = []
  nonisolated(unsafe) static var responseGate: TestResponseGate?

  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    Self.requests.append(request)
    Self.requestBodies.append(request.bodyData)
    let (status, body) = Self.responses.removeFirst()
    Self.responseGate?.holdResponse()

    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: status,
      httpVersion: nil,
      headerFields: nil
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
