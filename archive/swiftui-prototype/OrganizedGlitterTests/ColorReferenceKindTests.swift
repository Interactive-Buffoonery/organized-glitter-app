import Foundation
import Testing

@testable import OrganizedGlitter

@MainActor
struct ColorReferenceKindTests {
  /// `nil` is a record saved before swatch photos existed; it is the strip.
  @Test(arguments: [nil, "strip"] as [String?])
  func exportKeepsTheStripAndAddsSwatchesSeparately(stripKind: String?) async throws {
    let library = try await signedInLibrary(references: [
      reference(id: "swatchref", kind: "swatch", notes: "Swatch notes"),
      reference(id: "stripref", kind: stripKind, notes: "Strip notes"),
    ])
    let result = try await ArchiveExport(transport: ArchiveTransport(library: library)).create { _, _ in }
    defer { withExtendedLifetime(result) {} }
    let book = try #require(try PreparedArchives(urls: [result.url]).legacy?.books.first)
    let page = try #require(book["pages"]?.array?.first?.object)
    #expect(page["colorReference"]?.object?.text("notes") == "Strip notes")
    #expect(page["colorReference"]?.object?.text("ref") == "coloring-color-reference:stripref")
    #expect(page["swatchReference"]?.object?.text("notes") == "Swatch notes")
    try await library.close(removingData: false)
  }

  @Test func colorReferenceReadsTheStripWhenBothKindsExist() async throws {
    let library = try await signedInLibrary(references: [
      reference(id: "swatchref", kind: "swatch", notes: "Swatch notes"),
      reference(id: "stripref", kind: nil, notes: "Strip notes"),
    ])
    let strip = try await library.colorReference(pageID: "page1")
    #expect(strip?.id == "stripref")
    try await library.close(removingData: false)
  }

  @Test(arguments: [("coloring-color-reference:b", true), ("coloring-color-reference:a", false)])
  func manifestAcceptsSwatchPhotosWithTheirOwnRef(swatchRef: String, accepted: Bool) throws {
    let manifest = """
      {"source":"organized-glitter","schemaVersion":2,"diamondProjects":[],"warnings":[],"files":[],
       "coloringBooks":[{"ref":"coloring-book:book1","oldId":"book1","title":"Book","status":"in_progress","totalPages":1,
         "tags":[],"pages":[{"ref":"coloring-page:page1","oldId":"page1","pageNumber":1,"status":"in_progress","photoPaths":[],
           "progressNotes":[],
           "colorReference":{"ref":"coloring-color-reference:a","notes":"Strip","photoPaths":[]},
           "swatchReference":{"ref":"\(swatchRef)","notes":"Swatch","photoPaths":[]}}]}]}
      """
    let workspace = try ArchiveWorkspace()
    defer { withExtendedLifetime(workspace) {} }
    let url = workspace.url.appending(path: "library.zip")
    let writer = try ArchiveZIPWriter(url: url)
    try writer.add("manifest.json", Data(manifest.utf8))
    try writer.finish()
    if accepted {
      #expect(try PreparedArchives(urls: [url]).legacy?.books.count == 1)
    } else {
      #expect {
        try PreparedArchives(urls: [url])
      } throws: { error in
        if case .invalidManifest = error as? ArchiveError { true } else { false }
      }
    }
  }

  private func reference(id: String, kind: String?, notes: String) -> String {
    let kindField = kind.map { #","kind":"\#($0)""# } ?? ""
    return #"{"id":"\#(id)","page":"page1","user":"owner","notes":"\#(notes)","photos":[]\#(kindField)}"#
  }

  private func signedInLibrary(references: [String]) async throws -> LibrarySession {
    let host = "\(UUID().uuidString.lowercased()).example.test"
    ColorReferenceKindProtocol.references[host] = references
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ColorReferenceKindProtocol.self]
    let keychain = KeychainSessionStore(service: "ColorReferenceKind.\(UUID().uuidString)")
    let client = PocketBaseClient(baseURL: URL(string: "https://\(host)")!, sessionStore: keychain,
      urlSession: URLSession(configuration: configuration))
    _ = try await client.signIn(identity: "fixture", password: "fixture")
    try? keychain.clear()
    return LibrarySession(client: client, userID: "owner", store: try LocalLibraryStore.inMemory())
  }
}

private final class ColorReferenceKindProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var references: [String: [String]] = [:]

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let url = request.url!
    func list(_ items: [String]) -> String {
      #"{"page":1,"perPage":500,"totalItems":\#(items.count),"totalPages":1,"items":[\#(items.joined(separator: ","))]}"#
    }
    let body: String
    switch url.path {
    case "/api/collections/users/auth-with-password":
      body = #"{"token":"fixture-token","record":{"id":"owner","verified":true}}"#
    case "/api/archive/capabilities":
      body = #"{"restoreSchemaVersions":[1,2,3,4]}"#
    case "/api/collections/coloring_books/records":
      body = list([#"{"id":"book1","user":"owner","title":"Book","status":"in_progress","total_pages":1}"#])
    case "/api/collections/coloring_pages/records":
      body = list([#"{"id":"page1","book":"book1","page_number":1,"status":"in_progress","photos":[],"mediums":[]}"#])
    case "/api/collections/coloring_page_color_references/records":
      body = list(Self.references[url.host ?? ""] ?? [])
    default:
      body = list([])
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}
