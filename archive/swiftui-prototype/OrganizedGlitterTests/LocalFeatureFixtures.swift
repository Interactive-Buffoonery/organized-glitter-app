import Foundation
import Observation
import Testing
import XCTest

@testable import OrganizedGlitter

extension URLRequest {
  /// The body a URLProtocol stub sees: URLSession moves uploads into `httpBodyStream`.
  var bodyData: Data {
    if let httpBody { return httpBody }
    guard let stream = httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
      data.append(buffer, count: count)
    }
    return data
  }
}

@MainActor
func localFeatureLibrary(userID: String = "feature-user") throws -> LibrarySession {
  let client = PocketBaseClient(
    baseURL: URL(string: "https://offline.example.invalid")!,
    sessionStore: KeychainSessionStore(service: "FeatureTests.\(UUID().uuidString)"))
  return LibrarySession(client: client, userID: userID, store: try LocalLibraryStore.inMemory())
}

func featureProject(
  _ id: String, title: String, status: String = "wishlist", updated: String = "2026-09-01",
  user: String = "feature-user", dateCompleted: String? = nil, generalNotes: String? = nil,
  width: Double? = nil
) -> DiamondProjectRecord {
  DiamondProjectRecord(
    id: id, title: title, user: user, company: nil, artist: nil, status: status,
    kitCategory: "full", drillShape: "round", generalNotes: generalNotes, width: width, height: nil,
    image: nil, dateStarted: nil, dateCompleted: dateCompleted, created: "2026-09-01",
    updated: updated, expand: nil)
}

func featureBook(
  _ id: String, title: String, status: String = "purchased", totalPages: Int = 40
) -> ColoringBookRecord {
  ColoringBookRecord(
    id: id, user: "feature-user", title: title, series: nil, status: status,
    totalPages: totalPages, completedPages: nil, completionPercentage: nil, coverImage: nil,
    publisher: nil, illustrator: nil, created: "2026-09-01", updated: "2026-09-01",
    expand: nil)
}

func featurePage(
  _ id: String, book: String, number: Int, status: String = "not_started",
  completedAt: String? = nil
) -> ColoringPageRecord
{
  ColoringPageRecord(
    id: id, book: book, pageNumber: number, status: status, photos: [],
    revealedSubject: nil, completedAt: completedAt, startedAt: nil,
    created: "2026-09-01", updated: "2026-09-01", expand: nil)
}

final class TestSignal: Sendable {
  private let expectation = XCTestExpectation(description: "Test signal")

  func signal() {
    expectation.fulfill()
  }

  func arrives() async -> Bool {
    await XCTWaiter.fulfillment(of: [expectation], timeout: 5) == .completed
  }
}

final class TestResponseGate: Sendable {
  let started = TestSignal()
  private let released = DispatchSemaphore(value: 0)

  func holdResponse() {
    started.signal()
    if released.wait(timeout: .now() + 10) == .timedOut {
      Issue.record("The test did not release the held response")
    }
  }

  func release() {
    released.signal()
  }
}

@MainActor
func waitForAuthSubmission(_ model: AppModel) async throws {
  let finished = TestSignal()
  let isSubmitting = withObservationTracking {
    model.isSubmitting
  } onChange: {
    finished.signal()
  }
  if isSubmitting {
    try #require(await finished.arrives(), "Authentication did not finish")
  }
}
