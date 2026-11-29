import SwiftUI

struct AccountCraftToggles: View {
  let preferences: AccountPreferencesModel

  var body: some View {
    Toggle(
      "Diamond painting",
      isOn: verticalBinding(\.diamondPainting)
    )
    .disabled(preferences.isBusy || (preferences.verticals.diamondPainting && !preferences.verticals.coloringBooks))
    .accessibilityLabel("Enable diamond painting")

    Toggle(
      "Coloring",
      isOn: verticalBinding(\.coloringBooks)
    )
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
  @Environment(\.connectionAvailable) private var online
  @AppStorage private var seenRelease: String
  @State private var destination: Introduction?

  private static let release = "native-library-journals-1"

  private enum Introduction: String, Identifiable {
    case crafts = "Choose your crafts"
    case release = "What’s new"
    var id: Self { self }
  }

  init(model: AppModel, preferences: AccountPreferencesModel, library: LibrarySession) {
    self.model = model
    self.preferences = preferences
    self.library = library
    _seenRelease = AppStorage(wrappedValue: "", "home.seenRelease." + library.scope.storageKey)
  }

  private var available: Introduction? {
    switch preferences.user.coloringWalkthroughSeen {
    case false: .crafts
    case true where seenRelease != Self.release: .release
    default: nil
    }
  }

  var body: some View {
    VStack {
      if let available {
        Button(available.rawValue) { destination = available }
          .buttonStyle(.bordered)
          .padding(.vertical, 4)
      }
    }
    .sheet(item: $destination) { item in
      NavigationStack {
        Form {
          if item == .crafts {
            Section("Your library") {
              Text("Track diamond paintings and coloring books from your wishlist through completion. Each coloring book has pages with their own photos and progress notes.")
            }
            Section("Track these crafts") {
              AccountCraftToggles(preferences: preferences)
                .disabled(!online || preferences.errorMessage != nil)
              if !online { NeedsConnectionHint() }
            }
            if let message = preferences.errorMessage {
              Section {
                AccessibleErrorLabel(message: message)
                Button("Reload account settings") { Task { await preferences.load() } }
                  .disabled(!online || preferences.isBusy)
              }
            }
          } else {
            Section("In your library") {
              Label("Track diamond paintings and coloring books together.", systemImage: "books.vertical")
              Label("Add photos and progress notes as you work.", systemImage: "photo")
              Label("Save marker codes for mystery coloring pages.", systemImage: "paintpalette")
              Label("Choose where to show your crafting streak in Account.", systemImage: "flame")
            }
            NavigationLink("Send feedback") { AccountFeedbackView(appModel: model, library: library) }
          }
        }
        .navigationTitle(item.rawValue)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
              if item == .release {
                seenRelease = Self.release
                destination = nil
              } else {
                Task {
                  if await preferences.finishWalkthrough(appModel: model, library: library) { destination = nil }
                }
              }
            }
            .disabled(item == .crafts && (!online || preferences.isBusy))
          }
        }
      }
    }
  }
}
