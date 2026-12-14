import SwiftUI

struct DiamondSectionHelper: View {
  private enum PickMode: String, CaseIterable {
    case size = "Size"
    case number = "Number"
  }

  @Environment(\.theme) private var theme
  @State private var isOpen = false
  @State private var pickMode = PickMode.size
  @State private var presetSizes: Set<Int> = [3, 4, 5]
  @State private var usesCustomSize = false
  @State private var customWidth = "4"
  @State private var customHeight = "4"
  @State private var numberPicker = NumberSectionPicker()
  @State private var inputError: String?
  @State private var saveError: String?
  @State private var isSaving = false

  let project: DiamondProjectRecord
  let selection: RandomizerSelection
  let library: LibrarySession
  @Binding var section: RandomizerSection?

  var body: some View {
    DisclosureGroup("Pick a section", isExpanded: $isOpen) {
      VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
        Picker("Pick by", selection: $pickMode) {
          ForEach(PickMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
        }
        .pickerStyle(.segmented)
        .onChange(of: pickMode) { inputError = nil }

        switch pickMode {
        case .size: sizeControls
        case .number: numberControls
        }

        if let inputError {
          AccessibleErrorLabel(message: inputError)
        }
        if let section {
          Text(section.summary).font(.karla(.headline))
          if let estimate = section.estimateSummary { Text(estimate) }
        }
        if isSaving {
          ProgressView("Saving section…")
        } else if let saveError, let section {
          AccessibleErrorLabel(message: saveError)
          if case .saved = library.spinHistorySaveStates[selection.id] {
            Button("Retry saving section") { save(section) }
              .buttonStyle(QuietActionStyle())
          }
        }
      }
      .padding(.top, Theme.Spacing.sm)
      .disabled(isSaving || library.spinHistorySaveStates[selection.id] == .saving)
    }
  }

  @ViewBuilder
  private var sizeControls: some View {
    if let width = project.width, let height = project.height, width > 0, height > 0 {
      ForEach([3, 4, 5], id: \.self) { size in
        Toggle("\(size) × \(size) cm", isOn: Binding(
          get: { presetSizes.contains(size) },
          set: { selected in
            if selected { presetSizes.insert(size) } else { presetSizes.remove(size) }
          }))
      }
      Toggle("Custom size", isOn: $usesCustomSize)
      if usesCustomSize {
        TextField("Width in cm", text: $customWidth)
          .textFieldStyle(.roundedBorder)
          .keyboardType(.decimalPad)
          .accessibilityLabel("Width in cm")
        TextField("Height in cm", text: $customHeight)
          .textFieldStyle(.roundedBorder)
          .keyboardType(.decimalPad)
          .accessibilityLabel("Height in cm")
      }
      Button("Pick size", systemImage: "dice", action: pickSize)
        .buttonStyle(QuietActionStyle())
    } else {
      Text("Add canvas dimensions to pick section sizes.")
        .foregroundStyle(theme.pageSecondaryForeground)
    }
  }

  private var numberControls: some View {
    @Bindable var numberPicker = numberPicker
    return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      TextField("Section numbers", text: $numberPicker.numbers, prompt: Text("2, 5, 8, 12"))
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("Section numbers")
        .accessibilityHint("Whole numbers greater than zero, separated by commas")
      Button("Pick a number", systemImage: "dice") {
        numberPicker.pick()
        inputError = numberPicker.errorMessage
        if let number = numberPicker.selectedNumber,
          let candidates = NumberSectionPicker.candidates(from: numberPicker.numbers) {
          choose(.number(number, candidates: candidates))
        }
      }
      .buttonStyle(QuietActionStyle())
    }
  }

  private func pickSize() {
    var candidates = Set(presetSizes.compactMap {
      RandomizerSection.size(width: Double($0), height: Double($0), in: project)
    })
    if usesCustomSize {
      guard let width = try? Double(customWidth, format: .number),
        let height = try? Double(customHeight, format: .number),
        let custom = RandomizerSection.size(width: width, height: height, in: project)
      else {
        inputError = "Enter a width and height greater than zero that fit the canvas."
        return
      }
      candidates.insert(custom)
    }
    guard let picked = candidates.randomElement() else {
      inputError = "Select a section size that fits the canvas."
      return
    }
    choose(picked)
  }

  private func choose(_ picked: RandomizerSection) {
    inputError = nil
    section = picked
    AccessibilityNotification.Announcement([picked.summary, picked.estimateSummary]
      .compactMap { $0 }.joined(separator: ". ")).post()
    save(picked)
  }

  private func save(_ picked: RandomizerSection) {
    isSaving = true
    saveError = nil
    Task {
      defer { isSaving = false }
      do {
        try await library.saveRandomizerSection(picked, selection: selection)
      } catch {
        if library.isActive { saveError = "This section could not be saved to spin history." }
      }
    }
  }
}
