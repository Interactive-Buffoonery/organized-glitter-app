import Foundation
import Testing

@testable import OrganizedGlitter

@Suite("Optional crafting streak")
struct CraftingStreakTests {
  private let now = DetailDateOnly.date("2026-10-03", timeZone: .gmt)!

  @Test(arguments: [
    ([String](), 0),
    (["2026-10-03"], 1),
    (["2026-10-02"], 1),
    (["2026-10-01"], 0),
    (["2026-10-03", "2026-10-02", "2026-10-01"], 3),
    (["2026-10-02", "2026-10-01"], 2),
    (["2026-10-03", "2026-10-01", "2026-09-30"], 1),
    (["2026-10-02", "2026-09-30"], 1),
    (["2026-10-03", "2026-10-03", "2026-10-02"], 2),
    (["2026-10-04", "invalid", "2026-02-30"], 0),
  ])
  func countsConsecutiveDays(dates: [String], expected: Int) {
    #expect(CraftingStreak.count(noteDates: dates, now: now, timeZone: .gmt) == expected)
  }

  @Test func usesLocalCalendarDaysAcrossTimeZones() throws {
    let instant = try #require(ISO8601DateFormatter().date(from: "2026-10-03T02:30:00Z"))
    let west = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let east = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let dates = ["2026-10-03", "2026-10-02", "2026-10-01"]
    #expect(CraftingStreak.count(noteDates: dates, now: instant, timeZone: west) == 2)
    #expect(CraftingStreak.count(noteDates: dates, now: instant, timeZone: east) == 3)
  }

  @Test func crossesDaylightSavingAndYearBoundaries() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let spring = try #require(DetailDateOnly.date("2026-03-09", timeZone: zone))
    #expect(CraftingStreak.count(
      noteDates: ["2026-03-09", "2026-03-08", "2026-03-07"],
      now: spring, timeZone: zone) == 3)
    let fall = try #require(DetailDateOnly.date("2026-11-02", timeZone: zone))
    #expect(CraftingStreak.count(
      noteDates: ["2026-11-02", "2026-11-01", "2026-10-31"],
      now: fall, timeZone: zone) == 3)
    let newYear = try #require(DetailDateOnly.date("2027-01-01", timeZone: zone))
    #expect(CraftingStreak.count(
      noteDates: ["2027-01-01", "2026-12-31"], now: newYear, timeZone: zone) == 2)
  }

  @Test func weekCombinesNotesSlotsAndMarksInTheAccountZone() throws {
    let now = try #require(PocketBaseDate.date(from: "2026-10-03T02:30:00Z"))
    let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let slot = try #require(CraftingStreak.slot("2026-10-03 01:45:00.000Z"))
    let note = try #require(CraftingStreak.savedDay("2026-10-01 00:00:00.000Z"))
    let history = CraftingHistory(noteDays: [note], slots: [slot], marks: [
      .init(id: "manual", user: "owner", day: "2026-09-30"),
      .init(id: "overlap", user: "owner", day: "2026-10-02"),
      .init(id: "future", user: "owner", day: "2026-10-03"),
    ])
    let summary = CraftingStreak.summary(history, now: now, timeZone: zone)
    #expect(summary.count == 3)
    #expect(summary.hasWeekActivity)
    #expect(summary.week.map(\.label) == [
      "2026-09-26", "2026-09-27", "2026-09-28", "2026-09-29", "2026-09-30",
      "2026-10-01", "2026-10-02",
    ])
    #expect(summary.week.map(\.status) == [
      .none, .none, .none, .none, .marked("manual"), .activity, .activity,
    ])
    #expect(summary.week.filter(\.isToday).map(\.label) == ["2026-10-02"])
  }

  @Test func rejectsMalformedLabelsAndSlotFormats() {
    #expect(CraftingStreak.savedDay("2026-02-30") == nil)
    #expect(CraftingStreak.savedDay("2026-10-03 junk") == nil)
    #expect(CraftingStreak.slot("2026-10-03") == nil)
    #expect(CraftingStreak.slot("2026-10-03T02:30:00+01:00") == nil)
  }

  @Test func emptyWeekCanHaveNoActivity() {
    let summary = CraftingStreak.summary(
      .init(noteDays: [], slots: [], marks: []), now: now, timeZone: .gmt)
    #expect(summary.count == 0)
    #expect(summary.week.count == 7)
    #expect(!summary.hasWeekActivity)
  }

  @Test(arguments: [false, true])
  func migratesLegacyModeOnlyOnce(enabled: Bool) throws {
    let suite = "CraftingStreakTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(enabled, forKey: CraftingStreak.preferenceKey(userID: "first"))
    #expect(CraftingStreak.migrateMode(userID: "first", defaults: defaults) == (enabled ? "home" : "off"))
    #expect(defaults.bool(forKey: CraftingStreak.preferenceKey(userID: "first")) == enabled)
    defaults.set("notes", forKey: CraftingStreak.modeKey(userID: "first"))
    #expect(CraftingStreak.migrateMode(userID: "first", defaults: defaults) == "notes")
    #expect(CraftingStreak.migrateMode(userID: "second", defaults: defaults) == "off")
  }

  @Test(arguments: ["off", "home", "notes", "invalid", ""])
  func explicitModeAlwaysWins(raw: String) throws {
    let suite = "CraftingStreakTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: CraftingStreak.preferenceKey(userID: "first"))
    defaults.set(raw, forKey: CraftingStreak.modeKey(userID: "first"))
    let restored = CraftingStreak.migrateMode(userID: "first", defaults: defaults)
    #expect(restored == raw)
    #expect((CraftingStreakMode(rawValue: restored) ?? .off) == (CraftingStreakMode(rawValue: raw) ?? .off))
  }

  @Test func invalidNonStringModeDoesNotRemigrate() throws {
    let suite = "CraftingStreakTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: CraftingStreak.preferenceKey(userID: "first"))
    defaults.set(["invalid"], forKey: CraftingStreak.modeKey(userID: "first"))
    #expect(CraftingStreak.migrateMode(userID: "first", defaults: defaults) == "off")
  }

  @Test func sharedSyntheticCases() throws {
    let url = try #require(Bundle(for: StreakFixtureBundle.self).url(
      forResource: "crafting-streak-cases", withExtension: "json"))
    let cases = try JSONDecoder().decode([StreakCase].self, from: Data(contentsOf: url))
    for test in cases {
      let now = try #require(ISO8601DateFormatter().date(from: test.now))
      let zone = try #require(TimeZone(identifier: test.timeZone))
      #expect(CraftingStreak.count(noteDates: test.noteDates, now: now, timeZone: zone) == test.expected,
        "\(test.id)")
    }
  }
}

