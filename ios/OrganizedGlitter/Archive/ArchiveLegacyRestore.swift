import CryptoKit
import Foundation

struct ArchiveLegacySelection: Sendable {
  var diamonds = true
  var coloring = true
}

struct ArchiveRecovery {
  struct Receipt: Codable {
    let id: String
    let archiveCreated: Bool
    var confirmed: Bool
    var albumPaths: [String]?
  }

  private let directory: URL

  init(scope: LocalAccountScope, fingerprint: String) throws {
    var path = try Self.accountDirectory(scope).appending(path: fingerprint, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.complete])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try path.setResourceValues(values)
    directory = path
  }

  static func remove(scope: LocalAccountScope) throws {
    let url = try accountDirectory(scope)
    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
  }

  private static func accountDirectory(_ scope: LocalAccountScope) throws -> URL {
    try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true)
      .appending(path: "ArchiveRecovery", directoryHint: .isDirectory)
      .appending(path: hash(scope.storageKey), directoryHint: .isDirectory)
  }

  static func hash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).archiveHex
  }

  func read(_ ref: String) throws -> Receipt? {
    let file = path(ref)
    do { return try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: file)) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
  }

  func save(_ ref: String, _ receipt: Receipt) throws {
    try JSONEncoder().encode(receipt).write(to: path(ref), options: [.atomic, .completeFileProtection])
  }

  private func path(_ ref: String) -> URL { directory.appending(path: Self.hash(ref)) }
}

@MainActor
final class ArchiveLegacyRestore {
  private struct Parent {
    let archive: ArchiveObject
    let stored: ArchiveObject?
    var receipt: ArchiveRecovery.Receipt
  }

  private let transport: ArchiveTransport
  private let archive: LegacyArchive
  private let zip: ArchiveZIP
  private let selection: ArchiveLegacySelection
  private var report = ArchiveRestoreReport()
  private var mediumMap: [String: String] = [:]
  private var tagsByKind: [ListKind: [NamedRelationRecord]] = [:]
  private var nameCache: [String: [String: [ArchiveObject]]] = [:]

  init(transport: ArchiveTransport, archive: LegacyArchive, zip: ArchiveZIP, selection: ArchiveLegacySelection) {
    self.transport = transport
    self.archive = archive
    self.zip = zip
    self.selection = selection
  }

  func run(progress: (Int, Int) -> Void) async throws -> ArchiveRestoreReport {
    let zip = self.zip
    try await PreparedArchives.background {
      for (path, entry) in zip.entries where path != "manifest.json" {
        _ = try zip.digest(entry)
      }
    }
    if selection.coloring, archive.version >= 4 {
      let value: ArchiveObject
      do { value = try await transport.get(ArchiveTransport.EndPoint.capabilities) }
      catch APIError.notFound { throw ArchiveError.serverUpdate }
      guard value.list("restoreSchemaVersions").contains(.number(4)) else { throw ArchiveError.serverUpdate }
    }
    if selection.coloring, archive.books.contains(where: { book in
      book.objects("pages").contains { $0["swatchReference"] != nil }
    }) {
      try await transport.requireSeparateSwatches()
    }
    return try await transport.library.withArchiveRestore {
      report.warnings = archive.warningCount
      let recovery = try ArchiveRecovery(scope: transport.library.scope, fingerprint: archive.fingerprint)
      let total = (selection.diamonds ? archive.projects.count : 0)
        + (selection.coloring ? archive.books.count + archive.mediums.count : 0)
      var completed = 0
      progress(0, total)
      do {
        if selection.diamonds {
          let hasAlbums = archive.projects.contains { !archive.availableAlbumPaths(in: $0).isEmpty }
          let stored = try await transport.rows("projects", filter: transport.owner,
            fields: hasAlbums ? "id,title,source_url,user,album,revision" : "id,title,source_url,user")
          let plan = try parents(archive.projects, stored: stored, project: true, recovery: recovery)
          if plan.contains(where: { $0.stored == nil && !archive.availableAlbumPaths(in: $0.archive).isEmpty }) {
            // The capabilities endpoint lists multipart v3 and keys, but not the v5 album field.
            do {
              _ = try await transport.rows("projects",
                filter: "\(transport.owner) && id = '' && album != ''", fields: "id")
            } catch APIError.validation {
              throw ArchiveError.serverUpdate
            }
          }
          for parent in plan {
            try await perform("Diamond project", parent.archive) {
              try await self.restoreProject(parent, recovery: recovery)
            }
            completed += 1
            progress(completed, total)
          }
        }
        if selection.coloring {
          for medium in archive.mediums {
            try await perform("Coloring medium", medium) {
              try await self.restoreMedium(medium)
            }
            completed += 1
            progress(completed, total)
          }
          let stored = try await transport.rows("coloring_books", filter: transport.owner,
            expand: "publisher,illustrator",
            fields: "id,title,total_pages,user,expand.publisher.name,expand.illustrator.name")
          let plan = try parents(archive.books, stored: stored, project: false, recovery: recovery)
          for parent in plan {
            try await perform("Coloring book", parent.archive) {
              try await self.restoreBook(parent, recovery: recovery)
            }
            completed += 1
            progress(completed, total)
          }
        }
      } catch {
        report.stopped = true
        report.issue(ArchiveRestore.message(error))
      }
      return report
    }
  }

