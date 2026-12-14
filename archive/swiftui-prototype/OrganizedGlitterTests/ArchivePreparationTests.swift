import Foundation
import Testing

@testable import OrganizedGlitter

struct ArchivePreparationTests {
  @Test(arguments: [nil, "strip", "swatch", "unknown"] as [String?])
  func multipartReferencesKeepOnlySupportedKinds(_ kind: String?) throws {
    var metadata: ArchiveObject = ["notes": .string("Ink colors")]
    metadata["kind"] = kind.map(ArchiveValue.string)
    if kind == "unknown" {
      #expect(throws: ArchiveError.self) { try ArchiveMetadata.reference.validate(metadata, strict: true) }
    } else {
      try ArchiveMetadata.reference.validate(metadata, strict: true)
    }
  }

  enum AlbumRecovery: String, CaseIterable, Sendable {
    case matching, reversed, omitted, edited, repaired
  }

  @Test(arguments: AlbumRecovery.allCases)
  @MainActor
  func interruptedRestoreRequiresTheSamePhotosInOrder(_ scenario: AlbumRecovery) async throws {
    let reversed = scenario == .reversed
    let workspace = try ArchiveWorkspace()
    defer { withExtendedLifetime(workspace) {} }
    let url = workspace.url.appending(path: "library.zip")
    let writer = try ArchiveZIPWriter(url: url)
    try writer.add("manifest.json", Data("""
      {"source":"organized-glitter","schemaVersion":5,"diamondProjects":[
        {"ref":"project:kit","oldId":"kit","title":"Garden","status":"stash",
         "tags":[],"progressNotes":[],"albumPhotoPaths":["photos/a.jpg","photos/b.jpg"]}],
       "coloringBooks":[],"warnings":[],"files":[]}
      """.utf8))
    try writer.add("photos/a.jpg", Data((reversed ? "second" : "first").utf8))
    try writer.add("photos/b.jpg", Data((reversed ? "first" : "second").utf8))
    try writer.finish()
    let review = try PreparedArchives(urls: [url])
    defer { withExtendedLifetime(review) {} }
    let archive = try #require(review.legacy)
    let file = try #require(review.files.first)

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArchiveCompatibilityProtocol.self]
    let host = "recovery-\(scenario.rawValue)-\(UUID().uuidString).example.test"
    let keychain = KeychainSessionStore(service: host)
    defer { try? keychain.clear() }
    let client = PocketBaseClient(baseURL: URL(string: "https://\(host)")!,
      sessionStore: keychain, urlSession: URLSession(configuration: configuration))
    _ = try await client.signIn(identity: "fixture", password: "fixture")
    let library = LibrarySession(client: client, userID: "owner", store: try LocalLibraryStore.inMemory())
    let recovery = try ArchiveRecovery(scope: library.scope, fingerprint: archive.fingerprint)
    let submitted = scenario == .repaired ? ["photos/a.jpg"] : ["photos/a.jpg", "photos/b.jpg"]
    try recovery.save("project:kit", .init(id: "project00000001", archiveCreated: true,
      confirmed: scenario == .repaired, albumPaths: submitted))
    let restore = ArchiveLegacyRestore(transport: ArchiveTransport(library: library), archive: archive,
      zip: file.zip, selection: ArchiveLegacySelection(diamonds: true, coloring: false))
    let report = try await restore.run { _, _ in }

