import Foundation

struct AppleNativeName: Encodable, Sendable, Equatable {
  let givenName: String?
  let familyName: String?

  init?(fullName: PersonNameComponents?) {
    let givenName = fullName?.givenName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let familyName = fullName?.familyName?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.givenName = givenName?.isEmpty == false ? givenName : nil
    self.familyName = familyName?.isEmpty == false ? familyName : nil
    guard self.givenName != nil || self.familyName != nil else { return nil }
  }
}

enum AppleSignInError: Error, Equatable {
  case nonceGenerationFailed
  case invalidCredential
  case invalidAuthorization
  case rateLimited
  case unavailable
}

actor PocketBaseClient {
  struct ExternalAuthAttempt: Sendable {
    fileprivate let sessionGeneration: Int
    fileprivate let authGeneration: Int
  }

  nonisolated let baseURL: URL
  private let sessionStore: KeychainSessionStore
  private let urlSession: URLSession
  private let artworkStore: PrivateArtworkStore

  private var authentication: AuthenticatedSession?
  private var refreshTask: Task<AuthenticatedSession, Error>?
  private var refreshGeneration: Int?
  private var sessionGeneration = 0
  private var oauthGeneration = 0
  private var oauthAttemptID: UUID?

  init(
    baseURL: URL,
    sessionStore: KeychainSessionStore,
    urlSession: URLSession? = nil,
    artworkStore: PrivateArtworkStore = PrivateArtworkStore()
  ) {
    self.baseURL = baseURL
    self.sessionStore = sessionStore
    self.artworkStore = artworkStore
    self.urlSession = urlSession ?? Self.makeEphemeralURLSession()
  }

  private func deletionAuthentication(scope: LocalAccountScope) throws -> AuthenticatedSession {
    guard scope.backendURL == baseURL, let authentication, authentication.user.id == scope.userID else {
      throw APIError.unauthenticated
    }
    return authentication
  }

  func deletionMethods(scope: LocalAccountScope) async throws -> AccountDeletionMethods {
    _ = try deletionAuthentication(scope: scope)
    struct Methods: Decodable {
      struct Password: Decodable { let enabled: Bool }
      struct OAuth2: Decodable { let enabled: Bool; let providers: [OAuthProvider] }
      let password: Password?
      let oauth2: OAuth2
    }
    struct ExternalAuth: Decodable { let provider: String }
    let methods: Methods = try await request(path: "/api/collections/users/auth-methods",
      includesAuthentication: false)
    guard scope.userID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
      throw APIError.decoding
    }
    let links: [ExternalAuth] = try await request(
      path: "/api/collections/users/records/\(scope.userID)/external-auths",
      canRefreshAuthentication: false)
    let linked = Set(links.map(\.provider))
    let appleReady: Bool
    if linked.contains("apple") { appleReady = (try? await appleNativeReadiness()) == true }
    else { appleReady = false }
    _ = try deletionAuthentication(scope: scope)
    let configured = methods.oauth2.enabled ? Set(methods.oauth2.providers.map(\.name)) : []
    return AccountDeletionMethods(
      passwordAvailable: methods.password?.enabled == true,
      appleLinked: linked.contains("apple"),
      appleAvailable: appleReady && linked.contains("apple"),
      socialProviders: [SocialProvider.google, .discord].filter {
        configured.contains($0.rawValue) && linked.contains($0.rawValue)
      })
  }

  func verifyDeletionWithPassword(scope: LocalAccountScope, proof: String, password: String) async throws {
    let auth = try deletionAuthentication(scope: scope)
    struct Body: Encodable {
      let action = "delete_account"
      let targetProvider = "account"
      let password: String
      let proof: String
    }
    _ = try await deletionWire(path: "/api/auth/step-up/password", body: Body(password: password, proof: proof), token: auth.token)
    _ = try deletionAuthentication(scope: scope)
  }

  func verifyDeletionWithApple(scope: LocalAccountScope, proof: String, code: String, nonce: String) async throws {
    _ = try deletionAuthentication(scope: scope)
    struct Body: Encodable {
      let code: String
      let nonce: String
      let deletionUserId: String
      let deletionProof: String
    }
    let data = try await deletionWire(path: "/api/auth/apple/native", body: Body(code: code, nonce: nonce, deletionUserId: scope.userID, deletionProof: proof))
    _ = try deletionAuthentication(scope: scope)
    let response = try JSONDecoder().decode(AuthResponse.self, from: data)
    guard response.record.id == scope.userID, response.record.verified == true else { throw APIError.forbidden }
  }

  func verifyDeletionWithOAuth(
    scope: LocalAccountScope, proof: String, providerName: String,
    present: @MainActor @Sendable (URL, URL) async throws -> URL
  ) async throws {
    _ = try deletionAuthentication(scope: scope)
    let generation = sessionGeneration
    guard ["google", "discord"].contains(providerName),
      let provider = try await oauthProviders().first(where: { $0.name == providerName }) else { throw OAuthError.unavailable }
    guard generation == sessionGeneration else { throw APIError.cancelled }
    _ = try deletionAuthentication(scope: scope)
    let redirect = baseURL.appending(path: "/api/oauth2-redirect")
    let callback = try await present(provider.authorizationURL(redirectURL: redirect), redirect)
    guard generation == sessionGeneration else { throw APIError.cancelled }
    _ = try deletionAuthentication(scope: scope)
    struct Body: Encodable {
      let provider: String
      let code: String
      let codeVerifier: String
      let redirectURL: String
      let createData: [String: String]
    }
    let data = try await deletionWire(path: "/api/collections/users/auth-with-oauth2", body: Body(
      provider: providerName, code: try provider.authorizationCode(from: callback, redirectURL: redirect),
      codeVerifier: provider.codeVerifier, redirectURL: redirect.absoluteString,
      createData: ["og_step_up_action": "delete_account", "og_step_up_target_provider": "account",
        "og_step_up_user_id": scope.userID, "og_step_up_proof": proof]))
    guard generation == sessionGeneration else { throw APIError.cancelled }
    _ = try deletionAuthentication(scope: scope)
    let response = try JSONDecoder().decode(AuthResponse.self, from: data)
    guard response.record.id == scope.userID, response.record.verified == true else { throw APIError.forbidden }
  }

  func deleteAccount(scope: LocalAccountScope, proof: String, completionOnly: Bool) async throws -> AccountDeletionReceipt {
    guard scope.backendURL == baseURL else { throw APIError.forbidden }
    let token = completionOnly ? nil : try deletionAuthentication(scope: scope).token
    struct Body: Encodable { let proof: String; let confirmed = true }
    let data = try await deletionWire(path: "/api/account/delete", body: Body(proof: proof), token: token)
    let receipt = try JSONDecoder().decode(AccountDeletionReceipt.self, from: data)
    guard receipt.status == "deleted" else { throw APIError.decoding }
    return receipt
  }

  private func deletionWire(path: String, body: some Encodable, token: String? = nil) async throws -> Data {
    try Task.checkCancellation()
    let generation = sessionGeneration
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = "POST"
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(token, forHTTPHeaderField: "Authorization")
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response): (Data, URLResponse)
    do { (data, response) = try await urlSession.data(for: request) }
    catch { throw APIError.from(error) }
    guard generation == sessionGeneration else { throw APIError.cancelled }
    guard let response = response as? HTTPURLResponse else { throw APIError.server }
    guard response.statusCode == (path == "/api/auth/step-up/password" ? 204 : 200) else {
      throw APIError.from(statusCode: response.statusCode, body: Data())
    }
    return data
  }

  func signIn(identity: String, password: String) async throws -> AuthenticatedSession {
    sessionGeneration &+= 1
    let generation = sessionGeneration
    struct Body: Encodable {
      let identity: String
      let password: String
    }

    let response: AuthResponse = try await request(
      path: "/api/collections/users/auth-with-password",
      method: "POST",
      body: Body(identity: identity, password: password),
      includesAuthentication: false
    )

    guard generation == sessionGeneration else { throw APIError.cancelled }
    guard response.record.verified == true else {
      throw APIError.emailUnverified
    }
    return try persist(response.session)
  }

  func passwordAuthenticationEnabled() async throws -> Bool {
    struct Methods: Decodable {
      struct Password: Decodable { let enabled: Bool }
      let password: Password
    }
    let methods: Methods = try await request(
      path: "/api/collections/users/auth-methods", includesAuthentication: false)
    return methods.password.enabled
  }

  func oauthProviders() async throws -> [OAuthProvider] {
    struct Methods: Decodable {
      struct OAuth2: Decodable {
        let enabled: Bool
        let providers: [OAuthProvider]
      }
      let oauth2: OAuth2
    }

    let methods: Methods = try await request(
      path: "/api/collections/users/auth-methods",
      includesAuthentication: false
    )
    return methods.oauth2.enabled
      ? methods.oauth2.providers.filter { $0.name == "google" || $0.name == "discord" }
      : []
  }

  func appleNativeReadiness() async throws -> Bool {
    struct Readiness: Decodable {
      let available: Bool
    }

    let readiness: Readiness = try await request(
      path: "/api/auth/apple/native/readiness",
      includesAuthentication: false
    )
    return readiness.available
  }

  func signInWithApple(
    code: String,
    nonce: String,
    name: AppleNativeName?
  ) async throws -> AuthenticatedSession {
    guard !code.isEmpty, !nonce.isEmpty else {
      throw AppleSignInError.invalidCredential
    }
    try Task.checkCancellation()
    let attempt = beginExternalAuthAttempt()

    struct Body: Encodable {
      let code: String
      let nonce: String
      let name: AppleNativeName?

      enum CodingKeys: String, CodingKey {
        case code, nonce, name
      }

      func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(nonce, forKey: .nonce)
        try container.encodeIfPresent(name, forKey: .name)
      }
    }

    var request = URLRequest(url: baseURL.appending(path: "/api/auth/apple/native"))
    request.httpMethod = "POST"
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(Body(code: code, nonce: nonce, name: name))

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await urlSession.data(for: request)
    } catch {
      throw APIError.from(error)
    }
    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.server
    }
    switch httpResponse.statusCode {
    case 200..<300:
      break
    case 400:
      throw AppleSignInError.invalidAuthorization
    case 409:
      throw APIError.conflict
    case 429:
      throw AppleSignInError.rateLimited
    case 503:
      throw AppleSignInError.unavailable
    default:
      throw APIError.from(statusCode: httpResponse.statusCode, body: data)
    }

    let authResponse: AuthResponse
    do {
      authResponse = try JSONDecoder().decode(AuthResponse.self, from: data)
    } catch {
      throw APIError.decoding
    }
    return try acceptExternalAuthResponse(authResponse, attempt: attempt)
  }

  func signInWithOAuth(
    providerName: String,
    attemptID: UUID = UUID(),
    present: @MainActor @Sendable (URL, URL) async throws -> URL
  ) async throws -> AuthenticatedSession {
    try Task.checkCancellation()
    let attempt = beginExternalAuthAttempt(id: attemptID)
    guard let provider = try await oauthProviders().first(where: { $0.name == providerName }) else {
      throw OAuthError.unavailable
    }
    try checkExternalAuthAttempt(attempt)
    let redirectURL = baseURL.appending(path: "/api/oauth2-redirect")
    let authorizationURL = try provider.authorizationURL(redirectURL: redirectURL)
    let callback = try await present(authorizationURL, redirectURL)
    try checkExternalAuthAttempt(attempt)
    let code = try provider.authorizationCode(from: callback, redirectURL: redirectURL)

    struct Exchange: Encodable {
      let provider: String
      let code: String
      let codeVerifier: String
      let redirectURL: String
    }
    let response: AuthResponse = try await request(
      path: "/api/collections/users/auth-with-oauth2",
      method: "POST",
      body: Exchange(
        provider: provider.name,
        code: code,
        codeVerifier: provider.codeVerifier,
        redirectURL: redirectURL.absoluteString
      ),
      includesAuthentication: false
    )
    return try acceptExternalAuthResponse(response, attempt: attempt)
  }

  func beginExternalAuthAttempt(id: UUID = UUID()) -> ExternalAuthAttempt {
    oauthAttemptID = id
    oauthGeneration &+= 1
    return ExternalAuthAttempt(
      sessionGeneration: sessionGeneration,
      authGeneration: oauthGeneration
    )
  }

  func cancelExternalAuthAttempt(id: UUID) {
    guard oauthAttemptID == id else { return }
    oauthAttemptID = nil
    oauthGeneration &+= 1
  }

  func acceptExternalAuthResponse(
    _ response: AuthResponse,
    attempt: ExternalAuthAttempt
  ) throws -> AuthenticatedSession {
    guard response.record.verified == true else { throw APIError.emailUnverified }
    try checkExternalAuthAttempt(attempt)
    return try persist(response.session)
  }

  private func checkExternalAuthAttempt(_ attempt: ExternalAuthAttempt) throws {
    try Task.checkCancellation()
    guard attempt.authGeneration == oauthGeneration,
      attempt.sessionGeneration == sessionGeneration
    else {
      throw APIError.cancelled
    }
  }

  func register(email: String, username: String, password: String) async throws {
    struct Body: Encodable {
      let email: String
      let username: String
      let password: String
      let passwordConfirm: String
      let betaTester = true

      enum CodingKeys: String, CodingKey {
        case email, username, password, passwordConfirm
        case betaTester = "beta_tester"
      }
    }

    let _: UserRecord = try await request(
      path: "/api/collections/users/records",
      method: "POST",
      body: Body(
        email: email,
        username: username,
        password: password,
        passwordConfirm: password
      ),
      includesAuthentication: false
    )
  }

  func requestVerification(email: String) async throws {
    struct Body: Encodable {
      let email: String
    }

    _ = try await send(
      path: "/api/collections/users/request-verification",
      method: "POST",
      body: Body(email: email),
      includesAuthentication: false
    )
  }

  func requestEmailChange(email: String) async throws {
    struct Body: Encodable {
      let newEmail: String
    }

    _ = try await send(
      path: "/api/collections/users/request-email-change",
      method: "POST",
      body: Body(newEmail: email),
      canRefreshAuthentication: false
    )
  }

  func confirmAccountEmail(_ link: AccountEmailLink, password: String? = nil) async throws {
    guard link.isForBackend(baseURL), let token = link.token else { throw APIError.forbidden }
    struct Body: Encodable {
      let token: String
      let password: String?
    }
    let action: String
    let body: Body
    switch link.kind {
    case .verification:
      action = "confirm-verification"
      body = Body(token: token, password: nil)
    case .change:
      guard let password, !password.isEmpty else {
        throw APIError.validation("Enter your current password.")
      }
      action = "confirm-email-change"
      body = Body(token: token, password: password)
    }
    _ = try await sendResponseEncoded(
      path: "/api/collections/users/\(action)",
      method: "POST",
      body: try PocketBaseRequestBody(json: body),
      includesAuthentication: false,
      blocksRedirects: true
    )
  }

  func updateAvatar(_ photo: ProcessedDetailPhoto?, userID: String) async throws -> UserRecord {
    guard isAuthenticated(as: userID) else { throw APIError.unauthenticated }
    let body: PocketBaseRequestBody
    if let photo {
      let filename = photo.contentType == "image/png" ? "avatar.png" : "avatar.jpg"
      let file = PocketBaseMultipartFile(
        fieldName: "avatar", fileName: filename, contentType: photo.contentType, data: photo.data)
      body = try PocketBaseRequestBody(multipart: PocketBaseMultipartForm(files: [file]))
    } else {
      struct Reset: Encodable {
        func encode(to encoder: Encoder) throws {
          var container = encoder.container(keyedBy: CodingKeys.self)
          try container.encodeNil(forKey: .avatar)
        }
        enum CodingKeys: String, CodingKey { case avatar }
      }
      body = try PocketBaseRequestBody(json: Reset())
    }
    let user: UserRecord = try await requestEncoded(
      path: "/api/collections/users/records/\(userID)", method: "PATCH", body: body,
      canRefreshAuthentication: false)
    guard user.id == userID else { throw APIError.decoding }
    return user
  }

  func submitFeedback(_ feedback: AccountFeedback, userID: String) async throws {
    guard isAuthenticated(as: userID) else { throw APIError.unauthenticated }
    struct Receipt: Decodable { let success: Bool }
    let body = try PocketBaseRequestBody(json: feedback)
    let (data, _) = try await sendResponseEncoded(
      path: "/api/organized-glitter/feedback", method: "POST", body: body,
      canRefreshAuthentication: false, blocksRedirects: true)
    guard (try? JSONDecoder().decode(Receipt.self, from: data))?.success == true else {
      throw APIError.decoding
    }
  }

  func requestPasswordReset(email: String) async throws {
    struct Body: Encodable {
      let email: String
    }

    _ = try await send(
      path: "/api/collections/users/request-password-reset",
      method: "POST",
      body: Body(email: email),
      includesAuthentication: false
    )
  }

  func confirmPasswordReset(
    token: String,
    password: String,
    passwordConfirmation: String
  ) async throws {
    struct Body: Encodable {
      let token: String
      let password: String
      let passwordConfirm: String
    }

    _ = try await send(
      path: "/api/collections/users/confirm-password-reset",
      method: "POST",
      body: Body(
        token: token,
        password: password,
        passwordConfirm: passwordConfirmation
      ),
      includesAuthentication: false
    )
  }

  func changePassword(
    oldPassword: String,
    password: String,
    passwordConfirmation: String
  ) async throws {
    guard let authentication else { throw APIError.unauthenticated }
    struct Body: Encodable {
      let oldPassword: String
      let password: String
      let passwordConfirm: String
    }

    _ = try await send(
      path: "/api/collections/users/records/\(authentication.user.id)",
      method: "PATCH",
      body: Body(
        oldPassword: oldPassword,
        password: password,
        passwordConfirm: passwordConfirmation
      ),
      canRefreshAuthentication: false
    )
  }

  func reauthenticateAfterPasswordChange(
    identity: String, password: String, expectedUserID: String
  ) async throws -> AuthenticatedSession {
    guard authentication?.user.id == expectedUserID else { throw APIError.cancelled }
    try sessionStore.clear()
    authentication = nil
    sessionGeneration &+= 1
    let generation = sessionGeneration
    refreshTask?.cancel()
    refreshTask = nil
    refreshGeneration = nil
    struct Body: Encodable {
      let identity: String
      let password: String
    }
    let response: AuthResponse = try await request(
      path: "/api/collections/users/auth-with-password",
      method: "POST", body: Body(identity: identity, password: password),
      includesAuthentication: false)
    guard generation == sessionGeneration, !Task.isCancelled else { throw APIError.cancelled }
    guard response.record.id == expectedUserID else { throw APIError.forbidden }
    guard response.record.verified == true else { throw APIError.emailUnverified }
    return try persist(response.session)
  }

  func restore(_ stored: StoredSession) async throws -> AuthenticatedSession {
    prepareOfflineSession(stored)
    return try await refreshAuthentication()
  }

  func prepareOfflineSession(_ stored: StoredSession) {
    sessionGeneration &+= 1
    refreshTask?.cancel()
    refreshTask = nil
    refreshGeneration = nil
    authentication = AuthenticatedSession(
      token: stored.token,
      user: UserRecord(
        id: stored.userID,
        email: nil,
        verified: nil,
        username: nil,
        name: nil,
        avatar: nil,
        timezone: nil,
        themePreference: nil,
        themePalette: nil,
        analyticsOptOut: nil,
        created: nil,
        updated: nil
      )
    )

  }

  func refreshAuthentication() async throws -> AuthenticatedSession {
    do { return try await refreshAuthenticationTrackingFailure() }
    catch let failure as LibraryRequestFailure { throw failure.error }
  }

  private func refreshAuthenticationTrackingFailure() async throws -> AuthenticatedSession {
    if let refreshTask {
      guard let refreshGeneration else {
        throw LibraryRequestFailure(.authentication, error: .server)
      }
      return try acceptRefresh(
        try await refreshTask.value,
        generation: refreshGeneration
      )
    }

    guard let authentication else {
      throw APIError.unauthenticated
    }

    let generation = sessionGeneration
    let task = Task { [baseURL, urlSession] in
      var request = URLRequest(
        url: baseURL.appending(path: "/api/collections/users/auth-refresh")
      )
      request.httpMethod = "POST"
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      request.setValue(authentication.token, forHTTPHeaderField: "Authorization")

      let data: Data
      let response: URLResponse
      do {
        (data, response) = try await urlSession.data(for: request)
      } catch {
        throw LibraryRequestFailure(.authentication, transportError: error)
      }

      guard let httpResponse = response as? HTTPURLResponse else {
        throw LibraryRequestFailure(.authentication, error: .server)
      }
      guard 200..<300 ~= httpResponse.statusCode else {
        throw LibraryRequestFailure(.authentication, response: httpResponse, data: data)
      }

      let authResponse: AuthResponse
      do {
        authResponse = try JSONDecoder().decode(AuthResponse.self, from: data)
      } catch {
        throw LibraryRequestFailure(.authentication, error: .decoding)
      }

      return authResponse.session
    }

    refreshTask = task
    refreshGeneration = generation
    defer {
      if refreshGeneration == generation {
        refreshTask = nil
        refreshGeneration = nil
      }
    }

    do {
      return try acceptRefresh(try await task.value, generation: generation)
    } catch {
      if generation == sessionGeneration,
        let apiError = (error as? LibraryRequestFailure)?.error ?? (error as? APIError),
        apiError == .unauthenticated || apiError == .forbidden
      {
        self.authentication = nil
      }
      throw error
    }
  }

  func signOut() {
    sessionGeneration &+= 1
    oauthGeneration &+= 1
    authentication = nil
    refreshTask?.cancel()
    refreshTask = nil
    refreshGeneration = nil
    try? sessionStore.clear()
  }

  func list<Record: Decodable & Sendable>(
    collection: String,
    page: Int = 1,
    perPage: Int = 50,
    filter: String? = nil,
    sort: String? = nil,
    expand: String? = nil,
    fields: String? = nil,
    requiringUserID: String? = nil
  ) async throws -> RecordList<Record> {
    if let requiringUserID, !isAuthenticated(as: requiringUserID) { throw APIError.cancelled }
    var queryItems = [
      URLQueryItem(name: "page", value: String(page)),
      URLQueryItem(name: "perPage", value: String(perPage)),
    ]
    if let filter, !filter.isEmpty {
      queryItems.append(URLQueryItem(name: "filter", value: filter))
    }
    if let sort, !sort.isEmpty {
      queryItems.append(URLQueryItem(name: "sort", value: sort))
    }
    if let expand, !expand.isEmpty {
      queryItems.append(URLQueryItem(name: "expand", value: expand))
    }

    if let fields, !fields.isEmpty {
      queryItems.append(URLQueryItem(name: "fields", value: fields))
    }

    return try await request(
      path: "/api/collections/\(collection)/records",
      queryItems: queryItems
    )
  }

  func craftingHistory(userID: String, now: Date) async throws -> CraftingHistory {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    struct Note: Decodable, Identifiable, Sendable {
      let id: String
      let date: String
    }
    struct Activity: Decodable, Identifiable, Sendable {
      let id: String
      let user: String
      let slot: String
    }
    let owner = PocketBaseFilter.equals(.user, userID)
    let diamond: [Note] = try await craftingRecords(
      "progress_notes", userID: userID, filter: PocketBaseFilter.equals(.projectUser, userID),
      fields: "id,date")
    let coloring: [Note] = try await craftingRecords(
      "coloring_page_progress_notes", userID: userID,
      filter: PocketBaseFilter.all([owner, PocketBaseFilter.equals(.pageBookUser, userID)]),
      fields: "id,date")
    let since = PocketBaseDate.string(from: now.addingTimeInterval(-400 * 86_400))
      .replacingOccurrences(of: "T", with: " ")
    let activity: [Activity] = try await craftingRecords(
      "crafting_activity", userID: userID,
      filter: PocketBaseFilter.all([owner, PocketBaseFilter.greaterThanOrEqual(.slot, since)]),
      fields: "id,user,slot")
    let marks: [CraftingDayMark] = try await craftingRecords(
      CraftingDayMark.collection, userID: userID, filter: owner, fields: "id,user,day")
    guard activity.allSatisfy({ $0.user == userID }), marks.allSatisfy({ $0.user == userID })
    else { throw APIError.decoding }
    return CraftingHistory(
      noteDays: Set(Set((diamond + coloring).map(\.date)).compactMap(CraftingStreak.savedDay)),
      slots: activity.compactMap { CraftingStreak.slot($0.slot) },
      marks: marks.filter { CraftingStreak.savedDay($0.day) == $0.day })
  }

  private func craftingRecords<Record: Decodable & Identifiable & Sendable>(
    _ collection: String, userID: String, filter: String, fields: String
  ) async throws -> [Record] where Record.ID == String {
    let pageSize = 500
    var records: [Record] = []
    var seen: Set<String> = []
    var expectedTotal: Int?
    var page = 1
    while true {
      try Task.checkCancellation()
      guard isAuthenticated(as: userID) else { throw APIError.cancelled }
      let result: RecordList<Record> = try await list(
        collection: collection, page: page, perPage: pageSize, filter: filter,
        sort: "id", fields: fields)
      guard result.page == page, result.perPage == pageSize,
        (0...10_000).contains(result.totalItems),
        result.totalPages == (result.totalItems + pageSize - 1) / pageSize,
        expectedTotal == nil || expectedTotal == result.totalItems,
        result.items.count == min(pageSize, result.totalItems - records.count)
      else { throw APIError.decoding }
      for record in result.items {
        guard !record.id.isEmpty, seen.insert(record.id).inserted else { throw APIError.decoding }
      }
      records.append(contentsOf: result.items)
      if records.count == result.totalItems { return records }
      expectedTotal = result.totalItems
      page += 1
    }
  }

  func markCraftingDay(_ day: String, userID: String) async throws -> CraftingDayMark {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    struct Body: Encodable {
      let user: String
      let day: String
    }
    let mark: CraftingDayMark = try await create(
      collection: CraftingDayMark.collection, body: Body(user: userID, day: day))
    guard mark.user == userID, mark.day == day, !mark.id.isEmpty else { throw APIError.decoding }
    return mark
  }

  func unmarkCraftingDay(_ id: String, userID: String) async throws {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    try await delete(collection: CraftingDayMark.collection, id: id)
  }

  func get<Record: Decodable & Sendable>(
    collection: String,
    id: String,
    expand: String? = nil
  ) async throws -> Record {
    let queryItems = expand.map { [URLQueryItem(name: "expand", value: $0)] } ?? []
    return try await request(
      path: "/api/collections/\(collection)/records/\(id)",
      queryItems: queryItems
    )
  }

  func allRecords<Record: Decodable & Sendable>(
    collection: String,
    filter: String? = nil,
    sort: String? = nil,
    expand: String? = nil,
    requiringUserID: String? = nil
  ) async throws -> [Record] {
    var records: [Record] = []
    var page = 1
    var totalPages = 1

    repeat {
      let result: RecordList<Record> = try await list(
        collection: collection,
        page: page,
        filter: filter,
        sort: sort,
        expand: expand,
        requiringUserID: requiringUserID
      )
      records.append(contentsOf: result.items)
      totalPages = result.totalPages
      page += 1
    } while page <= totalPages

    return records
  }

  func create<Record: Decodable & Sendable>(
    collection: String,
    body: some Encodable,
    canRefreshAuthentication: Bool = true,
    requiringUserID: String? = nil
  ) async throws -> Record {
    if let requiringUserID, !isAuthenticated(as: requiringUserID) { throw APIError.cancelled }
    return try await request(
      path: "/api/collections/\(collection)/records",
      method: "POST",
      body: body,
      canRefreshAuthentication: canRefreshAuthentication
    )
  }

  func create<Record: Decodable & Sendable>(
    collection: String,
    multipart: PocketBaseMultipartForm
  ) async throws -> Record {
    try await requestEncoded(
      path: "/api/collections/\(collection)/records",
      method: "POST",
      body: try PocketBaseRequestBody(multipart: multipart)
    )
  }

  func update<Record: Decodable & Sendable>(
    collection: String,
    id: String,
    body: some Encodable,
    expectedRevision: Int? = nil
  ) async throws -> Record {
    try await requestEncoded(
      path: "/api/collections/\(collection)/records/\(id)",
      method: "PATCH",
      body: try PocketBaseRequestBody(json: body),
      headers: revisionHeaders(expectedRevision)
    )
  }

  func update<Record: Decodable & Sendable>(
    collection: String,
    id: String,
    multipart: PocketBaseMultipartForm,
    expectedRevision: Int? = nil
  ) async throws -> Record {
    try await requestEncoded(
      path: "/api/collections/\(collection)/records/\(id)",
      method: "PATCH",
      body: try PocketBaseRequestBody(multipart: multipart),
      headers: revisionHeaders(expectedRevision)
    )
  }

  private func revisionHeaders(_ revision: Int?) -> [String: String] {
    revision.map { ["X-OG-Expected-Revision": String($0)] } ?? [:]
  }

  func bookVersion(id: String, userID: String, includeRelations: Bool = false) async throws -> BookVersion {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    let generation = sessionGeneration
    let version: BookVersion = try await get(
      collection: "coloring_books", id: id,
      expand: includeRelations ? "publisher,illustrator,coloring_book_tags_via_book.tag" : nil)
    guard generation == sessionGeneration else { throw APIError.cancelled }
    guard version.book.id == id, version.book.user == userID else { throw APIError.forbidden }
    return version
  }

  func bookRevision(id: String, userID: String, matching condition: BookWriteCondition) async throws -> Int {
    let current = try await bookVersion(id: id, userID: userID)
    switch condition {
    case .lastUpdated(let updated):
      guard !updated.isEmpty, current.book.updated == updated else { throw APIError.conflict }
    case .cover(let filename):
      guard (current.book.coverImage ?? "") == filename else { throw APIError.conflict }
    case .reviewed(let revision):
      guard current.revision == revision else { throw APIError.conflict }
    }
    return current.revision
  }

  /// Reads the cover and album online; the mobile snapshot does not carry the album.
  func coverAlbum(projectID: String, userID: String) async throws -> CoverAlbumState {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    let generation = sessionGeneration
    let result: CoverAlbumSave = try await get(collection: "projects", id: projectID)
    guard sessionGeneration == generation else { throw APIError.cancelled }
    guard result.project.id == projectID, result.project.user == userID else { throw APIError.forbidden }
    return result.state
  }

  /// Applies a cover or album change only if nobody saved the project since 'revision'.
  func updateCoverAlbum(
    projectID: String, userID: String, update: CoverAlbumUpdate, revision: Int
  ) async throws -> CoverAlbumSave {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    let generation = sessionGeneration
    let saved: CoverAlbumSave = try await requestEncoded(
      path: "/api/collections/projects/records/\(projectID)",
      queryItems: [URLQueryItem(name: "expand", value: "company,artist")],
      method: "PATCH",
      body: try PocketBaseRequestBody(multipart: update.form()),
      headers: revisionHeaders(revision))
    guard sessionGeneration == generation else { throw APIError.cancelled }
    guard saved.project.id == projectID, saved.project.user == userID else { throw APIError.forbidden }
    return saved
  }

  func delete(collection: String, id: String) async throws {
    _ = try await send(
      path: "/api/collections/\(collection)/records/\(id)",
      method: "DELETE"
    )
  }

  func isAuthenticated(as userID: String) -> Bool {
    authentication?.user.id == userID
  }

  func progressNote(
    matching original: ProgressNoteItem, userID: String, uploading form: PocketBaseMultipartForm? = nil
  ) async throws -> ProgressNoteItem {
    guard isAuthenticated(as: userID) else { throw APIError.unauthenticated }
    let generation = sessionGeneration
    let path = "/api/collections/\(original.collection)/records/\(original.recordID)"
    let body = try form.map { try PocketBaseRequestBody(multipart: $0) }
    let note: ProgressNoteItem
    switch original {
    case .diamond:
      note = .diamond(try await requestEncoded(
        path: path, method: form == nil ? "GET" : "PATCH", body: body, canRefreshAuthentication: form == nil))
    case .coloring:
      note = .coloring(try await requestEncoded(
        path: path, method: form == nil ? "GET" : "PATCH", body: body, canRefreshAuthentication: form == nil))
    }
    guard generation == sessionGeneration, isAuthenticated(as: userID) else { throw APIError.cancelled }
    guard note.recordID == original.recordID else { throw APIError.decoding }
    switch (original, note) {
    case (.diamond(let before), .diamond(let after)) where before.project == after.project:
      return note
    case (.coloring(let before), .coloring(let after))
      where before.page == after.page && before.user == userID && after.user == userID:
      return note
    default: throw APIError.decoding
    }
  }

  func copyProgressPhoto<Record: Decodable & Sendable>(
    _ selection: ProgressPhotoSelection, userID: String
  ) async throws -> Record {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    let generation = sessionGeneration
    let saved: Record = try await request(
      path: "/api/detail/\(selection.kind.rawValue)/\(selection.parentID)/progress-photo",
      method: "POST", body: selection.payload, canRefreshAuthentication: false)
    guard sessionGeneration == generation, isAuthenticated(as: userID) else { throw APIError.cancelled }
    return saved
  }

  func setMainPagePhoto(pageID: String, filename: String, userID: String) async throws -> ColoringPageRecord {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    struct Body: Encodable { let filename: String }
    return try await request(
      path: "/api/coloring/pages/\(pageID)/main-photo", method: "POST", body: Body(filename: filename))
  }

  func removePagePhoto(pageID: String, filename: String, userID: String) async throws -> ColoringPageRecord {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    return try await update(collection: "coloring_pages", id: pageID, body: ["photos-": [filename]])
  }

  func saveColorReference(
    pageID: String, userID: String, kind: ColorReferenceKind = .strip, change: ColorReferenceChange
  ) async throws -> ColorReferenceRecord? {
    guard isAuthenticated(as: userID) else { throw APIError.cancelled }
    let form = change.form
    var fields = form.fields
    fields["kind"] = kind.rawValue
    let response: ColorReferenceResponse = try await requestEncoded(
      path: "/api/coloring/pages/\(pageID)/color-reference", method: "POST",
      body: try PocketBaseRequestBody(multipart: PocketBaseMultipartForm(fields: fields, files: form.files)))
    return response.reference
  }

  func diamondStatsSummary(year: Int) async throws -> DiamondStatsSummary {
    try validateStatsYear(year)
    return try await request(
      path: "api/stats/summary", queryItems: [URLQueryItem(name: "year", value: String(year))])
  }

  func coloringStatsSummary(year: Int) async throws -> ColoringStatsSummary {
    try validateStatsYear(year)
    return try await request(
      path: "api/stats/coloring/summary",
      queryItems: [URLQueryItem(name: "year", value: String(year))])
  }

  func statsCompletions(year: Int, coloring: Bool) async throws -> StatsCompletions {
    try validateStatsYear(year)
    return try await request(
      path: coloring ? "api/stats/coloring/completions" : "api/stats/completions",
      queryItems: [URLQueryItem(name: "year", value: String(year))])
  }

  func statsFinishes(in month: StatsMonth, craft: CraftScope, userID: String) async throws -> [StatsFinish] {
    let generation = sessionGeneration
    func checkSession() throws {
      guard isAuthenticated(as: userID), generation == sessionGeneration, !Task.isCancelled else {
        throw APIError.cancelled
      }
    }
    try checkSession()
    var projects: [DiamondProjectRecord] = []
    var pages: [ColoringPageRecord] = []
    if craft.includes(.diamonds) {
      projects = try await allRecords(
        collection: "projects",
        filter: PocketBaseFilter.all([PocketBaseFilter.equals(.user, userID), month.filter(for: .dateCompleted)]),
        sort: "-date_completed,title,id", requiringUserID: userID)
      try checkSession()
      guard projects.allSatisfy({ $0.user == userID }) else { throw APIError.forbidden }
    }
    if craft.includes(.pages) {
      pages = try await allRecords(
        collection: "coloring_pages",
        filter: PocketBaseFilter.all([
          PocketBaseFilter.equals(.bookUser, userID), PocketBaseFilter.equals(.status, PageStatus.completed.rawValue),
          month.filter(for: .completedAt),
        ]),
        sort: "-completed_at,page_number,id", expand: "book,mediums", requiringUserID: userID)
      try checkSession()
      guard pages.allSatisfy({ $0.expand?.book?.user == userID && $0.expand?.book?.id == $0.book })
      else { throw APIError.forbidden }
    }
    return month.finishes(projects: projects, pages: pages)
  }

  func statsReports(selection: StatsSelection, userID: String) async throws -> [StatsReport] {
    let generation = sessionGeneration
    var reports: [StatsReport] = []
    for craft in [CraftScope.diamond, .coloring] where selection.craft == .all || selection.craft == craft {
      guard isAuthenticated(as: userID), generation == sessionGeneration, !Task.isCancelled else {
        throw APIError.cancelled
      }
      reports.append(try await statsReport(craft: craft, time: selection.time))
    }
    guard generation == sessionGeneration, !Task.isCancelled else { throw APIError.cancelled }
    return reports
  }

  private func statsReport(craft: CraftScope, time: StatsTimeScope) async throws -> StatsReport {
    let year = time.year ?? StatsTimeScope.currentYear
    let coloring = craft == .coloring
    let prefix = coloring ? "api/stats/coloring" : "api/stats"
    let generation = sessionGeneration
    func checkSession() throws {
      guard generation == sessionGeneration, !Task.isCancelled else { throw APIError.cancelled }
    }

    let tiles: [StatsTile]
    let generatedAt: String
    if coloring {
      let summary = try await coloringStatsSummary(year: year)
      guard summary.year == year else { throw APIError.decoding }
      tiles = summary.tiles(for: time)
      generatedAt = summary.generatedAt
    } else {
      let summary = try await diamondStatsSummary(year: year)
      guard summary.year == year else { throw APIError.decoding }
      tiles = summary.tiles(for: time)
      generatedAt = summary.generatedAt
    }
    try checkSession()

    var monthly: StatsCompletions?
    if time.year != nil {
      let response = try await statsCompletions(year: year, coloring: coloring)
      guard response.year == year else { throw APIError.decoding }
      monthly = response
      try checkSession()
    }
    let yearly: StatsYearlyCompletions = try await request(path: "\(prefix)/completions/yearly")
    try checkSession()
    let timing: StatsTiming = try await request(path: "\(prefix)/completion-times")
    try checkSession()

    let groups: [StatsCollectionGroup]
    var mostCommonSize: String?
    if coloring {
      let collection: ColoringStatsCollection = try await request(path: "\(prefix)/collection")
      groups = collection.groups
    } else {
      let collection: DiamondStatsCollection = try await request(path: "\(prefix)/collection")
      groups = collection.groups
      mostCommonSize = collection.mostCommonSize
    }
    try checkSession()
    return StatsReport(
      craft: craft, summary: tiles, monthly: monthly, yearly: yearly,
      timing: timing, collection: groups, generatedAt: generatedAt, mostCommonSize: mostCommonSize)
  }

  private func validateStatsYear(_ year: Int) throws {
    guard (1900...2100).contains(year) else {
      throw APIError.validation("Choose a year from 1900 through 2100.")
    }
  }

  func mobileSnapshot(userID: String? = nil, tracksFailure: Bool = false) async throws -> LocalFullSnapshot {
    if let userID, !isAuthenticated(as: userID) { throw APIError.cancelled }
    if !tracksFailure { return try await request(path: "/api/mobile/sync/snapshot") }
    let response = try await sendResponseEncoded(
      path: "/api/mobile/sync/snapshot", libraryRequest: .snapshot)
    do { return try JSONDecoder().decode(LocalFullSnapshot.self, from: response.data) }
    catch { throw LibraryRequestFailure(.snapshot, error: .decoding, status: response.status) }
  }

  func applyLocalOperation(_ operation: LocalPendingOperation, tracksFailure: Bool = false) async throws -> LibraryItem {
    try await applyLocalOperationWithReceipt(operation, tracksFailure: tracksFailure).record
  }

  func applyLocalOperationWithReceipt(
    _ operation: LocalPendingOperation, tracksFailure: Bool = false
  ) async throws -> (record: LibraryItem, undo: PageStatusUndo?) {
    struct Body: Encodable {
      let operationId: String
      let collection: String
      let recordId: String
      let base: [String: LocalJSONValue]
      let patch: [String: LocalJSONValue]
    }
    let body = Body(
      operationId: operation.id.uuidString, collection: operation.key.kind.rawValue,
      recordId: operation.key.id, base: operation.base, patch: operation.patch)
    let result = try await sendResponseEncoded(
      path: "/api/mobile/sync/apply", method: "POST",
      body: PocketBaseRequestBody(json: body), acceptedStatusCodes: [409],
      libraryRequest: tracksFailure ? .apply : nil)
    let object = try JSONSerialization.jsonObject(with: result.data) as? [String: Any]
    guard let object else { throw APIError.decoding }
    if result.status == 409 {
      guard object["reason"] as? String == "field_conflict" else {
        throw APIError.validation("This edit could not be retried safely.")
      }
    }
    guard let recordObject = object["record"] else { throw APIError.decoding }
    let recordData = try JSONSerialization.data(withJSONObject: recordObject)
    let record: LibraryItem
    do {
      let decoder = JSONDecoder()
      switch operation.key.kind {
      case .project:
        record = .diamond(try decoder.decode(DiamondProjectRecord.self, from: recordData))
      case .book:
        record = .book(try decoder.decode(ColoringBookRecord.self, from: recordData))
      case .page:
        record = .page(try decoder.decode(ColoringPageRecord.self, from: recordData))
      }
    } catch {
      throw APIError.decoding
    }
    guard record.localRecordKey == operation.key else { throw APIError.decoding }
    if result.status == 409 { throw LocalSyncConflict(current: record) }
    let undo = object["outcome"] as? String == "updated"
      ? PageStatusUndo(operation: operation, record: record) : nil
    return (record, undo)
  }

  func applyPageMediums(attempt: PageMediumAttempt) async throws -> ColoringPageRecord {
    struct Body: Encodable {
      let operationId: String
      let collection = "coloring_pages"
      let recordId: String
      let base: ColoringPageMediumWrite
      let patch: ColoringPageMediumWrite
    }
    struct Response: Decodable {
      let outcome: String?
      let reason: String?
      let record: ColoringPageRecord?
    }
    let body = Body(
      operationId: attempt.id.uuidString, recordId: attempt.pageID,
      base: attempt.base, patch: attempt.patch)
    let result = try await sendResponseEncoded(
      path: "/api/mobile/sync/apply", method: "POST",
      body: PocketBaseRequestBody(json: body), acceptedStatusCodes: [409])
    let response: Response
    do { response = try JSONDecoder().decode(Response.self, from: result.data) }
    catch { throw APIError.decoding }
    if result.status == 409, response.reason == "operation_id_reused" {
      throw PageMediumSaveError.integrityFailure
    }
    guard let record = response.record, record.id == attempt.pageID,
      record.mediumIDs != nil else { throw APIError.decoding }
    if result.status == 409 {
      guard response.reason == "field_conflict" else { throw APIError.decoding }
      throw LocalSyncConflict(current: .page(record))
    }
    guard let outcome = response.outcome, ["updated", "replayed"].contains(outcome) else {
      throw APIError.decoding
    }
    return record
  }

  /// Fetches a short-lived token for protected file URLs.
  func fileToken() async throws -> String {
    struct Response: Decodable { let token: String }
    let response: Response = try await request(path: "/api/files/token", method: "POST")
    guard !response.token.isEmpty else { throw APIError.decoding }
    return response.token
  }

  /// Latest progress-note date per target, keyed by target id. `craft` is
  /// `diamond` (projects) or `coloring` (coloring pages); at most 100 ids.
  func latestNoteDates(craft: String, userID: String, targetIDs: [String]) async throws
    -> [String: String]
  {
    struct Body: Encodable {
      let userId: String
      let craft: String
      let targetIds: [String]
    }
    struct Response: Decodable {
      struct Item: Decodable {
        let targetId: String
        let date: String
      }
      let items: [Item]
    }
    guard !targetIDs.isEmpty else { return [:] }
    let response: Response = try await request(
      path: "/api/notes/latest",
      method: "POST",
      body: Body(userId: userID, craft: craft, targetIds: Array(targetIDs.prefix(100)))
    )
    return Dictionary(response.items.map { ($0.targetId, $0.date) }, uniquingKeysWith: max)
  }

  /// Builds an authenticated URL for a record's file field.
  nonisolated func fileURL(
    collection: String,
    recordID: String,
    filename: String,
    thumb: String? = nil,
    token: String
  ) -> URL {
    var url =
      baseURL
      .appending(path: "api/files")
      .appending(path: collection)
      .appending(path: recordID)
      .appending(path: filename)
    var queryItems = [URLQueryItem(name: "token", value: token)]
    if let thumb { queryItems.append(URLQueryItem(name: "thumb", value: thumb)) }
    url.append(queryItems: queryItems)
    return url
  }

  /// Empty-token URLs identify cached artwork and never authorize a download.
  func fileData(at url: URL, maximumByteCount: Int) async throws -> Data {
    guard let authentication else { throw APIError.unauthenticated }
    guard url.scheme == baseURL.scheme, url.host == baseURL.host, url.port == baseURL.port,
      url.path.hasPrefix(baseURL.appending(path: "api/files").path + "/")
    else { throw APIError.forbidden }
    let generation = sessionGeneration
    let scope = LocalAccountScope(backendURL: baseURL, userID: authentication.user.id)
    if let cached = try? await artworkStore.data(for: url, scope: scope) {
      guard generation == sessionGeneration else { throw APIError.cancelled }
      guard cached.count <= maximumByteCount else { throw RemoteArtworkError.payloadTooLarge }
      return cached
    }
    let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
      .first(where: { $0.name == "token" })?.value
    guard let token, !token.isEmpty else { throw APIError.offline }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue(authentication.token, forHTTPHeaderField: "Authorization")
    let fileURL: URL
    let response: URLResponse
    do {
      (fileURL, response) = try await urlSession.download(for: request)
    } catch { throw APIError.from(error) }
    defer { try? FileManager.default.removeItem(at: fileURL) }
    guard generation == sessionGeneration else { throw APIError.cancelled }
    guard let httpResponse = response as? HTTPURLResponse,
      response.url?.host == baseURL.host, response.url?.scheme == baseURL.scheme
    else { throw APIError.server }
    guard (200..<300).contains(httpResponse.statusCode) else {
      throw APIError.from(statusCode: httpResponse.statusCode, body: Data())
    }
    let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= maximumByteCount else { throw RemoteArtworkError.payloadTooLarge }
    let data = try Data(contentsOf: fileURL)
    try? await artworkStore.save(data, for: url, scope: scope)
    guard generation == sessionGeneration else { throw APIError.cancelled }
    return data
  }

  func retainDownloadedArtwork(
    items: [LibraryItem], notes: [DiamondProgressNoteRecord],
    coloringNotes: [ColoringProgressNoteRecord], scope: LocalAccountScope
  ) async throws {
    guard authentication?.user.id == scope.userID, scope.backendURL == baseURL else {
      throw APIError.unauthenticated
    }
    var urls: [URL] = []
    func include(_ collection: String, _ id: String, _ filenames: [String]) {
      for filename in filenames where !filename.isEmpty {
        for thumb in [nil, ArtworkThumb.gallery, ArtworkThumb.journal] as [String?] {
          urls.append(fileURL(collection: collection, recordID: id, filename: filename, thumb: thumb, token: ""))
        }
      }
    }
    for item in items {
      switch item {
      case .diamond(let record): include("projects", record.id, [record.image].compactMap { $0 })
      case .book(let record): include("coloring_books", record.id, [record.coverImage].compactMap { $0 })
      case .page(let record): include("coloring_pages", record.id, record.photos)
      }
    }
    for note in notes { include("progress_notes", note.id, [note.image].compactMap { $0 }) }
    for note in coloringNotes { include("coloring_page_progress_notes", note.id, [note.image].compactMap { $0 }) }
    try await artworkStore.retain(urls, scope: scope)
  }

  func removeDownloadedArtwork(scope: LocalAccountScope) async throws {
    try await artworkStore.remove(scope: scope)
  }

  private func persist(_ session: AuthenticatedSession) throws -> AuthenticatedSession {
    sessionGeneration &+= 1
    refreshTask?.cancel()
    refreshTask = nil
    refreshGeneration = nil
    try sessionStore.save(session)
    authentication = session
    return session
  }

  private func acceptRefresh(
    _ session: AuthenticatedSession,
    generation: Int
  ) throws -> AuthenticatedSession {
    guard generation == sessionGeneration, let current = authentication else {
      throw APIError.cancelled
    }
    guard session.user.id == current.user.id else { throw APIError.unauthenticated }
    try sessionStore.save(session)
    authentication = session
    return session
  }

  private static func makeEphemeralURLSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
  }

  func archiveRequest<Response: Decodable & Sendable>(
    scope: LocalAccountScope,
    path: String,
    query: [URLQueryItem] = [],
    method: String = "GET",
    json: ArchiveObject? = nil,
    multipart: PocketBaseMultipartForm? = nil,
    expectedRevision: Int? = nil
  ) async throws -> Response {
    try Task.checkCancellation()
    let account = try deletionAuthentication(scope: scope)
    if method != "GET", account.user.verified != true { throw APIError.emailUnverified }
    let body = try multipart.map(PocketBaseRequestBody.init(multipart:))
      ?? json.map(PocketBaseRequestBody.init(json:))
    let generation = sessionGeneration
    let response: Response = try await requestEncoded(
      path: path, queryItems: query, method: method, body: body,
      headers: expectedRevision.map { ["X-OG-Expected-Revision": String($0)] } ?? [:],
      canRefreshAuthentication: method == "GET")
    guard sessionGeneration == generation else { throw ArchiveError.accountChanged }
    try Task.checkCancellation()
    return response
  }

  func archiveFileToken(scope: LocalAccountScope) async throws -> String {
    _ = try deletionAuthentication(scope: scope)
    let generation = sessionGeneration
    let token = try await fileToken()
    guard sessionGeneration == generation else { throw ArchiveError.accountChanged }
    guard !token.isEmpty else { throw ArchiveError.invalidResponse }
    return token
  }

  func archivePhoto(
    scope: LocalAccountScope, collection: String, id: String, filename: String, token: String
  ) async throws -> Data {
    try Task.checkCancellation()
    _ = try deletionAuthentication(scope: scope)
    let generation = sessionGeneration
    let url = fileURL(collection: collection, recordID: id, filename: filename, token: token)
    var request = URLRequest(url: url)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    let (bytes, response) = try await urlSession.bytes(
      for: request, delegate: ArchiveNoRedirect())
    guard let http = response as? HTTPURLResponse else { throw APIError.server }
    guard (200..<300).contains(http.statusCode) else {
      throw APIError.from(statusCode: http.statusCode, body: Data())
    }
    guard response.expectedContentLength <= Int64(ArchiveLimits.entry) else { throw ArchiveError.limit }
    var data = Data()
    for try await byte in bytes {
      guard data.count < ArchiveLimits.entry else { throw ArchiveError.limit }
      data.append(byte)
      if data.count.isMultiple(of: ArchiveLimits.chunk) {
        try Task.checkCancellation()
        guard sessionGeneration == generation else { throw ArchiveError.accountChanged }
      }
    }
    guard sessionGeneration == generation else { throw ArchiveError.accountChanged }
    return data
  }

  private func request<Response: Decodable>(
    path: String,
    queryItems: [URLQueryItem] = [],
    method: String = "GET",
    body: (any Encodable)? = nil,
    includesAuthentication: Bool = true,
    canRefreshAuthentication: Bool = true
  ) async throws -> Response {
    try await requestEncoded(
      path: path,
      queryItems: queryItems,
      method: method,
      body: try body.map(PocketBaseRequestBody.init(json:)),
      includesAuthentication: includesAuthentication,
      canRefreshAuthentication: canRefreshAuthentication
    )
  }

  private func requestEncoded<Response: Decodable>(
    path: String,
    queryItems: [URLQueryItem] = [],
    method: String = "GET",
    body: PocketBaseRequestBody? = nil,
    headers: [String: String] = [:],
    includesAuthentication: Bool = true,
    canRefreshAuthentication: Bool = true
  ) async throws -> Response {
    let data = try await sendEncoded(
      path: path,
      queryItems: queryItems,
      method: method,
      body: body,
      headers: headers,
      includesAuthentication: includesAuthentication,
      canRefreshAuthentication: canRefreshAuthentication
    )

    do {
      return try JSONDecoder().decode(Response.self, from: data)
    } catch {
      throw APIError.decoding
    }
  }

  private func send(
    path: String,
    queryItems: [URLQueryItem] = [],
    method: String = "GET",
    body: (any Encodable)? = nil,
    includesAuthentication: Bool = true,
    canRefreshAuthentication: Bool = true
  ) async throws -> Data {
    try await sendEncoded(
      path: path,
      queryItems: queryItems,
      method: method,
      body: try body.map(PocketBaseRequestBody.init(json:)),
      includesAuthentication: includesAuthentication,
      canRefreshAuthentication: canRefreshAuthentication
    )
  }

  private func sendEncoded(
    path: String,
    queryItems: [URLQueryItem] = [],
    method: String = "GET",
    body: PocketBaseRequestBody? = nil,
    headers: [String: String] = [:],
    includesAuthentication: Bool = true,
    canRefreshAuthentication: Bool = true
  ) async throws -> Data {
    try await sendResponseEncoded(
      path: path, queryItems: queryItems, method: method, body: body, headers: headers,
      includesAuthentication: includesAuthentication,
      canRefreshAuthentication: canRefreshAuthentication).data
  }

  private func sendResponseEncoded(
    path: String,
    queryItems: [URLQueryItem] = [],
    method: String = "GET",
    body: PocketBaseRequestBody? = nil,
    headers: [String: String] = [:],
    includesAuthentication: Bool = true,
    canRefreshAuthentication: Bool = true,
    acceptedStatusCodes: Set<Int> = [],
    blocksRedirects: Bool = false,
    libraryRequest: LibraryRequestFailure.Request? = nil
  ) async throws -> (data: Data, status: Int) {
    let requestGeneration = sessionGeneration
    guard
      var components = URLComponents(
        url: baseURL.appending(path: path),
        resolvingAgainstBaseURL: false
      )
    else {
      throw APIError.server
    }
    components.queryItems = queryItems.isEmpty ? nil : queryItems
    guard let url = components.url else {
      throw APIError.server
    }

    var request = URLRequest(url: url)
    request.httpMethod = method
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }

    if let body {
      request.httpBody = body.data
      request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
    }

    if includesAuthentication {
      guard let authentication else {
        throw APIError.unauthenticated
      }
      request.setValue(authentication.token, forHTTPHeaderField: "Authorization")
    }

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await urlSession.data(
        for: request, delegate: blocksRedirects ? PocketBaseNoRedirect() : nil)
    } catch {
      if let libraryRequest { throw LibraryRequestFailure(libraryRequest, transportError: error) }
      throw APIError.from(error)
    }

    if includesAuthentication, requestGeneration != sessionGeneration {
      throw APIError.cancelled
    }

    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.server
    }

    if httpResponse.statusCode == 401,
      includesAuthentication,
      canRefreshAuthentication
    {
      if libraryRequest != nil {
        do { _ = try await refreshAuthenticationTrackingFailure() }
        catch let failure as LibraryRequestFailure { throw failure }
        catch let error as APIError { throw LibraryRequestFailure(.authentication, error: error) }
        catch { throw LibraryRequestFailure(.authentication, error: .server) }
      } else {
        _ = try await refreshAuthentication()
      }
      return try await sendResponseEncoded(
        path: path,
        queryItems: queryItems,
        method: method,
        body: body,
        headers: headers,
        includesAuthentication: true,
        canRefreshAuthentication: false,
        acceptedStatusCodes: acceptedStatusCodes, blocksRedirects: blocksRedirects,
        libraryRequest: libraryRequest
      )
    }

    guard 200..<300 ~= httpResponse.statusCode
      || acceptedStatusCodes.contains(httpResponse.statusCode)
    else {
      if let libraryRequest {
        throw LibraryRequestFailure(libraryRequest, response: httpResponse, data: data)
      }
      throw APIError.from(
        statusCode: httpResponse.statusCode,
        body: data,
        isPasswordAuthentication: method == "POST"
          && path == "/api/collections/users/auth-with-password"
          && !includesAuthentication
      )
    }
    return (data, httpResponse.statusCode)
  }
}

private final class PocketBaseNoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    nil
  }
}

private struct PocketBaseRequestBody: Sendable {
  let data: Data
  let contentType: String

  init(json: any Encodable) throws {
    data = try JSONEncoder().encode(AnyEncodable(json))
    contentType = "application/json"
  }

  init(multipart: PocketBaseMultipartForm) throws {
    let encoded = try multipart.encoded()
    data = encoded.data
    contentType = encoded.contentType
  }
}

private struct AnyEncodable: Encodable {
  private let encodeValue: (Encoder) throws -> Void

  init(_ value: any Encodable) {
    encodeValue = value.encode
  }

  func encode(to encoder: Encoder) throws {
    try encodeValue(encoder)
  }
}