  private func perform(_ label: String, _ row: ArchiveObject, _ operation: () async throws -> Void) async throws {
    do {
      try transport.library.checkArchiveAccess(writing: true)
      try await operation()
    } catch {
      if ArchiveRestore.stops(error) { throw error }
      let location = row.text("title").isEmpty ? label : "\(label) “\(row.text("title"))”"
      report.issue("\(location): \(ArchiveRestore.message(error))")
    }
  }

  private func parents(
    _ rows: [ArchiveObject], stored: [ArchiveObject], project: Bool, recovery: ArchiveRecovery
  ) throws -> [Parent] {
    guard stored.allSatisfy({ $0.text("user") == transport.library.userID && ArchivePart.isID($0.text("id")) })
    else { throw ArchiveError.accountChanged }
    let storedByID = Dictionary(grouping: stored) { $0.text("id") }
    let byNaturalKey = Dictionary(grouping: stored) { parentKey($0, project: project, stored: true) }
    let plannedIDs = Set(rows.map { identity($0.text("ref")) })
    var claimed = Set<String>()
    var receipts: [String: ArchiveRecovery.Receipt] = [:]
    for row in rows {
      let ref = row.text("ref")
      if let receipt = try recovery.read(ref) {
        guard claimed.insert(receipt.id).inserted else { throw ArchiveError.conflict }
        receipts[ref] = receipt
      }
    }
    var result: [Parent] = []
    for row in rows {
      let ref = row.text("ref")
      let id = identity(ref)
      let key = parentKey(row, project: project, stored: false)
      if var receipt = receipts[ref] {
        let selected = storedByID[receipt.id]?.first
        if selected == nil && receipt.confirmed
          || selected.map({ parentKey($0, project: project, stored: true) != key }) == true {
          report.issue("“\(row.text("title"))” has a changed or missing restore target.")
          continue
        }
        if !project, selected != nil { receipt.confirmed = true }
        result.append(Parent(archive: row, stored: selected, receipt: receipt))
        continue
      }
      let own = storedByID[id]?.first
      let candidates = (byNaturalKey[key] ?? []).filter {
        !claimed.contains($0.text("id")) && !plannedIDs.contains($0.text("id"))
      }
      if own.map({ parentKey($0, project: project, stored: true) != key }) == true
        || (own == nil && candidates.count > 1) {
        report.issue("“\(row.text("title"))” has an ambiguous restore target.")
        continue
      }
      let match = own ?? candidates.first
      let receipt = ArchiveRecovery.Receipt(id: match?.text("id") ?? id,
        archiveCreated: own != nil || match == nil, confirmed: match != nil && (!project || own == nil))
      guard claimed.insert(receipt.id).inserted else {
        report.issue("“\(row.text("title"))” shares a restore target with another record.")
        continue
      }
      result.append(Parent(archive: row, stored: match, receipt: receipt))
    }
    return result
  }

  private func parentKey(_ row: ArchiveObject, project: Bool, stored: Bool) -> [String] {
    if project { return [normalized(row.text("title")), normalized(row.text(stored ? "source_url" : "sourceUrl"))] }
    let relationNames = ["publisher", "illustrator"].map { relation in
      stored ? row["expand"]?.object?[relation]?.object?.text("name") ?? "" : row.text(relation)
    }
    return ([row.text("title")] + relationNames).map(normalized)
  }

