import SwiftUI
import UniformTypeIdentifiers

struct BulkPhotoImportView: View {
  @State private var model: BulkPhotoImportModel
  @State private var picker: PickerKind = .zip
  @State private var showImporter = false
  @State private var work: Work?

  init(library: LibrarySession) {
    _model = State(initialValue: BulkPhotoImportModel(library: library))
  }

  var body: some View {
    List {
      Section {
        Button {
          choose(.zip)
        } label: {
          Label("Choose a photo ZIP", systemImage: "doc.zipper")
        }
        .accessibilityIdentifier("bulkPhotos.chooseZIP")

        Button {
          choose(.folder)
        } label: {
          Label("Choose a photo folder", systemImage: "folder")
        }
        .accessibilityIdentifier("bulkPhotos.chooseFolder")
      } footer: {
        Text("Review matches before importing. Add an optional photo-import.csv or photo-import.json to the ZIP or folder to specify targets.")
      }
      .disabled(work != nil || model.busy || !model.isConnected || model.hasUnconfirmed)

      if !model.isConnected {
        Section { Text("Connect to the internet to import photos.") }
      }
      if let issue = model.issue {
        Section { Label(issue, systemImage: "exclamationmark.triangle") }
      }
      if let work {
        Section {
          switch work.action {
          case .analyze:
            ProgressView("Preparing photo review…")
          case .importPhotos:
            if model.total > 0 {
              ProgressView(value: Double(model.attempted), total: Double(model.total)) {
                Text("Importing photo \(model.attempted) of \(model.total)…")
              }
            } else {
              ProgressView("Importing photos…")
            }
          }
          Button("Stop", role: .cancel) { self.work = nil }
            .disabled(!model.busy)
        }
      }
      if model.hasResult {
        Section("Bulk photo result") {
          LabeledContent("Imported", value: "\(model.importedCount)")
          LabeledContent("Skipped", value: "\(model.skippedCount)")
          LabeledContent("Failed", value: "\(model.failedCount)")
          if model.remainingCount > 0 {
            LabeledContent("Waiting to import", value: "\(model.remainingCount)")
          }
          if model.hasUnconfirmed {
            LabeledContent("Unconfirmed", value: "\(model.unconfirmedCount)")
            Text("An upload may have completed. Check the destination in your library before starting a new import.")
              .font(.footnote)
          }
        }
      }
      if !model.rows.isEmpty {
        Section {
          ForEach(model.rows) { row in
            if work == nil, !model.busy, row.source.inputIssue == nil, isEditable(row) {
              NavigationLink {
                BulkPhotoReviewDetail(model: model, rowID: row.id)
              } label: {
                reviewLabel(row)
              }
            } else {
              reviewLabel(row)
            }
          }
        } header: {
          let count = model.rows.count
          if model.hasResult {
            Text(count == 1 ? "Photo details" : "Photo details (\(count))")
          } else {
            Text(count == 1 ? "Review 1 photo" : "Review \(count) photos")
          }
        }
      }
    }
    .navigationTitle("Import photos")
    .safeAreaInset(edge: .bottom) {
      if model.rows.contains(where: { $0.source.inputIssue == nil && isEditable($0) }) {
        let count = model.selectedCount
        Button {
          work = Work(action: .importPhotos)
        } label: {
          Text(count == 0 ? "Import confirmed photos" : "Import \(count) confirmed \(count == 1 ? "photo" : "photos")")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(count == 0 || !model.isConnected || model.busy || work != nil)
        .accessibilityIdentifier("bulkPhotos.importConfirmed")
        .padding()
        .background(.bar)
      }
    }
    .fileImporter(isPresented: $showImporter, allowedContentTypes: [picker.contentType]) { result in
      switch result {
      case .success(let url):
        work = Work(action: .analyze(picker == .zip ? .zip(url) : .folder(url)))
      case .failure:
        model.setIssue("Could not open the selected item.")
      }
    }
    .task(id: work?.id) {
      guard let work else { return }
      switch work.action {
      case .analyze(let selection): await model.analyze(selection)
      case .importPhotos: await model.importSelected()
      }
      if self.work?.id == work.id { self.work = nil }
    }
  }

  private enum PickerKind {
    case zip, folder
    var contentType: UTType { self == .zip ? .zip : .folder }
  }

  private struct Work {
    enum Action {
      case analyze(BulkPhotoInput.Selection)
      case importPhotos
    }

    let id = UUID()
    let action: Action
  }

  private func choose(_ kind: PickerKind) {
    picker = kind
    showImporter = true
  }

  private func isEditable(_ row: BulkPhotoReviewRow) -> Bool {
    switch row.outcome {
    case .pending, .failed: true
    case .imported, .skipped, .unconfirmed: false
    }
  }

  private func reviewLabel(_ row: BulkPhotoReviewRow) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(row.source.path).font(.body)
      if let type = row.type, let id = row.targetID {
        Text(model.label(kind: type.kind, id: id)).font(.subheadline)
        Text(type.title).font(.subheadline)
      }
      Text(status(row)).font(.footnote).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }

