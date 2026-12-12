import SwiftUI

struct DetailHeader<Summary: View>: View {
  @Environment(\.horizontalSizeClass) private var width
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.theme) private var theme

  let model: LibraryItemDetailModel
  let photo: DetailPhoto?
  let surface: AnalyticsPhotoSurface
  let artworkLabel: String
  @ViewBuilder let summary: () -> Summary

  @Environment(\.verticalSizeClass) private var height
  @State private var narrow = false

  private var featuresPhoto: Bool {
    switch model.item {
    case .diamond(let kit): kit.image?.nonEmpty != nil
    case .page(let page): page.photos.first?.nonEmpty != nil
    case .book: false
    }
  }

  var body: some View {
    let stacked = typeSize >= .xxLarge || (featuresPhoto && (width != .regular || narrow) && height != .compact)
    let layout = stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
      : AnyLayout(HStackLayout(alignment: .center, spacing: width == .regular ? 24 : 16))
    layout {
      artwork
        .shadow(color: .black.opacity(0.14), radius: 9, y: 5)
        .photoViewer(opening: photo, library: model.library, surface: surface)
        .accessibilityIdentifier("detail.hero")
        .frame(maxWidth: stacked && featuresPhoto ? .infinity : nil)
      VStack(alignment: .leading, spacing: 5) {
        summary()
      }
      .font(.karla(.subheadline))
      .foregroundStyle(theme.pageSecondaryForeground)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: Bool.self) { $0.size.width < 640 } action: { narrow = $0 }
  }

  @ViewBuilder
  private var artwork: some View {
    if featuresPhoto {
      let maxHeight: CGFloat = height == .compact ? 184 : typeSize.isAccessibilitySize ? 230 :
        width == .regular ? 416 : 380
      let maxWidth: CGFloat = height == .compact ? 216 : width == .regular ? 320 : .infinity
      RemoteArtwork(url: photo?.url, maxPixelDimension: 1248) { phase in
        switch phase {
        case .success(let image):
          image.resizable().scaledToFit()
            .clipShape(.rect(cornerRadius: Theme.Radius.medium))
            .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(artworkLabel)
        case .empty where photo != nil:
          theme.muted
            .aspectRatio(4 / 5, contentMode: .fit)
            .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            .clipShape(.rect(cornerRadius: Theme.Radius.medium))
        default:
          GeneratedCover(item: model.item)
            .aspectRatio(4 / 5, contentMode: .fit)
            .frame(maxWidth: maxWidth, maxHeight: maxHeight)
            .clipShape(.rect(cornerRadius: Theme.Radius.medium))
        }
      }
    } else {
      CoverArtwork(
        item: model.item, url: photo?.url, maxPixelDimension: 900,
        loadedAccessibilityLabel: artworkLabel)
        .frame(width: width == .regular && !narrow ? 188 : typeSize >= .xxLarge ? 148 : 116)
    }
  }
}

struct DetailShortcuts<Status: View, Photos: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var narrow = false
  let hasArtwork: Bool
  @ViewBuilder let status: () -> Status
  @ViewBuilder let photos: () -> Photos

  var body: some View {
    let vertical = typeSize >= .xxLarge || !hasArtwork || narrow
    let layout = vertical
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
    layout {
      status()
      if !vertical { Spacer(minLength: 0) }
      photos()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: Bool.self) { $0.size.width < 300 } action: { narrow = $0 }
  }
}

/// Status as a menu button: the current value is the label, the choices check-mark it.
struct DetailStatusMenu<Status: RecordStatus>: View {
  let current: String
  let model: LibraryItemDetailModel
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  var body: some View {
    DetailStatusPicker<Status>(
      current: current, kind: model.item.localRecordKey.kind,
      hasDate: model.item.completionDate?.nonEmpty != nil,
      isDisabled: model.isMutating || model.unresolvedWriteState != nil,
      revision: model.statusSaveRevision, save: save)
  }

  private func save(_ status: String) {
    Task {
      let changed = await model.setStatus(status)
      if changed || (model.unresolvedStatusWrite && model.unresolvedWriteState == .refreshed) {
        await onCollectionChanged()
      }
    }
  }
}