    let changed = reversed || scenario == .edited
    #expect(try recovery.read("project:kit")?.confirmed == !changed)
    #expect(report.matched == (changed ? 0 : 1))
    #expect(report.photos == (scenario == .omitted ? 2 : 0))
    #expect(report.issues.contains { $0.contains("Garden") } == (changed || scenario == .repaired))
    if scenario == .repaired {
      #expect(try recovery.read("project:kit")?.albumPaths == ["photos/a.jpg"])
      #expect(report.issues.first?.contains("extra photos") == true)
    }
    try await library.close(removingData: true)
  }

  @Test func webBackupTracksMissingAlbumPhotosBeforeRestore() throws {
    let source = try ArchiveWorkspace()
    defer { withExtendedLifetime(source) {} }
    let url = source.url.appending(path: "library.zip")
    let writer = try ArchiveZIPWriter(url: url)
    try writer.add("manifest.json", Data("""
      {"source":"organized-glitter","schemaVersion":5,"diamondProjects":[
        {"ref":"project:kit","oldId":"kit","title":"Garden","status":"stash",
         "tags":[],"progressNotes":[],"albumPhotoPaths":["photos/two.jpg","photos/one.jpg"]}],
       "coloringBooks":[],"warnings":[],"files":[]}
      """.utf8))
    try writer.add("photos/two.jpg", Data([1]))
    try writer.finish()

    let review = try PreparedArchives(urls: [url])
    let archive = try #require(review.legacy)
    #expect(archive.missing == ["photos/one.jpg"])
    let kit = try #require(archive.projects.first)
    #expect(kit.strings("albumPhotoPaths") == ["photos/two.jpg", "photos/one.jpg"])
    #expect(archive.availableAlbumPaths(in: kit) == ["photos/two.jpg"])
  }

  @Test(arguments: ["none", "evening", "afternoon", "partial", "recovered", "original", "copy"])
  @MainActor
  func sameDayRestoreKeepsDistinctPhotosAndSkipsEmptyEntries(existing: String) async throws {
    let matchedPartial = ["recovered", "original", "copy"].contains(existing)
    let partial = existing == "partial" || matchedPartial
    let caption = partial ? "Started" : ""
    let workspace = try ArchiveWorkspace()
    defer { withExtendedLifetime(workspace) {} }
    let url = workspace.url.appending(path: "journal.zip")
    let writer = try ArchiveZIPWriter(url: url)
    try writer.add("manifest.json", Data("""
      {"source":"organized-glitter","schemaVersion":5,"diamondProjects":[
        {"ref":"project:kit","oldId":"kit","title":"Garden","status":"stash","tags":[],
         "progressNotes":[
           {"ref":"project-note:a","oldId":"a","date":"2026-10-01","content":"\(caption)","imagePath":"photos/a.jpg"},
           {"ref":"project-note:b","oldId":"b","date":"2026-10-01","content":"","imagePath":"photos/b.jpg"}]}],
       "coloringBooks":[],"warnings":[],"files":[]}
      """.utf8))
    if !partial {
      try writer.add("photos/a.jpg", Data("morning".utf8))
      try writer.add("photos/b.jpg", Data("evening".utf8))
    }
    try writer.finish()
    let review = try PreparedArchives(urls: [url])
    defer { withExtendedLifetime(review) {} }

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArchiveCompatibilityProtocol.self]
    let archive = try #require(review.legacy)
    let recoveredID = ArchiveRecovery.hash("owner\0\(archive.fingerprint)\0photo:project-note:a").prefix(15)
    let copyID = ArchiveRecovery.hash("\(recoveredID)\0project00000001").prefix(15)
    let savedID = existing == "copy" ? copyID : recoveredID
    let host = "recovery-journal-\(existing)-\(UUID().uuidString).\(savedID).example.test"
    let keychain = KeychainSessionStore(service: host)
    defer { try? keychain.clear() }
    let client = PocketBaseClient(baseURL: URL(string: "https://\(host)")!,
      sessionStore: keychain, urlSession: URLSession(configuration: configuration))
    _ = try await client.signIn(identity: "fixture", password: "fixture")
    let library = LibrarySession(client: client, userID: "owner", store: try LocalLibraryStore.inMemory())
    let file = try #require(review.files.first)
    let restore = ArchiveLegacyRestore(transport: ArchiveTransport(library: library), archive: archive,
      zip: file.zip, selection: ArchiveLegacySelection(diamonds: true, coloring: false))

    let report = try await restore.run { _, _ in }
    #expect(report.issues.isEmpty)
    let expected = matchedPartial ? 0 : (existing == "evening" || partial ? 1 : 2)
    #expect(report.warnings == (partial ? 2 : 0))
    #expect(report.notes == expected)
    #expect(report.photos == (partial ? 0 : expected))
    #expect(report.matched == (existing == "evening" || matchedPartial ? 2 : 1))
    try await library.close(removingData: true)
  }

  @Test func restoreReviewAcceptsAcrylicGelPenMediums() throws {
    let source = try ArchiveWorkspace()
    defer { withExtendedLifetime(source) {} }
    let url = source.url.appending(path: "library.zip")
    let writer = try ArchiveZIPWriter(url: url)
    try writer.add("manifest.json", Data("""
      {"source":"organized-glitter","schemaVersion":4,"diamondProjects":[],
       "coloringBooks":[],"warnings":[],"files":[],
       "coloringMediums":[{"ref":"coloring-medium:gel","oldId":"gel",
         "name":"Studio set","type":"acrylic_gel_pen","colorCount":12}]}
      """.utf8))
    try writer.finish()

    let review = try PreparedArchives(urls: [url])
    let medium = try #require(review.legacy?.mediums.first)
    #expect(ColoringMediumType(rawValue: medium.text("type")) == .acrylicGelPen)
  }

  @Test(arguments: [1, 2, 4])
  func reviewKeepsAStableCopyOfTheChosenFile(version: Int) throws {
    let source = try ArchiveWorkspace()
    defer { withExtendedLifetime(source) {} }
    let url = source.url.appending(path: "library.zip")
    let manifest = Data("""
      {"source":"organized-glitter","schemaVersion":\(version),"diamondProjects":[],
       "coloringBooks":[],"warnings":[],"files":[]}
      """.utf8)
    let writer = try ArchiveZIPWriter(url: url)
    try writer.add("manifest.json", manifest)
    try writer.finish()

    let review = try PreparedArchives(urls: [url])
    defer { withExtendedLifetime(review) {} }
    try Data().write(to: url)
    #expect(review.legacy?.version == version)
    let reviewedFile = try #require(review.files.first)
    #expect(try reviewedFile.zip.data("manifest.json") == manifest)
  }
}

