import Foundation
import Testing

@testable import OrganizedGlitter

struct BulkPhotoImportTests {
  @Test func manifestFixtureMakesTwoMatchesAndExcludesTheUnmatchedPhoto() throws {
    let json = """
      {"files":[
        {"path":"photos/cover.jpg","title":"Organized CSV Project","targetType":"project-cover"},
        {"path":"photos/progress.jpg","title":"Organized CSV Project","targetType":"project-progress-note",
          "date":"2026-05-12","note":"Imported E2E progress photo"},
        {"path":"photos/unmatched.jpg"}
      ]}
      """
    let entries = try BulkPhotoManifestEntry.parse(Data(json.utf8), filename: "photo-import.json")
    let rows = entries.map { entry in
      matcher.row(for: source(entry.path), manifest: entry)
    }
    #expect(rows.map(\.included) == [true, true, false])
    #expect(rows.map(\.type) == [.projectCover, .projectNote, nil])
    #expect(rows.map(\.targetID) == ["kit123", "kit123", nil])
    #expect(rows[1].date == "2026-05-12")
    #expect(rows[1].note == "Imported E2E progress photo")
  }

  @Test(arguments: [
    #"[{"path":"x.jpg","targetRef":"other:123"}]"#,
    #"[{"path":"x.jpg","date":"2026-02-30"}]"#,
    #"[{"path":"x.jpg","date":"2026-05-12T00:00:00Z"}]"#,
    #"[{"path":"x.jpg","note":null}]"#,
    #"[{"path":"A\\X.jpg"},{"path":" a/x.JPG "}]"#,
  ])
  func invalidJSONManifestIsRejected(_ json: String) {
    #expect(throws: BulkPhotoInputError.self) {
      try BulkPhotoManifestEntry.parse(Data(json.utf8), filename: "photo-import.json")
    }
  }

  @Test(arguments: ["path,note\nx.jpg,\"unterminated", "path,note\nx.jpg,note,extra"])
  func malformedCSVIsRejected(_ csv: String) {
    #expect(throws: BulkPhotoInputError.self) {
      try BulkPhotoManifestEntry.parse(Data(csv.utf8), filename: "photo-import.csv")
    }
  }

  @Test func explicitReferenceNeverFallsBackToAnIDOrTitle() throws {
    let entries = try BulkPhotoManifestEntry.parse(
      Data(#"[{"path":"kit123.jpg","targetRef":"coloring-book:kit123"}]"#.utf8),
      filename: "photo-import.json")
    let manifest = try #require(entries.first)
    let row = matcher.row(for: source("kit123.jpg"), manifest: manifest)
    #expect(row.targetID == nil)
    #expect(!row.included)
  }

  @Test func duplicateProjectTitleNeedsARecordChoice() {
    let duplicate = BulkPhotoMatcher(targets: [
      BulkPhotoTarget(kind: .project, id: "kit123", title: "Twin Title"),
      BulkPhotoTarget(kind: .project, id: "kit456", title: "Twin Title"),
    ])
    let row = duplicate.row(for: source("Twin Title/cover.jpg"), manifest: nil)
    #expect(row.targetID == nil)
    #expect(!row.included)
    #expect(row.reason.contains("ambiguous"))
  }

  @Test func exactIDWinsOverPageNumberAndBookCoverIsOptIn() {
    let exactID = matcher.row(for: source("Sample Book/page 4/progress-page123.jpg"), manifest: nil)
    #expect(exactID.type == .pageNote)
    #expect(exactID.targetID == "page123")
    #expect(exactID.included)

    let inferredPage = matcher.row(for: source("Sample Book/page_4/scan.webp"), manifest: nil)
    #expect(inferredPage.type == .pagePhoto)
    #expect(inferredPage.targetID == "page123")
    #expect(inferredPage.included)

    let pageOnly = matcher.row(for: source("page 4.jpg"), manifest: nil)
    #expect(pageOnly.targetID == "page123")
    #expect(!pageOnly.included)

    let cover = matcher.row(for: source("book123.jpg"), manifest: nil)
    #expect(cover.type == .bookCover)
    #expect(!cover.included)
    #expect(!cover.overwrite)
  }

  @Test func reviewPreventsReplayingConfirmedOrUnconfirmedRows() {
    var row = matcher.row(for: source("kit123.jpg"), manifest: nil)
    #expect(row.canImport)
    row.outcome = .failed("The server rejected this photo.")
    #expect(row.canImport)
    row.outcome = .imported
    #expect(!row.canImport)
    row.outcome = .unconfirmed
    #expect(!row.canImport)
    row.outcome = .skipped("Existing cover")
    #expect(!row.canImport)
  }

  @Test func folderPreservesRelativePathsAndDoesNotGuessAnAmbiguousBasename() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for folder in ["a", "b"] {
      let directory = root.appending(path: folder)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("payload".utf8).write(to: directory.appending(path: "same.jpg"))
    }
    let manifest = root.appending(path: "photo-import.json")
    try Data(#"[{"path":"same.jpg","targetRef":"project:kit123"}]"#.utf8).write(to: manifest)
    let input = try BulkPhotoInput.load(.folder(root))
    let rows = try matcher.rows(for: input)
    #expect(rows.map { $0.source.path } == [
      "\(root.lastPathComponent)/a/same.jpg", "\(root.lastPathComponent)/b/same.jpg",
    ])
    #expect(rows.allSatisfy { $0.targetID == nil && !$0.included })
  }

  @Test func ZIPLoadsStoredPhotoAndDeflatedManifestThroughReview() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".zip")
    defer { try? FileManager.default.removeItem(at: url) }
    let data = try #require(Data(base64Encoded: Self.zipFixture))
    try data.write(to: url)
    let input = try BulkPhotoInput.load(.zip(url))
    let rows = try matcher.rows(for: input)
    let row = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(row.source.path == "nested/same.jpg")
    #expect(row.type == .projectNote)
    #expect(row.date == "2026-05-12")
    #expect(row.note == #"Progress, "now""#)
    #expect(row.included)
    #expect(try Data(contentsOf: #require(row.source.url)) == Data("payload".utf8))

    let zip = try BulkPhotoZIP(url: url, isManifest: { $0 == "photo-import.csv" })
    let photo = try #require(zip.entries.first(where: { $0.path == "nested/same.jpg" }))
    #expect(throws: BulkPhotoInputError.self) { try zip.data(for: photo, limit: 6) }

    var corrupt = data
    let payload = try #require(data.range(of: Data("payload".utf8)))
    corrupt[payload.lowerBound] = 0
    try corrupt.write(to: url)
    #expect(throws: BulkPhotoInputError.self) { try BulkPhotoInput.load(.zip(url)) }
  }

  private var matcher: BulkPhotoMatcher {
    BulkPhotoMatcher(targets: [
      BulkPhotoTarget(kind: .project, id: "kit123", title: "Organized CSV Project"),
      BulkPhotoTarget(kind: .book, id: "book123", title: "Sample Book", hasCover: true),
      BulkPhotoTarget(kind: .page, id: "page123", title: "Sample Book", bookID: "book123", pageNumber: 4),
    ])
  }

  private func source(_ path: String) -> BulkPhotoSource {
    BulkPhotoSource(id: 0, path: path, url: nil, modified: Date(), inputIssue: nil)
  }

  // Python zipfile fixture with a deflated CSV and a stored photo placeholder.
  private static let zipFixture = """
    UEsDBBQAAAAIAIqNfV2ODVFwXwAAAGwAAAAQAAAAcGhvdG8taW1wb3J0LmNzdkvLzEnVyUzRKUksSk8tCaksSNVJSSxJ1cnLL0nl5SpOzE3VyypI1ykoys9KTS6xys4sMTQyhnF1gXR6UWpxsS5IuY6RgZGZroGprqGRjlIAVEZHQUkpL79cSUmJlwsAUEsDBBQAAAAAAIqNfV0VaixCBwAAAAcAAAAPAAAAbmVzdGVkL3NhbWUuanBncGF5bG9hZFBLAQIUAxQAAAAIAIqNfV2ODVFwXwAAAGwAAAAQAAAAAAAAAAAAAACAAQAAAABwaG90by1pbXBvcnQuY3N2UEsBAhQDFAAAAAAAio19XRVqLEIHAAAABwAAAA8AAAAAAAAAAAAAAIABjQAAAG5lc3RlZC9zYW1lLmpwZ1BLBQYAAAAAAgACAHsAAADBAAAAAAA=
    """
}