struct DetailStatusPicker<Status: RecordStatus>: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pendingStatus: String?

  let current: String
  let kind: LocalRecordKind
  let hasDate: Bool
  let isDisabled: Bool
  var revision = 0
  var pageNumber: Int?
  let save: (String) -> Void

  var body: some View {
    let palette = DetailStatusAppearance.palette(for: current, colorScheme: colorScheme)
    Menu {
      Picker(
        "Status",
        selection: Binding(get: { current }, set: { select($0) })
      ) {
        ForEach(Status.allCases, id: \.rawValue) { status in
          Label(status.label, systemImage: status.systemImage)
            .tag(status.rawValue)
        }
      }
    } label: {
      HStack(spacing: 6) {
        Label {
          Text(Status.label(for: current))
        } icon: {
          if reduceMotion {
            Image(systemName: Status.systemImage(for: current))
          } else {
            Image(systemName: Status.systemImage(for: current))
              .symbolEffect(.bounce, options: .nonRepeating, value: revision)
          }
        }
        .labelStyle(.titleAndIcon)
        Image(systemName: "chevron.down")
          .font(.karla(.caption).weight(.semibold))
          .accessibilityHidden(true)
      }
      .font(.karla(pageNumber == nil ? .subheadline : .footnote).weight(.semibold))
      .foregroundStyle(palette.foreground)
      .padding(.horizontal, pageNumber == nil ? 14 : 10)
      .padding(.vertical, 7)
      .background(palette.background, in: .capsule)
      .fixedSize(horizontal: false, vertical: true)
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .sensoryFeedback(.success, trigger: revision)
    .disabledWhileFormPresented(
      formDrawer, or: isDisabled)
    .accessibilityLabel(pageNumber.map { "Change status for page \($0)" } ?? "Status")
    .accessibilityValue(Status.label(for: current))
    .accessibilityIdentifier(pageNumber.map { "detail.book.pageStatus.\($0)" } ?? "detail.status")
    .confirmCompletionStatus($pendingStatus, kind: kind, onChange: saveIfAvailable)
    .onChange(of: formDrawer.isPresenting) { _, isPresenting in
      if isPresenting { pendingStatus = nil }
    }
  }

  private func select(_ status: String) {
    guard !formDrawer.isPresenting else { return }
    if CompletionLifecycle.needsConfirmation(
      from: current, to: status, hasDate: hasDate)
    {
      pendingStatus = status
    } else {
      saveIfAvailable(status)
    }
  }

  private func saveIfAvailable(_ status: String) {
    guard !formDrawer.isPresenting, !isDisabled else { return }
    save(status)
  }
}

struct CompletionStatusPicker<Status: RecordStatus>: View {
  @Binding var status: String
  let savedStatus: String
  let completionDate: Date?
  let savedDate: Date?
  let kind: LocalRecordKind
  @State private var pendingStatus: String?

  private var hasNewDate: Bool {
    completionDate != nil && !DetailDateOnly.sameDay(completionDate, savedDate)
  }

  var body: some View {
    let displayed = CompletionLifecycle.status(status, hasNewDate: hasNewDate)
    Picker("Status", selection: Binding(get: { displayed }, set: select)) {
      ForEach(Status.allCases, id: \.rawValue) { option in
        Text(option.label).tag(option.rawValue)
      }
    }
    .accessibilityValue(Status.label(for: displayed))
    .accessibilityIdentifier("editor.status")
    .confirmCompletionStatus($pendingStatus, kind: kind) { status = $0 }
    if hasNewDate, displayed == "completed" {
      Text("Clear the new completion date to choose another status.")
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
  }

  private func select(_ next: String) {
    if !hasNewDate, savedStatus == "completed",
      CompletionLifecycle.needsConfirmation(from: status, to: next, hasDate: completionDate != nil)
    {
      pendingStatus = next
    } else {
      status = next
    }
  }
}

private extension View {
  func confirmCompletionStatus(
    _ pendingStatus: Binding<String?>, kind: LocalRecordKind,
    onChange: @escaping (String) -> Void
  ) -> some View {
    let isPresented = Binding(
      get: { pendingStatus.wrappedValue != nil },
      set: { if !$0 { pendingStatus.wrappedValue = nil } })
    return alert("Change from Completed?", isPresented: isPresented, presenting: pendingStatus.wrappedValue) { status in
      Button("Keep Completed", role: .cancel) {}
      Button("Change status") { onChange(status) }
    } message: { _ in
      let subject = kind.subject
      let ending = kind == .project ? " and this \(subject) still counts as finished." : "."
      Text("Did you mean to change this \(subject)'s status? The completion date will be kept" + ending)
    }
  }
}

/// Soft status pairs follow the web app's status color families.
enum DetailStatusAppearance {
  static func palette(
    for status: String, colorScheme: ColorScheme
  ) -> (foreground: Color, background: Color) {
    let (light, lightBackground, dark, darkBackground): (UInt32, UInt32, UInt32, UInt32) =
      switch status {
      case "wishlist", "destashed": (0x9F1239, 0xFFE4E6, 0xFFE4E6, 0x6B2138)
      case "purchased": (0x075985, 0xE0F2FE, 0xD9F2FF, 0x164E63)
      case "stash", "in_stash": (0x9A3412, 0xFFEDD5, 0xFFEDD5, 0x7C2D12)
      case "kitted", "palette_chosen": (0x115E59, 0xCCFBF1, 0xCCFBF1, 0x134E4A)
      case "progress", "in_progress": (0x6B21A8, 0xEAD7FF, 0xF3E8FF, 0x581C87)
      case "onhold", "on_hold": (0x92400E, 0xFEF3C7, 0xFEF3C7, 0x78350F)
      case "completed": (0x065F46, 0xD1FAE5, 0xD1FAE5, 0x064E3B)
      default: (0x374151, 0xE5E7EB, 0xE5E7EB, 0x374151)
      }
    return colorScheme == .dark
      ? (Color(hex: dark), Color(hex: darkBackground))
      : (Color(hex: light), Color(hex: lightBackground))
  }

