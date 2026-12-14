import CryptoKit
import Foundation

struct ArchiveExportResult: Sendable {
  let workspace: ArchiveWorkspace
  let url: URL
  let warningCount: Int
}

struct ArchiveExport {
  private struct Photo: Sendable {
    let path: String
    let role: ArchiveRole
    let id: String
    let filename: String
    let ref: String

    var declaration: ArchiveObject {
      ["path": .string(path), "role": .string(role.rawValue), "field": .string(role.field),
        "recordRef": .string(ref), "originalFilename": .string(filename)]
    }
  }

  private struct Source: Equatable, Sendable {
    let projects: [ArchiveObject]
    let books: [ArchiveObject]
    let pages: [ArchiveObject]
    let mediums: [ArchiveObject]
    let projectNotes: [ArchiveObject]
    let pageNotes: [ArchiveObject]
    let references: [ArchiveObject]
    let keys: [ArchiveObject]
    let projectTags: [ArchiveObject]
    let bookTags: [ArchiveObject]
  }

  let transport: ArchiveTransport

  @MainActor
  func create(progress: (Int, Int) -> Void) async throws -> ArchiveExportResult {
    let library = transport.library
    try library.checkArchiveAccess(writing: false)
    let source = try await readSource()
    let exportedAt = ISO8601DateFormatter().string(from: .now)
    let draft = try await PreparedArchives.background {
      var photos: [Photo] = []
      let manifest = try buildManifest(source, exportedAt: exportedAt, photos: &photos)
      guard photos.count <= ArchiveLimits.entries - 4 else { throw ArchiveError.limit }
      try validateSourceManifest(manifest)
      let csv = try csv(manifest: manifest, source: source)
      return (manifest, photos, csv)
    }
    var manifest = draft.0
    let photos = draft.1
    let csv = draft.2
    let workspace = try ArchiveWorkspace()
    let url = workspace.url.appending(path: "organized-glitter-export-\(exportedAt.prefix(10)).zip")
    let writer = try ArchiveZIPWriter(url: url)
    for (name, data) in csv { try writer.add(name, data) }
    var warnings: [ArchiveValue] = []
    var token = photos.isEmpty ? "" : try await library.client.archiveFileToken(scope: library.scope)
    var renewal = Date.now.addingTimeInterval(ProtectedFileAccess.renewalDelay(for: token))
    progress(0, photos.count)
    for (index, photo) in photos.enumerated() {
      try library.checkArchiveAccess(writing: false)
      if Date.now >= renewal {
        token = try await library.client.archiveFileToken(scope: library.scope)
        renewal = Date.now.addingTimeInterval(ProtectedFileAccess.renewalDelay(for: token))
      }
      func download() async throws -> Data {
        try await library.client.archivePhoto(
          scope: library.scope, collection: photo.role.collection,
          id: photo.id, filename: photo.filename, token: token)
      }
      let data: Data?
      do {
        data = try await download()
      } catch let error as APIError where [.unauthenticated, .forbidden, .notFound].contains(error) {
        token = try await library.client.archiveFileToken(scope: library.scope)
        renewal = Date.now.addingTimeInterval(ProtectedFileAccess.renewalDelay(for: token))
        data = try await optionalPhoto(download)
      } catch {
        try requirePhotoFailureCanContinue(error)
        data = nil
      }
      if let data, !data.isEmpty {
        try writer.add(photo.path, data)
      } else {
        warnings.append(.object([
          "code": .string("photo-fetch-failed"), "message": .string("Could not download this photo."),
          "path": .string(photo.path), "recordRef": .string(photo.ref),
        ]))
      }
      progress(index + 1, photos.count)
    }

    manifest["warnings"] = .array(warnings)
    let data = Data(manifest.canonical.utf8)
    try writer.add("manifest.json", data)
    try writer.finish()
    guard try await readSource() == source else { throw ArchiveError.changed }
    try library.checkArchiveAccess(writing: false)
    return ArchiveExportResult(workspace: workspace, url: url, warningCount: warnings.count)
  }

