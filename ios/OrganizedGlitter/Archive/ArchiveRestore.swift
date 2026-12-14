import Foundation

@MainActor
struct ArchiveRestore {
  let transport: ArchiveTransport

  func parts(
    _ files: [PreparedArchives.File], progress: (Int, Int) -> Void
  ) async throws -> ArchiveRestoreReport {
    let response: ArchiveObject
    do { response = try await transport.get(ArchiveTransport.EndPoint.capabilities) }
    catch APIError.notFound { throw ArchiveError.serverUpdate }
    let capabilities = try ArchiveCapabilities(response)
    try await PreparedArchives.background {
      for file in files {
        guard let part = file.part else { throw ArchiveError.invalidManifest }
        try capabilities.validate(part: part, zip: file.zip)
      }
    }
    if files.contains(where: { file in
      file.part?.items.contains { $0.kind == .reference && $0.metadata.text("kind") == "swatch" } == true
    }) {
      try await transport.requireSeparateSwatches()
    }
    return try await transport.library.withArchiveRestore {
      var report = ArchiveRestoreReport()
      report.warnings = files.reduce(0) { $0 + ($1.part?.warningCount ?? 0) }
      let total = files.reduce(0) { $0 + ($1.part?.items.count ?? 0) }
      var processed = Set<String>()
      var completed = 0
      progress(0, total)
      for file in files {
        guard let part = file.part else { throw ArchiveError.invalidManifest }
        for item in part.items {
          defer {
            completed += 1
            progress(completed, total)
          }
          if processed.contains(item.id) { continue }
          do {
            let result = try await send(item, part: part, zip: file.zip, capabilities: capabilities)
            if result.text("outcome") == "created" { report.created += 1 }
            else { report.matched += 1 }
            report.prepared += result["scaffoldedParentCount"]?.int ?? 0
            if let asset = result.objects("assetOutcomes").first {
              if asset.text("outcome") == "created" { report.photos += 1 }
              else { report.alreadyAppliedPhotos += 1 }
            }
            processed.insert(item.id)
          } catch {
            if Self.stops(error) {
              report.stopped = true
              report.issue(Self.message(error))
              return report
            }
            report.issue("Part \(part.number), \(item.kind.rawValue): \(Self.message(error))")
          }
        }
      }
      return report
    }
  }

  private func send(
    _ item: ArchivePart.Item, part: ArchivePart, zip: ArchiveZIP, capabilities: ArchiveCapabilities
  ) async throws -> ArchiveObject {
    let files: [PocketBaseMultipartFile]
    if let asset = item.asset {
      files = [try await PreparedArchives.background {
        try zip.upload(asset.path, field: "asset:\(asset.id)", originalFilename: asset.filename,
          type: asset.contentType, maximum: capabilities.maxAssets[asset.role.rawValue]?.int ?? 0)
      }]
    } else {
      files = []
    }
    let result = try await transport.mutate(ArchiveTransport.EndPoint.item,
      multipart: PocketBaseMultipartForm(fields: ["request": part.request(item).canonical], files: files))
    let outcomes = result.objects("assetOutcomes")
    let outcome = result.text("outcome")
    guard result.text("itemId") == item.id, !result.text("targetRecordId").isEmpty,
      ["created", "already_applied"].contains(outcome),
      let prepared = result["scaffoldedParentCount"]?.int, (0...2).contains(prepared),
      result["assetOutcomes"]?.array?.count == outcomes.count,
      outcomes.count == files.count,
      (item.asset == nil || outcomes.first?.text("assetId") == item.asset?.id),
      outcomes.allSatisfy({ ["created", "already_applied"].contains($0.text("outcome")) })
    else { throw ArchiveError.invalidResponse }
    return result
  }

  static func stops(_ error: Error) -> Bool {
    if Task.isCancelled || error is CancellationError { return true }
    if let error = error as? ArchiveError {
      switch error {
      case .accountChanged, .invalidResponse, .serverUpdate: return true
      default: return false
      }
    }
    guard let api = error as? APIError else { return false }
    return api.leavesWriteUncertain || api == .unauthenticated || api == .emailUnverified || api == .forbidden
  }

  static func message(_ error: Error) -> String {
    if let local = error as? ArchiveError { return local.errorDescription ?? "Restore failed." }
    if error is CancellationError || error as? APIError == .cancelled { return "Transfer cancelled." }
    switch error as? APIError {
    case .conflict: return "The server reported a conflict. Existing data was preserved."
    case .emailUnverified: return "Verify your email to restore an archive."
    case .validation: return "The server rejected this record."
    case .tryLater: return "The server is busy. Retry the same archive."
    default:
      return error.userMessage(permission: "The account cannot access this data.",
        fallback: "Could not complete the transfer. Try again.")
    }
  }
}
