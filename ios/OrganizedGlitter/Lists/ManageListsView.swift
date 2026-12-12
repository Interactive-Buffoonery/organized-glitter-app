import SwiftUI

struct ManageListsView: View {
  @Environment(\.theme) private var theme

  let library: LibrarySession
  let verticals: VerticalPreferences
  let onLibraryRequest: (LibraryRequest) -> Void

  var body: some View {
    List {
      if verticals.diamondPainting {
        Section("Diamond art") { rows(ListKind.diamond) }
      }
      if verticals.coloringBooks {
        Section("Coloring") { rows(ListKind.coloring) }
      }
    }
    .font(.karla(.body))
    .themedScrollBackground()
    .navigationTitle("Customize your library")
  }

  private func rows(_ kinds: [ListKind]) -> some View {
    ForEach(kinds) { kind in
      NavigationLink {
        ListEntriesView(library: library, kind: kind, onLibraryRequest: onLibraryRequest)
      } label: {
        Label(kind.title, systemImage: kind.systemImage)
      }
      .listRowBackground(theme.card)
    }
  }
}

struct ListEntriesView: View {
  @Environment(\.theme) private var theme
  @Environment(\.connectionAvailable) private var connectionAvailable

  let library: LibrarySession
  let kind: ListKind
  let onLibraryRequest: (LibraryRequest) -> Void

  @State private var entries: [ManagedListEntry]?
  @State private var listRefreshFailed = false
  @State private var errorMessage: String?
  @State private var busy = false
  @State private var showNameAlert = false
  @State private var editing: ManagedListEntry?
  @State private var mediumEditor: MediumEditorPresentation?
  @State private var name = ""
  @State private var deletion: ManagedListEntry?
  @State private var showDeleteConfirmation = false
  @State private var usage: ListUsagePresentation?

  private var canWrite: Bool { connectionAvailable && !busy && entries != nil }

