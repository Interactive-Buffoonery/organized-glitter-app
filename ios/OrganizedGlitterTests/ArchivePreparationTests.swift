import Foundation
import Testing

@testable import OrganizedGlitter

struct ArchivePreparationTests {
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
