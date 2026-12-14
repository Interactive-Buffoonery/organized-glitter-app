import SwiftUI

struct LibraryView: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  @AppStorage("library.viewMode.diamonds") private var diamondViewMode: LibraryViewMode = .covers
  @AppStorage("library.viewMode.coloring") private var coloringViewMode: LibraryViewMode = .covers

  @State private var model: LibraryModel
  @State private var path: [LibraryItem] = []
  @State private var showsFilters = false
  @State private var contentWidth: CGFloat = 0
  @State private var logEditor: LibraryItemDetailModel?
  @State private var showsRandomizer = false
  @State private var showsNumberPicker = false
  @State private var showsStats = false
  @State private var selectedFinish: LibraryItem?
  let presentation: LibraryPresentation
  let libraryRefresh: LibraryRefresh
  let verticals: VerticalPreferences
  let request: LibraryRequest?
  let onAddNote: () -> Void

  init(
    library: LibrarySession,
    presentation: LibraryPresentation = .browse,
    libraryRefresh: LibraryRefresh,
    verticals: VerticalPreferences = .defaultValue,
    request: LibraryRequest? = nil,
    onAddNote: @escaping () -> Void,
    onSessionExpired: @escaping @MainActor @Sendable () async -> Void = {}
  ) {
    let model = LibraryModel(library: library, searchesColoringPages: presentation == .search)
    model.onSessionExpired = onSessionExpired
    if let section = presentation.pinnedSection {
      model.select(section)
      if case .shelf(_, let status) = presentation { model.statusFilter = status }
    } else {
      model.align(to: verticals)
    }
    if let request, presentation.accepts(request) {
      model.apply(request)
    }
    _model = State(initialValue: model)
    self.presentation = presentation
    self.libraryRefresh = libraryRefresh
    self.verticals = verticals
    self.request = request
    self.onAddNote = onAddNote
  }

  var body: some View {
    NavigationStack(path: $path) {
      browsingScroll
        .navigationDestination(for: LibraryItem.self) { item in
          detail(for: item)
        }
        .navigationDestination(isPresented: $showsRandomizer) {
          PickForMeView(library: model.library, initialSection: model.section,
            verticals: verticals, onCollectionChanged: { await model.load() })
        }
        .navigationDestination(isPresented: $showsNumberPicker) {
          RandomizerView()
        }
        .navigationDestination(isPresented: $showsStats) {
          StatsView(library: model.library, verticals: verticals) { selectedFinish = $0 }
            .navigationDestination(item: $selectedFinish) { item in
              detail(for: item)
            }
        }
    }
    .sheet(isPresented: $showsFilters) {
      LibraryFilterSheet(filters: Bindable(model).filters, section: model.section,
        options: model.filterOptions, hasSelectedStatuses: !model.selectedStatuses.isEmpty)
    }
    .onChange(of: viewMode, initial: true) { _, mode in
      model.usesTableLayout = mode == .table
    }
    .progressNoteDrawer(editor: $logEditor) { _ in await model.load() }
    .task(id: model.listingIdentity) {
      path = []
      guard !isAwaitingSearch else { return }
      await model.load()
    }
    .onChange(of: libraryRefresh.generation) { _, _ in
      Task { await model.load() }
    }
    .onChange(of: request) { _, request in
      guard let request, presentation.accepts(request) else { return }
      path = []
      model.apply(request)
    }
    .onChange(of: verticals) { _, next in
      guard presentation.pinnedSection != nil else {
        let previous = model.listingIdentity
        model.align(to: next)
        if model.listingIdentity != previous {
          path = []
        }
        return
      }
    }
  }

  private var showsLibraryTools: Bool {
    switch presentation {
    case .browse, .craft: true
    case .shelf, .search: false
    }
  }

  /// A craft with nothing in it gets one prompt instead of an empty grid.
  private var isEmptyLibrary: Bool {
    presentation != .search && model.library.hasSnapshot && model.hasLoaded
      && !model.isLoading && model.items.isEmpty
      && model.errorMessage == nil && model.selectedStatuses.isEmpty
      && model.committedSearch.isEmpty && model.filters.isEmpty && model.statusCounts.isEmpty
  }

  /// The search tab shows a prompt until something has been searched.
  private var isAwaitingSearch: Bool {
    presentation == .search && model.committedSearch.isEmpty && model.statusFilter == nil
  }

  @ViewBuilder
  private var browsingScroll: some View {
    let scroll = ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        if presentation.showsCraftPicker {
          craftPicker
        }

        if presentation == .search, model.section == .diamonds {
          Toggle("Include notes and source URLs", isOn: Bindable(model).searchesNotesAndSource)
            .accessibilityIdentifier("library.search.notesAndSource")
        }

        if presentation == .search, model.section == .pages, let status = model.statusFilter {
          pageSearchFilter(status)
        }

        if horizontalSizeClass == .regular, presentation != .search {
          pageHeading
        }

        if presentation != .search, !isEmptyLibrary {
          filterRow
        }
        if !activeFacets.isEmpty {
          activeFilterSummary
        }
        libraryBody
      }
      .frame(
        maxWidth: horizontalSizeClass == .regular ? LibraryViewMode.regularMaxWidth : 760,
        alignment: .leading)
      .padding(.horizontal, 20)
      .padding(.top, 12)
      .padding(.bottom, 32)
      .frame(maxWidth: .infinity)
    }
    .onGeometryChange(for: CGFloat.self) { proxy in
      min(LibraryViewMode.regularMaxWidth, max(0, proxy.size.width - 40))
    } action: { contentWidth = $0 }
    .refreshable { await model.refresh() }
    .navigationTitle(presentation.title)
    .background {
      theme.themedBackground.ignoresSafeArea()
    }
    .toolbar {
      if showsLibraryTools {
        if horizontalSizeClass != .regular {
          ToolbarItem(placement: .topBarLeading) {
            randomizerButton
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("Stats", systemImage: "chart.bar") { showsStats = true }
              .accessibilityIdentifier("library.stats")
            Button(RandomizerPageCopy.title, systemImage: "shuffle") { showsRandomizer = true }
              .accessibilityIdentifier("library.pickForMe")
            Button("Pick a section number", systemImage: "number") { showsNumberPicker = true }
              .accessibilityIdentifier("library.pickSectionNumber")
          } label: {
            Label("More", systemImage: "ellipsis.circle")
          }
          .disabledWhileFormPresented(formDrawer)
          .accessibilityIdentifier("library.more")
        }
      }
      if presentation != .search {
        ToolbarItem(placement: .topBarTrailing) {
          CreateMenu(
            library: model.library,
            verticals: verticals,
            onRefresh: { await model.load() },
            onSaved: created,
            onAddNote: onAddNote
          )
        }
      }
    }
    .overlay(alignment: .bottom) {
      if model.isLoading, !model.items.isEmpty {
        ProgressView("Loading more library items")
          .padding()
          .accessibilityAddTraits(.updatesFrequently)
      }
    }
    .onChange(of: model.isLoading) { _, isLoading in
      if isLoading, !model.items.isEmpty {
        AccessibilityNotification.Announcement("Loading more library items").post()
      }
    }

    if presentation.isSearchable {
      scroll
        .searchable(text: Bindable(model).searchText, prompt: searchPrompt)
        .onSubmit(of: .search) {
          Task { await model.submitSearch() }
        }
        .onChange(of: model.searchText) { _, text in
          if text.isEmpty {
            Task { await model.clearSearch() }
          }
        }
    } else {
      scroll
    }
  }

  private var craftPicker: some View {
    let selection = Binding<LibrarySection>(
      get: { model.section == .pages ? .books : model.section },
      set: { model.select($0, userInitiated: true) }
    )
    return Group {
      if dynamicTypeSize.isAccessibilitySize {
        Menu {
          Picker("Craft", selection: selection) {
            ForEach(LibrarySection.available(for: verticals)) { section in
              Text(section.pickerTitle).tag(section)
            }
          }
        } label: {
          HStack(spacing: 8) {
            Text(selection.wrappedValue.pickerTitle)
              .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.down")
              .font(.caption.weight(.semibold))
          }
        }
        .buttonStyle(QuietActionStyle())
        .accessibilityLabel("Craft")
        .accessibilityValue(selection.wrappedValue.pickerTitle)
      } else {
        Picker("Craft", selection: selection) {
          ForEach(LibrarySection.available(for: verticals)) { section in
            Text(section.pickerTitle).tag(section)
          }
        }
        .pickerStyle(.segmented)
      }
    }
    .accessibilityIdentifier("library.craft")
  }

  private func pageSearchFilter(_ status: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Coloring pages: \(PageStatus.label(for: status))", systemImage: PageStatus.systemImage(for: status))
        .labelStyle(.titleAndIcon)
        .font(.karla(.subheadline).weight(.semibold))
        .foregroundStyle(DetailStatusAppearance.palette(for: status, colorScheme: colorScheme).foreground)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("library.pageSearchFilter")
      Button("Clear filter", systemImage: "xmark.circle") { model.select(.books) }
        .buttonStyle(.bordered)
        .accessibilityLabel("Clear coloring page status filter")
        .accessibilityIdentifier("library.clearPageSearchFilter")
    }
  }

  private var randomizerButton: some View {
    Button {
      showsRandomizer = true
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "shuffle").accessibilityHidden(true)
        Text(RandomizerPageCopy.title)
      }
    }
    .disabledWhileFormPresented(formDrawer)
    .accessibilityIdentifier("library.randomizer")
  }

  /// iPadOS 26 hides a tab root's navigation title when the tab bar is at
  /// the top, so regular width repeats it in the content.
  private var pageHeading: some View {
    let stacked = dynamicTypeSize.isAccessibilitySize
    let layout = stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 12))
    return layout {
      Text(presentation.title)
        .font(.caveat(size: 44))
        .foregroundStyle(theme.foreground)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("library.heading")
      if showsLibraryTools {
        if !stacked { Spacer(minLength: 0) }
        randomizerButton.buttonStyle(QuietActionStyle())
      }
    }
  }

  private var filterRow: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 4) {
          filterMenus(compact: false)
          viewModePicker(expanded: true)
        }
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 16) {
            filterMenus(compact: false)
            Spacer(minLength: 0)
            viewModePicker()
          }
          HStack(spacing: 0) {
            HStack(spacing: 8) { filterMenus(compact: true) }
            Spacer(minLength: 0)
            viewModePicker()
          }
          VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 16) { filterMenus(compact: false) }
              HStack(spacing: 8) { filterMenus(compact: true) }
            }
            viewModePicker(expanded: true)
          }
        }
      }
    }
    .buttonStyle(.plain)
    .font(.karla(.subheadline).weight(.semibold))
    .foregroundStyle(theme.pageAction)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func filterMenus(compact: Bool) -> some View {
    if presentation.showsStatusFilter {
      statusMenu
    }
    sortMenu
    let count = activeFacets.count
    Button { showsFilters = true } label: {
      HStack(spacing: 4) {
        Image(systemName: count == 0 ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
          .font(.body.weight(.medium))
        if !compact { Text(count == 0 ? "Filters" : "Filters (\(count))") }
      }
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(.rect)
    }
    .accessibilityLabel("Filters, \(count) active")
    .accessibilityIdentifier("library.filters")
  }

  private func clearFilters() {
    model.resetFilters()
    AccessibilityNotification.Announcement("Filters cleared").post()
  }

  private var activeFacets: [String] {
    model.filters.activeFacets(showingVisibility: model.selectedStatuses.isEmpty)
  }

  private var activeFilterSummary: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Filtered: \(activeFacets.joined(separator: ", "))")
        .font(.karla(.subheadline))
        .foregroundStyle(theme.pageSecondaryForeground)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("library.filters.summary")
      Button("Clear filters", action: clearFilters)
        .buttonStyle(QuietActionStyle())
        .accessibilityIdentifier("library.filters.clear")
    }
  }

  private var viewMode: LibraryViewMode {
    let saved = model.section == .diamonds ? diamondViewMode : coloringViewMode
    if presentation.isSearchable, saved == .table { return .list }
    return saved
  }

  private func viewModePicker(expanded: Bool = false) -> some View {
    Picker("Library view", selection: Binding(
      get: { viewMode },
      set: { mode in
        if model.section == .diamonds { diamondViewMode = mode }
        else { coloringViewMode = mode }
      }
    )) {
      ForEach(LibraryViewMode.allCases) { mode in
        if expanded, contentWidth >= 300, dynamicTypeSize <= .large {
          Text(mode.title).tag(mode)
        } else {
          Label(mode.title, systemImage: mode.systemImage)
            .labelStyle(.iconOnly)
            .accessibilityLabel(mode.title)
            .tag(mode)
        }
      }
    }
    .pickerStyle(.segmented)
    .frame(minWidth: 176, maxWidth: expanded ? 420 : 176)
    .accessibilityLabel("Library view")
    .accessibilityIdentifier("library.viewMode")
  }

  private var statusMenu: some View {
    let counts = model.statusCounts
    let total = model.allStatusCount
    let selections = model.selectedStatuses
    let selection = model.statusFilter
    let title = selection.map(model.section.statusLabel)
      ?? (selections.isEmpty ? "All" : "\(selections.count) statuses")
    let count = selections.isEmpty ? total : selections.reduce(0) { $0 + counts[$1, default: 0] }
    return Menu {
      if model.section == .diamonds {
        Section("Quick views") {
          ForEach(DiamondQuickView.allCases, id: \.self) { view in
            Button(view.rawValue) { model.apply(view) }
          }
        }
      }
      if model.section == .books {
        bookStatusOption("All", count: total, selected: selections.isEmpty) {
          model.selectedStatuses = []
        }
        ForEach(model.section.statusOptions, id: \.self) { status in
          bookStatusOption(model.section.statusLabel(status), count: counts[status, default: 0],
            selected: selections.contains(status))
          {
            if selections.contains(status) { model.selectedStatuses.remove(status) }
            else { model.selectedStatuses.insert(status) }
          }
        }
      } else {
        Picker("Status", selection: Bindable(model).statusFilter) {
          statusOption("All", count: total, systemImage: "square.grid.2x2", hue: theme.primary)
            .tag(String?.none)
          ForEach(model.section.statusOptions, id: \.self) { status in
            statusOption(
              model.section.statusLabel(status), count: counts[status, default: 0],
              systemImage: model.section.statusSystemImage(status), hue: statusHue(status)
            )
            .tag(Optional(status))
          }
        }
      }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: dynamicTypeSize.isAccessibilitySize ? 10 : 4) {
        Text(title)
        Text(count, format: .number)
          .monospacedDigit()
          .foregroundStyle(theme.pageSecondaryForeground)
        Image(systemName: "chevron.down")
          .font(.caption.weight(.semibold))
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(minWidth: 44, minHeight: 44, alignment: .leading)
      .contentShape(.rect)
    }
    .accessibilityLabel("Status")
    .accessibilityValue("\(title), \(count)")
    .accessibilityIdentifier("library.status")
  }

  private func bookStatusOption(_ title: String, count: Int, selected: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Label("\(title) \(count.formatted())", systemImage: selected ? "checkmark.circle.fill" : "circle")
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
    .menuActionDismissBehavior(.disabled)
  }

  /// Menus draw template symbols in the label color, so the hue is baked in.
  /// Menu rows drop subtitles, so the count follows the title as on the
  /// button.
  private func statusOption(
    _ title: String, count: Int, systemImage: String, hue: Color
  ) -> some View {
    let symbol = UIImage(systemName: systemImage)?
      .withTintColor(UIColor(hue), renderingMode: .alwaysOriginal)
    return Label {
      Text("\(title) \(count.formatted())")
    } icon: {
      Image(uiImage: symbol ?? UIImage())
    }
  }

  private func statusHue(_ status: String) -> Color {
    DetailStatusAppearance.hue(for: status, colorScheme: colorScheme)
  }

  private var sortMenu: some View {
    Menu {
      Picker("Sort", selection: Bindable(model).sort) {
        ForEach(model.section.sortOptions) { option in
          Text(option.title).tag(option)
        }
      }
    } label: {
      HStack(spacing: 3) {
        Text(model.sort.field.label)
        Image(systemName: model.sort.ascending ? "arrow.up" : "arrow.down")
          .font(.caption.weight(.bold))
      }
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(.rect)
    }
    .accessibilityLabel("Sort")
    .accessibilityValue(model.sort.title)
    .accessibilityIdentifier("library.sort")
  }

  @ViewBuilder
  private var libraryBody: some View {
    if !model.library.hasSnapshot, model.library.syncMessage == nil,
      model.errorMessage == nil
    {
      ProgressView("Loading \(model.section.rawValue.lowercased())")
        .frame(maxWidth: .infinity, minHeight: 220)
    } else if !model.library.hasSnapshot || (model.errorMessage != nil && model.items.isEmpty) {
      ContentUnavailableView {
        Label("Couldn’t load your library", systemImage: "exclamationmark.triangle")
      } description: {
        Text(model.errorMessage ?? model.library.syncMessage ?? "Connect to download your library.")
      } actions: {
        retryButton
      }
      .frame(minHeight: 280)
    } else if isAwaitingSearch {
      ContentUnavailableView(
        "Search your library",
        systemImage: "magnifyingglass",
        description: Text("Find projects, books, and pages by title, artist, or company.")
      )
      .frame(minHeight: 280)
    } else if model.items.isEmpty, model.isLoading || !model.hasLoaded {
      ProgressView("Loading \(model.section.rawValue.lowercased())")
        .frame(maxWidth: .infinity, minHeight: 220)
    } else {
      if let errorMessage = model.errorMessage {
        AccessibleErrorLabel(message: errorMessage)
        retryButton
      }
      if model.items.isEmpty {
        emptyState
          .frame(minHeight: 280)
      } else if viewMode == .table {
        libraryTable
      } else if pairsShortShelves {
        let column = GridItem(.flexible(), spacing: 28, alignment: .topLeading)
        LazyVGrid(columns: [column, column], alignment: .leading, spacing: 24) {
          ForEach(model.shelves) { shelf in
            VStack(alignment: .leading, spacing: 12) {
              shelfHeader(shelf)
              LazyVGrid(columns: galleryColumns, alignment: .leading) {
                ForEach(shelf.items, content: galleryItem)
              }
            }
          }
        }
      } else {
        LazyVGrid(columns: galleryColumns, alignment: .leading, spacing: viewMode == .list ? 8 : 14) {
          listingRows(content: galleryItem)
        }
      }
    }
  }

  @ViewBuilder
  private func listingRows<Row: View>(@ViewBuilder content: @escaping (LibraryItem) -> Row) -> some View {
    if model.isShelved {
      ForEach(model.shelves) { shelf in
        Section {
          ForEach(shelf.items, content: content)
        } header: {
          shelfHeader(shelf)
        }
      }
    } else {
      ForEach(model.items.prefix(model.datedItemCount), content: content)
      if let label = model.displayedSort.field.missingDateLabel, model.datedItemCount < model.items.count {
        Section {
          ForEach(model.items.dropFirst(model.datedItemCount), content: content)
        } header: {
          let count = model.undatedCount
          Text("Kits with no \(label) (\(count.formatted()) \(count == 1 ? "kit" : "kits"))")
            .font(.karla(.headline))
            .foregroundStyle(theme.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("library.undated")
        }
      }
    }
  }

  @ViewBuilder
  private var emptyState: some View {
    if !model.filters.isEmpty {
      ContentUnavailableView {
        Label("No matches", systemImage: "line.3.horizontal.decrease.circle")
          .font(.karla(.title2).bold())
      } description: {
        Text("Try changing or clearing your filters.")
      }
    } else if !model.committedSearch.isEmpty {
      ContentUnavailableView.search(text: model.committedSearch)
    } else if let status = model.statusFilter {
      ContentUnavailableView {
        Label("Nothing \(model.section.statusLabel(status).lowercased())", systemImage: "line.3.horizontal.decrease.circle")
      } description: {
        Text("Try another status.")
      } actions: {
        Button("Show All") { model.statusFilter = nil }
          .buttonStyle(QuietActionStyle())
      }
    } else if !model.selectedStatuses.isEmpty {
      ContentUnavailableView {
        Label("No matches", systemImage: "line.3.horizontal.decrease.circle")
      } description: {
        Text("Try different statuses.")
      } actions: {
        Button("Show All") { model.selectedStatuses = [] }
          .buttonStyle(QuietActionStyle())
      }
    } else if !model.statusCounts.isEmpty {
      ContentUnavailableView {
        Label("No items in this view", systemImage: "line.3.horizontal.decrease.circle")
      } actions: {
        Button("Change Filters") { showsFilters = true }
          .buttonStyle(QuietActionStyle())
      }
    } else {
      switch model.section {
      case .diamonds:
        firstItemPrompt("Add your first kit", message: "Diamond painting projects you add appear here as covers.", target: .diamond)
      case .books:
        firstItemPrompt("Add your first book", message: "Coloring books you add appear here as covers.", target: .book)
      case .pages:
        ContentUnavailableView(
          "No pages yet",
          systemImage: model.section.systemImage,
          description: Text("Pages come from your coloring books.")
        )
      }
    }
  }

  private func firstItemPrompt(_ title: String, message: String, target: CreateTarget) -> some View {
    ContentUnavailableView {
      Label(title, systemImage: model.section.systemImage)
    } description: {
      Text(message)
    } actions: {
      Button(title) {
        formDrawer.present(detents: [.large]) {
          CreateEditor(
            target: target, library: model.library,
            onRefresh: { await model.load() }, onSaved: created)
        }
      }
      .buttonStyle(.borderedProminent)
      .foregroundStyle(theme.primaryForeground)
      .disabledWhileFormPresented(formDrawer)
      .accessibilityIdentifier("library.first")
    }
  }

  private func created(_ item: LibraryItem) {
    if item.section == model.section {
      Task { await selectSaved(item) }
    } else {
      libraryRefresh.bump()
    }
  }

  private var tableColumns: [LibraryTableColumn] {
    model.section == .diamonds
      ? [.kit, .status, .company, .size, .latest]
      : [.book, .status, .format, .publisher, .pages, .activity]
  }

  private var usesWideTable: Bool {
    horizontalSizeClass == .regular && contentWidth >= 600 && dynamicTypeSize <= .large
  }

  private var libraryTable: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      if usesWideTable {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          ForEach(tableColumns) { column in
            tableHeading(column)
              .frame(width: tableWidth(column), alignment: .leading)
          }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
      } else {
        Menu {
          ForEach(tableColumns) { column in
            if let field = column.sortField(for: model.section) {
              Button { toggleTableSort(field) } label: {
                tableSortLabel(column, field: field)
              }
              .accessibilityValue(tableSortValue(field))
            }
          }
        } label: {
          Label("Sort table", systemImage: "arrow.up.arrow.down")
            .font(.karla(.subheadline).weight(.semibold))
        }
        .accessibilityIdentifier("library.table.sort")
        .padding(.vertical, 8)
      }
      Divider()
      listingRows(content: tableRow)
    }
    .accessibilityIdentifier("library.table")
  }

  @ViewBuilder
  private func tableHeading(_ column: LibraryTableColumn) -> some View {
    if let field = column.sortField(for: model.section) {
      Button { toggleTableSort(field) } label: {
        tableSortLabel(column, field: field)
          .frame(minHeight: 44, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Sort by \(column.rawValue)")
      .accessibilityAddTraits(.isHeader)
      .accessibilityValue(tableSortValue(field))
      .accessibilityIdentifier("library.table.sort.\(column.rawValue)")
    } else {
      Text(column.rawValue)
        .accessibilityAddTraits(.isHeader)
    }
  }

  private func tableSortLabel(_ column: LibraryTableColumn, field: LibrarySort.Field) -> some View {
    let active = model.sort.field == field
    return Label(column.rawValue, systemImage: active
      ? (model.sort.ascending ? "arrow.up" : "arrow.down") : "arrow.up.arrow.down")
      .font(.karla(.subheadline).weight(.semibold))
      .foregroundStyle(active ? theme.primary : theme.foreground)
  }

  private func tableSortValue(_ field: LibrarySort.Field) -> String {
    guard model.sort.field == field else { return "" }
    return model.sort.ascending ? "Ascending" : "Descending"
  }

  private func toggleTableSort(_ field: LibrarySort.Field) {
    let ascending = model.sort.field != field || !model.sort.ascending
    if let sort = model.section.sortOptions.first(where: { $0.field == field && $0.ascending == ascending }) {
      model.sort = sort
    }
  }

  private func tableWidth(_ column: LibraryTableColumn) -> CGFloat {
    let gap: CGFloat = 12
    let units = CGFloat(tableColumns.count + 1)
    let unit = (contentWidth - gap * CGFloat(tableColumns.count - 1)) / units
    return unit * (column.isTitle ? 2 : 1)
  }

  private func tableRow(_ item: LibraryItem) -> some View {
    let metadata = LibraryItemMetadata(item: item, sortField: model.displayedSort.field)
    return VStack(spacing: 0) {
      itemLink(item) {
        Group {
          if usesWideTable {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
              ForEach(tableColumns) { column in
                if column.isTitle {
                  tableTitle(item)
                    .frame(width: tableWidth(column), alignment: .leading)
                } else {
                  Text(column.value(for: item, metadata: metadata))
                    .font(.karla(.subheadline))
                    .frame(width: tableWidth(column), alignment: .leading)
                }
              }
            }
          } else {
            VStack(alignment: .leading, spacing: 6) {
              tableTitle(item)
              ForEach(tableColumns.filter { !$0.isTitle }) { column in
                let value = column.value(for: item, metadata: metadata)
                if !value.isEmpty {
                  Text("\(column.rawValue): \(value)")
                    .font(.karla(.subheadline))
                }
              }
            }
          }
        }
        .foregroundStyle(theme.foreground)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 8)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([item.title] + tableColumns.filter { !$0.isTitle }.compactMap { column in
          let value = column.value(for: item, metadata: metadata)
          return value.isEmpty ? nil : "\(column.rawValue): \(value)"
        }).joined(separator: ", "))
      }
      Divider()
    }
  }

  private func tableTitle(_ item: LibraryItem) -> some View {
    HStack(spacing: 8) {
      LibraryThumbnail(item: item, library: model.library, maxPixelDimension: 96)
        .frame(width: 32)
        .accessibilityHidden(true)
      Text(item.title)
        .font(.karla(.subheadline).weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var pairsShortShelves: Bool {
    guard horizontalSizeClass == .regular, contentWidth >= 720, dynamicTypeSize <= .large,
      viewMode == .covers || viewMode == .compact,
      model.isShelved, model.shelfCounts.count > 1 else { return false }
    // Use the full counts so loading another page never rearranges the shelves.
    let halfWidth = (contentWidth - 28) / 2
    let minimum: CGFloat = viewMode == .covers ? 160 : 100
    let capacity = Int((halfWidth + 14) / (minimum + 14))
    return model.shelfCounts.values.allSatisfy { $0 <= capacity }
  }

  private var galleryColumns: [GridItem] {
    viewMode.columns(
      regularWidth: horizontalSizeClass == .regular,
      dynamicTypeSize: dynamicTypeSize,
      availableWidth: contentWidth)
  }

  private func galleryItem(_ item: LibraryItem) -> some View {
    let hidesAnswer = model.library.hidesMysteryThumbnail(for: item)
    return itemLink(item) {
      LibraryGalleryCard(
        item: item,
        imageURL: hidesAnswer ? nil : protectedFiles?.artworkURL(for: item, thumb: ArtworkThumb.gallery),
        mode: viewMode,
        sortField: model.displayedSort.field,
        timeZone: model.library.dateTimeZone,
        showsStatus: !model.isShelved && model.selectedStatuses.count != 1,
        hidesMysteryAnswer: hidesAnswer)
    }
  }

  private func itemLink<Content: View>(_ item: LibraryItem, @ViewBuilder content: () -> Content) -> some View {
    NavigationLink(value: item, label: content)
    .buttonStyle(.plain)
    .contextMenu {
      Button("Open details", systemImage: "arrow.right.circle") { path.append(item) }
      if item.section != .books {
        Button("Log progress", systemImage: "square.and.pencil") {
          logEditor = LibraryItemDetailModel(item: item, library: model.library)
        }
        .disabledWhileFormPresented(formDrawer)
      }
    }
    .task {
      if item.id == model.items.last?.id {
        await model.load(reset: false)
      }
    }
  }

  /// Matches Home's section headers; tapping narrows Library to the shelf.
  private func shelfHeader(_ shelf: LibraryShelf) -> some View {
    let title = model.section.statusLabel(shelf.status)
    let count = model.shelfCounts[shelf.status] ?? shelf.items.count
    return Button {
      model.statusFilter = shelf.status
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: "circle.fill")
          .font(.karla(.caption2))
          .foregroundStyle(statusHue(shelf.status))
        Text(title)
          .font(.karla(.title3).weight(.semibold))
          .foregroundStyle(theme.foreground)
        Text(count, format: .number)
          .font(.karla(.subheadline).weight(.medium))
          .monospacedDigit()
          .foregroundStyle(theme.pageSecondaryForeground)
        Image(systemName: "chevron.right")
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
      }
      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title), \(count)")
    .accessibilityHint("Shows only this shelf")
    .accessibilityAddTraits([.isHeader, .isButton])
    .accessibilityIdentifier("library.shelf.\(shelf.status)")
  }

  private var retryButton: some View {
    Button("Try Again") {
      Task { await model.refresh() }
    }
    .buttonStyle(QuietActionStyle())
    .disabled(model.isLoading || model.library.isSyncing)
    .accessibilityIdentifier("library.retry")
  }

  @ViewBuilder
  private func detail(for item: LibraryItem) -> some View {
    LibraryItemDetailDestination(
      item: item,
      library: model.library,
      logEditor: $logEditor,
      onCollectionChanged: { await model.load() },
      onEditPageCount: { book in
        formDrawer.presentPageCountEditor(book: book, library: model.library) { saved in
          model.acceptSavedBook(saved)
        }
      }
    )
    .environment(formDrawer)
  }

  private func selectSaved(_ item: LibraryItem) async {
    if let selected = await model.selection(afterSaving: item, previousSelection: path.last) {
      path = [selected]
    } else {
      path = []
    }
  }

  private var searchPrompt: String {
    switch model.section {
    case .diamonds: "Search diamond art"
    case .books: "Search books and pages"
    case .pages: "Search books and pages"
    }
  }
}