  private func identity(_ ref: String) -> String {
    String(ArchiveRecovery.hash("\(transport.library.userID)\0\(archive.fingerprint)\0\(ref)").prefix(15))
  }

  private func normalized(_ text: String) -> String {
    text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private func albumMatches(_ saved: ArchiveObject, paths: [String]) async throws -> Bool {
    let names = saved.strings("album")
    guard names.count == paths.count else { return false }
    if paths.isEmpty { return true }
    let library = transport.library
    var token = try await library.client.archiveFileToken(scope: library.scope)
    var renewal = Date.now.addingTimeInterval(ProtectedFileAccess.renewalDelay(for: token))
    let zip = self.zip
    for (name, path) in Swift.zip(names, paths) {
      try library.checkArchiveAccess(writing: true)
      if Date.now >= renewal {
        token = try await library.client.archiveFileToken(scope: library.scope)
        renewal = Date.now.addingTimeInterval(ProtectedFileAccess.renewalDelay(for: token))
      }
      let data = try await library.client.archivePhoto(
        scope: library.scope, collection: "projects", id: saved.text("id"), filename: name, token: token)
      let matches = try await PreparedArchives.background {
        try zip.data(path, maximum: 10_485_760) == data
      }
      guard matches else { return false }
    }
    try library.checkArchiveAccess(writing: true)
    return true
  }

  private func albumFiles(_ paths: [String], field: String) async throws -> [PocketBaseMultipartFile] {
    var files = [PocketBaseMultipartFile]()
    for path in paths {
      let parts = try await photo(path, field: field, maximum: 10_485_760)
      guard let part = parts.first, !part.data.isEmpty else { throw ArchiveError.missingPhoto }
      files.append(part)
    }
    return files
  }

  private func verifyAlbum(
    _ project: ArchiveObject, receipt: ArchiveRecovery.Receipt, paths: [String], recovering: Bool
  ) async throws -> Bool {
    guard project.text("id") == receipt.id, project.text("user") == transport.library.userID
    else { throw ArchiveError.accountChanged }
    // An earlier restore hook saved the cover but ignored album files. Only finish
    // our own pending create while the kit is untouched, even if another client races us.
    if receipt.archiveCreated, !receipt.confirmed, receipt.albumPaths == paths, !paths.isEmpty,
      project["album"] == .array([]), project["revision"]?.int == 0 {
      let files = try await albumFiles(paths, field: "album+")
      let saved = try await transport.mutate(ArchiveTransport.records("projects", receipt.id),
        method: "PATCH", multipart: PocketBaseMultipartForm(files: files), expectedRevision: 0)
      guard saved.text("id") == receipt.id, saved.text("user") == transport.library.userID,
        saved["revision"]?.int == 1, saved.strings("album").count == paths.count
      else { throw ArchiveError.invalidResponse }
      if recovering { report.photos += paths.count }
      return true
    }
    if recovering || project["revision"]?.int != 0 {
      return try await albumMatches(project, paths: paths)
    }
    return project.strings("album").count == paths.count
  }

  private func restoreProject(_ plan: Parent, recovery: ArchiveRecovery) async throws {
    let project = plan.archive
    let ref = project.text("ref")
    var receipt = plan.receipt
    let paths = archive.availableAlbumPaths(in: project)
    if let stored = plan.stored {
      if receipt.archiveCreated, !receipt.confirmed, !project.strings("albumPhotoPaths").isEmpty {
        let expected = receipt.albumPaths ?? paths
        guard !expected.contains(where: archive.missing.contains),
          try await verifyAlbum(stored, receipt: receipt, paths: expected, recovering: true)
        else {
          report.issue("The album for “\(project.text("title"))” could not be verified. Check the project before retrying.")
          return
        }
        receipt.albumPaths = expected
      }
      receipt.confirmed = true
    } else if !project.strings("albumPhotoPaths").isEmpty {
      // A repaired ZIP can supply more files without changing its manifest or fingerprint.
      receipt.albumPaths = paths
    }
    try recovery.save(ref, receipt)
    if plan.stored == nil {
      var files = try await photo(project.text("coverPhotoPath"), field: "image", maximum: 10_485_760)
      files += try await albumFiles(paths, field: "album")
      var row = project.subset("title status kitCategory drillShape width height totalDiamonds colorCount datePurchased dateReceived dateStarted dateCompleted generalNotes sourceUrl")
      row["id"] = .string(receipt.id)
      row["company"] = try await named("companies", name: project.text("company"), fields: [:]).map(ArchiveValue.string)
      row["artist"] = try await named("artists", name: project.text("artist"), fields: [:]).map(ArchiveValue.string)
      let restored = try await transport.mutate(ArchiveTransport.EndPoint.projects,
        multipart: ArchiveTransport.form(row, files: files))
      guard restored.text("id") == receipt.id, restored.text("status") == project.text("status")
      else { throw ArchiveError.invalidResponse }
      let photoCount = files.count
      // Release up to 210 MiB before an older hook can require a separate album upload.
      files.removeAll()
      if !paths.isEmpty {
        let saved = try await transport.get(ArchiveTransport.records("projects", receipt.id),
          query: [URLQueryItem(name: "fields", value: "id,user,album,revision")])
        guard try await verifyAlbum(saved, receipt: receipt, paths: paths, recovering: false)
        else { throw ArchiveError.conflict }
      }
      receipt.confirmed = true
      try recovery.save(ref, receipt)
      report.projects += 1
      report.photos += photoCount
    } else {
      report.matched += 1
      if !receipt.archiveCreated, !paths.isEmpty {
        report.issue("Kept the existing project “\(project.text("title"))” and skipped its backup album.")
      } else if !Set(paths).isSubset(of: receipt.albumPaths ?? []) {
        report.issue("Kept the album for “\(project.text("title"))” and skipped the extra photos in this backup.")
      }
    }

    if receipt.archiveCreated {
      try await tags(project.strings("tags"), parentID: receipt.id, coloring: false)
    }
    try await notes(project.objects("progressNotes"), parentID: receipt.id, coloring: false,
      location: "“\(project.text("title"))”")
  }

  private func restoreBook(_ plan: Parent, recovery: ArchiveRecovery) async throws {
    let book = plan.archive
    let ref = book.text("ref")
    var receipt = plan.receipt
    try recovery.save(ref, receipt)
    let id = receipt.id
    let currentPages: [ArchiveObject]
    if receipt.archiveCreated {
      let total = book["totalPages"]?.int ?? 0
      var pages: [ArchiveObject] = []
      if plan.stored != nil { report.matched += 1 }
      for first in stride(from: 1, through: total, by: 100) {
        let count = min(100, total - first + 1)
        var body: ArchiveObject = [
          "archiveFingerprint": .string(archive.fingerprint), "archiveBookRef": .string(ref),
          "title": book["title"] ?? .null, "totalPages": .number(Double(total)),
          "firstPage": .number(Double(first)), "pageCount": .number(Double(count)),
          "allowCreate": .bool(first == 1 && !receipt.confirmed),
        ]
        let files: [PocketBaseMultipartFile]
        if first == 1 && !receipt.confirmed {
          body.merge(book.subset("series theme isbn publicationYear edition language sourceUrl datePurchased dateReceived dateStarted dateCompleted bookFormat notes isMystery status completedPages completionPercentage lastActivityAt")) { first, _ in first }
          body["publisher"] = try await named("book_publishers", name: book.text("publisher"), fields: [:]).map(ArchiveValue.string)
          body["illustrator"] = try await named("book_illustrators", name: book.text("illustrator"), fields: [:]).map(ArchiveValue.string)
          files = try await photo(book.text("coverPhotoPath"), field: "cover_image")
        } else { files = [] }
        let response = try await transport.mutate(ArchiveTransport.EndPoint.books,
          multipart: ArchiveTransport.form(body, files: files))
        let batch = response.objects("pages")
        guard response.text("bookId") == id, response["created"]?.bool != nil, batch.count == count,
          Set(batch.compactMap { $0["pageNumber"]?.int }) == Set(first..<(first + count)),
          batch.allSatisfy({ $0.text("bookId") == id && ArchivePart.isID($0.text("id")) })
        else { throw ArchiveError.invalidResponse }
        receipt.confirmed = true
        try recovery.save(ref, receipt)
        if response["created"]?.bool == true {
          report.books += 1
          report.photos += files.count
        }
        pages.append(contentsOf: batch)
      }
      currentPages = pages
      try await tags(book.strings("tags"), parentID: id, coloring: true)
    } else {
      report.matched += 1
      currentPages = try await transport.rows("coloring_pages",
        filter: PocketBaseFilter.equals(.book, id), limit: 100_000).map(Self.pageDTO)
    }

    let indexed = Dictionary(grouping: currentPages) { $0["pageNumber"]?.int ?? 0 }
    for page in book.objects("pages") {
      let number = page["pageNumber"]?.int ?? 0
      guard let matches = indexed[number], matches.count == 1, let current = matches.first else {
        report.issue("“\(book.text("title"))”, page \(number): No matching page is available.")
        continue
      }
      try await restorePage(page, current: current, book: book.text("title"))
    }
    if receipt.archiveCreated {
      _ = try await transport.mutate(ArchiveTransport.EndPoint.bookMetrics, body: ["bookId": .string(id)])
    }
  }

  private static func pageDTO(_ row: ArchiveObject) -> ArchiveObject {
    var result = row.subset("id status photos")
    let keys = [
      "book": "bookId", "page_number": "pageNumber", "mediums": "mediumIds",
      "revealed_subject": "revealedSubject", "revealed_at": "revealedAt",
      "started_at": "startedAt", "completed_at": "completedAt", "created": "createdAt", "updated": "updatedAt",
    ]
    for (key, mapped) in keys { result[mapped] = row[key] }
    return result
  }

  private func restorePage(_ page: ArchiveObject, current: ArchiveObject, book: String) async throws {
    let id = current.text("id")
    let number = page["pageNumber"]?.int ?? 0
    guard ArchivePart.isID(id) else { throw ArchiveError.invalidResponse }
    let prefix = "“\(book)”, page \(number)"
    let mediums = page.strings("mediumRefs").compactMap { mediumMap[$0] }
    report.warnings += page.strings("mediumRefs").count - mediums.count
    if page.strings("mediumRefs").isEmpty && !page.strings("mediumIds").isEmpty { report.warnings += 1 }
    var intended = metadata(page)
    intended["mediumIds"] = .array(Set(mediums).sorted().map(ArchiveValue.string))
    let currentSnapshot = metadata(current)
    if currentSnapshot != intended {
      let untouched = current.text("createdAt") == current.text("updatedAt")
        && current.text("status") == "not_started" && current.strings("mediumIds").isEmpty
        && ["revealedSubject", "revealedAt", "startedAt", "completedAt"].allSatisfy { current.text($0).isEmpty }
      if untouched && !current.text("updatedAt").isEmpty && current.strings("photos").isEmpty {
        var baseline = currentSnapshot
        baseline["updatedAt"] = .string(current.text("updatedAt"))
        do {
          let outcome = try await transport.mutate(ArchiveTransport.EndPoint.pageMetadata,
            body: ["pageId": .string(id), "baseline": .object(baseline), "intended": .object(intended)])
          guard ["updated", "already_applied"].contains(outcome.text("outcome")) else {
            throw ArchiveError.invalidResponse
          }
        } catch {
          if ArchiveRestore.stops(error) { throw error }
          report.issue("\(prefix): \(ArchiveRestore.message(error))")
        }
      } else {
        report.issue("\(prefix): Existing page details differ. They were kept.")
      }
    }

    try await perform("\(prefix) photos", [:]) {
      try await self.gallery(page.strings("photoPaths"), current: current.strings("photos"), id: id)
    }
    for (key, swatch) in [("colorReference", false), ("swatchReference", true)] {
      guard let reference = page[key]?.object else { continue }
      try await perform("\(prefix) \(swatch ? "swatch photos" : "color reference")", [:]) {
        try await self.reference(reference, pageRef: page.text("ref"), id: id, swatch: swatch)
      }
    }
    if let keys = page["colorKeys"]?.array, !keys.isEmpty {
      try await perform("\(prefix) color keys", [:]) {
        let response = try await self.transport.mutate(ArchiveTransport.EndPoint.keys, body: [
          "pageId": .string(id), "pageRef": .string(page.text("ref")),
          "keys": .array(keys), "archiveFingerprint": .string(self.archive.fingerprint),
        ])
        switch response.text("outcome") {
        case "skipped": self.report.warnings += 1
        case "created", "already_applied": break
        default: throw ArchiveError.invalidResponse
        }
      }
    }
    try await perform("\(prefix) progress notes", [:]) {
      try await self.notes(page.objects("progressNotes"), parentID: id, coloring: true, location: prefix)
    }
  }

  private func metadata(_ row: ArchiveObject) -> ArchiveObject {
    [
      "status": .string(row.text("status")),
      "mediumIds": .array(Set(row.strings("mediumIds")).sorted().map(ArchiveValue.string)),
      "revealedSubject": .string(row.text("revealedSubject")),
      "revealedAt": .string(row.text("revealedAt")),
      "startedAt": .string(String(row.text("startedAt").prefix(10))),
      "completedAt": .string(String(row.text("completedAt").prefix(10))),
    ]
  }

  private func gallery(_ references: [String], current: [String], id: String) async throws {
    let paths = references.filter { zip.entries[$0] != nil }
    guard !paths.isEmpty else { return }
    let url = ArchiveTransport.records("coloring_pages", id)
    let marker = { (path: String) in "ogarchive_" + String(ArchiveRecovery.hash(self.archive.fingerprint + ":" + path).prefix(20)) }
    let originals = paths.map { archive.files[$0]?.text("originalFilename") ?? "" }
    let ownedPrefix = Swift.zip(current, paths).enumerated().allSatisfy { index, pair in
      pair.0 == originals[index] || pair.0.hasPrefix(marker(pair.1) + "_")
    }
    guard ownedPrefix else { throw ArchiveError.conflict }
    report.alreadyAppliedPhotos += min(current.count, paths.count)
    guard current.count < paths.count else { return }

    var expected = current
    for path in paths.dropFirst(current.count) {
      guard let file = try await photo(path, field: "photos+").first else {
        throw ArchiveError.missingPhoto
      }
      let suffix = URL(fileURLWithPath: file.fileName).pathExtension
      let named = PocketBaseMultipartFile(fieldName: file.fieldName,
        fileName: "\(marker(path)).\(suffix)", contentType: file.contentType, data: file.data)
      let latest = try await transport.get(url)
      guard latest.strings("photos") == expected else { throw ArchiveError.conflict }
      let saved = try await transport.mutate(url, method: "PATCH",
        multipart: PocketBaseMultipartForm(files: [named]))
      let photos = saved.strings("photos")
      guard photos.count == expected.count + 1, photos.starts(with: expected),
        photos.last?.hasPrefix(marker(path) + "_") == true
      else { throw ArchiveError.invalidResponse }
      expected = photos
      report.photos += 1
    }
  }

  private func reference(_ reference: ArchiveObject, pageRef: String, id: String, swatch: Bool) async throws {
    let paths = reference.strings("photoPaths")
    let route = "/api/coloring/pages/\(id)/color-reference"
    for index in 0..<max(1, paths.count) {
      let files = paths.isEmpty ? [] : try await photo(paths[index], field: "photos")
      if !paths.isEmpty && files.isEmpty { throw ArchiveError.missingPhoto }
      // Strip keys stay as they were so retrying an older restore resumes in place.
      var fields = [
        "action": "restore", "notes": reference.text("notes"),
        "restoreKey": "\(archive.fingerprint):\(pageRef)\(swatch ? ":swatch" : "")", "restoreOffset": String(index),
      ]
      if swatch { fields["kind"] = "swatch" }
      let form = PocketBaseMultipartForm(fields: fields, files: files)
      let response = try await transport.mutate(route, multipart: form)
      guard let added = response["addedPhotoCount"]?.int, (0...files.count).contains(added),
        let record = response["reference"]?.object, !record.text("id").isEmpty,
        (record.text("kind").nonEmpty ?? "strip") == (swatch ? "swatch" : "strip")
      else { throw ArchiveError.invalidResponse }
      report.photos += added
      report.alreadyAppliedPhotos += files.count - added
    }
  }

  private func restoreMedium(_ row: ArchiveObject) async throws {
    var body = row.subset("type brand notes")
    body["color_count"] = row["colorCount"]
    let id = try await named("coloring_mediums", name: row.text("name"), fields: body)
    guard let id else { throw ArchiveError.invalidManifest }
    mediumMap[row.text("ref")] = id
  }

  private func named(_ collection: String, name: String, fields: ArchiveObject) async throws -> String? {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return nil }
    if nameCache[collection] == nil {
      let rows = try await transport.rows(collection, filter: transport.owner, fields: "id,name,user")
      guard rows.allSatisfy({ $0.text("user") == transport.library.userID }) else {
        throw ArchiveError.accountChanged
      }
      nameCache[collection] = Dictionary(grouping: rows) { normalized($0.text("name")) }
    }
    let key = normalized(name)
    if let matches = nameCache[collection]?[key], !matches.isEmpty {
      guard matches.count == 1, let id = matches.first?.text("id"), ArchivePart.isID(id)
      else { throw ArchiveError.conflict }
      return id
    }
    let id = identity("taxonomy:\(collection):\(key)")
    var body = fields
    body["name"] = .string(title)
    body["user"] = .string(transport.library.userID)
    body["id"] = .string(id)
    let response = try await transport.mutate(ArchiveTransport.records(collection), body: body)
    let saved = response.text("id")
    guard ArchivePart.isID(saved), response.text("user") == transport.library.userID
    else { throw ArchiveError.invalidResponse }
    nameCache[collection]?[key] = [response]
    return saved
  }

