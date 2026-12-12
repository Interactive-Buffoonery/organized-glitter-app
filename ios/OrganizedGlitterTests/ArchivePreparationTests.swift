import Foundation
import Testing

@testable import OrganizedGlitter

struct ArchivePreparationTests {
  @Test(arguments: [false, true])
  @MainActor
  func interruptedRestoreRequiresTheSamePhotosInOrder(reversed: Bool) async throws {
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
    let host = "recovery-\(UUID().uuidString).example.test"
    let client = PocketBaseClient(baseURL: URL(string: "https://\(host)")!,
      sessionStore: KeychainSessionStore(service: host), urlSession: URLSession(configuration: configuration))
    await client.prepareOfflineSession(StoredSession(token: "fixture", userID: "owner"))
    let library = LibrarySession(client: client, userID: "owner", store: try LocalLibraryStore.inMemory())
    let recovery = try ArchiveRecovery(scope: library.scope, fingerprint: archive.fingerprint)
    try recovery.save("project:kit", .init(id: "project00000001", archiveCreated: true, confirmed: false))
    let restore = ArchiveLegacyRestore(transport: ArchiveTransport(library: library), archive: archive,
      zip: file.zip, selection: ArchiveLegacySelection(diamonds: true, coloring: false))
    let report = try await restore.run { _, _ in }

    #expect(try recovery.read("project:kit")?.confirmed == !reversed)
    #expect(report.matched == (reversed ? 0 : 1))
    #expect(report.issues.contains { $0.contains("Garden") } == reversed)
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
      status = 200
      body = """
        {"totalItems":1,"totalPages":1,"items":[{"id":"project00000001","user":"owner",
         "title":"Garden","album":["a.jpg","b.jpg"]}]}
        """
    case "/api/files/token":
      status = 200
      body = #"{"token":"file-access"}"#
    case "/api/files/projects/project00000001/a.jpg", "/api/files/projects/project00000001/b.jpg":
      status = 200
      body = url.lastPathComponent == "a.jpg" ? "first" : "second"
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