private final class StreakFixtureBundle: NSObject {}

private struct StreakCase: Decodable {
  let id: String
  let noteDates: [String]
  let now: String
  let timeZone: String
  let expected: Int
}

@Suite("Crafting streak transport", .serialized)
struct CraftingStreakTransportTests {
  private let now = Date(timeIntervalSince1970: 1_791_000_000)

  @Test func readsBothCraftsAndEveryPageOfScopedHistory() async throws {
    let client = await makeClient()
    let history = try await client.craftingHistory(userID: "owner", now: now)
    #expect(history.noteDays == ["2026-10-01", "2026-10-02", "2026-10-03"])
    #expect(history.slots == [CraftingStreak.slot("2026-10-04 02:00:00.000Z")!])
    #expect(history.marks.map(\.day) == ["2026-10-05"])

    let reads = CraftingStreakURLProtocol.requests
    #expect(reads.map { $0.url?.pathComponents.dropLast().last } == [
      "progress_notes", "progress_notes", "coloring_page_progress_notes",
      "crafting_activity", "crafting_day_marks",
    ])
    let queries = reads.map { CraftingStreakURLProtocol.query($0) }
    #expect(queries.map { $0["page"] } == ["1", "2", "1", "1", "1"])
    #expect(queries.allSatisfy { $0["sort"] == "id" && $0["perPage"] == "500" })
    #expect(queries.map { $0["fields"] } == ["id,date", "id,date", "id,date", "id,user,slot", "id,user,day"])
    #expect(queries[0]["filter"] == #"project.user = "owner""#)
    #expect(queries[2]["filter"] == #"user = "owner" && page.book.user = "owner""#)
    let cutoff = PocketBaseDate.string(from: now.addingTimeInterval(-400 * 86_400))
      .replacingOccurrences(of: "T", with: " ")
    #expect(queries[3]["filter"] == "user = \"owner\" && slot >= \"\(cutoff)\"")
    #expect(queries[4]["filter"] == #"user = "owner""#)
  }

  @Test(arguments: ["duplicate", "changed-total", "foreign-mark"])
  func rejectsIncompleteOrForeignHistory(scenario: String) async {
    let client = await makeClient(scenario: scenario)
    await #expect(throws: APIError.decoding) {
      try await client.craftingHistory(userID: "owner", now: now)
    }
  }

  @Test func marksAndUnmarksTheOwnedRecord() async throws {
    let client = await makeClient()
    let day = "2026-10-05"
    let mark = try await client.markCraftingDay(day, userID: "owner")
    #expect(mark.id == "saved-mark")
    #expect(mark.day == day)
    try await client.unmarkCraftingDay(mark.id, userID: "owner")

    let requests = CraftingStreakURLProtocol.requests
    #expect(requests.map(\.httpMethod) == ["POST", "DELETE"])
    let body = try JSONDecoder().decode([String: String].self, from: CraftingStreakURLProtocol.writeBody)
    #expect(body == ["user": "owner", "day": day])
    #expect(requests[1].url?.path == "/api/collections/crafting_day_marks/records/saved-mark")
  }

  @Test func rejectsDifferentAccountBeforeRequest() async {
    let client = await makeClient()
    await #expect(throws: APIError.cancelled) {
      try await client.craftingHistory(userID: "other", now: now)
    }
    #expect(CraftingStreakURLProtocol.requests.isEmpty)
  }

  private func makeClient(scenario: String = "complete") async -> PocketBaseClient {
    CraftingStreakURLProtocol.requests = []
    CraftingStreakURLProtocol.writeBody = Data()
    CraftingStreakURLProtocol.scenario = scenario
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [CraftingStreakURLProtocol.self]
    let client = PocketBaseClient(
      baseURL: URL(string: "https://streak.example.test")!,
      sessionStore: KeychainSessionStore(service: "example.crafting-streak-tests"),
      urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(.init(token: "fixture-token", userID: "owner"))
    return client
  }
}