  private func status(_ row: BulkPhotoReviewRow) -> String {
    if let issue = row.source.inputIssue { return issue }
    switch row.outcome {
    case .pending:
      return row.included ? "Included. \(row.reason)" : "Excluded. \(row.reason)"
    case .imported: return "Imported"
    case .skipped(let reason): return "Skipped. \(reason)"
    case .failed(let reason): return "Failed. \(reason)"
    case .unconfirmed: return "Upload unconfirmed. Check the destination before trying again."
    }
  }
}

private struct BulkPhotoReviewDetail: View {
  let model: BulkPhotoImportModel
  let rowID: Int

  var body: some View {
    if model.rows.indices.contains(rowID) {
      let row = model.rows[rowID]
      Form {
        Section {
          Text(row.source.path)
        } footer: {
          Text(row.reason)
        }
        Section("Destination") {
          Picker("Target type", selection: Binding(
            get: { model.rows[rowID].type },
            set: { model.changeType(rowID, to: $0) }
          )) {
            Text("Choose a target type").tag(nil as BulkPhotoTargetType?)
            ForEach(BulkPhotoTargetType.allCases) { type in
              Text(type.title).tag(Optional(type))
            }
          }
          if let type = row.type {
            NavigationLink {
              BulkPhotoTargetPicker(model: model, rowID: rowID, kind: type.kind)
            } label: {
              Text(row.targetID.map { model.label(kind: type.kind, id: $0) } ?? "Choose a record")
            }
          }
          if let id = row.targetID, let type = row.type, let saved = model.savedCover(row),
            let incoming = row.source.url {
            CoverComparison(
              collection: type == .bookCover ? "coloring_books" : "projects",
              recordID: id, filename: saved, proposal: .file(incoming))
            Toggle("Replace saved cover", isOn: Binding(
              get: { model.rows[rowID].overwrite },
              set: { model.approveCover(rowID, filename: $0 ? saved : nil) }
            ))
          } else {
            Toggle("Include photo", isOn: Binding(
              get: { model.rows[rowID].included },
              set: { model.include(rowID, $0) }
            ))
            .disabled(row.targetID == nil)
          }
        }
        if row.type?.isNote == true {
          Section("Progress note") {
            LabeledContent("Date", value: DetailDateOnly.formatted(row.date) ?? row.date)
            Text(row.note)
          }
        }
      }
      .navigationTitle("Review photo")
      .navigationBarTitleDisplayMode(.inline)
    }
  }
}

private struct BulkPhotoTargetPicker: View {
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  let model: BulkPhotoImportModel
  let rowID: Int
  let kind: BulkPhotoTargetKind

  var body: some View {
    let targets = model.targets[kind] ?? []
    let filtered = search.isEmpty ? targets : targets.filter {
      model.label(kind: kind, id: $0.id).localizedStandardContains(search)
    }
    List(filtered, id: \.id) { target in
      Button {
        model.changeTarget(rowID, to: target.id)
        dismiss()
      } label: {
        HStack {
          Text(model.label(kind: kind, id: target.id))
          if model.rows.indices.contains(rowID), model.rows[rowID].targetID == target.id {
            Spacer()
            Image(systemName: "checkmark").accessibilityLabel("Selected")
          }
        }
      }
    }
    .overlay {
      if filtered.isEmpty { ContentUnavailableView("No matching records", systemImage: "magnifyingglass") }
    }
    .searchable(text: $search, prompt: "Find a record")
    .navigationTitle("Choose a record")
  }
}