private enum LibraryTableColumn: String, Identifiable {
  case kit = "Kit"
  case book = "Book"
  case status = "Status"
  case company = "Company"
  case size = "Size and shape"
  case latest = "Latest"
  case format = "Format"
  case publisher = "Publisher"
  case pages = "Pages"
  case activity = "Latest activity"

  var id: Self { self }
  var isTitle: Bool { self == .kit || self == .book }

  func sortField(for section: LibrarySection) -> LibrarySort.Field? {
    switch self {
    case .kit, .book: .title
    case .status: section == .diamonds ? .status : nil
    case .company: .company
    case .size: .width
    case .publisher: .publisher
    case .pages: .completion
    case .activity: .activity
    case .latest, .format: nil
    }
  }

  func value(for item: LibraryItem, metadata: LibraryItemMetadata) -> String {
    switch (self, item) {
    case (.status, _):
      item.statusLabel
    case (.company, .diamond(let project)):
      project.expand?.company.flatMap { $0.id == project.company ? $0.name : nil } ?? ""
    case (.size, .diamond(let project)):
      metadata.specifications.isEmpty
        ? (project.width.flatMap { $0 > 0 ? $0.formatted() : nil } ?? "")
        : metadata.specifications
    case (.latest, .diamond):
      metadata.lifecycle
    case (.format, .book(let book)):
      book.bookFormat.map {
        $0 == "pdf" ? "PDF" : $0.replacingOccurrences(of: "_", with: " ").capitalized
      } ?? ""
    case (.publisher, .book(let book)):
      book.expand?.publisher.flatMap { $0.id == book.publisher ? $0.name : nil } ?? ""
    case (.pages, .book):
      metadata.specifications
    case (.activity, .book(let book)):
      book.lastActivityAt.flatMap { DetailDateOnly.formatted($0) } ?? ""
    default:
      ""
    }
  }
}

