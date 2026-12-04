import SwiftUI

struct ColoringMediumForm: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme

  let library: LibrarySession
  let entry: ManagedListEntry?
  let entries: [NamedRelationRecord]
  let onSave: (ManagedListEntry) -> Void

  @State private var draft: ColoringMediumDraft
  @State private var isSaving = false
  @State private var errorMessage: String?

  init(
    library: LibrarySession, entry: ManagedListEntry?,
    entries: [NamedRelationRecord], onSave: @escaping (ManagedListEntry) -> Void
  ) {
    self.library = library
    self.entry = entry
    self.entries = entries
    self.onSave = onSave
    _draft = State(initialValue: ColoringMediumDraft(entry: entry))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Name", text: $draft.name)
          Picker("Type", selection: $draft.type) {
            ForEach(ColoringMediumType.allCases) { type in
              Text(type.label).tag(type)
            }
          }
          TextField("Brand", text: $draft.brand)
          TextField("Color count", text: $draft.colorCount)
            .keyboardType(.numberPad)
          if !draft.isColorCountValid {
            AccessibleErrorLabel(message: "Enter a whole number of colors, zero or more.")
          }
          TextField("Notes", text: $draft.notes, axis: .vertical)
            .lineLimit(3...8)
        } footer: {
          NeedsConnectionHint()
        }
        .disabled(isSaving)
        .listRowBackground(theme.card)

        if let errorMessage {
          AccessibleErrorLabel(message: errorMessage)
            .listRowBackground(theme.card)
        }
      }
      .themedScrollBackground()
      .font(.karla(.body))
      .navigationTitle(entry == nil ? "Add coloring medium" : "Edit coloring medium")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { dismiss() }
            .disabled(isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { Task { await save() } }
            .disabled(!connectionAvailable || isSaving || draft.trimmedName.isEmpty || !draft.isColorCountValid)
        }
      }
    }
    .presentationSizing(.form)
    .interactiveDismissDisabled(isSaving)
  }

  private func save() async {
    guard connectionAvailable, !isSaving,
      let payload = draft.changes(from: entry, userID: library.userID)
    else { return }
    if let name = payload.name, let validation = ListEntryNames.validation(
      name, entries: entries, excluding: entry?.id
    ) {
      errorMessage = validation
      return
    }
    guard !payload.isEmpty else {
      dismiss()
      return
    }

    isSaving = true
    errorMessage = nil
    defer { isSaving = false }
    do {
      let saved: ManagedListEntry
      if let entry {
        saved = try await library.updateOnline(collection: ListKind.medium.collection, id: entry.id, body: payload)
      } else {
        saved = try await library.create(collection: ListKind.medium.collection, body: payload)
      }
      onSave(saved)
      dismiss()
    } catch APIError.cancelled {
    } catch {
      errorMessage = error.userMessage(
        permission: "Your account does not have permission to manage coloring mediums.",
        offline: APIError.needsConnection("Saving a coloring medium"),
        fallback: "The coloring medium could not be saved. Try again.")
    }
  }
}
