import SwiftUI

struct LibraryFilterSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Binding var filters: LibraryFilters
  let section: LibrarySection
  let options: LibraryFilterOptions
  let hasSelectedStatuses: Bool

  var body: some View {
    NavigationStack {
      Form {
        if !activeFacets.isEmpty {
          Section { activeSummary }
        }
        if section == .diamonds {
          singleSelection("Company", options: options.companies,
            selection: $filters.companyID, unavailable: "Unavailable company")
          singleSelection("Artist", options: options.artists,
            selection: $filters.artistID, unavailable: "Unavailable artist")
          singleSelection("Drill shape", options: options.drillShapes,
            selection: $filters.drillShape, unavailable: "Unavailable drill shape")
          if !options.completionYears.isEmpty || filters.completionYear != nil {
            Section("Finished in") {
              Picker("Finished in", selection: $filters.completionYear) {
                Text("Any").tag(Int?.none)
                ForEach(years, id: \.self) { year in
                  Text(String(year)).tag(Optional(year))
                    .accessibilityIdentifier("library.filter.year.\(year)")
                }
              }
              .pickerStyle(.inline)
              .labelsHidden()
              .accessibilityIdentifier("library.filter.year")
            }
          }
        } else if section == .books {
          Toggle("Mystery books only", isOn: $filters.mysteryOnly)
            .accessibilityIdentifier("library.filter.mysteryOnly")
          multipleSelection("Publisher", options: options.publishers,
            selection: $filters.publisherIDs, unavailable: "Unavailable publisher")
          multipleSelection("Illustrator", options: options.illustrators,
            selection: $filters.illustratorIDs, unavailable: "Unavailable illustrator")
        }
        Section("Include in results") {
          if section == .diamonds {
            Toggle("Mini kits", isOn: $filters.includeMiniKits)
              .accessibilityIdentifier("library.filter.miniKits")
          }
          if section == .books || !hasSelectedStatuses {
            Toggle("Archived", isOn: $filters.includeArchived)
              .disabled(hasSelectedStatuses)
              .accessibilityIdentifier("library.filter.archived")
            Toggle("Destashed", isOn: $filters.includeDestashed)
              .disabled(hasSelectedStatuses)
              .accessibilityIdentifier("library.filter.destashed")
          }
        }
        if !options.tags.isEmpty || !filters.tagIDs.isEmpty {
          Section {
            selectionRows(options: includingUnavailable(options.tags, selected: filters.tagIDs,
              label: "Unavailable tag"), selection: $filters.tagIDs, facet: "Tags")
          } header: {
            Text("Tags")
          } footer: {
            Text("Shows items with any selected tag.")
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .font(.karla(.body))
      .scrollContentBackground(.hidden)
      .background(theme.themedBackground.ignoresSafeArea())
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Text(title)
            .font(.karla(.headline))
            .foregroundStyle(theme.foreground)
            .accessibilityAddTraits(.isHeader)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("library.filters.done")
        }
      }
    }
    .tint(theme.primary)
    .presentationSizing(.form)
  }

  /// Stacks at accessibility sizes so the summary keeps its two lines.
  private var activeSummary: some View {
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
    return layout {
      Text("Filtered: \(activeFacets.joined(separator: ", "))")
        .lineLimit(2)
        .truncationMode(.tail)
        .foregroundStyle(theme.pageSecondaryForeground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("library.filters.sheetSummary")
      Button("Clear filters") {
        filters = LibraryFilters()
        AccessibilityNotification.Announcement("Filters cleared").post()
      }
      .buttonStyle(.borderless)
      .fixedSize()
      .accessibilityIdentifier("library.filters.sheetClear")
    }
  }

  private var activeFacets: [String] {
    filters.activeFacets(showingVisibility: !hasSelectedStatuses)
  }

  private var title: String {
    section == .diamonds ? "Filter diamond art" : "Filter coloring books"
  }

  private var years: [Int] {
    Set(options.completionYears + [filters.completionYear].compactMap { $0 }).sorted(by: >)
  }

  @ViewBuilder
  private func singleSelection(_ title: String, options: [LibraryFilterOption],
    selection: Binding<String?>, unavailable: String) -> some View
  {
    if !options.isEmpty || selection.wrappedValue != nil {
      Section(title) {
        Picker(title, selection: selection) {
          Text("Any").tag(String?.none)
          ForEach(includingUnavailable(options, selected: Set([selection.wrappedValue].compactMap { $0 }),
            label: unavailable)) { option in
            Text(option.name)
              .fixedSize(horizontal: false, vertical: true)
              .tag(Optional(option.id))
              .accessibilityIdentifier("library.filter.\(title).\(option.id)")
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .accessibilityIdentifier("library.filter.\(title)")
      }
    }
  }

  @ViewBuilder
  private func multipleSelection(_ title: String, options: [LibraryFilterOption],
    selection: Binding<Set<String>>, unavailable: String) -> some View
  {
    if !options.isEmpty || !selection.wrappedValue.isEmpty {
      Section(title) {
        selectionRows(options: includingUnavailable(options, selected: selection.wrappedValue,
          label: unavailable), selection: selection, facet: title)
      }
    }
  }

  private func selectionRows(options: [LibraryFilterOption], selection: Binding<Set<String>>,
    facet: String) -> some View
  {
    Group {
      selectionRow("Any", selected: selection.wrappedValue.isEmpty,
        identifier: "library.filter.\(facet).any") { selection.wrappedValue.removeAll() }
      ForEach(options) { option in
        let selected = selection.wrappedValue.contains(option.id)
        selectionRow(option.name, selected: selected,
          identifier: "library.filter.\(facet).\(option.id)")
        {
          if selected { selection.wrappedValue.remove(option.id) }
          else { selection.wrappedValue.insert(option.id) }
        }
      }
    }
  }

  private func selectionRow(_ name: String, selected: Bool, identifier: String,
    action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      HStack(alignment: .firstTextBaseline) {
        Text(name)
          .fixedSize(horizontal: false, vertical: true)
          .foregroundStyle(theme.foreground)
        Spacer(minLength: 12)
        if selected { Image(systemName: "checkmark").foregroundStyle(theme.primary) }
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(name)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier(identifier)
  }

  private func includingUnavailable(_ options: [LibraryFilterOption], selected: Set<String>,
    label: String) -> [LibraryFilterOption]
  {
    let known = Set(options.map(\.id))
    return options + selected.subtracting(known).sorted().map {
      LibraryFilterOption(id: $0, name: label)
    }
  }
}