  var body: some View {
    let counts = library.hasSnapshot ? kind.usageCounts(in: library.items, userID: library.userID) : nil
    List {
      if let entries, !entries.isEmpty, listRefreshFailed
        || (kind != .medium && (library.showingStaleSnapshot || !library.hasSnapshot)) {
        Section {
          Label(
            listRefreshFailed
              ? "Couldn’t refresh this list. Showing the last downloaded entries."
              : "Counts may be out of date.",
            systemImage: "exclamationmark.circle")
            .fixedSize(horizontal: false, vertical: true)
          Button("Try Again") { Task { await load(refreshCounts: true) } }
            .disabled(busy || !connectionAvailable)
        }
        .listRowBackground(theme.card)
      }
      Section {
        if let entries {
          if entries.isEmpty {
            ContentUnavailableView(
              "No \(kind.title.lowercased())", systemImage: kind.systemImage,
              description: Text(kind == .medium
                ? "Add coloring mediums here, then attach them to a page."
                : "Add one here or while editing a record."))
          }
          ForEach(entries, id: \.id) { entry in
            HStack(spacing: 8) {
              entryRow(entry, count: counts.map { $0[entry.id, default: 0] })
                .frame(maxWidth: .infinity, alignment: .leading)
              Menu {
                actions(entry)
              } label: {
                Image(systemName: "ellipsis.circle")
                  .frame(minWidth: 44, minHeight: 44)
                  .contentShape(.rect)
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("Actions for \(entry.name)")
              .disabled(!canWrite)
            }
            .swipeActions(allowsFullSwipe: false) { actions(entry) }
            .contextMenu { actions(entry) }
          }
        } else if errorMessage == nil {
          ProgressView("Loading lists")
        }
      } footer: {
        NeedsConnectionHint()
      }
      .listRowBackground(theme.card)

      if let errorMessage {
        Section {
          AccessibleErrorLabel(message: errorMessage)
          if entries == nil {
            Button("Try Again") { Task { await load() } }
              .accessibilityLabel("Try loading \(kind.title.lowercased()) again")
              .disabled(busy)
          }
        }
        .listRowBackground(theme.card)
      }
    }
    .font(.karla(.body))
    .themedScrollBackground()
    .navigationTitle(kind.title)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("Add \(kind.singular.lowercased())", systemImage: "plus") {
          showEditor(for: nil)
        }
        .disabled(!canWrite)
      }
    }
    .task { await load() }
    .refreshable { await load(refreshCounts: true) }
    .alert(editing == nil ? "Add \(kind.singular.lowercased())" : "Rename \(kind.singular.lowercased())",
           isPresented: $showNameAlert) {
      TextField("Name", text: $name)
        .accessibilityLabel("\(kind.singular) name")
      Button("Cancel", role: .cancel) {}
      Button("Save") { Task { await save() } }
        .disabled(!canWrite || trimmedName.isEmpty
          || (editing != nil && kind.nameValidationMessage(name) != nil))
    } message: {
      if editing != nil, let validation = kind.nameValidationMessage(name) {
        Text(validation)
      }
    }
    .confirmationDialog(
      "Delete “\(deletion?.name ?? "")”?", isPresented: $showDeleteConfirmation,
      titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) {
        if let deletion { Task { await delete(deletion) } }
      }
      .disabled(!canWrite)
      Button("Cancel", role: .cancel) {}
    }
    .sheet(item: $mediumEditor) { presentation in
      ColoringMediumForm(library: library, entry: presentation.entry,
        entries: entries?.map(\.relation) ?? [], onSave: upsert)
    }
    .sheet(item: $usage) { presentation in
      NavigationStack {
        List {
          Section {
            Text("Remove it from these first, then delete it.")
            ForEach(Array(presentation.titles.enumerated()), id: \.offset) { _, title in
              Text(title)
            }
            if presentation.total > presentation.titles.count {
              Text("and \(presentation.total - presentation.titles.count) more")
            }
          }
          .listRowBackground(theme.card)
        }
        .font(.karla(.body))
        .themedScrollBackground()
        .navigationTitle("“\(presentation.name)” is in use")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { usage = nil }
              .accessibilityLabel("Done viewing list usage")
          }
        }
      }
    }
  }

  private var trimmedName: String {
    kind.isTag ? TagNames.trimmed(name) : name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @ViewBuilder
  private func entryRow(_ entry: ManagedListEntry, count: Int?) -> some View {
    if let count, count > 0, let request = kind.libraryRequest(for: entry.id) {
      Button {
        onLibraryRequest(request)
      } label: {
        HStack {
          entryLabel(entry, count: count)
          Spacer(minLength: 4)
          Image(systemName: "chevron.forward")
            .font(.karla(.caption))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityHint("Show in Library")
    } else {
      entryLabel(entry, count: count)
    }
  }

  private func usageLabel(_ count: Int?) -> String {
    if ListKind.diamond.contains(kind) {
      guard let count else { return "Project count unavailable" }
      if count == 0 { return "No projects" }
      return count == 1 ? "1 project" : "\(count) projects"
    }
    guard let count else { return "Book count unavailable" }
    if count == 0 { return "No books" }
    return count == 1 ? "1 book" : "\(count) books"
  }

  private func entryLabel(_ entry: ManagedListEntry, count: Int?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        if kind.isTag, let color = entry.color, color.hasPrefix("#"), color.count == 7,
          let hex = UInt32(color.dropFirst(), radix: 16)
        {
          Circle().fill(Color(hex: hex))
            .overlay { Circle().strokeBorder(theme.cardForeground.opacity(0.25)) }
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
        }
        Text(entry.name)
          .foregroundStyle(theme.cardForeground)
      }
      if kind != .medium {
        Group {
          Text(usageLabel(count))
          if kind.isTag, let created = entry.created.flatMap(PocketBaseDate.date(from:)) {
            Text("Created \(created.formatted(date: .abbreviated, time: .omitted))")
          }
        }
        .font(.karla(.subheadline))
        .foregroundStyle(theme.mutedForeground)
      }
      if kind == .medium {
        VStack(alignment: .leading, spacing: 4) {
          if let type = entry.mediumType { Text(type.label) }
          if let brand = entry.brand, !brand.isEmpty { Text(brand) }
          if let count = entry.colorCount, count > 0 {
            LabeledContent("Color count", value: String(count))
          }
          if let notes = entry.notes, !notes.isEmpty { Text(notes) }
        }
        .font(.karla(.subheadline))
        .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func showEditor(for entry: ManagedListEntry?) {
    if kind == .medium {
      mediumEditor = MediumEditorPresentation(entry: entry)
    } else {
      editing = entry
      name = entry?.name ?? ""
      showNameAlert = true
    }
  }

  private func actions(_ entry: ManagedListEntry) -> some View {
    Group {
      Button(kind == .medium ? "Edit" : "Rename", systemImage: "pencil") {
        showEditor(for: entry)
      }
      .accessibilityLabel(kind == .medium ? "Edit \(entry.name)" : "Rename \(entry.name)")
      Button("Delete", systemImage: "trash", role: .destructive) {
        Task { await checkUsage(entry) }
      }
      .accessibilityLabel("Delete \(entry.name)")
    }
    .disabled(!canWrite)
  }

  private func upsert(_ saved: ManagedListEntry) {
    var updated = (entries ?? []).filter { $0.id != saved.id }
    updated.append(saved)
    entries = updated.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  private func load(refreshCounts: Bool = false) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    errorMessage = nil
    do {
      entries = try await library.listEntries(kind: kind)
      listRefreshFailed = false
    } catch APIError.cancelled {
      return
    } catch is CancellationError {
      return
    } catch {
      if entries?.isEmpty == false {
        listRefreshFailed = true
      } else {
        entries = nil
        errorMessage = message(error, action: "Loading")
      }
      return
    }
    if refreshCounts && kind != .medium {
      try? await library.refreshFromServer()
    }
  }

  private func save() async {
    guard canWrite else { return }
    let trimmed = trimmedName
    let relations = entries?.map(\.relation) ?? []
    let validation = if kind.isTag {
      editing.flatMap { ListEntryNames.tagRenameValidation(
        trimmed, entry: $0.relation, entries: relations, kind: kind) }
    } else {
      ListEntryNames.validation(trimmed, entries: relations, excluding: editing?.id)
    }
    if let validation {
      errorMessage = validation
      return
    }
    busy = true
    defer { busy = false }
    errorMessage = nil
    do {
      let saved: ManagedListEntry
      if let editing {
        saved = try await library.updateOnline(
          collection: kind.collection, id: editing.id, body: kind.renameBody(name: trimmed))
      } else if kind.isTag {
        let tag = try await library.createOrReuseTag(kind: kind, name: trimmed)
        saved = ManagedListEntry(id: tag.id, name: tag.name)
      } else {
        saved = try await library.create(
          collection: kind.collection, body: kind.createBody(name: trimmed, userID: library.userID))
      }
      upsert(saved)
    } catch APIError.cancelled {
    } catch {
      errorMessage = message(error, action: "Saving")
    }
  }

  private func checkUsage(_ entry: ManagedListEntry) async {
    guard canWrite else { return }
    busy = true
    defer { busy = false }
    errorMessage = nil
    do {
      let result = try await fetchUsage(entry)
      if result.total > 0 {
        usage = result
      } else {
        deletion = entry
        showDeleteConfirmation = true
      }
    } catch APIError.cancelled {
    } catch {
      errorMessage = message(error, action: "Checking usage of")
    }
  }

  private var usageExpansion: String? {
    switch kind {
    case .diamondTag: "project"
    case .coloringTag, .medium: "book"
    default: nil
    }
  }

  private func fetchUsage(_ entry: ManagedListEntry) async throws -> ListUsagePresentation {
    let result: RecordList<ListUsageRecord> = try await library.client.list(
      collection: kind.usageCollection, perPage: 20,
      filter: kind.usageFilter(entryID: entry.id), sort: "+id",
      expand: usageExpansion)
    return ListUsagePresentation(
      name: entry.name, titles: result.items.map { $0.displayTitle(kind: kind) },
      total: result.totalItems)
  }

  private func delete(_ entry: ManagedListEntry) async {
    guard canWrite else { return }
    busy = true
    defer { busy = false }
    errorMessage = nil
    do {
      try await library.delete(collection: kind.collection, id: entry.id)
      entries?.removeAll { $0.id == entry.id }
    } catch APIError.cancelled {
    } catch APIError.validation(let detail) where detail.localizedCaseInsensitiveContains("still in use") {
      usage = ListUsagePresentation(name: entry.name, titles: [], total: 0)
      if let refreshed = try? await fetchUsage(entry) { usage = refreshed }
    } catch {
      errorMessage = message(error, action: "Deleting")
    }
  }

  private func message(_ error: Error, action: String) -> String {
    error.userMessage(
      permission: "Your account does not have permission to manage this list.",
      offline: APIError.needsConnection("\(action) a \(kind.singular.lowercased())"),
      fallback: "The list could not be updated. Try again.")
  }
}

private struct MediumEditorPresentation: Identifiable {
  let id = UUID()
  let entry: ManagedListEntry?
}

enum ListEntryNames {
  static func tagRenameValidation(
    _ name: String, entry: NamedRelationRecord, entries: [NamedRelationRecord], kind: ListKind
  ) -> String? {
    if let message = kind.nameValidationMessage(name) { return message }
    let key = TagNames.key(name)
    guard !key.isEmpty else { return "Enter a name." }
    if key != TagNames.key(entry.name), entries.contains(where: { TagNames.key($0.name) == key }) {
      return "An entry with that name already exists in this list."
    }
    return nil
  }

  static func validation(
    _ name: String, entries: [NamedRelationRecord], excluding id: String? = nil
  ) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "Enter a name." }
    if entries.contains(where: {
      $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
        .localizedCaseInsensitiveCompare(trimmed) == .orderedSame
    }) {
      return "An entry with that name already exists in this list."
    }
    return nil
  }
}

struct ListUsageRecord: Decodable, Sendable {
  let title: String?
  let pageNumber: Int?
  let expand: Expansion?

  struct Parent: Decodable, Sendable {
    let title: String
  }

  struct Expansion: Decodable, Sendable {
    let project: Parent?
    let book: Parent?
  }

  enum CodingKeys: String, CodingKey {
    case title, expand
    case pageNumber = "page_number"
  }

  func displayTitle(kind: ListKind) -> String {
    switch kind {
    case .diamondTag: expand?.project?.title ?? "Unavailable project"
    case .coloringTag: expand?.book?.title ?? "Unavailable book"
    case .medium: "Page \(pageNumber.map(String.init) ?? "?") · \(expand?.book?.title ?? "Unavailable book")"
    default: title ?? "Untitled record"
    }
  }
}

private struct ListUsagePresentation: Identifiable {
  let id = UUID()
  let name: String
  let titles: [String]
  let total: Int
}
