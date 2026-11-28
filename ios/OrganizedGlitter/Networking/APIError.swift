import Foundation

enum APIError: Error, Equatable {
  case unauthenticated
  case emailUnverified
  case forbidden
  case conflict
  case validation(String)
  case notFound
  case offline
  case server
  /// Rate limited or temporarily unavailable (429 or 503).
  case tryLater
  case decoding
  case cancelled

  /// The request may have reached the server, so whether the write landed is unknown.
  var leavesWriteUncertain: Bool {
    switch self {
    case .offline, .server, .tryLater, .decoding, .cancelled: true
    default: false
    }
  }

  static func from(
    statusCode: Int, body: Data, isPasswordAuthentication: Bool = false
  ) -> APIError {
    switch statusCode {
    case 400:
      let response = try? JSONDecoder().decode(PocketBaseErrorResponse.self, from: body)
      return .validation(response?.message ?? "Check the information and try again.")
    case 401:
      return .unauthenticated
    case 403:
      if isPasswordAuthentication,
        let response = try? JSONDecoder().decode(PocketBaseErrorResponse.self, from: body),
        response.message
          == "The request doesn't satisfy the collection requirements to authenticate."
      {
        return .emailUnverified
      }
      return .forbidden
    case 409:
      return .conflict
    case 404:
      return .notFound
    case 429, 503:
      return .tryLater
    default:
      return .server
    }
  }

  static func from(_ error: Error) -> APIError {
    if error is CancellationError {
      return .cancelled
    }

    guard let urlError = error as? URLError else {
      return .server
    }

    switch urlError.code {
    case .cancelled:
      return .cancelled
    case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost:
      return .offline
    default:
      return .server
    }
  }
}

struct LibraryRequestFailure: Error {
  enum Request: String {
    case snapshot, apply, authentication
  }

  let request: Request
  let error: APIError
  var status: Int?
  var transportCode: Int?
  var retryAfter: Date?

  init(_ request: Request, error: APIError, status: Int? = nil) {
    self.request = request
    self.error = error
    self.status = status
  }

  init(_ request: Request, transportError: Error) {
    self.init(request, error: APIError.from(transportError))
    transportCode = (transportError as? URLError)?.code.rawValue
  }

  init(_ request: Request, response: HTTPURLResponse, data: Data) {
    let status = response.statusCode
    self.init(request, error: APIError.from(statusCode: status, body: data), status: status)
    guard status == 429 || status == 503,
      let header = response.value(forHTTPHeaderField: "Retry-After") else { return }
    let value = header.trimmingCharacters(in: .whitespaces)
    if let seconds = Int(value), seconds >= 0 {
      retryAfter = min(.distantFuture, .now.addingTimeInterval(Double(seconds)))
    } else {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
      retryAfter = formatter.date(from: value)
    }
  }

  var allowsSnapshotRetry: Bool {
    guard request == .snapshot else { return false }
    if let status { return [429, 502, 503, 504].contains(status) }
    guard let transportCode else { return false }
    return [
      URLError.networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost,
    ].contains { $0.rawValue == transportCode }
  }
}

private struct PocketBaseErrorResponse: Decodable {
  let message: String
}

extension Error {
  func userMessage(
    permission: String,
    offline: String = APIError.offlineMessage,
    fallback: @autoclosure () -> String
  ) -> String {
    if let error = self as? LibrarySessionError, let message = error.errorDescription {
      return message
    }
    switch self as? APIError {
    case .unauthenticated:
      return APIError.sessionExpiredMessage
    case .forbidden:
      return permission
    case .validation(let message):
      return message
    case .offline:
      return offline
    default:
      return fallback()
    }
  }
}

extension APIError {
  static let sessionExpiredMessage = "Your session has expired. Sign in again."
  static let offlineMessage = "You’re offline. Reconnect and try again."
  static let deleteNeedsConnectionMessage = needsConnection("Deleting an item")

  static func needsConnection(_ action: String) -> String {
    "\(action) needs a connection. Reconnect and try again."
  }
}