  /// A dot or symbol beside a label. Dark foregrounds are near white for
  /// text on a tinted pill, so dark mode uses the family's mid tone.
  static func hue(for status: String, colorScheme: ColorScheme) -> Color {
    guard colorScheme == .dark else { return palette(for: status, colorScheme: .light).foreground }
    let hex: UInt32 =
      switch status {
      case "wishlist", "destashed": 0xFB7185
      case "purchased": 0x38BDF8
      case "stash", "in_stash": 0xFB923C
      case "kitted", "palette_chosen": 0x2DD4BF
      case "progress", "in_progress": 0xC084FC
      case "onhold", "on_hold": 0xFBBF24
      case "completed": 0x34D399
      default: 0x9CA3AF
      }
    return Color(hex: hex)
  }
}

struct DetailStatusRecovery: View {
  let model: LibraryItemDetailModel
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  var body: some View {
    if let message = model.editErrorMessage {
      AccessibleErrorLabel(message: message)
    }
    if model.unresolvedStatusWrite {
      VStack(alignment: .leading, spacing: 8) {
        if let message = model.mutationErrorMessage {
          AccessibleErrorLabel(message: message)
        }
        switch model.unresolvedWriteState {
        case .needsRefresh:
          Button("Refresh status") {
            Task {
              if await model.refreshUnresolvedWriteStatus() {
                await onCollectionChanged()
              }
            }
          }
          .disabled(model.isMutating)
          .accessibilityIdentifier("detail.status.refresh")
        case .refreshed:
          Button("Done reviewing status") {
            Task { await model.clearUnresolvedWriteRecovery() }
          }
          .accessibilityIdentifier("detail.status.reviewed")
        case nil:
          EmptyView()
        }
      }
      .buttonStyle(.bordered)
    }
  }
}

struct DetailSpec: Identifiable {
  struct Choice {
    struct Option {
      let value: String
      let label: String
    }

    let title: String
    let options: [Option]
    let selection: String
    let onSelect: (String) -> Void
  }

  let title: String
  let value: String
  let caption: String?
  let accessibilityValue: String
  /// Non-empty makes the cell a menu of inline pickers, like the status menu.
  var choices: [Choice] = []

  var id: String { title }
}

/// App Store-style info row. Falls back to labeled rows at accessibility sizes.
struct DetailSpecStrip: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let specs: [DetailSpec]
  var isDisabled = false

  var body: some View {
    if dynamicTypeSize >= .xxLarge {
      DetailMetadataCard {
        ForEach(specs) { spec in
          let value = [spec.value, spec.caption].compactMap { $0 }.joined(separator: ", ")
          if spec.choices.isEmpty {
            DetailMetadataRow(label: spec.title.capitalized, value: value)
          } else {
            DetailMetadataRow(label: spec.title.capitalized, combinesChildren: false) {
              choiceMenu(spec) {
                valueLabel(value, isEditable: true)
                  .foregroundStyle(theme.pageAction)
              }
            }
          }
        }
      }
    } else {
      HStack(alignment: .top, spacing: 0) {
        ForEach(Array(specs.enumerated()), id: \.element.id) { index, spec in
          if index > 0 {
            Divider().frame(height: 44)
          }
          if spec.choices.isEmpty {
            cell(spec)
          } else {
            choiceMenu(spec) { cell(spec) }
          }
        }
      }
      .padding(.vertical, 12)
      .overlay(alignment: .top) { Divider() }
      .overlay(alignment: .bottom) { Divider() }
      .accessibilityElement(children: .contain)
    }
  }

