import Foundation
import Synchronization
import Testing
@testable import OrganizedGlitter

struct LibraryCSVTests {
  @Test
  func organizedCSVReadsQuotedTextAndLegacyColumns() throws {
    let text = "\u{feff}Project Name,State,Brand,Dimensions,Shape,Type of Kit,Purchase Date,Notes,Tags,Colors\r"
      + "\"'=Sketch, no. 1\",on hold,Other,12 x 18 in,S,mini kit,2026-10-08,"
      + "\"Line one\rLine \"\"two\"\"\",Space; Forest,1\r"
      + ",completed,,,,,,,,"
    let parsed = try ProjectCSVImport.parse(text, source: .organizedGlitter)
    let row = try #require(parsed.projects.first)
    #expect(parsed.projects.count == 1)
    #expect(parsed.skipped == 1)
    #expect(parsed.warnings.map(\.row) == [4])
    #expect(row.title == "=Sketch, no. 1")
    #expect(row.status == .onhold)
    #expect(row.company.isEmpty)
    #expect(abs((row.width ?? 0) - 30.48) < 0.001)
    #expect(abs((row.height ?? 0) - 45.72) < 0.001)
    #expect(row.drillShape == "square")
    #expect(row.kit == "mini")
    #expect(row.datePurchased == "2026-10-08")
    #expect(row.notes == "Line one\rLine \"two\"")
    #expect(row.tags == ["Space", "Forest"])
    #expect(row.colorCount == 1)
  }

