import SwiftUI

struct AccountCraftToggles: View {
  let preferences: AccountPreferencesModel

  var body: some View {
    Toggle(isOn: verticalBinding(\.diamondPainting)) {
      Label("Diamond paintings", systemImage: LibrarySection.diamonds.systemImage)
    }
    .disabled(preferences.isBusy || (preferences.verticals.diamondPainting && !preferences.verticals.coloringBooks))
    .accessibilityLabel("Enable diamond painting")

    Toggle(isOn: verticalBinding(\.coloringBooks)) {
      Label("Coloring books", systemImage: LibrarySection.books.systemImage)
    }
    .disabled(preferences.isBusy || (preferences.verticals.coloringBooks && !preferences.verticals.diamondPainting))
    .accessibilityLabel("Enable coloring")
  }

  private func verticalBinding(_ keyPath: WritableKeyPath<VerticalPreferences, Bool>) -> Binding<Bool> {
    Binding(
      get: { preferences.verticals[keyPath: keyPath] },
      set: { enabled in
        var next = preferences.verticals
        next[keyPath: keyPath] = enabled
        Task { _ = await preferences.updateVerticals(next) }
      }
    )
  }
}

struct HomeIntroduction: View {
  let model: AppModel
  let preferences: AccountPreferencesModel
  let library: LibrarySession
  let isHomeVisible: Bool
  @Environment(\.connectionAvailable) private var online
  @Environment(\.theme) private var theme
  @AppStorage private var seenRelease: String
  @State private var destination: Introduction?
  @State private var offeredWelcome = false

  private static let release = "native-albums-and-notes-1"

  private enum Introduction: String, Identifiable {
    case crafts = "Choose your crafts"
    case release = "What’s new"
    var id: Self { self }
  }

  init(
    model: AppModel, preferences: AccountPreferencesModel, library: LibrarySession,
    isHomeVisible: Bool
  ) {
    self.model = model
    self.preferences = preferences
    self.library = library
    self.isHomeVisible = isHomeVisible
    _seenRelease = AppStorage(wrappedValue: "", "home.seenRelease." + library.scope.storageKey)
  }

  private var available: Introduction? {
    switch preferences.user.coloringWalkthroughSeen {
    case false: .crafts
    case true where seenRelease != Self.release: .release
    default: nil
    }
  }

  private var canWelcome: Bool {
    available == .crafts && isHomeVisible && online && preferences.hasLoadedSettings
      && !preferences.isBusy && preferences.errorMessage == nil
  }

  var body: some View {
    Group {
      if let available {
        HStack(spacing: 12) {
          Button {
            destination = available
          } label: {
            Label(available.rawValue, systemImage: available == .crafts ? "checklist" : "sparkles")
              .font(.karla(.headline))
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .contentShape(.rect)
          }
          if available == .release {
            Button("Dismiss What’s new", systemImage: "xmark") { seenRelease = Self.release }
              .labelStyle(.iconOnly)
              .frame(width: 44, height: 44)
          }
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.pageAction)
      }
    }
    .onChange(of: canWelcome, initial: true) { _, ready in
      guard ready, !offeredWelcome, destination == nil else { return }
      offeredWelcome = true
      destination = .crafts
    }
    .sheet(item: $destination, onDismiss: {
      // Closing the welcome sheet also counts as seeing it. A failed write
      // leaves the entry point on Home for the next time we’re online.
      guard offeredWelcome, canWelcome else { return }
      Task { _ = await preferences.finishWalkthrough(appModel: model, library: library) }
    }) { item in
      NavigationStack {
        if item == .crafts {
          welcome
        } else {
          releaseNotes
        }
      }
      .presentationDragIndicator(.visible)
    }
  }

  private var welcome: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        Text("Welcome to Organized Glitter!")
          .font(.caveat(size: 44))
          .accessibilityAddTraits(.isHeader)
        Text("Keep your kits and books in Library. Add photos as you work and look back at your progress in Notes.")
          .font(.karla(.body))
        Text("What do you want to track?")
          .font(.karla(.title3).weight(.bold))
          .accessibilityAddTraits(.isHeader)
        VStack(spacing: 12) {
          AccountCraftToggles(preferences: preferences)
            .disabled(!online || !preferences.hasLoadedSettings || preferences.errorMessage != nil)
        }
        .font(.karla(.body).weight(.semibold))
        .foregroundStyle(theme.cardForeground)
        .padding(18)
        .background(theme.card, in: .rect(cornerRadius: 18))
        Text("You can change this anytime in Account.")
          .font(.karla(.subheadline))
        if !online {
          NeedsConnectionHint()
        } else if let message = preferences.errorMessage {
          AccessibleErrorLabel(message: message)
          Button("Reload account settings") { Task { await preferences.load() } }
            .disabled(preferences.isBusy)
        } else if !preferences.hasLoadedSettings {
          ProgressView("Loading your crafts…")
        }
        Button {
          Task {
            if await preferences.finishWalkthrough(appModel: model, library: library) {
              destination = nil
            }
          }
        } label: {
          Text("Get started").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(theme.primary)
        .foregroundStyle(theme.primaryForeground)
        .disabled(!online || preferences.isBusy || !preferences.hasLoadedSettings || preferences.errorMessage != nil)
      }
      .foregroundStyle(theme.foreground)
      .frame(maxWidth: 520, alignment: .leading)
      .padding(24)
      .frame(maxWidth: .infinity)
    }
    .background { theme.themedBackground.ignoresSafeArea() }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Close welcome", systemImage: "xmark") { destination = nil }
          .labelStyle(.iconOnly)
          .disabled(preferences.isSaving)
      }
    }
    .onAppear {
      offeredWelcome = true
      seenRelease = Self.release
    }
    .interactiveDismissDisabled(preferences.isSaving)
  }

  private var releaseNotes: some View {
    Form {
      Section {
        Label("Browse progress photos in Notes and tap one to read the full entry.", systemImage: "square.grid.2x2")
        Label("Keep previous covers in each kit’s album.", systemImage: "photo.stack")
        Label("See the kits and pages you finished each month in Stats.", systemImage: "chart.bar")
      }
      .listRowBackground(theme.card)
      NavigationLink("Send feedback") { AccountFeedbackView(appModel: model, library: library) }
        .listRowBackground(theme.card)
    }
    .themedScrollBackground()
    .navigationTitle("What’s new")
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Done") {
          seenRelease = Self.release
          destination = nil
        }
      }
    }
  }
}