@MainActor
struct ArchiveExportCompatibilityTests {
  @Test(arguments: [false, true])
  func missingColorKeysRequireTheLegacyBackendContract(supportsColorKeys: Bool) async throws {
    let host = supportsColorKeys ? "current.example.test" : "legacy.example.test"
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ArchiveCompatibilityProtocol.self]
    let keychain = KeychainSessionStore(service: "ArchiveCompatibility.\(UUID().uuidString)")
    defer { try? keychain.clear() }
    let client = PocketBaseClient(baseURL: URL(string: "https://\(host)")!, sessionStore: keychain,
      urlSession: URLSession(configuration: configuration))
    _ = try await client.signIn(identity: "fixture", password: "fixture")
    let library = LibrarySession(client: client, userID: "owner", store: try LocalLibraryStore.inMemory())
    let exporter = ArchiveExport(transport: ArchiveTransport(library: library))
    if supportsColorKeys {
      await #expect(throws: APIError.notFound) { try await exporter.create { _, _ in } }
    } else {
      let result = try await exporter.create { _, _ in }
      defer { withExtendedLifetime(result) {} }
      #expect(result.warningCount == 0)
      #expect(try PreparedArchives(urls: [result.url]).legacy?.version == 2)
    }
    try await library.close(removingData: false)
  }
}

