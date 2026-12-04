import SwiftUI

/// Chosen and most used mediums as chips, a quick add, and a way into the full list.
struct MediumPickerInline: View {
  @Bindable var picker: MediumPickerModel
  let onDone: () -> Void
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme
  @State private var isAdding = false
  @State private var showsSheet = false

  var body: some View {
    let header = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
    VStack(alignment: .leading, spacing: 12) {
      header {
        Text(MediumCopy.title)
          .font(.karla(.headline))
          .accessibilityAddTraits(.isHeader)
        if !dynamicTypeSize.isAccessibilitySize { Spacer() }
        Button(MediumCopy.done) {
          picker.finish()
          onDone()
        }
          .disabled(picker.saving || picker.adding)
          .frame(minHeight: 44)
          .accessibilityIdentifier("mediums.done")
      }
      if let attempt = picker.attempt, !picker.saving {
        PageMediumRecovery(library: picker.library, attempt: attempt) { await picker.reload() }
      } else if picker.loading {
        ProgressView(MediumCopy.loading)
      } else if picker.loadFailed {
        Button("Try again") { Task { await picker.load() } }
          .buttonStyle(.bordered)
          .disabled(!connectionAvailable)
      } else if picker.entries.isEmpty, picker.unavailableCount == 0 {
        Text(MediumCopy.empty)
          .foregroundStyle(theme.mutedForeground)
          .fixedSize(horizontal: false, vertical: true)
        MediumAddForm(picker: picker, full: false)
        MediumManageLink(picker: picker)
      } else {
        MediumFlowLayout(spacing: 8) {
          ForEach(picker.suggestions) { medium in
            MediumChip(picker: picker, title: medium.name, checked: picker.selection.contains(medium.id)) {
              await picker.toggle(medium.id, connected: $0)
            }
          }
          if picker.unavailableCount > 0 {
            let count = picker.unavailableCount
            MediumChip(picker: picker, title: "\(count) unavailable coloring medium\(count == 1 ? "" : "s")", checked: true) {
              await picker.removeUnavailable(connected: $0)
            }
            .accessibilityHint("Removes them from this page")
            .accessibilityIdentifier("mediums.unavailable")
          }
          if !isAdding {
            Button { isAdding = true } label: {
              Label(MediumCopy.newMedium, systemImage: "plus")
                .fixedSize(horizontal: false, vertical: true)
                .font(.karla(.subheadline))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .overlay {
                  RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(theme.border, style: StrokeStyle(lineWidth: 1, dash: [4]))
                }
                .contentShape(.rect(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.mutedForeground)
            .disabled(!picker.canEdit(connected: connectionAvailable))
            .accessibilityIdentifier("mediums.new")
          }
        }
        if isAdding {
          MediumAddForm(picker: picker, full: false, onCancel: { isAdding = false }) { isAdding = false }
        }
        Divider()
        Button(MediumCopy.allMediums(picker.entries.count)) { showsSheet = true }
          .frame(minHeight: 44)
          .accessibilityIdentifier("mediums.all")
      }
      if !showsSheet, let message = picker.errorMessage { AccessibleErrorLabel(message: message) }
      NeedsConnectionHint()
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
    .sheet(isPresented: $showsSheet) { MediumPickerSheet(picker: picker) }
    .task { await picker.load() }
  }
}

/// Every medium, searchable and grouped by type.
struct MediumPickerSheet: View {
  @Bindable var picker: MediumPickerModel
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @State private var addName: String?
  @FocusState private var searchFocused: Bool

  private var typed: String { picker.search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isNoMatch: Bool { !typed.isEmpty && picker.matches.isEmpty }
  private var canAddTyped: Bool { !typed.isEmpty && !picker.hasExactMatch }

  var body: some View {
    NavigationStack {
      List {
        Group {
          if let attempt = picker.attempt, !picker.saving {
            Section { PageMediumRecovery(library: picker.library, attempt: attempt) { await picker.reload() } }
          }
          if let formName = addName ?? (isNoMatch ? typed : nil) {
            Section {
              if isNoMatch {
                Text(MediumCopy.noMatch)
                  .foregroundStyle(theme.mutedForeground)
              }
              MediumAddForm(
                picker: picker, full: true, name: formName,
                onCancel: {
                  picker.search = ""
                  addName = nil
                }
              ) { addName = nil }
              .id(formName)
            }
          } else {
            ForEach(picker.sections) { section in
              Section(section.title) {
                ForEach(section.items) { medium in
                  let checked = picker.selection.contains(medium.id)
                  Button {
                    Task { await picker.toggle(medium.id, connected: connectionAvailable) }
                  } label: {
                    HStack {
                      Text(medium.name).foregroundStyle(theme.foreground)
                      Spacer()
                      Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(checked ? theme.primary : theme.mutedForeground)
                        .accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                  }
                  .disabled(!picker.canToggle(connected: connectionAvailable))
                  .accessibilityAddTraits(checked ? .isSelected : [])
                  .accessibilityIdentifier("mediums.row.\(medium.id)")
                }
              }
            }
            Section {
              Button(canAddTyped ? MediumCopy.addNamed(typed) : MediumCopy.newMedium, systemImage: "plus") {
                searchFocused = false
                addName = canAddTyped ? typed : ""
              }
              .disabled(!picker.canEdit(connected: connectionAvailable))
              .accessibilityIdentifier("mediums.sheet.new")
              MediumManageLink(picker: picker)
            } footer: {
              NeedsConnectionHint()
            }
          }
          if let message = picker.errorMessage {
            Section { AccessibleErrorLabel(message: message) }
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .font(.karla(.body))
      .safeAreaInset(edge: .top, spacing: 0) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").accessibilityHidden(true)
          TextField(
            MediumCopy.searchLabel, text: $picker.search,
            prompt: Text(MediumCopy.searchPlaceholder(picker.entries.count)))
            .focused($searchFocused)
            .submitLabel(.search)
            .onSubmit { searchFocused = false }
            .accessibilityIdentifier("mediums.search")
          if !picker.search.isEmpty {
            Button("Clear search", systemImage: "xmark.circle.fill") { picker.search = "" }
              .labelStyle(.iconOnly)
              .buttonStyle(.plain)
          }
        }
        .padding(12)
        .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(theme.background)
      }
      .onChange(of: picker.search) { addName = nil }
      .navigationTitle(MediumCopy.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Text(MediumCopy.title)
            .font(.karla(.headline))
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(MediumCopy.countOnThisPage(picker.selection.count))
        }
        ToolbarItem(placement: .cancellationAction) {
          Button(MediumCopy.close, systemImage: "xmark") { dismiss() }
            .disabled(picker.saving || picker.adding)
            .accessibilityIdentifier("mediums.close")
        }
      }
    }
    .presentationSizing(.form)
    .interactiveDismissDisabled(picker.saving || picker.adding)
  }
}

private struct MediumChip: View {
  let picker: MediumPickerModel
  let title: String
  let checked: Bool
  let action: (_ connected: Bool) async -> Void
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme

  var body: some View {
    Button {
      Task { await action(connectionAvailable) }
    } label: {
      HStack(spacing: 4) {
        if checked { Image(systemName: "checkmark").accessibilityHidden(true) }
        Text(title).fixedSize(horizontal: false, vertical: true)
      }
      .font(.karla(.subheadline))
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .frame(minHeight: 44)
      .foregroundStyle(checked ? theme.primaryForeground : theme.foreground)
      .background(checked ? theme.primary : theme.background, in: .rect(cornerRadius: 22))
      .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(checked ? theme.primary : theme.border) }
      .contentShape(.rect(cornerRadius: 22))
    }
    .buttonStyle(.plain)
    .disabled(!picker.canToggle(connected: connectionAvailable))
    .accessibilityAddTraits(checked ? .isSelected : [])
  }
}

private struct MediumManageLink: View {
  let picker: MediumPickerModel

  var body: some View {
    NavigationLink(MediumCopy.manage) {
      ListEntriesView(library: picker.library, kind: .medium, onLibraryRequest: { _ in })
        .onDisappear { Task { await picker.load() } }
    }
    .frame(minHeight: 44)
    .accessibilityIdentifier("mediums.manage")
  }
}

/// Name and type for a quick add; brand, colors, and notes too when `full`.
private struct MediumAddForm: View {
  let picker: MediumPickerModel
  let full: Bool
  var onCancel: (() -> Void)?
  var onAdded: () -> Void = {}
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme
  @State private var draft: ColoringMediumDraft
  @State private var asking = false
  @FocusState private var nameFocused: Bool

  init(
    picker: MediumPickerModel, full: Bool, name: String = "",
    onCancel: (() -> Void)? = nil, onAdded: @escaping () -> Void = {}
  ) {
    self.picker = picker
    self.full = full
    self.onCancel = onCancel
    self.onAdded = onAdded
    var draft = ColoringMediumDraft()
    draft.name = name
    _draft = State(initialValue: draft)
  }

  private var canAdd: Bool {
    picker.canEdit(connected: connectionAvailable) && !draft.trimmedName.isEmpty && draft.isColorCountValid
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      field(MediumCopy.name) {
        TextField(MediumCopy.namePlaceholder, text: $draft.name)
          .focused($nameFocused)
          .accessibilityIdentifier("mediums.newName")
      }
      HStack {
        Text(MediumCopy.type).font(.karla(.subheadline).weight(.medium))
        Spacer()
        Picker(MediumCopy.type, selection: $draft.type) {
          ForEach(ColoringMediumType.allCases) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .accessibilityIdentifier("mediums.newType")
      }
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(MediumCopy.missingType).foregroundStyle(theme.mutedForeground)
        Button(MediumCopy.askForType) { asking = true }
          .buttonStyle(.borderless)
      }
      .font(.karla(.footnote))
      if full {
        field(MediumCopy.brand) { TextField(MediumCopy.brand, text: $draft.brand) }
        field(MediumCopy.colorCount) {
          TextField(MediumCopy.colorCount, text: $draft.colorCount).keyboardType(.numberPad)
        }
        if !draft.isColorCountValid {
          AccessibleErrorLabel(message: "Enter a whole number of colors, zero or more.")
        }
        field(MediumCopy.notes) {
          TextField(MediumCopy.notesPlaceholder, text: $draft.notes, axis: .vertical).lineLimit(2...6)
        }
      }
      HStack(spacing: 12) {
        Button {
          Task { if await picker.add(draft, connected: connectionAvailable) { onAdded() } }
        } label: {
          if picker.adding { ProgressView() } else {
            Text(MediumCopy.addAndUse).foregroundStyle(theme.primaryForeground)
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canAdd)
        .accessibilityIdentifier("mediums.add")
        if let onCancel {
          Button(MediumCopy.cancel, role: .cancel, action: onCancel)
            .buttonStyle(.bordered)
            .disabled(picker.adding)
        }
      }
    }
    .onAppear { if !full { nameFocused = true } }
    .sheet(isPresented: $asking) { MediumTypeRequest(library: picker.library) }
  }

  private func field(_ label: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.karla(.subheadline).weight(.medium))
      content()
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(label)
    }
  }
}

/// "Ask for it": sends a request for a missing medium type as feedback.
private struct MediumTypeRequest: View {
  let library: LibrarySession
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @State private var message = ""
  @State private var isSending = false
  @State private var didSend = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if didSend {
            Label("Feedback sent. Thank you!", systemImage: "checkmark.circle")
          } else {
            Text(MediumCopy.askForTypeSubtitle)
            TextField("Feedback", text: $message, axis: .vertical)
              .lineLimit(4...10)
              .disabled(isSending)
            if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
          }
        } footer: {
          if !didSend {
            Text("Enter 10 to 5,000 characters. Your account email and ID are included with your feedback.")
            NeedsConnectionHint()
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .font(.karla(.body))
      .navigationTitle(MediumCopy.askForTypeTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(didSend ? MediumCopy.close : MediumCopy.cancel) { dismiss() }.disabled(isSending)
        }
        if !didSend {
          ToolbarItem(placement: .confirmationAction) {
            Button("Send") { Task { await send() } }
              .disabled(isSending || !connectionAvailable || !canSend)
          }
        }
      }
    }
    .presentationSizing(.form)
    .interactiveDismissDisabled(isSending)
  }

