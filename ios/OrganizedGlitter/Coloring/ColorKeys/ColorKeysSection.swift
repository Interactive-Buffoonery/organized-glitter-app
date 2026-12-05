import SwiftUI
import UIKit

/// The editable symbol key on the Colors screen, with swatch photos under its heading.
struct ColorKeysSection<Photos: View>: View {
  @Environment(\.accountEmail) private var accountEmail
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 40

  let model: ColorKeysModel
  @Binding var entry: ColorKeyEntryTarget?
  let onEdit: (String) -> Void
  @State private var sheet: ColorKeySheet?
  @State private var copyCount = 0
  /// Prefills a symbol request, such as "Book · Page 3".
  let bookLabel: String
  @ViewBuilder let photos: Photos

  @State private var requestedKey: ColorKeyRecord?

  var body: some View {
    section
      .environment(\.symbolRequestThumbnails, model.requestThumbnails(using: protectedFiles))
      .task { await model.loadHistoryIfNeeded() }
  }

  private var requester: SymbolRequester {
    SymbolRequester(bookLabel: bookLabel, email: accountEmail, send: model.sendRequest)
  }

  private var section: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      photos
      switch model.loadState {
      case .idle where model.keys.isEmpty, .loading where model.keys.isEmpty:
        ProgressView("Loading colors…")
          .frame(maxWidth: .infinity, alignment: .leading)
      default:
        if model.loadState == .failed || model.loadState == .unavailable {
          AccessibleErrorLabel(message: "Couldn’t load colors.")
          Button("Try again") { Task { await model.load() } }
            .accessibilityIdentifier("colorKeys.retry")
        }
        if !model.keys.isEmpty || entry != nil {
          rows
          if let message = model.reorderError { AccessibleErrorLabel(message: message) }
        } else if model.loadState == .loaded {
          emptyState
        }
      }
      NeedsConnectionHint()
    }
    .sheet(item: $sheet) { sheet in
      sheetContent(sheet)
        .task { await model.loadHistoryIfNeeded() }
        .environment(\.connectionAvailable, connectionAvailable)
        .environment(\.symbolRequestThumbnails, model.requestThumbnails(using: protectedFiles))
    }
    .sensoryFeedback(.success, trigger: copyCount)
  }

  private var header: some View {
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
    return layout {
      Text("Color key")
        .font(.karla(.title3).weight(.semibold))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
      if !dynamicTypeSize.isAccessibilitySize { Spacer() }
      if !model.keys.isEmpty {
        Button("Copy", systemImage: "doc.on.doc") {
          UIPasteboard.general.string = model.copyText()
          copyCount += 1
          AccessibilityNotification.Announcement("Copied colors").post()
        }
        .frame(minHeight: 44)
        .accessibilityLabel("Copy colors")
        .accessibilityIdentifier("colorKeys.copy")
        Button("Add symbol", systemImage: "plus") {
          sheet = .picker(position: model.nextPosition)
        }
        .frame(minHeight: 44)
        .disabledWhileFormPresented(formDrawer, or: !connectionAvailable || model.isSaving || entry != nil)
        .accessibilityIdentifier("colorKeys.add")
        if model.keys.count > 1 {
          Button("Sort", systemImage: "arrow.up.arrow.down") {
            formDrawer.present(detents: [.medium, .large]) { ColorKeyReorderPanel(model: model) }
          }
          .frame(minHeight: 44)
          .disabledWhileFormPresented(formDrawer, or: !connectionAvailable || model.isSaving || entry != nil)
          .accessibilityIdentifier("colorKeys.reorder")
        }
        Text("\(model.keys.filter { !$0.code.isEmpty }.count) of \(model.keys.count) filled in")
          .font(.karla(.caption))
          .foregroundStyle(theme.pageSecondaryForeground)
      }
    }
    .font(.karla(.body))
  }

  private var emptyState: some View {
    ContentUnavailableView {
      Label("No colors yet", systemImage: "paintpalette")
    } description: {
      Text("Set up the symbols on this page, then add the color you used for each.")
    } actions: {
      Button("Set up symbols") { sheet = .setup }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("colorKeys.setup")
      Button("Add one symbol") { sheet = .picker(position: model.nextPosition) }
        .accessibilityIdentifier("colorKeys.addFirst")
    }
    .disabled(!connectionAvailable || model.isSaving)
    .frame(maxWidth: .infinity)
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(model.keys) { key in
        Group {
          if let entry, entry.recordID == key.id {
            editor(entry)
          } else {
            Button {
              if entry == nil {
                open(ColorKeyEntryTarget(write: key.write, recordID: key.id))
              } else {
                requestedKey = key
              }
            } label: {
              ColorKeyRow(key: key, symbolSize: symbolSize)
            }
            .buttonStyle(.plain)
            .disabledWhileFormPresented(formDrawer, or: model.isSaving || !connectionAvailable)
            .accessibilityHint("Edit color")
            .accessibilityIdentifier("colorKeys.row.\(key.position)")
          }
        }
        .id(key.id)
        if key.id != model.keys.last?.id { Divider() }
      }
      if let entry, entry.recordID == nil || !model.keys.contains(where: { $0.id == entry.recordID }) {
        editor(entry).id(entry.id)
      }
    }
    .padding(.horizontal, 16)
    .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
  }

  private func editor(_ target: ColorKeyEntryTarget) -> some View {
    ColorKeyInlineEditor(model: model, initial: target.write, id: target.recordID, requester: requester,
      requestedKey: $requestedKey, onClose: { entry = nil }) { saved, advance in
      if advance, let next = model.key(after: saved) {
        open(ColorKeyEntryTarget(write: next.write, recordID: next.id))
      } else {
        entry = nil
      }
    } onSwitch: { key in
      open(ColorKeyEntryTarget(write: key.write, recordID: key.id))
    }
    .id("inline-\(target.id)")
  }

  private func open(_ target: ColorKeyEntryTarget) {
    entry = target
    onEdit(target.id)
  }

  @ViewBuilder
  private func sheetContent(_ sheet: ColorKeySheet) -> some View {
    switch sheet {
    case .setup:
      ColorKeySetupSheet(recentSymbols: model.recentSymbols, requester: requester,
        hasSavedKeys: !model.keys.isEmpty) {
        symbols in await model.setUp(symbols: symbols)
      }
    case .picker(let position):
      SymbolPickerSheet(recentSymbols: model.recentSymbols, requester: requester) { symbol in
        self.sheet = nil
        open(ColorKeyEntryTarget(write: model.newKey(symbol: symbol, position: position), recordID: nil))
      }
    }
  }
}

