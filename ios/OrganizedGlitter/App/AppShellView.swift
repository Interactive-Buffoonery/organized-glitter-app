import SwiftUI
import UIKit

enum AppTab: Hashable {
  case home
  case account
  case library
  case craft(LibrarySection)
  case shelf(LibrarySection, status: String)
  case notes
  case search

  var librarySection: LibrarySection? {
    switch self {
    case .craft(let section), .shelf(let section, _): section
    case .home, .account, .library, .notes, .search: nil
    }
  }

  func sidebarAnalytics(from previous: AppTab) -> [SidebarAnalyticsAction] {
    guard self != previous, let section = librarySection else { return [] }
    var actions: [SidebarAnalyticsAction] = []
    if previous.librarySection != section {
      actions.append(SidebarAnalyticsAction(event: .craftChanged,
        recordType: section.analyticsCollection))
    }
    switch self {
    case .shelf:
      actions.append(SidebarAnalyticsAction(event: section.filterAnalyticsEvent,
        recordType: section.analyticsCollection, filterActive: true))
    case .craft:
      if case .shelf(let previousSection, _) = previous, previousSection == section {
        actions.append(SidebarAnalyticsAction(event: section.filterAnalyticsEvent,
          recordType: section.analyticsCollection, filterActive: false))
      }
    case .home, .account, .library, .notes, .search:
      break
    }
    return actions
  }
}

struct SidebarAnalyticsAction: Equatable {
  let event: AnalyticsEvent
  let recordType: String
  var filterActive: Bool? = nil
}

struct AppShellView: View {
  let model: AppModel
  let client: PocketBaseClient
  let user: UserRecord
  let library: LibrarySession

  @AppStorage private var craftingStreakModeValue: String

  @Environment(\.scenePhase) private var scenePhase

  @Environment(\.horizontalSizeClass) private var sizeClass

  @State private var selectedTab: AppTab = .home
  @State private var notesLogEditor: LibraryItemDetailModel?
  @State private var notesPath: [LibraryItem] = []
  @State private var homePath: [LibraryItem] = []
  @State private var homeLogEditor: LibraryItemDetailModel?
  @State private var homePendingLoggedItemID: LibraryItem.ID?
  @State private var homeRevealedLoggedItemID: LibraryItem.ID?
  @State private var homeRefreshGeneration = 0
  @State private var isShowingAccount = false
  @State private var libraryRefresh = LibraryRefresh()
  @State private var libraryRequest: LibraryRequest?
  @State private var accountPreferences: AccountPreferencesModel
  @State private var protectedFiles: ProtectedFileAccess
  @State private var connectivity = Connectivity()
  @State private var lastAnnouncedSyncMessage: String?
  @State private var formDrawer = FormDrawer()

  init(model: AppModel, client: PocketBaseClient, user: UserRecord, library: LibrarySession) {
    self.model = model
    self.client = client
    self.user = user
    self.library = library
    _craftingStreakModeValue = AppStorage(
      wrappedValue: CraftingStreak.migrateMode(userID: user.id),
      CraftingStreak.modeKey(userID: user.id))
    _protectedFiles = State(initialValue: ProtectedFileAccess(client: client))
    _accountPreferences = State(
      initialValue: AccountPreferencesModel(
        client: client,
        user: user,
        onUserRefresh: model.replaceSignedInUser,
        onAnalyticsConsentUnknown: model.pauseAnalyticsUntilAccountRefresh,
        onAnalyticsLocalPauseChanged: { model.setAnalyticsLocallyPaused($0, accountID: user.id) },
        analytics: model.analytics
      ))
  }

  private var shouldPollAnalyticsPreference: Bool {
    scenePhase == .active && connectivity.connectionAvailable && model.analytics.isCollecting
  }