  private var canSend: Bool {
    (10...5000).contains(message.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
  }

  private func send() async {
    guard !isSending else { return }
    isSending = true
    errorMessage = nil
    defer { isSending = false }
    do {
      try await library.submitFeedback(AccountFeedback(message: message, replyEmail: "", type: .feature))
      didSend = true
      AccessibilityNotification.Announcement("Feedback sent").post()
    } catch {
      errorMessage = error.userMessage(
        permission: "Verify your email before sending feedback.",
        offline: "Check your connection. We couldn’t confirm whether your feedback was sent.",
        fallback: "We couldn’t confirm whether your feedback was sent.")
    }
  }
}

/// Wraps chips onto as many rows as they need.
private struct MediumFlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let frames = frames(in: width, subviews: subviews)
    return CGSize(
      width: proposal.width ?? (frames.map(\.maxX).max() ?? 0), height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (subview, frame) in zip(subviews, frames(in: bounds.width, subviews: subviews)) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(in width: CGFloat, subviews: Subviews) -> [CGRect] {
    var origin = CGPoint.zero
    var rowHeight: CGFloat = 0
    return subviews.map { subview in
      var size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
      size.width = min(size.width, width)
      if origin.x > 0, origin.x + size.width > width {
        origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
        rowHeight = 0
      }
      defer {
        origin.x += size.width + spacing
        rowHeight = max(rowHeight, size.height)
      }
      return CGRect(origin: origin, size: size)
    }
  }
}