struct ColorKeyEntryTarget: Identifiable {
  let write: ColorKeyWrite
  let recordID: String?

  var id: String { recordID ?? "new-color-key" }
}

private enum ColorKeySheet: Identifiable {
  case setup
  case picker(position: Int)

  var id: String {
    switch self {
    case .setup: "setup"
    case .picker(let position): "picker-\(position)"
    }
  }
}

/// "Sort Color Order": the page's colors with system drag handles. The order saves when the panel closes.
struct ColorKeyReorderPanel: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .title) private var symbolSize: CGFloat = 32

  let model: ColorKeysModel
  @State private var order: [ColorKeyRecord]

  init(model: ColorKeysModel) {
    self.model = model
    _order = State(initialValue: model.keys)
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(order) { key in
          ColorKeyRow(key: key, symbolSize: symbolSize)
            .accessibilityIdentifier("colorKeys.reorder.\(key.id)")
        }
        .onMove { order.move(fromOffsets: $0, toOffset: $1) }
        .listRowBackground(theme.card)
      }
      .environment(\.editMode, .constant(.active))
      .scrollContentBackground(.hidden)
      .background(theme.themedBackground.ignoresSafeArea())
      .navigationTitle("Sort Color Order")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { formDrawer.dismiss() }.accessibilityIdentifier("colorKeys.reorder.done")
        }
      }
    }
    .onDisappear { Task { await model.reorder(order) } }
  }
}

struct ColorKeyRow: View {
  @Environment(\.theme) private var theme
  let key: ColorKeyRecord
  let symbolSize: CGFloat

  var body: some View {
    HStack(spacing: 14) {
      ColorKeySymbolView(id: key.symbol, size: symbolSize)
      VStack(alignment: .leading, spacing: 2) {
        Text(key.code.isEmpty ? "No code yet" : key.code)
          .font(.karla(.headline))
          .foregroundStyle(key.code.isEmpty ? theme.mutedForeground : theme.foreground)
        if !key.colorName.isEmpty {
          Text(key.colorName)
            .font(.karla(.subheadline))
            .foregroundStyle(theme.mutedForeground)
        }
      }
      Spacer(minLength: 0)
      SwatchDot(hex: key.swatch)
    }
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .contentShape(.rect)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
  }

  private var accessibilityLabel: String {
    let symbol = SymbolCatalog.bundled.accessibilityName(for: key.symbol)
    return [symbol, key.code.isEmpty ? "No code yet" : key.code, key.colorName]
      .filter { !$0.isEmpty }.joined(separator: ", ")
  }
}

struct SwatchDot: View {
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 28
  let hex: String

  var body: some View {
    if let color = Color(swatchHex: hex) {
      Circle()
        .fill(color)
        .strokeBorder(theme.mutedForeground.opacity(0.4), lineWidth: 1)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
  }
}

extension Color {
  init?(swatchHex hex: String) {
    guard let parts = ColorKeys.swatchComponents(hex) else { return nil }
    self.init(.sRGB, red: parts.red, green: parts.green, blue: parts.blue)
  }

  /// The `#RRGGBB` form of this color in sRGB.
  var swatchHex: String {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return ColorKeys.swatchHex(red: red, green: green, blue: blue)
  }
}
