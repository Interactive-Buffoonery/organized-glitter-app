import Foundation

enum LibraryRefreshTrigger: String {
  case initial, activation, connectivity, manual, edits, afterWrite, recovery

  var isPassive: Bool {
    self == .initial || self == .activation || self == .connectivity
  }
}

struct LibraryRefreshFailure: Error {
  enum Phase: String {
    case snapshot, apply, reconciliation, ingest, projection, artwork
  }

  let phase: Phase
  let error: Error

  init(_ phase: Phase, _ error: Error) {
    self.phase = phase
    self.error = error
  }

  var request: LibraryRequestFailure? { error as? LibraryRequestFailure }
  var underlying: Error { request?.error ?? error }

  var message: String {
    switch phase {
    case .ingest, .projection: "Couldn’t update the library on this device."
    default: "Couldn’t check for library updates."
    }
  }
}

struct LibraryRefreshReceipt {
  let trigger: LibraryRefreshTrigger
  let phase: LibraryRefreshFailure.Phase
  let request: LibraryRequestFailure.Request?
  let status: Int?
  let transportCode: Int?
  let pathAvailable: Bool?
  var outcome: Outcome

  enum Outcome: String {
    case failed, waiting, recovered, recoveryFailed
  }

  var report: String {
    let bundle = Bundle.main
    let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    let build = (bundle.object(forInfoDictionaryKey: "SquircleBuildID") as? String)
      .flatMap { UUID(uuidString: $0)?.uuidString } ?? version
    return [
      "Build: \(build)", "Trigger: \(trigger.rawValue)", "Phase: \(phase.rawValue)",
      "Request: \(request?.rawValue ?? "none")",
      "HTTP: \(status.map(String.init) ?? "none")",
      "Transport: \(transportCode.map(String.init) ?? "none")",
      "Network path: \(pathAvailable.map { $0 ? "available" : "unavailable" } ?? "unknown")",
      "Outcome: \(outcome.rawValue)",
    ].joined(separator: "\n")
  }
}
