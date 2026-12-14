import Foundation
import Testing

@testable import OrganizedGlitter

struct CoverAlbumTests {
  @Test func keepingACoverRequiresAnAlbumBeforeClearingIt() async throws {
    await #expect(throws: APIError.conflict) {
      try await CoverAlbumCommand.removeCover(keepInAlbum: true)
        .update(current: state(album: nil), fetch: fetch)
    }
  }

  private let photo = ProcessedDetailPhoto(data: Data([9]), fileName: "new.jpg", contentType: "image/jpeg")

  private func fetch(_ name: String) async throws -> Data {
    Data(name.utf8)
  }

  private func file(_ field: String, _ name: String, _ type: String = "image/jpeg") -> PocketBaseMultipartFile {
    PocketBaseMultipartFile(fieldName: field, fileName: name, contentType: type, data: Data(name.utf8))
  }

  private func state(image: String = "cover.png", album: [String]? = []) -> CoverAlbumState {
    CoverAlbumState(image: image, album: album, revision: 4)
  }

  @Test func replacingCoverArchivesTheOldCover() async throws {
    let update = try await CoverAlbumCommand.replaceCover(photo).update(current: state(album: ["a.jpg"]), fetch: fetch)
    #expect(update.cover == PocketBaseMultipartFile(fieldName: "image", fileName: "new.jpg", contentType: "image/jpeg", data: Data([9])))
    #expect(update.added == [file("album+", "cover.png", "image/png")])
    #expect(update.removed.isEmpty)
    #expect(!update.clearsCover)
  }

  @Test func replacingCoverWithoutAlbumSupportOnlyReplaces() async throws {
    let update = try await CoverAlbumCommand.replaceCover(photo).update(current: state(album: nil), fetch: fetch)
    #expect(update.cover?.fileName == "new.jpg")
    #expect(update.added.isEmpty)
    #expect(update.removed.isEmpty)
  }

  @Test func replacingMissingCoverArchivesNothing() async throws {
    let update = try await CoverAlbumCommand.replaceCover(photo).update(current: state(image: ""), fetch: fetch)
    #expect(update.added.isEmpty)
    #expect(update.removed.isEmpty)
  }

  @Test func settingCoverSwapsItWithTheCurrentCover() async throws {
    let update = try await CoverAlbumCommand.setCover("b.jpg").update(current: state(album: ["a.jpg", "b.jpg"]), fetch: fetch)
    #expect(update.cover == file("image", "b.jpg"))
    #expect(update.added == [file("album+", "cover.png", "image/png")])
    #expect(update.removed == ["b.jpg"])
  }

  @Test func settingCoverWithoutCurrentCoverOnlyMovesThePhoto() async throws {
    let update = try await CoverAlbumCommand.setCover("b.jpg").update(current: state(image: "", album: ["b.jpg"]), fetch: fetch)
    #expect(update.cover == file("image", "b.jpg"))
    #expect(update.added.isEmpty)
    #expect(update.removed == ["b.jpg"])
  }

  @Test func settingCoverToMissingPhotoFails() async throws {
    await #expect(throws: APIError.self) {
      try await CoverAlbumCommand.setCover("gone.jpg").update(current: state(album: ["a.jpg"]), fetch: fetch)
    }
  }

  @Test func fullAlbumPreservesEveryPhotoWhenReplacingCover() async throws {
    let album = (1...20).map { "p\($0).jpg" }
    await #expect(throws: CoverAlbumError.full) {
      try await CoverAlbumCommand.replaceCover(photo).update(current: state(album: album), fetch: fetch)
    }
  }

  @Test func fullAlbumPreservesEveryPhotoWhenAdding() async throws {
    let album = (1...20).map { "p\($0).jpg" }
    await #expect(throws: CoverAlbumError.full) {
      try await CoverAlbumCommand.addPhoto(photo).update(current: state(album: album), fetch: fetch)
    }
  }

  @Test func settingCoverInFullAlbumDropsNothingElse() async throws {
    let album = (1...20).map { "p\($0).jpg" }
    let update = try await CoverAlbumCommand.setCover("p5.jpg").update(current: state(album: album), fetch: fetch)
    #expect(update.removed == ["p5.jpg"])
  }

  @Test func addingPhotoLeavesCoverAlone() async throws {
    let update = try await CoverAlbumCommand.addPhoto(photo).update(current: state(album: ["a.jpg"]), fetch: fetch)
    #expect(update.cover == nil)
    #expect(!update.clearsCover)
    #expect(update.added.map(\.fileName) == ["new.jpg"])
    #expect(update.removed.isEmpty)
  }

  @Test func albumEditsNeedAlbumSupport() async throws {
    await #expect(throws: APIError.self) {
      try await CoverAlbumCommand.addPhoto(photo).update(current: state(album: nil), fetch: fetch)
    }
  }

  @Test func deletingPhotoRemovesOnlyThatPhoto() async throws {
    let update = try await CoverAlbumCommand.deletePhoto("a.jpg").update(current: state(album: ["a.jpg", "b.jpg"]), fetch: fetch)
    #expect(update == CoverAlbumUpdate(removed: ["a.jpg"]))
  }

  @Test func removingCoverCanKeepItInAlbum() async throws {
    let update = try await CoverAlbumCommand.removeCover(keepInAlbum: true).update(current: state(), fetch: fetch)
    #expect(update.clearsCover)
    #expect(update.cover == nil)
    #expect(update.added == [file("album+", "cover.png", "image/png")])
  }

  @Test func removingCoverCanDeleteIt() async throws {
    let update = try await CoverAlbumCommand.removeCover(keepInAlbum: false).update(current: state(), fetch: fetch)
    #expect(update == CoverAlbumUpdate(clearsCover: true))
  }

  @Test func formSendsFieldsAsJSONPayloadAndFilesAsParts() throws {
    let update = CoverAlbumUpdate(
      cover: file("image", "b.jpg"), clearsCover: false,
      added: [file("album+", "cover.png", "image/png")], removed: ["b.jpg"])
    let form = try update.form()
    #expect(form.fields == ["@jsonPayload": #"{"album-":["b.jpg"]}"#])
    #expect(form.files.map(\.fieldName) == ["image", "album+"])

    let cleared = try CoverAlbumUpdate(clearsCover: true).form()
    #expect(cleared.fields == ["@jsonPayload": #"{"image":""}"#])
    #expect(cleared.files.isEmpty)
  }

  @Test func stateDecodesMissingAlbumAsUnsupported() throws {
    let old = try JSONDecoder().decode(CoverAlbumState.self, from: Data(#"{"id":"p","image":"","revision":2}"#.utf8))
    #expect(old == CoverAlbumState(image: "", album: nil, revision: 2))
    let new = try JSONDecoder().decode(CoverAlbumState.self, from: Data(#"{"image":"c.png","album":["a.jpg"],"revision":3}"#.utf8))
    #expect(new.album == ["a.jpg"])
  }
}