private final class ArchiveCompatibilityProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let url = request.url!
    let status: Int
    let body: String
    switch url.path {
    case "/api/collections/projects/records" where url.host?.hasPrefix("recovery-") == true:
      let host = url.host ?? ""
      let edited = host.hasPrefix("recovery-edited-")
      let photos = edited || host.hasPrefix("recovery-omitted-") ? "[]"
        : host.hasPrefix("recovery-repaired-") ? #"["a.jpg"]"# : #"["a.jpg","b.jpg"]"#
      status = 200
      body = """
        {"totalItems":1,"totalPages":1,"items":[{"id":"project00000001","user":"owner",
         "title":"Garden","revision":\(edited ? 2 : 0),"album":\(photos)}]}
        """
    case "/api/collections/projects/records/project00000001" where request.httpMethod == "PATCH":
      status = request.value(forHTTPHeaderField: "X-OG-Expected-Revision") == "0" ? 200 : 409
      body = """
        {"id":"project00000001","user":"owner","title":"Garden","revision":1,"album":["a.jpg","b.jpg"]}
        """
    case "/api/files/token":
      status = 200
      body = #"{"token":"file-access"}"#
    case "/api/files/projects/project00000001/a.jpg", "/api/files/projects/project00000001/b.jpg":
      status = 200
      body = url.lastPathComponent == "a.jpg" ? "first" : "second"
    case "/api/collections/progress_notes/records" where request.httpMethod == "GET"
      && url.host?.hasPrefix("recovery-journal-original-") == true:
      status = 200
      body = """
        {"totalItems":1,"totalPages":1,"items":[{"id":"a","date":"2026-10-01",
         "content":" Started ","image":"original.jpg"}]}
        """
    case "/api/collections/progress_notes/records" where request.httpMethod == "GET"
      && (url.host?.hasPrefix("recovery-journal-recovered-") == true
        || url.host?.hasPrefix("recovery-journal-copy-") == true):
      let id = url.host?.split(separator: ".").dropFirst().first ?? ""
      status = 200
      body = """
        {"totalItems":1,"totalPages":1,"items":[{"id":"\(id)","date":"2026-10-01",
         "content":"Edited after recovery","image":"saved.jpg"}]}
        """
    case "/api/collections/progress_notes/records" where request.httpMethod == "GET"
      && (url.host?.hasPrefix("recovery-journal-evening-") == true
        || url.host?.hasPrefix("recovery-journal-afternoon-") == true):
      status = 200
      let image = url.host?.hasPrefix("recovery-journal-evening-") == true ? "evening" : "afternoon"
      body = """
        {"totalItems":1,"totalPages":1,"items":[{"id":"othernote000001","date":"2026-10-01",
         "content":"","image":"\(image).jpg"}]}
        """
    case "/api/files/progress_notes/othernote000001/evening.jpg",
      "/api/files/progress_notes/othernote000001/afternoon.jpg":
      status = 200
      body = url.deletingPathExtension().lastPathComponent
    case "/api/collections/progress_notes/records" where request.httpMethod == "POST"
      && url.host?.hasPrefix("recovery-journal-") == true:
      let form = String(decoding: request.bodyData, as: UTF8.self)
      let fields = form.components(separatedBy: "name=\"id\"\r\n\r\n")
      let id = fields.count == 2 ? String(fields[1].prefix(15)) : ""
      let mustAddMorning = url.host?.hasPrefix("recovery-journal-evening-") == true
      let mustSaveCaption = url.host?.hasPrefix("recovery-journal-partial-") == true
      let wrongPhoto = mustAddMorning && !form.contains("\r\n\r\nmorning\r\n")
      let missingCaption = mustSaveCaption && !form.contains("\r\n\r\nStarted\r\n")
      status = wrongPhoto || missingCaption ? 400 : 200
      body = #"{"id":"\#(id)","project":"project00000001"}"#
    case "/api/collections/users/auth-with-password":
      status = 200
      body = #"{"token":"fixture-token","record":{"id":"owner","verified":true}}"#
    case "/api/collections/coloring_page_color_keys/records":
      status = 404
      body = "{}"
    case "/api/archive/capabilities":
      status = 200
      body = url.host == "legacy.example.test"
        ? #"{"restoreSchemaVersions":[1,2,3]}"# : #"{"restoreSchemaVersions":[1,2,3,4]}"#
    default:
      status = 200
      body = #"{"totalItems":0,"totalPages":0,"items":[]}"#
    }
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}
