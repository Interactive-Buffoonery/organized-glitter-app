import Foundation

struct ArchivePart: Sendable {
  struct Asset: Sendable {
    let id: String
    let path: String
    let role: ArchiveRole
    let length: Int
    let digest: String
    let filename: String?
    let contentType: String?

    init(_ row: ArchiveObject) throws {
      guard Set(row.keys).isSubset(of: ["assetId", "path", "role", "field", "byteLength", "digest", "originalFilename", "contentType"]),
        let role = ArchiveRole(rawValue: row.text("role")), role.field == row.text("field"),
        let length = row["byteLength"]?.int, (0...ArchiveLimits.entry).contains(length),
        ArchivePart.isID(row.text("assetId")), ArchivePart.isDigest(row.text("digest")),
        row["originalFilename"] == nil || row["originalFilename"]?.string != nil,
        row["contentType"] == nil || row["contentType"]?.string != nil
      else { throw ArchiveError.invalidManifest }
      self.role = role
      self.length = length
      id = row.text("assetId")
      path = row.text("path")
      digest = row.text("digest")
      filename = row["originalFilename"]?.string
      contentType = row["contentType"]?.string
      let components = path.split(separator: "/")
      guard ArchiveLimits.safePath(path), components.count == 3, components[0] == "assets",
        components[1] == id else { throw ArchiveError.invalidManifest }
    }
  }

  struct Item: Sendable {
    let row: ArchiveObject
    let id: String
    let kind: ArchiveMetadata
    let metadata: ArchiveObject
    let parent: ArchiveObject?
    let asset: Asset?

    init(_ row: ArchiveObject) throws {
      guard Set(row.keys).isSubset(of: ["itemId", "kind", "digest", "metadata", "parent", "assets"]),
        ArchivePart.isID(row.text("itemId")), ArchivePart.isDigest(row.text("digest")),
        let kind = ArchiveMetadata(rawValue: row.text("kind")), let metadata = row["metadata"]?.object,
        let assets = row["assets"]?.array, assets.count <= 1
      else { throw ArchiveError.invalidManifest }
      try kind.validate(metadata, strict: true)
      let parent = try ArchivePart.parent(in: row, expected: kind.parentKind)
      let asset: Asset?
      if let value = assets.first {
        guard let object = value.object else { throw ArchiveError.invalidManifest }
        asset = try Asset(object)
      } else {
        asset = nil
      }
      let allowedRoles: Set<ArchiveRole>
      switch kind {
      case .asset: allowedRoles = [.pagePhoto, .swatch]
      case .project: allowedRoles = [.projectCover]
      case .book: allowedRoles = [.bookCover]
      case .projectNote: allowedRoles = [.projectNote]
      case .pageNote: allowedRoles = [.pageNote]
      default: allowedRoles = []
      }
      if let asset {
        guard allowedRoles.contains(asset.role) else { throw ArchiveError.invalidManifest }
      }
      if kind == .asset {
        guard let asset, asset.role == .swatch
          ? ArchivePart.isID(metadata.text("ownerItemId")) : metadata["ownerItemId"] == nil
        else { throw ArchiveError.invalidManifest }
      }
      guard row.without("digest").digest == row.text("digest")
      else { throw ArchiveError.invalidManifest }
      self.row = row
      id = row.text("itemId")
      self.kind = kind
      self.metadata = metadata
      self.parent = parent
      self.asset = asset
    }

    var pageMetadata: ArchiveObject? {
      kind == .page ? metadata : parent?.text("kind") == ArchiveMetadata.page.rawValue
        ? parent?["metadata"]?.object : nil
    }
  }

  let backupID: String
  let number: Int
  let count: Int
  let digest: String
  let exportedAt: String
  let items: [Item]
  let warningCount: Int

