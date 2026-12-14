import SwiftUI

/// Search, recently used symbols, then the catalog by group.
struct SymbolPickerView: View {
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .title) private var cellSize: CGFloat = 52
  @State private var query = ""
  @State private var isRequesting = false

  let recentSymbols: [String]
  var requester: SymbolRequester? = nil
  let onPick: (String) -> Void
  var catalog: SymbolCatalog = .bundled

  var body: some View {
    let results = catalog.search(query)
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        if query.isEmpty, !recentSymbols.isEmpty {
          section("Recently used") {
            ScrollView(.horizontal) {
              LazyHStack(spacing: 8) { ForEach(recentSymbols, id: \.self, content: cell) }
            }
            .scrollIndicators(.hidden)
          }
        }
        if query.isEmpty {
          ForEach(catalog.grouped(results)) { group in
            section(group.group.label) { grid(group.symbols) }
          }
        } else {
          // Search results stay in rank order, best match first.
          grid(results)
        }
        if results.isEmpty {
          ContentUnavailableView.search(text: query)
        }
        Group {
          if requester != nil {
            Button { isRequesting = true } label: {
              Text("Can’t find your symbol? Send us a photo and we’ll add it.")
                .frame(maxWidth: .infinity, minHeight: 44)
            }
          } else {
            Text("Can’t find your symbol? Send us a photo and we’ll add it.")
              .foregroundStyle(theme.mutedForeground)
          }
        }
        .font(.karla(.footnote))
        .frame(maxWidth: .infinity, alignment: .center)
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("symbolPicker.footer")
      }
      .padding(20)
    }
    .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
      prompt: "Search symbols")
    .navigationTitle("Choose a symbol")
    .navigationBarTitleDisplayMode(.inline)
    .background(theme.themedBackground.ignoresSafeArea())
    .sheet(isPresented: $isRequesting) {
      if let requester { SymbolRequestSheet(requester: requester, onUse: onPick) }
    }
  }

  private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.karla(.headline))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
      content()
    }
  }

  private func grid(_ symbols: [SymbolCatalog.Symbol]) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: cellSize + 8), spacing: 8)], spacing: 8) {
      ForEach(symbols.map(\.id), id: \.self, content: cell)
    }
  }

  private func cell(_ id: String) -> some View {
    Button { onPick(id) } label: {
      ColorKeySymbolView(id: id, size: cellSize * 0.75, catalog: catalog)
        .frame(width: cellSize, height: cellSize)
        .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("symbolPicker.\(id)")
  }
}

/// The picker presented on its own, with Cancel.
struct SymbolPickerSheet: View {
  @Environment(\.dismiss) private var dismiss

  let recentSymbols: [String]
  var requester: SymbolRequester? = nil
  let onPick: (String) -> Void

  var body: some View {
    NavigationStack {
      SymbolPickerView(recentSymbols: recentSymbols, requester: requester, onPick: onPick)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel) { dismiss() }
          }
        }
    }
  }
}