  private func tags(_ names: [String], parentID: String, coloring: Bool) async throws {
    guard !names.isEmpty else { return }
    let join = coloring ? "coloring_book_tags" : "project_tags"
    let field = coloring ? "book" : "project"
    let kind: ListKind = coloring ? .coloringTag : .diamondTag
    let rows = try await transport.rows(join, filter: PocketBaseFilter.equals(coloring ? .book : .project, parentID),
      fields: "tag")
    var existing = Set(rows.map { $0.text("tag") })
    var known = tagsByKind[kind]
    defer { tagsByKind[kind] = known }
    for name in names {
      guard let tag = try await transport.library.tagIDForImport(name, kind: kind, known: &known),
        !existing.contains(tag) else { continue }
      let response = try await transport.mutate(ArchiveTransport.records(join), body: [
        field: .string(parentID), "tag": .string(tag),
        "id": .string(identity("join:\(parentID):\(tag)")),
      ])
      guard response.text("tag") == tag, response.text(field) == parentID else { throw ArchiveError.invalidResponse }
      existing.insert(tag)
    }
  }

  private func notes(
    _ notes: [ArchiveObject], parentID: String, coloring: Bool, location: String
  ) async throws {
    guard !notes.isEmpty else { return }
    let field = coloring ? "page" : "project"
    let collection = coloring ? "coloring_page_progress_notes" : "progress_notes"
    let current = try await transport.rows(collection,
      filter: PocketBaseFilter.equals(coloring ? .page : .project, parentID),
      fields: "id,content,date,image")
    let zip = self.zip
    var available = Dictionary(current.map { ($0.text("id"), $0) }, uniquingKeysWith: { first, _ in first })

    // Web can restore the same backup to a second kit after the first kit is renamed.
    func copyID(_ id: String) -> String {
      String(ArchiveRecovery.hash("\(id)\0\(parentID)").prefix(15))
    }
    func take(_ id: String) -> ArchiveObject? {
      if let saved = available.removeValue(forKey: id) { return saved }
      guard !coloring, !available.isEmpty else { return nil }
      return available.removeValue(forKey: copyID(id))
    }

    // Reserve exact IDs before any saved note can match a different entry by content.
    var pending: [(note: ArchiveObject, id: String?, key: NoteKey, keptCaption: Bool)] = []
    for note in notes {
      let ref = note.text("ref")
      let path = note.text("imagePath")
      let key = NoteKey(note, hasPhoto: zip.entries[path] != nil)
      let id = identity(ref)
      let saved = take(id)
      if path.isEmpty {
        if saved != nil { report.matched += 1 }
        else { pending.append((note, id, key, false)) }
        continue
      }

      // Either part of a previous recovery can survive an edit or deletion of the other.
      let captionID = identity("caption:\(ref)")
      let photoID = identity("photo:\(ref)")
      let caption = take(captionID)
      let photo = take(photoID)
      if !key.hasPhoto {
        if saved != nil || caption != nil || photo != nil { report.matched += 1 }
        else if !key.caption.isEmpty { pending.append((note, captionID, key, false)) }
        continue
      }
      if saved?.text("image").nonEmpty != nil || photo?.text("image").nonEmpty != nil {
        report.matched += 1
        continue
      }
      // Older restores may have used the full note ID for just the caption.
      let destination = saved == nil ? id : (photo == nil ? photoID : nil)
      pending.append((note, destination, key, saved != nil || caption != nil || photo != nil))
    }
    pending.removeAll { entry in
      let source = entry.note.text("oldId")
      guard let row = available[source] else { return false }
      let saved = NoteKey(row, hasPhoto: !row.text("image").isEmpty)
      // An export can omit the file while the original note still has its photo.
      let missingFile = !entry.key.hasPhoto && !entry.note.text("imagePath").isEmpty
      guard saved == entry.key || (missingFile && saved == NoteKey(entry.note, hasPhoto: true))
      else { return false }
      available.removeValue(forKey: source)
      report.matched += 1
      return true
    }
    let keys = Set(pending.map(\.key))
    var matches = try await noteMatches(available.values, collection: collection, keys: keys)
    for (note, id, key, keptCaption) in pending {
      let image = note.text("imagePath")
      if matches[key] != nil {
        var digest = ""
        if let entry = zip.entries[image] {
          digest = try await PreparedArchives.background { try zip.digest(entry) }
        }
        if let count = matches[key]?[digest], count > 0 {
          matches[key]?[digest] = count - 1
          report.matched += 1
          continue
        }
      }
      guard let id else {
        report.issue("\(location): Kept both saved notes from \(key.day). Use Edit note to add the progress photo from the ZIP.")
        continue
      }
      let files = try await photo(image, field: "image")
      func save(_ noteID: String) async throws {
        var row = note.subset("content date")
        row["id"] = .string(noteID)
        row[field] = .string(parentID)
        if coloring { row["user"] = .string(transport.library.userID) }
        let response = try await transport.mutate(ArchiveTransport.records(collection),
          multipart: ArchiveTransport.form(row, files: files))
        guard response.text("id") == noteID, response.text(field) == parentID
        else { throw ArchiveError.invalidResponse }
      }
      do {
        try await save(id)
      } catch let error as APIError {
        guard case .validation = error, !coloring else { throw error }
        let owner = PocketBaseFilter.equals(.projectUser, transport.library.userID)
        let existing = try await transport.rows(collection,
          filter: "\(PocketBaseFilter.equals(.id, id)) && \(owner)", fields: "id,project", limit: 1)
        guard let other = existing.first, other.text("id") == id,
          ArchivePart.isID(other.text("project")), other.text("project") != parentID
        else { throw error }
        try await save(copyID(id))
      }
      if key.hasPhoto && keptCaption {
        report.issue("\(location): Restored the progress photo from \(key.day) in a separate note and kept the earlier caption.")
      }
      report.notes += 1
      report.photos += files.count
    }
  }