private final class CraftingStreakURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var requests: [URLRequest] = []
  nonisolated(unsafe) static var writeBody = Data()
  nonisolated(unsafe) static var scenario = "complete"

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  static func query(_ request: URLRequest) -> [String: String] {
    let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
      .queryItems ?? []
    return Dictionary(uniqueKeysWithValues: items.compactMap { item in
      item.value.map { (item.name, $0) }
    })
  }

  override func startLoading() {
    Self.requests.append(request)
    guard let url = request.url else { return }
    let status: Int
    let bytes: Data
    switch request.httpMethod {
    case "POST":
      Self.writeBody = request.bodyData
      status = 200
      bytes = Data(#"{"id":"saved-mark","user":"owner","day":"2026-10-05"}"#.utf8)
    case "DELETE":
      status = 204
      bytes = Data()
    default:
      status = 200
      bytes = listBytes(collection: url.pathComponents.dropLast().last ?? "")
    }
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: bytes)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  private func listBytes(collection: String) -> Data {
    let page = Int(Self.query(request)["page"] ?? "1") ?? 1
    let rows: [[String: String]]
    let total: Int
    switch collection {
    case "progress_notes":
      total = page == 2 && Self.scenario == "changed-total" ? 502 : 501
      if page == 1 {
        rows = (0..<500).map { ["id": "note-\($0)", "date": "2026-10-01 00:00:00.000Z"] }
      } else {
        rows = [["id": Self.scenario == "duplicate" ? "note-0" : "note-500", "date": "2026-10-02"]]
      }
    case "coloring_page_progress_notes":
      total = 1
      rows = [["id": "coloring-note", "date": "2026-10-03"]]
    case "crafting_activity":
      total = 1
      rows = [["id": "slot", "user": "owner", "slot": "2026-10-04 02:00:00.000Z"]]
    default:
      total = 1
      rows = [["id": "mark", "user": Self.scenario == "foreign-mark" ? "other" : "owner", "day": "2026-10-05"]]
    }
    return try! JSONSerialization.data(withJSONObject: [
      "page": page, "perPage": 500, "totalItems": total,
      "totalPages": (total + 499) / 500, "items": rows,
    ])
  }
}