  init(_ manifest: ArchiveObject, zip: ArchiveZIP) throws {
    guard Set(manifest.keys).isSubset(of: ["schemaVersion", "source", "backupId", "exportedAt", "appVersion", "partNumber", "partCount", "partId", "inventoryDigest", "items", "warnings"]),
      let number = manifest["partNumber"]?.int, let count = manifest["partCount"]?.int,
      (1...10_000).contains(count), (1...count).contains(number),
      let rows = manifest["items"]?.array, rows.count <= 10_000,
      let warnings = manifest["warnings"]?.array, warnings.count <= 10_000,
      ArchivePart.isDigest(manifest.text("inventoryDigest")),
      let uuid = UUID(uuidString: manifest.text("backupId")),
      uuid.uuidString.lowercased() == manifest.text("backupId"),
      manifest.text("partId") == "\(manifest.text("backupId")):\(number)",
      manifest["appVersion"] == nil || manifest["appVersion"]?.string != nil,
      !manifest.text("exportedAt").isEmpty
    else { throw ArchiveError.invalidManifest }
    var items: [Item] = []
    var indexed: [String: Item] = [:]
    var assets = Set<String>()
    var paths: Set<String> = ["manifest.json"]
    var descriptors: [String: ArchiveObject] = [:]
    func track(_ parent: ArchiveObject) throws {
      let id = parent.text("itemId")
      if let known = descriptors[id], known != parent { throw ArchiveError.invalidManifest }
      descriptors[id] = parent
      if let ancestor = parent["parent"]?.object { try track(ancestor) }
    }
    for value in rows {
      try Task.checkCancellation()
      guard let row = value.object else { throw ArchiveError.invalidManifest }
      let item = try Item(row)
      guard indexed[item.id] == nil else { throw ArchiveError.invalidManifest }
      if let parent = item.parent { try track(parent) }
      if let page = item.pageMetadata {
        guard page.strings("mediumItemIds").allSatisfy({ indexed[$0]?.kind == .medium })
        else { throw ArchiveError.invalidManifest }
      }
      if let asset = item.asset {
        guard assets.insert(asset.id).inserted, paths.insert(asset.path).inserted,
          zip.entries[asset.path]?.size == asset.length
        else { throw ArchiveError.invalidManifest }
        if asset.role == .swatch {
          let owner = indexed[item.metadata.text("ownerItemId")]
          guard owner?.kind == .reference, owner?.parent == item.parent
          else { throw ArchiveError.invalidManifest }
        }
      }
      indexed[item.id] = item
      items.append(item)
    }
    for item in items where descriptors[item.id] != nil {
      var parent = item.row.without("assets").without("digest")
      var envelope = parent
      envelope["assets"] = .array([])
      parent["digest"] = .string(envelope.digest)
      guard parent == descriptors[item.id] else { throw ArchiveError.invalidManifest }
    }
    for warning in warnings {
      guard let fields = warning.object,
        Set(fields.keys).isSubset(of: ["code", "message", "path", "recordRef"]),
        fields["code"]?.string != nil, fields["message"]?.string != nil,
        fields.values.allSatisfy({ $0.string != nil })
      else { throw ArchiveError.invalidManifest }
    }
    guard Set(zip.entries.keys) == paths,
      manifest.without("inventoryDigest").digest == manifest.text("inventoryDigest")
    else { throw ArchiveError.invalidManifest }
    self.items = items
    backupID = manifest.text("backupId")
    self.number = number
    self.count = count
    digest = manifest.text("inventoryDigest")
    exportedAt = manifest.text("exportedAt")
    warningCount = warnings.count
  }

  private static func parent(in row: ArchiveObject, expected: ArchiveMetadata?) throws -> ArchiveObject? {
    guard let expected else {
      guard row["parent"] == nil else { throw ArchiveError.invalidManifest }
      return nil
    }
    guard let parent = row["parent"]?.object,
      Set(parent.keys).isSubset(of: ["kind", "itemId", "digest", "metadata", "parent"]),
      parent.text("kind") == expected.rawValue, isID(parent.text("itemId")),
      row.text("itemId") != parent.text("itemId"), let metadata = parent["metadata"]?.object
    else { throw ArchiveError.invalidManifest }
    try expected.validate(metadata, strict: true)
    _ = try self.parent(in: parent, expected: expected.parentKind)
    var envelope = parent.without("digest")
    envelope["assets"] = .array([])
    guard parent.text("digest") == envelope.digest else { throw ArchiveError.invalidManifest }
    return parent
  }