  private func validateSourceManifest(_ manifest: ArchiveObject) throws {
    _ = try LegacyArchive(manifest, availablePaths: Set(manifest.objects("files").map { $0.text("path") }),
      fingerprint: "")
  }

  @MainActor
  private func optionalPhoto(_ download: () async throws -> Data) async throws -> Data? {
    do { return try await download() }
    catch {
      try requirePhotoFailureCanContinue(error)
      return nil
    }
  }

  @MainActor
  private func requirePhotoFailureCanContinue(_ error: Error) throws {
    try transport.library.checkArchiveAccess(writing: false)
    if error is CancellationError || error is ArchiveError || error as? APIError == .cancelled {
      throw error
    }
  }

  @MainActor
  private func readSource() async throws -> Source {
    let owner = transport.owner
    let user = transport.library.userID
    var bytesLeft = 2 * ArchiveLimits.entry
    func read(
      _ collection: String, filter: String, expand: String? = nil, limit: Int = 10_000
    ) async throws -> [ArchiveObject] {
      let rows = try await transport.rows(collection, filter: filter, expand: expand, limit: limit,
        byteLimit: min(ArchiveLimits.entry, bytesLeft))
      for row in rows { bytesLeft -= row.canonical.utf8.count }
      return rows
    }
    let projects = try await read("projects", filter: owner, expand: "company,artist")
    let books = try await read("coloring_books", filter: owner, expand: "publisher,illustrator")
    let pages = try await read("coloring_pages",
      filter: PocketBaseFilter.equals(.bookUser, user), limit: 100_000)
    let mediums = try await read("coloring_mediums", filter: owner)
    let projectNotes = try await read("progress_notes",
      filter: PocketBaseFilter.equals(.projectUser, user))
    let pageNotes = try await read("coloring_page_progress_notes", filter: owner)
    let references = try await read("coloring_page_color_references", filter: owner)
    let keys: [ArchiveObject]
    do {
      keys = try await read("coloring_page_color_keys", filter: owner, limit: 100_000)
    } catch APIError.notFound {
      // Only a server that predates color keys may omit the collection.
      let capabilities = try await transport.get(ArchiveTransport.EndPoint.capabilities)
      let versions = capabilities.list("restoreSchemaVersions")
      guard Set(versions.compactMap(\.int)) == Set([1, 2, 3]),
        versions.allSatisfy({ $0.int != nil }) else { throw APIError.notFound }
      keys = []
    }
    let projectTags = try await read("project_tags", filter: PocketBaseFilter.equals(.projectUser, user), expand: "tag")
    let bookTags = try await read("coloring_book_tags", filter: PocketBaseFilter.equals(.bookUser, user), expand: "tag")
    guard (projects + books + mediums + pageNotes + references + keys).allSatisfy({ $0.text("user") == user })
    else { throw ArchiveError.accountChanged }
    return Source(projects: projects, books: books, pages: pages, mediums: mediums,
      projectNotes: projectNotes, pageNotes: pageNotes, references: references, keys: keys,
      projectTags: projectTags, bookTags: bookTags)
  }