/// First run on a page with no keys: 1-9, 0 and a-z start on; extras come from the picker.
struct ColorKeySetupSheet: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .title) private var cellSize: CGFloat = 48

  let recentSymbols: [String]
  var requester: SymbolRequester? = nil
  /// After a partial save, the choices are locked so a retry sends the same symbols.
  let hasSavedKeys: Bool
  let onSave: (_ symbols: [String]) async -> String?

  @State private var enabled = Set(SymbolCatalog.setupDefaults)
  @State private var extras: [String] = []
  @State private var isPickingExtra = false
  @State private var isSaving = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text("Turn off any symbols that aren’t on this page.")
            .font(.karla(.body))
            .foregroundStyle(theme.foreground)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: cellSize + 8), spacing: 8)], spacing: 8) {
            ForEach(SymbolCatalog.setupDefaults, id: \.self) { id in
              Toggle(isOn: binding(for: id)) {
                ColorKeySymbolView(id: id, size: cellSize * 0.6)
                  .opacity(enabled.contains(id) ? 1 : 0.35)
                  .frame(maxWidth: .infinity, minHeight: cellSize)
                  .overlay(alignment: .topTrailing) {
                    if enabled.contains(id) {
                      Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .accessibilityHidden(true)
                    }
                  }
              }
              .toggleStyle(.button)
              .disabled(isLocked)
              .accessibilityIdentifier("colorKeys.setup.\(id)")
            }
          }
          Text("More symbols")
            .font(.karla(.headline))
            .foregroundStyle(theme.foreground)
            .accessibilityAddTraits(.isHeader)
          if !extras.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cellSize + 8), spacing: 8)], spacing: 8) {
              ForEach(extras, id: \.self) { id in
                Button { extras.removeAll { $0 == id } } label: {
                  ColorKeySymbolView(id: id, size: cellSize * 0.6)
                    .frame(maxWidth: .infinity, minHeight: cellSize)
                }
                .buttonStyle(.bordered)
                .disabled(isLocked)
                .accessibilityLabel("Remove \(SymbolCatalog.bundled.accessibilityName(for: id))")
              }
            }
          }
          Button("Add symbol", systemImage: "plus") { isPickingExtra = true }
            .frame(minHeight: 44)
            .disabled(isLocked)
            .accessibilityIdentifier("colorKeys.setup.addExtra")
          if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
          NeedsConnectionHint()
        }
        .font(.karla(.body))
        .padding(20)
      }
      .background(theme.themedBackground.ignoresSafeArea())
      .navigationTitle("Set up symbols")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Skip") { dismiss() }
            .disabled(isSaving)
            .accessibilityIdentifier("colorKeys.setup.skip")
        }
        ToolbarItem(placement: .confirmationAction) {
          if isSaving {
            ProgressView().accessibilityLabel("Saving symbols")
          } else {
            Button("Save") { save() }
              .disabled(!connectionAvailable || symbols.isEmpty)
              .accessibilityIdentifier("colorKeys.setup.save")
          }
        }
      }
      .sheet(isPresented: $isPickingExtra) {
        SymbolPickerSheet(recentSymbols: recentSymbols, requester: requester) { id in
          if SymbolCatalog.setupDefaults.contains(id) {
            enabled.insert(id)
          } else if !extras.contains(id) {
            extras.append(id)
          }
          isPickingExtra = false
        }
      }
    }
    .interactiveDismissDisabled(isSaving)
  }

  private var isLocked: Bool { isSaving || hasSavedKeys }

  private var symbols: [String] {
    SymbolCatalog.setupDefaults.filter(enabled.contains) + extras
  }

  private func binding(for id: String) -> Binding<Bool> {
    Binding(get: { enabled.contains(id) }, set: { isOn in
      if isOn { enabled.insert(id) } else { enabled.remove(id) }
    })
  }

  private func save() {
    guard !isSaving else { return }
    isSaving = true
    AccessibilityNotification.Announcement("Saving symbols").post()
    Task {
      errorMessage = await onSave(symbols)
      isSaving = false
      if errorMessage == nil { dismiss() }
    }
  }
}