  @Test
  func importsUTF16AndTabDelimitedRows() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).csv")
    defer { try? FileManager.default.removeItem(at: url) }
    try #require("Title\tStatus\r\nGlitter 星\tDone".data(using: .utf16)).write(to: url)
    let parsed = try ProjectCSVImport.parse(LibraryCSV.read(url), source: .organizedGlitter)
    #expect(parsed.projects.first?.title == "Glitter 星")
    #expect(parsed.projects.first?.status == .completed)
  }

  @Test
  func rejectsUnterminatedQuotesAndMissingHeader() {
    #expect(throws: LibraryCSVError.self) {
      try ProjectCSVImport.parse("Title\n\"Never closed", source: .organizedGlitter)
    }
    #expect(throws: LibraryCSVError.self) {
      try ProjectCSVImport.parse("Title,Date\nKit,2026-11-19", source: .diamondArtClub)
    }
  }

  @Test
  func dacSplitAndDuplicatesUseOrderDate() throws {
    let text = """
      Date,Products
      "November 19, 2026","Fox, with Snow,Moon,Moon"
      2026-11-20,Moon
      2025-02-29,Ferns
      """
    let parsed = try ProjectCSVImport.parse(text, source: .diamondArtClub)
    #expect(parsed.projects.map(\.title) == ["Fox, with Snow", "Moon", "Moon", "Moon", "Ferns"])
    #expect(parsed.projects[0].datePurchased == "2026-11-19")
    #expect(parsed.projects[4].datePurchased == nil)
    #expect(parsed.warnings.map(\.row) == [4])
    #expect(parsed.projects.allSatisfy { $0.company == "Diamond Art Club" && $0.status == .purchased })
    var existing = featureProject("project-one", title: " moon ")
    existing.datePurchased = "2026-11-19 00:00:00.000Z"
    existing.expand = DiamondProjectExpand(company: .init(id: "company", name: "diamond art club"), artist: nil)
    let matches = ProjectCSVDuplicates(source: .diamondArtClub, projects: [existing])
    #expect(matches.matchingIndices(in: parsed.projects) == [1, 2])
  }

  @Test
  func projectDuplicatesConsumeOneMatchAndPreserveDifferentSizes() throws {
    let parsed = try ProjectCSVImport.parse(
      "Title,Company,Width\nFox,other,20\nFox,other,30\nFox,other,20",
      source: .organizedGlitter)
    let existing = try JSONDecoder().decode(DiamondProjectRecord.self, from: Data("""
      {"id":"p","title":"FOX","user":"owner","status":"wishlist","kit_category":"full",
      "width":20,"created":"","updated":""}
      """.utf8))
    let matches = ProjectCSVDuplicates(source: .organizedGlitter, projects: [existing])
    #expect(matches.matchingIndices(in: parsed.projects) == [0])
  }

  @Test
  func matchingReservesTheClosestKitForTheMostDetailedRow() throws {
    let parsed = try ProjectCSVImport.parse("""
      Title,Width,Source URL
      Fox,,
      Fox,25.1,https://example.test/Kit?q=Blue
      Fox,40,
      """, source: .organizedGlitter)
    let sparse = featureProject("sparse", title: "Fox")
    var detailed = featureProject("detailed", title: "Fox", width: 25)
    detailed.sourceURL = "HTTPS://example.test:443/Kit/?q=Blue"
    let matches = ProjectCSVDuplicates(source: .organizedGlitter, projects: [sparse, detailed])
    #expect(matches.matchingIndices(in: parsed.projects) == [1, 2])
  }

  @Test
  func longTitlesMatchOriginalOrShortenedAndInchSizesRound() throws {
    let title = String(repeating: "x", count: 205)
    let shorter = String(repeating: "x", count: 197) + "..."
    let word = String(repeating: "a", count: 155)
    let csv = "Title,Dimensions\n\(title),10.125\" x 20\n\(word) \(word),5 cm x 10″"
    let parsed = try ProjectCSVImport.parse(csv, source: .organizedGlitter)
    #expect(parsed.projects.map(\.title) == [shorter, word])
    #expect(parsed.projects.first?.originalTitle == title)
    #expect(parsed.projects.map(\.width) == [25.72, 5])
    #expect(parsed.projects.map(\.height) == [50.8, 25.4])
    #expect(parsed.warnings.map(\.row) == [2, 3])
    for name in [title, shorter] {
      let project = featureProject("old", title: name)
      #expect(ProjectCSVDuplicates(source: .organizedGlitter, projects: [project])
        .matchingIndices(in: parsed.projects) == [0])
    }
  }

  @Test
  func dacOrdersKeepDistinctDatesAcrossFormats() throws {
    let csv = """
      Date,Products
      2/29/24,Meadow
      "Feb 29, 2024 23:59:00 GMT-0400",Meadow
      1-Mar-24,Meadow
      """
    let imported = try ProjectCSVImport.parse(csv, source: .diamondArtClub)
    #expect(imported.projects.map(\.datePurchased) == ["2024-02-29", "2024-03-01", "2024-03-01"])
    let duplicates = ProjectCSVDuplicates(source: .diamondArtClub, projects: [])
    #expect(duplicates.matchingIndices(in: imported.projects) == [2])
  }

  @Test
  func orderDatesRejectImpossibleValuesAndResolveISOOffsetInUTC() {
    #expect(LibraryCSVDate.imported("2026-01-01T00:30:00+02:00") == "2025-12-31")
    #expect(LibraryCSVDate.imported("2026-02-30T01:30:00Z") == nil)
    #expect(LibraryCSVDate.imported("02/30/2026") == nil)
    #expect(LibraryCSVDate.imported("2024-02-29") == "2024-02-29")
  }

  @Test(arguments: ["\n", "\r", "\r\n"])
  func projectDatesUseWrittenDayAndPhysicalRow(lineEnding: String) throws {
    let rows = [
      "Title,Notes,Date Purchased", "Leap day,,2024-02-29T23:30:00-05:00", "",
      "Bad date,\"first line", "second line\",2/30/26", "Bad time,,2024-02-29T24:00:01Z",
      "DAC format,,\"Feb 29, 2024 23:59:00 GMT\"", "Short day,,29-Feb-24",
      "End of day,,2024-02-29T24:00:00Z", "Bad month,,Febtober 3 2024",
    ]
    let parsed = try ProjectCSVImport.parse(rows.joined(separator: lineEnding), source: .organizedGlitter)
    #expect(parsed.projects.map(\.datePurchased) ==
      ["2024-02-29", nil, nil, "2024-02-29", "2024-02-29", "2024-02-29", nil])
    #expect(parsed.warnings.map(\.row) == [4, 6, 10])
  }

  @Test
  func diamondExportMatchesWebHeadersAndRoundTripsText() throws {
    var project = featureProject("p", title: "=SUM(A1,A2)",
      dateCompleted: "2026-10-30 00:00:00.000Z", generalNotes: "**Blue**, then _green_.")
    project.colorCount = 20
    project.expand = .init(
      company: .init(id: "c", name: "North, South"), artist: .init(id: "a", name: "'Studio"),
      projectTags: [.init(id: "t", expand: .init(tag: .init(id: "t", name: " ＋Flowers")))])
    let data = try LibraryCSVExport.diamondProjects([project])
    let csv = String(decoding: data, as: UTF8.self)
    #expect(csv.hasPrefix(
      "Title,Status,Company,Artist,Width,Height,Drill Shape,Canvas Type,Drill Type,Total Diamonds,# of Colors,Type of Kit,Source URL,Date Purchased,Date Received,Date Started,Date Completed,General Notes,Tags\n"))
    #expect(csv.contains("\"'=SUM(A1,A2)\""))
    #expect(csv.contains("''Studio"))
    let imported = try #require(ProjectCSVImport.parse(csv, source: .organizedGlitter).projects.first)
    #expect(imported.title == project.title)
    #expect(imported.company == "North, South")
    #expect(imported.artist == "'Studio")
    #expect(imported.dateCompleted == "2026-10-30")
    let body = imported.createBody(userID: "owner", companyID: nil, artistID: nil)
    #expect(body["general_notes"] == .string("**Blue**, then _green_."))
    #expect(imported.colorCount == 20)
    #expect(imported.tags == ["＋Flowers"])
    #expect(LibraryCSV.escape("\r\n=t") == "\"'\r\n=t\"")
  }

  @Test
  func coloringExportsIncludeRelationsCountsAndDateSemantics() throws {
    var book = featureBook("b", title: "A Book")
    book.datePurchased = "2026-10-30 00:00:00.000Z"
    book.expand = .init(
      publisher: .init(id: "p", name: "Publisher"), illustrator: .init(id: "i", name: "Artist"),
      bookTags: [.init(id: "t", expand: .init(tag: .init(id: "t", name: "Trees")))])
    let page = try JSONDecoder().decode(ColoringPageRecord.self, from: Data("""
      {"id":"p","book":"b","page_number":3,"status":"completed","photos":["a.png","b.png"],
      "revealed_subject":"Moon","revealed_at":"2026-10-30T02:00:00Z","started_at":"2026-10-29T00:00:00Z",
      "completed_at":"2026-10-30","created":"","updated":"","mediums":["m","legacy"],
      "expand":{"mediums":[{"id":"m","name":"Pencil"}]}}
      """.utf8))
    let other = featurePage("other", book: "foreign-book", number: 1)
    let books = try LibraryCSVExport.coloringBooks([book])
    let pages = try LibraryCSVExport.coloringPages(
      [page, other], books: [book], notePageIDs: ["p", "p", "other"],
      timeZone: try #require(TimeZone(identifier: "America/New_York")))
    #expect(String(decoding: books, as: UTF8.self) == """
      Title,Publisher,Illustrator,Series,Theme,ISBN,Total Pages,Status,Date Purchased,Date Started,Date Completed,Tags
      A Book,Publisher,Artist,,,,40,purchased,2026-10-30,,,Trees
      """)
    #expect(String(decoding: pages, as: UTF8.self) == """
      Book Title,Publisher,Illustrator,Page Number,Status,Mediums,Revealed Subject,Revealed At,Started At,Completed At,Photo Count,Progress Note Count
      A Book,Publisher,Artist,3,completed,Pencil; legacy,Moon,2026-10-29,2026-10-29,2026-10-30,2,2
      """)
  }

  @MainActor
  @Test
  func importSkipsDuplicatesContinuesPastRejectedTagAndStopsAfterUnconfirmedWrite() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [CSVImportProtocol.self]
    let keychain = KeychainSessionStore(service: "CSVImportTests.\(UUID().uuidString)")
    defer { try? keychain.clear() }
    let client = PocketBaseClient(
      baseURL: URL(string: "https://csv-import.example.test")!, sessionStore: keychain,
      urlSession: URLSession(configuration: configuration))
    _ = try await client.signIn(identity: "fixture", password: "fixture")
    let library = LibrarySession(client: client, userID: "feature-user", store: try LocalLibraryStore.inMemory())
    let plan = try ProjectCSVImport.parse(
      "Title,Tags\nExisting,Unused\nSaved,!!!;Trees;RAIN;Rain;RAIN;Moon  Light\nUnconfirmed,\nUnprocessed,",
      source: .organizedGlitter)
    var progress: [Int] = []
    let result = try await library.importProjectCSV(plan) { progress.append($0) }
    try await library.close(removingData: false)

    #expect(progress == [1, 2, 3])
    #expect(result.imported == 1)
    #expect(result.duplicates == 1)
    #expect(result.failed == 1)
    #expect(result.unchecked == 1)
    #expect(result.issues.map(\.row) == [2, 3, 4])
    #expect(result.issues.first?.message == "Duplicate skipped: Existing")
    #expect(CSVImportProtocol.writes.withLock { $0 } == [
      "project:feature-user:Saved", "tag:feature-user:Trees", "link:saved:trees",
      "link:saved:upper", "link:saved:mixed", "link:saved:double-space",
      "project:feature-user:Unconfirmed",
    ])
  }
}

private final class CSVImportProtocol: URLProtocol, @unchecked Sendable {
  static let writes = Mutex<[String]>([])

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let url = request.url!
    let method = request.httpMethod
    let values = (try? JSONSerialization.jsonObject(with: request.bodyData)) as? [String: String] ?? [:]
    let existing = #"{"id":"existing","title":"Existing","user":"feature-user","status":"wishlist","kit_category":"full","created":"","updated":""}"#
    let saved = #"{"id":"saved","title":"Saved","user":"feature-user","status":"wishlist","kit_category":"full","created":"","updated":""}"#
    let status: Int
    let body: String
    switch (method, url.path) {
    case ("POST", "/api/collections/users/auth-with-password"):
      Self.writes.withLock { $0.removeAll() }
      status = 200
      body = #"{"token":"fixture-token","record":{"id":"feature-user","verified":true}}"#
    case ("GET", "/api/collections/projects/records"), ("GET", "/api/collections/tags/records"):
      let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "filter" })?.value
      status = filter == #"user = "feature-user""# ? 200 : 403
      let tags = #"{"id":"mixed","name":"Rain"},{"id":"upper","name":"RAIN"},{"id":"single-space","name":"Moon Light"},{"id":"double-space","name":"Moon  Light"}"#
      let items = url.path.contains("/projects/") ? existing : tags
      body = #"{"page":1,"perPage":50,"totalPages":1,"totalItems":1,"items":["# + items + "]}"
    case ("POST", "/api/collections/projects/records"):
      let title = values["title", default: ""]
      Self.writes.withLock { $0.append("project:\(values["user", default: ""]):\(title)") }
      status = title == "Unconfirmed" ? 500 : 200
      body = status == 200 ? saved : "{}"
    case ("POST", "/api/collections/tags/records"):
      Self.writes.withLock { $0.append("tag:\(values["user", default: ""]):\(values["name", default: ""])") }
      status = 200
      body = #"{"id":"trees","name":"Trees"}"#
    case ("POST", "/api/collections/project_tags/records"):
      Self.writes.withLock { $0.append("link:\(values["project", default: ""]):\(values["tag", default: ""])") }
      status = 200
      body = #"{"id":"link"}"#
    case ("GET", "/api/mobile/sync/snapshot"):
      status = 200
      body = #"{"version":1,"projects":["# + existing + "," + saved
        + #"],"coloringBooks":[],"coloringPages":[],"progressNotes":[],"coloringPageProgressNotes":[]}"#
    default:
      status = 404
      body = "{}"
    }

    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}