  var body: some View {
    TabView(selection: tabSelection) {
      Tab("Home", systemImage: "house", value: .home) {
        tabContent(NavigationStack(path: $homePath) {
          OverviewView(
            library: library, verticals: accountPreferences.verticals,
            logEditor: $homeLogEditor,
            loggedItemID: homeRevealedLoggedItemID,
            refreshGeneration: homeRefreshGeneration,
            craftingStreak: craftingStreakMode.wrappedValue == .home ? streakView(for: .home) : nil,
            introduction: HomeIntroduction(
              model: model, preferences: accountPreferences, library: library,
              isHomeVisible: selectedTab == .home && homePath.isEmpty && !isShowingAccount
                && !model.hasPendingAccountEmailLink && !formDrawer.isPresenting),
            onLibraryRequest: openLibrary,
            onCreated: { item in
              libraryRefresh.bump()
              homePath.append(item)
            },
            onSessionExpired: { await model.expireSession() }
          )
          .navigationDestination(isPresented: isShowingAccount(in: .regular)) { accountView }
          .toolbar {
            ToolbarItem(placement: .topBarLeading) {
              Button("Account", systemImage: "person.crop.circle") {
                isShowingAccount = true
              }
              .accessibilityIdentifier("account.open")
            }
            ToolbarItem(placement: .topBarTrailing) {
              CreateMenu(
                library: library,
                verticals: accountPreferences.verticals,
                onRefresh: { libraryRefresh.bump() },
                onSaved: { _ in libraryRefresh.bump() },
                onAddNote: presentNoteTargetPicker
              )
            }
          }
        }
        .progressNoteDrawer(editor: $homeLogEditor, onDismiss: {
          homeRevealedLoggedItemID = homePendingLoggedItemID
          homePendingLoggedItemID = nil
        }) { editor in
          if editor.lastAddedProgressNoteID != nil {
            homePendingLoggedItemID = editor.item.id
          } else {
            homeRefreshGeneration += 1
          }
        }
        .onChange(of: homeLogEditor == nil) { _, isDismissed in
          if !isDismissed { homeRevealedLoggedItemID = nil }
        })
      }

      // ponytail: iPad lists each craft and its shelves as sidebar rows so
      // Library never nests a second sidebar; compact width keeps one Library
      // tab with a craft picker. `defaultVisibility(_:for:)` doesn't hide tabs
      // on iPhone.
      if sizeClass == .regular {
        Tab("Account", systemImage: "person.crop.circle", value: .account) {
          tabContent(NavigationStack { accountView })
        }
        .defaultVisibility(.hidden, for: .tabBar)

        ForEach(LibrarySection.available(for: accountPreferences.verticals)) { section in
          craftSidebarSection(section)
        }
      } else {
        Tab("Library", systemImage: "rectangle.grid.2x2", value: .library) {
          tabContent(library(.browse))
        }
      }

      Tab("Notes", systemImage: "note.text", value: .notes) {
        tabContent(NavigationStack(path: $notesPath) {
          NotesFeedView(
            library: library,
            verticals: accountPreferences.verticals,
            craftingStreak: craftingStreakMode.wrappedValue == .notes ? streakView(for: .notes) : nil,
            onAddNote: { presentNoteTargetPicker(initialDay: nil, source: $0) },
            openItem: { notesPath.append($0) }
          )
          .navigationDestination(for: LibraryItem.self) { item in
            LibraryItemDetailDestination(
              item: item,
              library: library,
              logEditor: $notesLogEditor,
              onCollectionChanged: { libraryRefresh.bump() },
              onEditPageCount: { book in
                formDrawer.presentPageCountEditor(book: book, library: library)
              }
            )
          }
        }
        .progressNoteDrawer(editor: $notesLogEditor) { _ in libraryRefresh.bump() })
      }

      Tab("Search", systemImage: "magnifyingglass", value: .search) {
        tabContent(library(.search))
      }
    }
    .tabViewStyle(.sidebarAdaptable)
    .onChange(of: selectedTab, initial: true) { _, tab in
      let screen: String = switch tab {
      case .home: "home"
      case .account: "account"
      case .library, .craft: "library"
      case .shelf: "shelf"
      case .notes: "notes"
      case .search: "search"
      }
      model.analytics.capture(.screenViewed, properties: ["screen": screen])
    }
    .onChange(of: isShowingAccount) { _, presented in
      if presented { model.analytics.capture(.screenViewed, properties: ["screen": "account"]) }
    }
    .formDrawerHost(formDrawer, emailLinkWaiting: model.hasPendingAccountEmailLink)
    .onChange(of: formDrawer.isPresenting && sizeClass != .regular, initial: true) { _, presented in
      model.setEditorSheetPresented(presented)
    }
    .onChange(of: sizeClass) { _, sizeClass in
      switch (sizeClass, selectedTab) {
      case (.regular, .library):
        if let first = LibrarySection.available(for: accountPreferences.verticals).first {
          selectedTab = .craft(first)
        }
      case (.compact, .craft), (.compact, .shelf):
        selectedTab = .library
      case (.compact, .account):
        selectedTab = .home
        isShowingAccount = true
      default:
        break
      }
    }
    .onChange(of: syncAnnouncement, initial: true) { _, announcement in
      guard let announcement else {
        lastAnnouncedSyncMessage = nil
        return
      }
      guard announcement != lastAnnouncedSyncMessage else { return }
      lastAnnouncedSyncMessage = announcement
      if UIAccessibility.isVoiceOverRunning {
        UIAccessibility.post(notification: .announcement, argument: announcement)
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        Task {
          await accountPreferences.refreshAnalyticsPreference()
          await library.requestPassiveRefresh(.activation)
        }
      }
    }
    .onChange(of: connectivity.connectionAvailable) { _, available in
      if available, scenePhase == .active {
        Task { await accountPreferences.refreshAnalyticsPreference() }
      }
    }
    .onChange(of: library.generation) { _, _ in libraryRefresh.bump() }
    .environment(\.noteDefaultTimeZone, accountTimeZone)
    .environment(\.pocketBaseClient, client)
    .environment(\.protectedFiles, protectedFiles)
    .environment(\.connectionAvailable, connectivity.connectionAvailable)
    .environment(\.accountEmail, accountPreferences.user.email ?? "")
    .task(id: user.id) { await protectedFiles.run() }
    .task { await accountPreferences.load() }
    .task(id: shouldPollAnalyticsPreference) {
      guard shouldPollAnalyticsPreference else { return }
      await accountPreferences.pollAnalyticsPreference(while: { shouldPollAnalyticsPreference })
    }
    .task { await library.requestPassiveRefresh(.initial) }
    .task { await library.monitorConnectivity() }
    .task { await connectivity.monitor() }
    .onChange(of: model.hasPendingAccountEmailLink) { _, pending in
      if pending && sizeClass == .compact { isShowingAccount = false }
    }
    .sheet(isPresented: isShowingAccount(in: .compact), onDismiss: {
      model.setAccountSheetPresented(false)
    }) {
      NavigationStack {
        accountView
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { isShowingAccount = false }
            }
          }
      }
      .environment(\.connectionAvailable, connectivity.connectionAvailable)
      .environment(\.pocketBaseClient, client)
      .environment(\.protectedFiles, protectedFiles)
      .onAppear { model.setAccountSheetPresented(true) }
    }
  }

  private var accountTimeZone: TimeZone {
    accountPreferences.user.timezone.flatMap { TimeZone(identifier: $0) } ?? .autoupdatingCurrent
  }

  private var craftingStreakMode: Binding<CraftingStreakMode> {
    Binding(
      get: { CraftingStreakMode(rawValue: craftingStreakModeValue) ?? .off },
      set: { craftingStreakModeValue = $0.rawValue })
  }

  private var accountView: some View {
    AccountView(
      appModel: model, library: library, client: client, preferences: accountPreferences,
      craftingStreakMode: craftingStreakMode,
      onLibraryRequest: openLibrary)
  }

  private func openLibrary(_ request: LibraryRequest) {
    isShowingAccount = false
    libraryRequest = request
    if request.section == .pages {
      selectedTab = .search
    } else if sizeClass == .regular {
      selectedTab = request.status.map { .shelf(request.section, status: $0) } ?? .craft(request.section)
    } else {
      selectedTab = .library
    }
  }

  /// iPad pushes Account onto Home as its own page; iPhone keeps the sheet.
  private func isShowingAccount(in sizeClass: UserInterfaceSizeClass) -> Binding<Bool> {
    Binding(
      get: { isShowingAccount && (self.sizeClass ?? .compact) == sizeClass },
      set: { isShowingAccount = $0 })
  }

  private var tabSelection: Binding<AppTab> {
    Binding(
      get: { selectedTab },
      set: { selection in
        for action in selection.sidebarAnalytics(from: selectedTab) {
          var properties: [String: Any] = ["record_type": action.recordType]
          if let filterActive = action.filterActive { properties["filter_active"] = filterActive }
          library.captureAnalytics(action.event, properties: properties)
        }
        selectedTab = selection
      })
  }

  private func streakView(for tab: AppTab) -> CraftingStreakView {
    CraftingStreakView(
      library: library, timeZone: accountTimeZone,
      isVisible: selectedTab == tab && (tab != .home || homePath.isEmpty && !isShowingAccount),
      onNotesRequest: tab == .home ? { selectedTab = .notes } : nil,
      onAddNote: { presentNoteTargetPicker(initialDay: $0) })
  }

  private func presentNoteTargetPicker() {
    presentNoteTargetPicker(initialDay: nil)
  }

  private func presentNoteTargetPicker(initialDay: String?, source: NotesSourceID? = nil) {
    formDrawer.present(detents: [.medium, .large]) {
      NoteTargetPicker(
        library: library,
        verticals: accountPreferences.verticals,
        initialDay: initialDay, source: source,
        onSaved: { libraryRefresh.bump() })
    }
  }

  /// One sidebar section per craft: everything, then each shelf with its
  /// on-device count. Empty shelves are hidden unless selected, so emptying
  /// the open shelf doesn't pull the row out from under the user.
  private func craftSidebarSection(_ section: LibrarySection) -> some TabContent<AppTab> {
    let counts = library.shelfCounts(for: section)
    let shelves = section.shelfOrder.filter { status in
      counts[status, default: 0] > 0 || selectedTab == .shelf(section, status: status)
    }
    return TabSection(section.pickerTitle) {
      Tab(value: AppTab.craft(section)) {
        tabContent(library(.craft(section)))
      } label: {
        Label("All", systemImage: section.systemImage)
          .accessibilityLabel("All \(section.pickerTitle)")
      }
      .badge(counts.values.reduce(0, +))
      ForEach(shelves, id: \.self) { status in
        Tab(
          section.statusLabel(status), systemImage: section.statusSystemImage(status),
          value: AppTab.shelf(section, status: status)
        ) {
          tabContent(library(.shelf(section, status: status)))
        }
        .badge(counts[status, default: 0])
      }
    }
    .sectionActions {
      if let target = section.createTarget {
        Button("New \(target.title)", systemImage: "plus") { presentCreate(target) }
          .disabledWhileFormPresented(formDrawer)
      }
    }
  }

  private func presentCreate(_ target: CreateTarget) {
    formDrawer.present(detents: [.large]) {
      CreateEditor(
        target: target, library: library,
        onRefresh: { libraryRefresh.bump() },
        onSaved: { _ in libraryRefresh.bump() })
    }
  }

  private func library(_ presentation: LibraryPresentation) -> some View {
    LibraryView(
      library: library,
      presentation: presentation,
      libraryRefresh: libraryRefresh,
      verticals: accountPreferences.verticals,
      request: libraryRequest,
      onAddNote: presentNoteTargetPicker,
      onSessionExpired: { await model.expireSession() }
    )
  }

  private func tabContent<Content: View>(_ content: Content) -> some View {
    content
      .safeAreaPadding(.bottom, 24)
      .safeAreaInset(edge: .bottom) {
        LibrarySyncStatusView(library: library)
      }
  }

  private var syncAnnouncement: String? { library.syncAnnouncement }
}