extension LibraryViewMode {
  /// Wide enough for two list rows, too narrow for three.
  static let regularMaxWidth: CGFloat = 1060

  /// iPhone keeps fixed counts. Regular width fits as many cards as the width
  /// allows, so iPad shows a screenful of projects in every mode.
  func columns(
    regularWidth: Bool, dynamicTypeSize: DynamicTypeSize,
    availableWidth: CGFloat = regularMaxWidth
  ) -> [GridItem] {
    if self == .table {
      return [GridItem(.flexible(), spacing: 14, alignment: .top)]
    }
    guard regularWidth else {
      let count = dynamicTypeSize.isAccessibilitySize || self == .list ? 1 : (self == .compact ? 3 : 2)
      return Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: count)
    }
    if dynamicTypeSize >= .accessibility5 {
      return [GridItem(.flexible(), spacing: 14, alignment: .top)]
    }
    if dynamicTypeSize.isAccessibilitySize {
      let growth: CGFloat = switch dynamicTypeSize {
      case .accessibility2: 60
      case .accessibility3: 120
      case .accessibility4: 180
      default: 0
      }
      let minimum: CGFloat = (self == .list ? 360 : 300) + growth
      if availableWidth < minimum {
        return [GridItem(.flexible(), spacing: 14, alignment: .top)]
      }
      return [GridItem(.adaptive(minimum: minimum, maximum: minimum * 1.4), spacing: 14, alignment: .top)]
    }
    let (minimum, maximum): (CGFloat, CGFloat) = switch self {
    case .covers: (160, 220)
    case .compact: (100, 140)
    case .list, .table: (360, 530)
    }
    return [GridItem(.adaptive(minimum: minimum, maximum: maximum), spacing: 14, alignment: .top)]
  }
}