  private func buildManifest(_ source: Source, exportedAt: String, photos: inout [Photo]) throws -> ArchiveObject {
    let pages = Dictionary(grouping: source.pages) { $0.text("book") }
    let projectNotes = Dictionary(grouping: source.projectNotes) { $0.text("project") }
    let pageNotes = Dictionary(grouping: source.pageNotes) { $0.text("page") }
    let projectTags = Dictionary(grouping: source.projectTags) { $0.text("project") }
    let bookTags = Dictionary(grouping: source.bookTags) { $0.text("book") }
    let references = Dictionary(grouping: source.references) { $0.text("page") }
    let keys = Dictionary(grouping: source.keys) { $0.text("page") }
    let mediumIDs = Set(source.mediums.map { $0.text("id") })
    var hasKeys = false

    func photo(_ filename: String, under base: String, role: ArchiveRole, id: String, ref: String) -> ArchiveValue? {
      guard !filename.isEmpty else { return nil }
      let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
      let clean = !ext.isEmpty && ext.count <= 10 && ext.utf8.allSatisfy {
        (48...57).contains($0) || (97...122).contains($0)
      }
      let path = "\(base).\(clean ? ext : "jpg")"
      photos.append(Photo(path: path, role: role, id: id, filename: filename, ref: ref))
      return .string(path)
    }

    func notes(_ source: [ArchiveObject], under base: String, prefix: String, role: ArchiveRole) -> ArchiveValue {
      .array(source.sorted {
        $0.text("date") == $1.text("date") ? $0.text("id") < $1.text("id") : $0.text("date") < $1.text("date")
      }.map { row in
        let id = row.text("id")
        var result = row.archiveRecord(prefix: prefix, mapping: ["content": "content", "date": "date"])
        result["imagePath"] = photo(row.text("image"), under: "\(base)/progress-notes/\(id)",
          role: role, id: id, ref: result.text("ref"))
        return .object(result)
      })
    }

    var hasAlbums = false
    let diamond = try source.projects.map { row in
      let id = row.text("id")
      let base = "photos/projects/\(id)"
      var result = row.archiveRecord(prefix: "project", mapping: Self.projectFields)
      if result.text("kitCategory").isEmpty { result["kitCategory"] = nil }
      result["company"] = row.relationName("company")
      result["artist"] = row.relationName("artist")
      result["tags"] = .array((projectTags[id] ?? []).compactMap { $0.relationName("tag") })
      result["coverPhotoPath"] = photo(row.text("image"), under: "\(base)/cover",
        role: .projectCover, id: id, ref: result.text("ref"))
      if let album = row["album"] {
        guard let names = album.array, names.count <= CoverAlbumCommand.albumLimit
        else { throw ArchiveError.invalidResponse }
        if !names.isEmpty {
          hasAlbums = true
          result["albumPhotoPaths"] = .array(try names.enumerated().map { index, value in
            guard let name = value.string, let path = photo(name, under: "\(base)/album/\(index + 1)",
              role: .projectAlbum, id: id, ref: result.text("ref"))
            else { throw ArchiveError.invalidResponse }
            return path
          })
        }
      }
      result["progressNotes"] = notes(projectNotes[id] ?? [], under: base, prefix: "project-note", role: .projectNote)
      return ArchiveValue.object(result)
    }
    let books = try source.books.map { row in
      let id = row.text("id")
      let base = "photos/coloring-books/\(id)"
      var result = row.archiveRecord(prefix: "coloring-book", mapping: Self.bookFields)
      result["publisher"] = row.relationName("publisher")
      result["illustrator"] = row.relationName("illustrator")
      result["tags"] = .array((bookTags[id] ?? []).compactMap { $0.relationName("tag") })
      result["coverPhotoPath"] = photo(row.text("cover_image"), under: "\(base)/cover",
        role: .bookCover, id: id, ref: result.text("ref"))
      result["pages"] = .array(try (pages[id] ?? []).sorted {
        ($0["page_number"]?.int ?? 0) < ($1["page_number"]?.int ?? 0)
      }.map { rawPage in
        let pageID = rawPage.text("id")
        let slate = "\(base)/pages/\(rawPage["page_number"]?.int ?? 0)"
        var page = rawPage.archiveRecord(prefix: "coloring-page", mapping: Self.pageFields)
        for field in ["startedAt", "completedAt"] {
          if let date = page[field]?.string { page[field] = .string(String(date.prefix(10))) }
        }
        page["mediumRefs"] = .array(rawPage.strings("mediums").filter(mediumIDs.contains).map {
          .string("coloring-medium:\($0)")
        })
        page["photoPaths"] = .array(rawPage.strings("photos").enumerated().compactMap { index, name in
          photo(name, under: "\(slate)/\(index + 1)", role: .pagePhoto, id: pageID, ref: page.text("ref"))
        })
        page["progressNotes"] = notes(pageNotes[pageID] ?? [], under: slate, prefix: "coloring-page-note", role: .pageNote)
        let pageReferences = references[pageID] ?? []
        // Records saved before swatch photos have no kind; they are the strip.
        let strips = pageReferences.filter { $0.text("kind") != "swatch" }
        let swatches = pageReferences.filter { $0.text("kind") == "swatch" }
        guard strips.count <= 1, swatches.count <= 1 else { throw ArchiveError.invalidResponse }
        // The strip keeps its original `swatches/` folder so old and new exports match.
        for (key, reference, folder) in [
          ("colorReference", strips.first, "swatches"), ("swatchReference", swatches.first, "swatch-sheets"),
        ] {
          guard let reference, !reference.text("notes").isEmpty || !reference.strings("photos").isEmpty
          else { continue }
          let refID = reference.text("id")
          let ref = "coloring-color-reference:\(refID)"
          page[key] = .object([
            "ref": .string(ref), "notes": .string(reference.text("notes")),
            "photoPaths": .array(reference.strings("photos").enumerated().compactMap { index, name in
              photo(name, under: "\(slate)/\(folder)/\(index + 1)", role: .swatch, id: refID, ref: ref)
            }),
          ])
        }
        if let pageKeys = keys[pageID], !pageKeys.isEmpty {
          hasKeys = true
          page["colorKeys"] = .array(pageKeys.sorted {
            ($0["position"]?.int ?? 0, $0.text("created"), $0.text("id"))
              < ($1["position"]?.int ?? 0, $1.text("created"), $1.text("id"))
          }.map { raw in
            var key = raw.subset("position symbol code color_name swatch tried note created updated")
            key["ref"] = .string("coloring-color-key:\(raw.text("id"))")
            return .object(key)
          })
        }
        return .object(page)
      })
      return ArchiveValue.object(result)
    }
    let mediums = source.mediums.map { row in
      ArchiveValue.object(row.archiveRecord(prefix: "coloring-medium", mapping: Self.mediumFields))
    }
    var manifest: ArchiveObject = [
      "schemaVersion": .number(hasAlbums ? 5 : hasKeys ? 4 : 2), "source": .string("organized-glitter"),
      "exportedAt": .string(exportedAt), "diamondProjects": .array(diamond),
      "coloringBooks": .array(books), "coloringMediums": .array(mediums),
      "files": .array(photos.map { .object($0.declaration) }), "warnings": .array([]),
    ]
    if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
      manifest["appVersion"] = .string(version)
    }
    return manifest
  }

  private func csv(manifest: ArchiveObject, source: Source) throws -> [(String, Data)] {
    let mediumNames = Dictionary(grouping: source.mediums) { "coloring-medium:\($0.text("id"))" }
    let projectSource = Dictionary(grouping: source.projects) { $0.text("id") }
    let projectCSV = manifest.objects("diamondProjects").map { archived in
      var row = archived
      if let raw = projectSource[row.text("oldId")]?.first {
        row["canvasType"] = raw["canvas_type"]
        row["drillType"] = raw["drill_type"]
      }
      let keys = "title status company artist width height drillShape canvasType drillType totalDiamonds colorCount kitCategory sourceUrl datePurchased dateReceived dateStarted dateCompleted generalNotes tags"
      return Self.csvFields(row, keys)
    }
    let books = manifest.objects("coloringBooks")
    let bookCSV = books.map {
      Self.csvFields($0, "title publisher illustrator series theme isbn totalPages status datePurchased dateStarted dateCompleted tags")
    }
    let pageCSV = books.flatMap { book in
      book.objects("pages").map { page in
        let mediums = page.strings("mediumRefs").compactMap { mediumNames[$0]?.first?.text("name") }
        var row = page
        row["mediums"] = .array(mediums.map(ArchiveValue.string))
        row["photoCount"] = .number(Double(page.list("photoPaths").count))
        row["noteCount"] = .number(Double(page.list("progressNotes").count))
        return Self.csvFields(book, "title publisher illustrator")
          + Self.csvFields(row, "pageNumber status mediums revealedSubject revealedAt startedAt completedAt photoCount noteCount")
      }
    }
    return [
      ("diamond-projects.csv", try Self.csvData(
        "Title|Status|Company|Artist|Width|Height|Drill Shape|Canvas Type|Drill Type|Total Diamonds|# of Colors|Type of Kit|Source URL|Date Purchased|Date Received|Date Started|Date Completed|General Notes|Tags", projectCSV)),
      ("coloring-books.csv", try Self.csvData(
        "Title|Publisher|Illustrator|Series|Theme|ISBN|Total Pages|Status|Date Purchased|Date Started|Date Completed|Tags", bookCSV)),
      ("coloring-pages.csv", try Self.csvData(
        "Book Title|Publisher|Illustrator|Page Number|Status|Mediums|Revealed Subject|Revealed At|Started At|Completed At|Photo Count|Progress Note Count", pageCSV)),
    ]
  }

  private static func csvFields(_ row: ArchiveObject, _ keys: String) -> [String] {
    keys.split(separator: " ").map { field in
      let key = String(field)
      guard let value = row[key] else { return "" }
      if let values = value.array {
        return values.compactMap(\.string).joined(separator: "; ")
      }
      if let text = value.string {
        return key.hasPrefix("date") || ["revealedAt", "startedAt", "completedAt"].contains(key)
          ? String(text.prefix(10)) : text
      }
      return value.number != nil ? value.canonical : ""
    }
  }

  private static func csvData(_ header: String, _ records: [[String]]) throws -> Data {
    let triggers: Set<Character> = ["=", "+", "-", "@", "\t", "\r", "\n", "＝", "＋", "－", "＠", "'"]
    var data = Data(header.replacingOccurrences(of: "|", with: ",").utf8)
    for row in records {
      try Task.checkCancellation()
      let line = row.map { value in
        let safe = value.first.map(triggers.contains) == true ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
      }.joined(separator: ",")
      guard line.utf8.count < ArchiveLimits.entry - data.count else { throw ArchiveError.limit }
      data.append(10)
      data.append(contentsOf: line.utf8)
    }
    return data
  }

  private static let projectFields = [
    "title": "title", "status": "status", "kit_category": "kitCategory", "drill_shape": "drillShape",
    "width": "width", "height": "height", "total_diamonds": "totalDiamonds", "color_count": "colorCount",
    "date_purchased": "datePurchased", "date_received": "dateReceived", "date_started": "dateStarted",
    "date_completed": "dateCompleted", "general_notes": "generalNotes", "source_url": "sourceUrl",
  ]
  private static let bookFields = [
    "title": "title", "series": "series", "theme": "theme", "isbn": "isbn",
    "publication_year": "publicationYear", "edition": "edition", "language": "language", "source_url": "sourceUrl",
    "date_purchased": "datePurchased", "date_received": "dateReceived", "date_started": "dateStarted",
    "date_completed": "dateCompleted", "book_format": "bookFormat", "notes": "notes", "is_mystery": "isMystery",
    "status": "status", "total_pages": "totalPages", "completed_pages": "completedPages",
    "completion_percentage": "completionPercentage", "last_activity_at": "lastActivityAt",
  ]
  private static let pageFields = [
    "page_number": "pageNumber", "status": "status", "revealed_subject": "revealedSubject",
    "revealed_at": "revealedAt", "started_at": "startedAt", "completed_at": "completedAt",
  ]
  private static let mediumFields = ["name": "name", "type": "type", "brand": "brand", "color_count": "colorCount", "notes": "notes"]
}

private extension ArchiveObject {
  func archiveRecord(prefix: String, mapping: [String: String]) -> ArchiveObject {
    let id = text("id")
    var row: ArchiveObject = ["ref": .string("\(prefix):\(id)"), "oldId": .string(id)]
    for (source, destination) in mapping {
      if let value = self[source], value != .null { row[destination] = value }
    }
    return row
  }

  func relationName(_ key: String) -> ArchiveValue? {
    self["expand"]?.object?[key]?.object?["name"]
  }
}
