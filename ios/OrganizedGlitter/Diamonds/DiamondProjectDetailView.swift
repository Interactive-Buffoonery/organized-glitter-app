import PhotosUI
import SwiftUI
import UIKit

struct DiamondProjectDetailView: View {
  @Environment(\.protectedFiles) private var protectedFiles
  @Environment(\.theme) private var theme

  let project: DiamondProjectRecord
  let model: LibraryItemDetailModel
  let onEditNotes: () -> Void
  @Binding var logEditor: LibraryItemDetailModel?
  let onCollectionChanged: @MainActor @Sendable () async -> Void

  var body: some View {
    let purchasedDate = project.datePurchased.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    let startedDate = project.dateStarted.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    let completedDate = project.dateCompleted.flatMap { DetailDateOnly.date($0, timeZone: .gmt) }
    let today = DetailDateOnly.pickerToday(in: model.library.dateTimeZone)
    let status = DiamondStatus(rawValue: project.status)
    let showsStart = status == .progress || status == .onhold
    let showsFinish = status == .completed
    let startRow = DetailDateRow(
      label: "Started",
      value: project.dateStarted,
      isDisabled: model.isMutating || model.unresolvedWriteState != nil,
      minimumDate: purchasedDate,
      maximumDate: min(completedDate ?? today, today)
    ) { date in
      save { await model.setDate("date_started", to: date) }
    }
    let finishRow = DetailDateRow(
      label: "Completed",
      value: project.dateCompleted,
      isDisabled: model.isMutating || model.unresolvedWriteState != nil,
      minimumDate: startedDate,
      maximumDate: today
    ) { date in
      save { await model.setDate("date_completed", to: date) }
    }
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 20) {
          header
          DetailStatusRecovery(model: model, onCollectionChanged: onCollectionChanged)

          VStack(alignment: .leading, spacing: 0) {
            if showsStart { startRow }
            if showsFinish { finishRow }
            DetailSpecStrip(
              specs: specs, isDisabled: model.isMutating || model.unresolvedWriteState != nil)
          }
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("detail.specs")

          DetailNotes(
            heading: "Notes about this kit", source: project.generalNotes,
            isDisabled: model.isMutating || model.unresolvedWriteState != nil,
            edit: onEditNotes)

          ProgressNotesSection(
            model: model, onCollectionChanged: onCollectionChanged,
            logEditor: $logEditor,
            onReveal: { proxy.scrollTo($0, anchor: .center) })

          detailSection("Details") {
            DetailMetadataCard {
              if let company = project.expand?.company, company.name.nonEmpty != nil {
                DetailCreditRow(credit: company, kind: .company, library: model.library)
                  .id(company)
              }
              if let artist = project.expand?.artist?.name.nonEmpty {
                DetailMetadataRow(label: "Artist", value: artist)
              }
              DetailMetadataRow(label: "Kit", value: project.kitCategory.capitalized)
              DetailDateRow(
                label: "Purchased",
                value: project.datePurchased,
                isDisabled: model.isMutating || model.unresolvedWriteState != nil,
                maximumDate: min(startedDate ?? today, today)
              ) { date in
                save { await model.setDate("date_purchased", to: date) }
              }
              DetailDateRow(
                label: "Received",
                value: project.dateReceived,
                isDisabled: model.isMutating || model.unresolvedWriteState != nil,
                maximumDate: today
              ) { date in
                save { await model.setDate("date_received", to: date) }
              }
              if !showsStart { startRow }
              if !showsFinish { finishRow }
              if !project.tags.isEmpty {
                DetailMetadataRow(label: "Tags", value: project.tags.map(\.name).formatted(.list(type: .and)))
              }
              if let source = project.sourceURL.flatMap(DiamondProjectDraft.websiteLink) {
                DetailSourceRow(source: source)
                  .accessibilityIdentifier("detail.diamond.source")
              }
            }
          }

          DetailLoadError(model: model)

          if let mutationErrorMessage = model.mutationErrorMessage,
            model.unresolvedWriteState == nil
          {
            AccessibleErrorLabel(message: mutationErrorMessage)
          }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
      }
      .background {
        theme.themedBackground.ignoresSafeArea()
      }
      .defaultScrollAnchor(.top, for: .initialOffset)
      .refreshable { await model.refresh() }
    }
  }

  private var header: some View {
    DetailHeader(model: model, photo: coverPhoto, surface: .projectCover, artworkLabel: "Project artwork") {
      DetailInlineTitle(
        value: project.title, field: "title", label: "Title", model: model,
        onCollectionChanged: onCollectionChanged)
      if !LibraryItem.diamond(project).subtitle.isEmpty {
        Text(LibraryItem.diamond(project).subtitle)
          .foregroundStyle(theme.pageSecondaryForeground)
      }
      DetailShortcuts(hasArtwork: project.image?.nonEmpty != nil) {
        DetailStatusMenu<DiamondStatus>(
          current: project.status, model: model, onCollectionChanged: onCollectionChanged)
      } photos: {
        CoverAlbumLink(projectID: project.id, library: model.library)
      }
    }
  }

  private var specs: [DetailSpec] {
    var specs: [DetailSpec] = []
    let width = project.width.flatMap { $0 > 0 ? $0 : nil }
    let height = project.height.flatMap { $0 > 0 ? $0 : nil }
    if let width, let height {
      specs.append(
        DetailSpec(
          title: "Size", value: "\(width.formatted())×\(height.formatted())", caption: "cm",
          accessibilityValue: "\(width.formatted()) by \(height.formatted()) centimeters"))
    } else if let length = width ?? height {
      specs.append(DetailSpec(
        title: width == nil ? "Height" : "Width", value: length.formatted(), caption: "cm",
        accessibilityValue: "\(length.formatted()) centimeters"))
    }
    let drill = project.drillShape?.nonEmpty
    let kit = "\(project.kitCategory.lowercased()) kit"
    specs.append(
      DetailSpec(
        title: "Drill", value: drill?.capitalized ?? "Not set", caption: kit,
        accessibilityValue: "\(drill ?? "Not set"), \(kit)",
        choices: [
          DetailSpec.Choice(
            title: "Drill shape",
            options: [
              .init(value: "", label: "Not set"),
              .init(value: "round", label: "Round"),
              .init(value: "square", label: "Square"),
            ],
            selection: drill ?? ""
          ) { value in
            guard value != (drill ?? "") else { return }
            save { await model.updateFields(["drill_shape": value]) }
          },
          DetailSpec.Choice(
            title: "Kit",
            options: [
              .init(value: "full", label: "Full size"),
              .init(value: "mini", label: "Mini"),
            ],
            selection: project.kitCategory
          ) { value in
            guard value != project.kitCategory else { return }
            save { await model.updateFields(["kit_category": value]) }
          },
        ]))
    let count = project.colorCount.flatMap { $0 > 0 ? Int($0) : nil }
    if let total = project.totalDiamonds, total > 0 {
      let colors = count.map { $0 == 1 ? "1 color" : "\($0.formatted()) colors" }
      specs.append(
        DetailSpec(
          title: "Diamonds",
          value: Int(total).formatted(.number.notation(.compactName).precision(.significantDigits(1...3))),
          caption: colors,
          accessibilityValue: [Int(total).formatted(), colors].compactMap { $0 }.joined(separator: ", ")))
    } else if let count {
      specs.append(DetailSpec(
        title: "Colors", value: count.formatted(), caption: nil, accessibilityValue: count.formatted()))
    }
    return specs
  }

  private func save(_ write: @escaping @MainActor () async -> Bool) {
    saveDetailChange(write, onCollectionChanged: onCollectionChanged)
  }

  private func sectionTitle(_ title: String) -> some View {
    Text(title)
      .font(.karla(.title3).weight(.semibold))
      .foregroundStyle(theme.foreground)
      .accessibilityAddTraits(.isHeader)
  }

  private var coverPhoto: DetailPhoto? {
    guard let url = protectedFiles?.artworkURL(for: .diamond(project)) else { return nil }
    return DetailPhoto(
      id: "project-cover", url: url, fullSizeURL: url,
      accessibilityLabel: "Project artwork")
  }

  private func detailSection<Content: View>(
    _ title: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      sectionTitle(title)
      content()
    }
  }
}

