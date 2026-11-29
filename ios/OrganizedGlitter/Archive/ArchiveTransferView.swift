import SwiftUI
import UniformTypeIdentifiers

struct ArchiveTransferView: View {
  enum Mode {
    case restore, export, both
  }

  let library: LibrarySession
  var mode: Mode = .both

  @State private var choosing = false
  @State private var confirming = false
  @State private var task: Task<Void, Never>?
  @State private var archives: PreparedArchives?
  @State private var export: ArchiveExportResult?
  @State private var selected = Set<Int>()
  @State private var legacySelection = ArchiveLegacySelection()
  @State private var progress: (completed: Int, total: Int)?
  @State private var activity = ""
  @State private var error: String?
  @State private var report: ArchiveRestoreReport?
  @State private var restoredParts: [Int] = []
  @State private var restoredPartCount = 0

  var body: some View {
    Form {
      if mode == .both || mode == .export { exportSection }
      if mode == .both || mode == .restore { restoreSection }
      if let activity = task == nil ? nil : activity {
        Section {
          if let progress, progress.total > 0 {
            ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
              Text(activity)
            }
          } else {
            ProgressView(activity)
          }
          Button("Cancel", role: .cancel) { task?.cancel() }
        }
      }
      if let error { Section { Text(error).foregroundStyle(.red) } }
      if let report { resultSection(report) }
    }
    .navigationTitle(title)
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.zip], allowsMultipleSelection: true) { result in
      switch result {
      case .success(let urls): prepare(urls)
      case .failure: error = "Could not open the selected ZIP files."
      }
    }
    .confirmationDialog("Restore to this account?", isPresented: $confirming, titleVisibility: .visible) {
      Button("Restore Archive") { restore() }
    } message: {
      Text("This will add archive records and restore missing details where possible. Keep your ZIP until the restore is complete.")
    }
    .onChange(of: library.isActive) { _, active in
      if !active { reset() }
    }
    .onDisappear { reset() }
  }

  private var title: String {
    switch mode {
    case .both: "Archive"
    case .export: "Export Full Archive"
    case .restore: "Restore Archive"
    }
  }

  private var exportSection: some View {
    Section {
      Button("Create Backup ZIP", systemImage: "archivebox") { exportArchive() }
        .disabled(task != nil || !library.isActive)
      if let export {
        ShareLink(item: export.url) { Label("Save or Share ZIP", systemImage: "square.and.arrow.up") }
        if export.warningCount > 0 {
          Text("\(export.warningCount) photos could not be downloaded. The ZIP lists them in its manifest.")
            .foregroundStyle(.secondary)
        }
      }
    } footer: {
      Text("Includes projects, coloring books and pages, notes, and photos saved to your account.")
    }
  }

  private var restoreSection: some View {
    Section {
      Button("Choose Archive ZIP Files", systemImage: "folder") { choosing = true }
        .disabled(task != nil || !library.isActive)
      if let archives {
        if let legacy = archives.legacy {
          Text(archives.files.first?.name ?? "Archive ZIP")
            .font(.headline)
          Toggle("Diamond projects (\(legacy.projects.count))", isOn: $legacySelection.diamonds)
            .disabled(legacy.projects.isEmpty || task != nil)
          Toggle("Coloring library (\(legacy.books.count) books)", isOn: $legacySelection.coloring)
            .disabled((legacy.books.isEmpty && legacy.mediums.isEmpty) || task != nil)
          if legacy.warningCount > 0 {
            Text("\(legacy.warningCount) archive warnings")
              .foregroundStyle(.secondary)
          }
        } else {
          ForEach(archives.files) { file in
            if let part = file.part {
              Toggle(isOn: partSelected(file.id)) {
                VStack(alignment: .leading) {
                  Text("Part \(part.number) of \(part.count)")
                  Text(file.name).font(.subheadline).foregroundStyle(.secondary)
                  Text("\(part.items.count) items").font(.caption).foregroundStyle(.secondary)
                }
              }
              .disabled(task != nil)
            }
          }
          if let count = archives.files.first?.part?.count, selected.count < count {
            Text("This selection restores \(selected.count) of \(count) backup parts.")
              .foregroundStyle(.secondary)
          }
        }
        Button("Review and Restore", systemImage: "arrow.down.document") { confirming = true }
          .disabled(!canRestore || task != nil || !library.isActive)
      }
    } footer: {
      Text("Choose one archive ZIP or one or more parts from the same backup.")
    }
  }

  private func resultSection(_ result: ArchiveRestoreReport) -> some View {
    Section(result.stopped ? "Restore stopped" : result.issueCount > 0 ? "Restore finished with issues" : "Restore finished") {
      if restoredPartCount > 0 {
        let selected = Set(restoredParts)
        Text("Selected \(selected.count) of \(restoredPartCount) backup parts")
        if restoredParts.count < restoredPartCount {
          let missing = (1...restoredPartCount).filter { !selected.contains($0) }
          let listed = missing.prefix(20).map(String.init).joined(separator: ", ")
          Text("Missing parts \(listed)\(missing.count > 20 ? " and \(missing.count - 20) more" : "")")
        }
        Text("\(result.created) new items, \(result.prepared) prepared parents, \(result.matched) already applied")
      } else {
        Text("\(result.projects) new projects, \(result.books) new books, \(result.notes) new progress notes")
        Text("\(result.matched) existing records kept")
      }
      Text("\(result.photos) photos restored, \(result.alreadyAppliedPhotos) already present")
      if result.warnings > 0 { Text("\(result.warnings) warnings") }
      ForEach(Array(result.issues.enumerated()), id: \.offset) { _, issue in Text(issue) }
      if result.issueCount > result.issues.count {
        Text("\(result.issueCount - result.issues.count) more issues")
      }
      if result.stopped { Text("Retry the same archive files to continue from confirmed changes.") }
    }
  }

  private var canRestore: Bool {
    guard let archives else { return false }
    if archives.legacy != nil { return legacySelection.diamonds || legacySelection.coloring }
    return !selected.isEmpty
  }

  private func partSelected(_ id: Int) -> Binding<Bool> {
    Binding(get: { selected.contains(id) }, set: { checked in
      if checked { selected.insert(id) } else { selected.remove(id) }
    })
  }

  private func prepare(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    archives = nil
    report = nil
    begin("Reading archive") {
      let opened = try await PreparedArchives.prepare(urls: urls)
      try library.checkArchiveAccess(writing: false)
      archives = opened
      selected = Set(opened.files.map(\.id))
      legacySelection = .init(diamonds: !(opened.legacy?.projects.isEmpty ?? true),
        coloring: opened.legacy.map { !$0.books.isEmpty || !$0.mediums.isEmpty } ?? false)
    }
  }

  private func exportArchive() {
    export = nil
    begin("Preparing your archive") {
      let transfer = ArchiveExport(transport: ArchiveTransport(library: library))
      export = try await transfer.create { completed, total in
        activity = "Downloading photos"
        progress = (completed, total)
      }
    }
  }

  private func restore() {
    guard let archives, canRestore else { return }
    let chosen = archives.files.filter { selected.contains($0.id) }
    let selection = legacySelection
    report = nil
    restoredParts = chosen.compactMap { $0.part?.number }
    restoredPartCount = chosen.first?.part?.count ?? 0
    begin("Checking archive") {
      let transport = ArchiveTransport(library: library)
      let update: (Int, Int) -> Void = { completed, total in
        activity = "Restoring archive"
        progress = (completed, total)
      }
      let outcome: ArchiveRestoreReport
      if let legacy = archives.legacy, let file = archives.files.first {
        outcome = try await ArchiveLegacyRestore(
          transport: transport, archive: legacy, zip: file.zip, selection: selection
        ).run(progress: update)
      } else {
        outcome = try await ArchiveRestore(transport: transport).parts(chosen, progress: update)
      }
      if library.isActive { report = outcome }
    }
  }

  private func begin(_ title: String, operation: @escaping @MainActor () async throws -> Void) {
    guard task == nil else { return }
    error = nil
    progress = nil
    activity = title
    task = Task {
      defer { task = nil }
      do { try await operation() }
      catch {
        if library.isActive { self.error = ArchiveRestore.message(error) }
      }
    }
  }

  private func reset() {
    task?.cancel()
    archives = nil
    export = nil
    report = nil
    error = nil
  }
}
