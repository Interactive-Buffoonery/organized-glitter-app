import SwiftUI
import UniformTypeIdentifiers

struct AccountDataView: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme

  let library: LibrarySession
  let timezone: String?

  @State private var importSource: ProjectCSVSource?
  @State private var isPicking = false
  @State private var preview: ProjectCSVImport?
  @State private var result: ProjectCSVImportResult?
  @State private var errorMessage: String?
  @State private var operation: Task<Void, Never>?
  @State private var activity: String?
  @State private var checkedProjects = 0
  @State private var document: CSVDocument?
  @State private var filename = ""
  @State private var isExporting = false

  var body: some View {
    List {
      if !connectionAvailable {
        Section { NeedsConnectionHint() }
          .listRowBackground(theme.card)
      }

      Section {
        if let template = Bundle.main.url(forResource: "diamond_painting_template", withExtension: "csv") {
          ShareLink(item: template) {
            Label("Save CSV template", systemImage: "doc")
          }
          .accessibilityIdentifier("account.data.csvTemplate")
        }
        Button {
          choose(.organizedGlitter)
        } label: {
          Label("Organized Glitter CSV", systemImage: "square.and.arrow.down")
        }
        .accessibilityIdentifier("account.data.importOrganizedCSV")
        .disabled(actionsDisabled)

        Button {
          choose(.diamondArtClub)
        } label: {
          Label("Diamond Art Club CSV", systemImage: "square.and.arrow.down")
        }
        .accessibilityIdentifier("account.data.importDacCSV")
        .disabled(actionsDisabled)
      } header: {
        Text("Import diamond projects")
      } footer: {
        Text("Choose a project spreadsheet or a Diamond Art Club order export.")
      }
      .listRowBackground(theme.card)

      if let preview { reviewSection(preview) }

      if let result { resultSection(result) }

      Section {
        NavigationLink {
          BulkPhotoImportView(library: library)
        } label: {
          Label("Import photos", systemImage: "photo.on.rectangle.angled")
        }
        .accessibilityIdentifier("account.data.importPhotos")
        NavigationLink {
          ArchiveTransferView(library: library)
        } label: {
          Label("Backup and restore", systemImage: "archivebox")
        }
        .accessibilityIdentifier("account.data.archives")
      }
      .disabled(actionsDisabled)
      .listRowBackground(theme.card)

      Section {
        ForEach(LibraryCSVExport.allCases) { target in
          Button {
            export(target)
          } label: {
            Label(target.label, systemImage: "square.and.arrow.up")
          }
          .accessibilityIdentifier("account.data.export.\(target.rawValue)")
        }
      } header: {
        Text("Export CSV")
      } footer: {
        Text("Spreadsheets contain metadata only. Coloring page exports include photo and progress note counts.")
      }
      .disabled(actionsDisabled)
      .listRowBackground(theme.card)

      if let activity {
        Section {
          if checkedProjects > 0, let preview {
            ProgressView(value: Double(checkedProjects), total: Double(preview.projects.count)) {
              Text(activity)
            }
          } else {
            ProgressView(activity)
          }
        }
        .listRowBackground(theme.card)
      }

      if let errorMessage {
        Section {
          Label(errorMessage, systemImage: "exclamationmark.circle")
            .foregroundStyle(theme.destructive)
            .accessibilityIdentifier("account.data.error")
        }
        .listRowBackground(theme.card)
      }
    }
    .themedScrollBackground()
    .navigationTitle("Account Data")
    .accessibilityIdentifier("account.data.list")
    .fileImporter(isPresented: $isPicking, allowedContentTypes: [.commaSeparatedText]) { response in
      readImport(response)
    }
    .fileExporter(
      isPresented: $isExporting, document: document,
      contentTypes: [.commaSeparatedText], defaultFilename: filename
    ) { response in
      document = nil
      if case .failure = response { errorMessage = "The CSV couldn’t be saved. Try again." }
    } onCancellation: {
      document = nil
    }
    .onDisappear {
      operation?.cancel()
      if !library.isActive {
        preview = nil
        result = nil
        document = nil
      }
    }
  }

  private var actionsDisabled: Bool { !connectionAvailable || operation != nil || !library.isActive }

  private func reviewSection(_ preview: ProjectCSVImport) -> some View {
    Section {
      Text("\(preview.projects.count) projects found")
      ForEach(preview.projects.prefix(5).indices, id: \.self) { index in
        Text(preview.projects[index].title)
      }
      if preview.skipped > 0 { Text("\(preview.skipped) rows skipped") }
      issueDetails(preview.warnings)
      if !preview.projects.isEmpty {
        Button("Import Projects") { submit(preview) }
          .disabled(actionsDisabled)
          .accessibilityIdentifier("account.data.confirmImport")
      }
      Button("Clear Preview", role: .cancel) { self.preview = nil }
        .disabled(operation != nil)
    } header: {
      Text("Review \(preview.source.label)")
    } footer: {
      if !preview.projects.isEmpty { Text("Existing matches will be skipped when importing.") }
    }
    .listRowBackground(theme.card)
  }

  private func resultSection(_ result: ProjectCSVImportResult) -> some View {
    Section("Import Results") {
      LabeledContent("Imported", value: result.imported.formatted())
      LabeledContent("Duplicates skipped", value: result.duplicates.formatted())
      if result.skippedRows > 0 { LabeledContent("Rows skipped", value: result.skippedRows.formatted()) }
      if result.failed > 0 { LabeledContent("Failed or unconfirmed", value: result.failed.formatted()) }
      if result.unchecked > 0 { LabeledContent("Unprocessed", value: result.unchecked.formatted()) }
      issueDetails(result.issues)
    }
    .accessibilityIdentifier("account.data.importResults")
    .listRowBackground(theme.card)
  }

  @ViewBuilder
  private func issueDetails(_ issues: [ProjectCSVImport.Issue]) -> some View {
    if !issues.isEmpty {
      DisclosureGroup("\(issues.count) import notices") {
        ForEach(issues.prefix(50).indices, id: \.self) { index in
          let issue = issues[index]
          Text("Row \(issue.row) — \(issue.message)")
        }
        if issues.count > 50 { Text("Showing the first 50 notices.") }
      }
    }
  }

  private func choose(_ source: ProjectCSVSource) {
    importSource = source
    isPicking = true
  }

  private func readImport(_ response: Result<URL, Error>) {
    guard let source = importSource, operation == nil else { return }
    switch response {
    case .success(let url):
      preview = nil
      result = nil
      perform("Reading CSV") {
        let work = Task.detached { try ProjectCSVImport.parse(LibraryCSV.read(url), source: source) }
        let imported = try await withTaskCancellationHandler {
          try await work.value
        } onCancel: { work.cancel() }
        try Task.checkCancellation()
        guard library.isActive else { throw APIError.cancelled }
        preview = imported
      }
    case .failure:
      errorMessage = "The CSV couldn’t be opened. Choose the file again."
    }
  }

  private func submit(_ preview: ProjectCSVImport) {
    guard !actionsDisabled, !preview.projects.isEmpty else { return }
    result = nil
    perform("Importing projects") {
      let imported = try await library.importProjectCSV(preview) { checkedProjects = $0 }
      guard library.isActive, !Task.isCancelled else { return }
      result = imported
      self.preview = nil
    }
  }

  private func export(_ target: LibraryCSVExport) {
    guard !actionsDisabled else { return }
    let timeZone = timezone.flatMap(TimeZone.init(identifier:)) ?? .current
    perform("Preparing CSV") {
      let data = try await library.exportCSV(target, timeZone: .current)
      try Task.checkCancellation()
      document = CSVDocument(data: data)
      filename = target.filename(on: .now, timeZone: timeZone)
      isExporting = true
    }
  }

  private func perform(_ label: String, action: @escaping @MainActor () async throws -> Void) {
    guard operation == nil else { return }
    activity = label
    checkedProjects = 0
    errorMessage = nil
    operation = Task {
      defer {
        activity = nil
        checkedProjects = 0
        operation = nil
      }
      do {
        try await action()
      } catch is CancellationError {
      } catch APIError.cancelled {
      } catch {
        if let csvError = error as? LibraryCSVError { errorMessage = csvError.errorDescription }
        else {
          errorMessage = error.userMessage(
            permission: "Your account does not have permission to access this data.",
            fallback: "The request couldn’t be completed. Try again.")
        }
      }
    }
  }
}

private struct CSVDocument: FileDocument {
  static let readableContentTypes: [UTType] = [.commaSeparatedText]
  let data: Data

  init(data: Data) { self.data = data }

  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
    self.data = data
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