  private func cell(_ spec: DetailSpec) -> some View {
    VStack(spacing: 2) {
      Text(spec.title)
        .font(.karla(.footnote).weight(.medium))
        .foregroundStyle(theme.pageSecondaryForeground)
      valueLabel(spec.value, isEditable: !spec.choices.isEmpty)
        .font(.karla(.headline))
        .foregroundStyle(theme.foreground)
      if let caption = spec.caption {
        Text(caption)
          .font(.karla(.caption))
          .foregroundStyle(theme.pageSecondaryForeground)
      }
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, minHeight: 44)
    .contentShape(.rect)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spec.title.capitalized)
    .accessibilityValue(spec.accessibilityValue)
  }

  private func valueLabel(_ value: String, isEditable: Bool) -> some View {
    HStack(spacing: 3) {
      Text(value)
      if isEditable {
        Image(systemName: "chevron.down")
          .font(.karla(.caption2).weight(.bold))
          .foregroundStyle(theme.pageAction)
          .accessibilityHidden(true)
      }
    }
  }

  private func choiceMenu<Label: View>(
    _ spec: DetailSpec, @ViewBuilder label: () -> Label
  ) -> some View {
    Menu {
      ForEach(spec.choices, id: \.title) { choice in
        Picker(
          choice.title,
          selection: Binding(
            get: { choice.selection },
            set: { value in
              guard !formDrawer.isPresenting, !isDisabled else { return }
              choice.onSelect(value)
            }
          )
        ) {
          ForEach(choice.options, id: \.value) { option in
            Text(option.label).tag(option.value)
          }
        }
        .pickerStyle(.inline)
      }
    } label: {
      label()
    }
    .buttonStyle(.plain)
    .disabledWhileFormPresented(formDrawer, or: isDisabled)
    .accessibilityLabel(spec.title.capitalized)
    .accessibilityValue(spec.accessibilityValue)
    .accessibilityHint("Opens choices")
    .accessibilityIdentifier("detail.spec.\(spec.title.lowercased())")
  }
}

/// A title that becomes a text field when tapped, saved through `updateFields`.
/// `value` is the stored field; `placeholder` is shown while it is empty.
struct DetailInlineTitle: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.theme) private var theme

  let value: String
  var placeholder = ""
  let field: String
  let label: String
  var allowsEmpty = false
  let model: LibraryItemDetailModel
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  @State private var draft = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    if model.isEditingTitle {
      TextField(label, text: $draft, prompt: Text(placeholder.nonEmpty ?? label))
        .font(.karla(.title2).bold())
        .foregroundStyle(theme.foreground)
        .disabledWhileFormPresented(
          formDrawer, or: model.isMutating || model.unresolvedWriteState != nil)
        .focused($isFocused)
        .submitLabel(.done)
        .onSubmit(commit)
        .onChange(of: isFocused) { _, focused in
          if !focused { commit() }
        }
        .onAppear { isFocused = true }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
        .accessibilityLabel(label)
        .accessibilityIdentifier("detail.title.field")
    } else {
      Button {
        draft = value
        model.isEditingTitle = true
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(value.nonEmpty ?? placeholder)
            .font(.karla(.title2).bold())
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(theme.foreground)
          Image(systemName: "pencil")
            .font(.karla(.body).weight(.semibold))
            .foregroundStyle(theme.pageAction)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabledWhileFormPresented(
        formDrawer, or: model.isMutating || model.unresolvedWriteState != nil)
      .accessibilityLabel(value.nonEmpty ?? placeholder)
      .accessibilityHint("Double-tap to change the \(label.lowercased())")
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("detail.title")
    }
  }

  private func commit() {
    guard model.isEditingTitle, !formDrawer.isPresenting else { return }
    model.isEditingTitle = false
    guard !model.isMutating, model.unresolvedWriteState == nil else { return }
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != value, allowsEmpty || !trimmed.isEmpty else { return }
    saveDetailChange(
      { await model.updateFields([field: trimmed]) },
      onCollectionChanged: onCollectionChanged)
  }
}

@MainActor
func saveDetailChange(
  _ write: @escaping @MainActor () async -> Bool,
  onCollectionChanged: @escaping @MainActor @Sendable () async -> Void
) {
  Task {
    if await write() {
      await onCollectionChanged()
    }
  }
}

/// The load failure message with a retry, shared by the detail screens.
struct DetailLoadError: View {
  let model: LibraryItemDetailModel

  var body: some View {
    if let errorMessage = model.errorMessage {
      VStack(alignment: .leading, spacing: 12) {
        AccessibleErrorLabel(message: errorMessage)
        Button("Try again") {
          Task { await model.load() }
        }
      }
    }
  }
}