  static func isID(_ text: String) -> Bool {
    let ascii = text.utf8
    func alphanumeric(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (97...122).contains(byte) }
    return ascii.count <= 255 && ascii.first.map(alphanumeric) == true
      && ascii.dropFirst().allSatisfy { alphanumeric($0) || [45, 46, 58, 95].contains($0) }
  }

  static func isDigest(_ text: String) -> Bool {
    text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  func request(_ item: Item) -> ArchiveObject {
    ["backupId": .string(backupID), "partNumber": .number(Double(number)),
      "partCount": .number(Double(count)), "inventoryDigest": .string(digest), "item": .object(item.row)]
  }
}

struct ArchiveCapabilities: Sendable {
  let versions: [Int]
  let maxPart: Int
  let maxAssets: [String: ArchiveValue]
  let maxRequest: Int
  let maxString: Int
  let maxList: Int
  let maxListEntry: Int
  let maxNumber: Int
  let maxPosition: Int

  init(_ response: ArchiveObject) throws {
    versions = response.list("restoreSchemaVersions").compactMap(\.int)
    guard response["multipartRestore"]?.bool == true, versions.contains(3),
      response["receiptVersion"]?.int == 1, let maxAssets = response["maxAssetBytesByRole"]?.object,
      ArchiveRole.allCases.allSatisfy({ $0 == .projectAlbum || (maxAssets[$0.rawValue]?.int ?? 0) > 0 }),
      let maxPart = response["maxPartBytes"]?.int, maxPart > 0,
      let maxRequest = response["maxRestoreRequestChars"]?.int, maxRequest > 0,
      let maxString = response["maxMetadataStringChars"]?.int, maxString > 0,
      let maxList = response["maxMetadataListEntries"]?.int, maxList > 0,
      let maxListEntry = response["maxMetadataListEntryChars"]?.int, maxListEntry > 0,
      let maxNumber = response["maxMetadataNumber"]?.int, maxNumber > 0,
      let maxPosition = response["maxAssetPosition"]?.int, maxPosition > 0
    else { throw ArchiveError.serverUpdate }
    self.maxPart = maxPart
    self.maxAssets = maxAssets
    self.maxRequest = maxRequest
    self.maxString = maxString
    self.maxList = maxList
    self.maxListEntry = maxListEntry
    self.maxNumber = maxNumber
    self.maxPosition = maxPosition
  }

  func validate(part: ArchivePart, zip: ArchiveZIP) throws {
    guard zip.size <= maxPart else { throw ArchiveError.limit }
    for item in part.items {
      try Task.checkCancellation()
      try validateMetadata(item.metadata)
      var parent = item.parent
      while let descriptor = parent {
        try validateMetadata(descriptor["metadata"]?.object ?? [:])
        parent = descriptor["parent"]?.object
      }
      guard part.request(item).canonical.utf16.count <= maxRequest,
        item.kind != .asset || (item.metadata["position"]?.int ?? Int.max) <= maxPosition
      else { throw ArchiveError.limit }
      if let asset = item.asset, let entry = zip.entries[asset.path] {
        let maximum = maxAssets[asset.role.rawValue]?.int ?? 0
        guard try zip.digest(entry, maximum: maximum) == asset.digest
        else { throw ArchiveError.invalidManifest }
      }
    }
  }

  private func validateMetadata(_ metadata: ArchiveObject) throws {
    guard metadata.values.allSatisfy({ value in
      if let string = value.string { return string.utf16.count <= maxString }
      if let number = value.number { return abs(number) <= Double(maxNumber) }
      if let list = value.array {
        return list.count <= maxList && list.allSatisfy { ($0.string?.utf16.count ?? Int.max) <= maxListEntry }
      }
      return value.bool != nil
    }) else { throw ArchiveError.limit }
  }
}