struct DetailMetadataCard<Content: View>: View {
  @Environment(\.theme) private var theme
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    VStack(spacing: 0) {
      content
    }
    .padding(.horizontal, 16)
    .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
  }
}

struct DetailSourceRow: View {
  @Environment(\.theme) private var theme
  let source: URL

  var body: some View {
    DetailMetadataRow(label: "Source") {
      Link(destination: source) {
        Label(source.host() ?? source.absoluteString, systemImage: "arrow.up.right")
          .foregroundStyle(theme.pageAction)
          .fixedSize(horizontal: false, vertical: true)
          .frame(minHeight: 44)
      }
    }
  }
}

struct DetailCreditRow: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme
  @State private var website: URL?

  let credit: NamedRelationRecord
  let kind: ListKind
  let library: LibrarySession

  var body: some View {
    DetailMetadataRow(label: kind.singular, combinesChildren: website == nil) {
      if let website, let host = website.host() {
        Link(destination: website) {
          VStack(alignment: .leading, spacing: 3) {
            Text(credit.name)
            Label(host, systemImage: "arrow.up.right")
              .font(.karla(.footnote))
              .foregroundStyle(theme.pageAction)
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(minHeight: 44)
        }
        .accessibilityIdentifier("detail.\(kind.rawValue).website")
      } else {
        Text(credit.name)
      }
    }
    .task(id: connectionAvailable) {
      guard connectionAvailable else { return }
      let address = await library.website(for: credit, kind: kind)
      if !Task.isCancelled { website = address }
    }
  }
}

struct DetailMetadataRow<Content: View>: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let label: String
  let content: Content
  private var combinesChildren = true

  init(label: String, value: String) where Content == Text {
    self.label = label
    content = Text(value)
  }

  /// Rows holding several controls pass `combinesChildren: false` so each stays reachable.
  init(label: String, combinesChildren: Bool = true, @ViewBuilder content: () -> Content) {
    self.label = label
    self.combinesChildren = combinesChildren
    self.content = content()
  }

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 4) {
          labelView
          content
            .foregroundStyle(theme.foreground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        LabeledContent {
          content
            .foregroundStyle(theme.foreground)
        } label: {
          labelView
        }
      }
    }
    .accessibilityElement(children: combinesChildren ? .combine : .contain)
    .padding(.vertical, 10)
    .frame(minHeight: 44)
    .overlay(alignment: .bottom) {
      Divider()
    }
  }

  private var labelView: some View {
    Text(label)
      .foregroundStyle(theme.pageSecondaryForeground)
  }
}