/// Records the color used for one symbol.
struct ColorKeyInlineEditor: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 40
  @FocusState private var focusedCode: Bool

  let model: ColorKeysModel
  let initial: ColorKeyWrite
  let id: String?
  let requester: SymbolRequester?
  @Binding var requestedKey: ColorKeyRecord?
  let onClose: () -> Void
  let onSwitch: (ColorKeyRecord) -> Void
  let onSaved: (_ saved: ColorKeyRecord, _ advance: Bool) -> Void

  @State private var draft: ColorKeyWrite
  @State private var tried: [TriedColor]
  @State private var errorMessage: String?
  @State private var showDetails = false
  @State private var isConfirmingDelete = false
  @State private var isChangingSymbol = false

  init(model: ColorKeysModel, initial: ColorKeyWrite, id: String?, requester: SymbolRequester? = nil,
    requestedKey: Binding<ColorKeyRecord?>, onClose: @escaping () -> Void,
    onSaved: @escaping (_ saved: ColorKeyRecord, _ advance: Bool) -> Void,
    onSwitch: @escaping (ColorKeyRecord) -> Void) {
    self.model = model
    self.initial = initial
    self.id = id
    self.requester = requester
    self.onSaved = onSaved
    self.onClose = onClose
    self.onSwitch = onSwitch
    _requestedKey = requestedKey
    _draft = State(initialValue: initial)
    _tried = State(initialValue: initial.tried.map { TriedColor(text: $0) })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        ColorKeySymbolView(id: draft.symbol, size: symbolSize)
        Button("Change Symbol") { isChangingSymbol = true }
          .frame(minHeight: 44)
          .accessibilityIdentifier("colorKeys.entry.changeSymbol")
      }
      TextField("Code", text: $draft.code, prompt: Text("Code"))
        .focused($focusedCode)
        .textInputAutocapitalization(.characters)
        .autocorrectionDisabled()
        .accessibilityIdentifier("colorKeys.entry.code")
      if focusedCode {
        ForEach(suggestions, id: \.self) { suggestion in
          Button { apply(suggestion) } label: {
            HStack {
              Text(suggestion.code).foregroundStyle(theme.foreground)
              Text(suggestion.colorName).foregroundStyle(theme.mutedForeground)
              Spacer()
              SwatchDot(hex: suggestion.swatch)
            }
            .frame(minHeight: 44)
          }
          .accessibilityLabel("Use \(suggestion.code) \(suggestion.colorName)")
          .accessibilityHint("Fills in the color name and swatch")
        }
      }
      TextField("Color name", text: $draft.colorName)
        .accessibilityIdentifier("colorKeys.entry.colorName")
      ColorPicker("Swatch", selection: swatch, supportsOpacity: false)
      if !draft.swatch.isEmpty {
        Button("Remove swatch", role: .destructive) { draft.swatch = "" }
      }

      DisclosureGroup("Tried first and note", isExpanded: $showDetails) {
        VStack(alignment: .leading, spacing: 8) {
          ForEach($tried) { $color in
            HStack {
              TextField("Color tried", text: $color.text)
              Button("Remove color tried", systemImage: "minus.circle", role: .destructive) {
                tried.removeAll { $0.id == color.id }
              }
              .labelStyle(.iconOnly)
              .frame(minWidth: 44, minHeight: 44)
            }
          }
          Button("Add color tried", systemImage: "plus") { tried.append(TriedColor(text: "")) }
            .disabled(tried.count >= ColorKeys.maxTried)
          TextField("Note", text: $draft.note, axis: .vertical)
            .lineLimit(3...8)
        }
        .padding(.top, 8)
      }

      if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
      NeedsConnectionHint()
      if let id, let key = model.keys.first(where: { $0.id == id }), model.key(after: key) != nil {
        Button("Save and next") { Task { await save(advance: true) } }
          .disabled(!canSave)
          .accessibilityIdentifier("colorKeys.entry.saveNext")
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { buttons }
        VStack(alignment: .leading, spacing: 8) { buttons }
      }
    }
    .textFieldStyle(.roundedBorder)
    .font(.karla(.body))
    .padding(.vertical, 12)
    .disabled(model.isSaving)
    .sheet(isPresented: $isChangingSymbol) {
      SymbolPickerSheet(recentSymbols: model.recentSymbols, requester: requester) { symbol in
        draft.symbol = symbol
        isChangingSymbol = false
      }
    }
    .confirmationDialog("Delete this color?", isPresented: $isConfirmingDelete,
      titleVisibility: .visible) {
      Button("Delete", role: .destructive) { Task { await delete() } }
    }
    .onChange(of: requestedKey?.id) {
      guard let key = requestedKey else { return }
      requestedKey = nil
      Task { await save(advance: false, switchingTo: key) }
    }
    .task { if draft.code.isEmpty { focusedCode = true } }
  }

  @ViewBuilder
  private var buttons: some View {
    Button("Save") { Task { await save(advance: false) } }
      .buttonStyle(.borderedProminent)
      .disabled(!canSave)
      .accessibilityIdentifier("colorKeys.entry.save")
    Button("Cancel", role: .cancel, action: onClose)
    if id != nil {
      Button("Delete color", role: .destructive) { isConfirmingDelete = true }
        .disabled(!canSave)
    }
  }

  /// A suggestion that matches what's already entered would change nothing.
  private var suggestions: [ColorKeySuggestion] {
    let current = ColorKeySuggestion(code: draft.code, colorName: draft.colorName, swatch: draft.swatch)
    return model.suggestions(for: draft.code).filter { $0 != current }
  }

  private var canSave: Bool { connectionAvailable && !model.isSaving }

  private var swatch: Binding<Color> {
    Binding(get: { Color(swatchHex: draft.swatch) ?? .clear },
      set: { draft.swatch = $0.swatchHex })
  }

  private func apply(_ suggestion: ColorKeySuggestion) {
    draft.code = suggestion.code
    draft.colorName = suggestion.colorName
    draft.swatch = suggestion.swatch
    focusedCode = false
  }

  private func save(advance: Bool, switchingTo next: ColorKeyRecord? = nil) async {
    guard canSave else { return }
    var write = draft
    write.tried = tried.map(\.text)
    switch await model.save(write, id: id, baseline: initial) {
    case .success(let saved):
      if let next, let current = model.keys.first(where: { $0.id == next.id }) {
        onSwitch(current)
      } else {
        onSaved(saved, advance)
      }
    case .failure(let failure): errorMessage = failure.message
    }
  }

  private func delete() async {
    guard let id else { return }
    errorMessage = await model.delete(id: id)
    if errorMessage == nil { onClose() }
  }
}

private struct TriedColor: Identifiable {
  let id = UUID()
  var text: String
}