  private struct NoteKey: Hashable {
    let day: String
    let caption: String
    let hasPhoto: Bool

    init(_ row: ArchiveObject, hasPhoto: Bool) {
      day = String(row.text("date").prefix(10))
      caption = row.text("content").trimmingCharacters(in: .whitespacesAndNewlines)
      self.hasPhoto = hasPhoto
    }
  }

  private func noteMatches(
    _ rows: some Sequence<ArchiveObject>, collection: String, keys: Set<NoteKey>
  ) async throws -> [NoteKey: [String: Int]] {
    let library = transport.library
    var token = ""
    var renewal = Date.distantPast
    var matches: [NoteKey: [String: Int]] = [:]
    for row in rows {
      let image = row.text("image")
      let key = NoteKey(row, hasPhoto: !image.isEmpty)
      guard keys.contains(key) else { continue }
      var digest = ""
      if key.hasPhoto {
        try library.checkArchiveAccess(writing: true)
        if Date.now >= renewal {
          token = try await library.client.archiveFileToken(scope: library.scope)
          renewal = Date.now.addingTimeInterval(ProtectedFileAccess.renewalDelay(for: token))
        }
        let data = try await library.client.archivePhoto(
          scope: library.scope, collection: collection, id: row.text("id"), filename: image, token: token)
        digest = try await PreparedArchives.background { SHA256.hash(data: data).archiveHex }
      }
      matches[key, default: [:]][digest, default: 0] += 1
    }
    return matches
  }

  private func photo(
    _ path: String, field: String, maximum: Int = ArchiveLimits.entry
  ) async throws -> [PocketBaseMultipartFile] {
    let zip = self.zip
    guard !path.isEmpty, zip.entries[path] != nil else { return [] }
    let declaration = archive.files[path]
    return [try await PreparedArchives.background {
      try zip.upload(path, field: field, originalFilename: declaration?["originalFilename"]?.string,
        type: declaration?["contentType"]?.string, maximum: maximum)
    }]
  }
}
