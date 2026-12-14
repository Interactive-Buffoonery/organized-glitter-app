import SwiftUI

struct DetailNotes: View {
  @Environment(FormDrawer.self) private var formDrawer
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.theme) private var theme
  @State private var expanded = false

  let heading: String
  let source: String?
  let isDisabled: Bool
  let edit: () -> Void

  var body: some View {
    let saved = source?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    let note = saved?.projectNoteSource.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(spacing: 12))
    VStack(alignment: .leading, spacing: 4) {
      layout {
        Text(heading)
          .font(.karla(.title3).weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
        Button(saved == nil ? "Add note" : "Edit notes", action: edit)
          .font(.karla(.subheadline).weight(.semibold))
          .foregroundStyle(theme.pageAction)
          .frame(minHeight: 44)
          .disabledWhileFormPresented(formDrawer, or: isDisabled)
          .accessibilityIdentifier("detail.editNotes")
      }

      if let note {
        let long = note.count > 280 || note.split(separator: "\n", omittingEmptySubsequences: false).count > 5
        Text(FormattedNoteField.render(note))
          .textSelection(.enabled)
          .lineLimit(long && !expanded ? 4 : nil)
          .fixedSize(horizontal: false, vertical: true)
          .lineSpacing(3)
          .frame(maxWidth: .infinity, alignment: .leading)
        if long {
          Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
            .font(.karla(.subheadline).weight(.semibold))
            .foregroundStyle(theme.pageAction)
            .frame(minHeight: 44)
            .accessibilityIdentifier("detail.expandNotes")
        }
      } else if saved != nil {
        Text("Edit this note to view its original formatting.")
          .foregroundStyle(theme.pageSecondaryForeground)
      }
    }
    .foregroundStyle(theme.foreground)
  }
}

struct FormattedNoteField: View {
  let title: String
  @Binding var text: String
  var identifier: String?
  @State private var selection: TextSelection?
  @State private var showsLink = false
  @State private var linkAddress = ""
  @State private var linkRange: NSRange?
  @State private var showPreview = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Menu("Format", systemImage: "textformat") {
          Button("Bold", systemImage: "bold") { surround("**") }
          Button("Italic", systemImage: "italic") { surround("_") }
          Button("Strikethrough", systemImage: "strikethrough") { surround("~~") }
          Button("Heading", systemImage: "textformat.size.larger") { prefixLines("### ") }
          Button("Bullet list", systemImage: "list.bullet") { prefixLines("- ") }
          Button("Numbered list", systemImage: "list.number") { prefixLines("1. ") }
          Button("Add link", systemImage: "link") {
            linkRange = NSRange(selectedRange, in: text)
            linkAddress = ""
            showsLink = true
          }
        }
        .disabled(showPreview)
        Spacer()
        Button(showPreview ? "Edit text" : "Preview") { showPreview.toggle() }
          .disabled(text.isEmpty && !showPreview)
      }
      .buttonStyle(.borderless)
      if showPreview {
        Text(Self.render(text))
      } else if let identifier {
        field.accessibilityIdentifier(identifier)
      } else {
        field
      }
    }
    .alert("Add link", isPresented: $showsLink) {
      TextField("Web address", text: $linkAddress)
        .keyboardType(.URL)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      Button("Cancel", role: .cancel) {}
      Button("Insert") {
        guard let destination, let linkRange, let range = Range(linkRange, in: text) else { return }
        let label = text[range].isEmpty ? destination : String(text[range])
        replace(range, with: "[" + label.replacingOccurrences(of: "]", with: "\\]") + "](<" + destination + ">)")
      }
      .disabled(destination == nil)
    }
  }

  private var field: some View {
    TextField(title, text: $text, selection: $selection, axis: .vertical)
      .lineLimit(3...12)
      .accessibilityLabel(title)
  }

  private var destination: String? {
    guard let url = URL(string: linkAddress.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme), url.host != nil,
      url.user == nil, url.password == nil else { return nil }
    return url.absoluteString
  }

  private var selectedRange: Range<String.Index> {
    if case .selection(let range) = selection?.indices { return range }
    return text.endIndex..<text.endIndex
  }

  static func render(_ source: String) -> AttributedString {
    (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)))
      ?? AttributedString(source)
  }

  private func surround(_ marker: String) {
    let range = selectedRange
    let body = String(text[range])
    if text[..<range.lowerBound].hasSuffix(marker), text[range.upperBound...].hasPrefix(marker) {
      let start = text.index(range.lowerBound, offsetBy: -marker.count)
      let end = text.index(range.upperBound, offsetBy: marker.count)
      replace(start..<end, with: body, selectionStart: 0, selectionLength: body.utf16.count)
    } else {
      replace(range, with: marker + body + marker,
        selectionStart: marker.utf16.count, selectionLength: body.utf16.count)
    }
  }

  private func prefixLines(_ prefix: String) {
    let range = selectedRange
    let start = text[..<range.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
    let lines = text[start..<range.upperBound].components(separatedBy: "\n")
    let marked = lines.enumerated().map { index, line in
      prefix == "1. " ? "\(index + 1). " + line : prefix + line
    }.joined(separator: "\n")
    replace(start..<range.upperBound, with: marked)
  }

  private func replace(_ range: Range<String.Index>, with replacement: String,
    selectionStart: Int? = nil, selectionLength: Int = 0
  ) {
    let offset = NSRange(range, in: text).location
    var result = text
    result.replaceSubrange(range, with: replacement)
    let position = NSRange(location: offset + (selectionStart ?? replacement.utf16.count), length: selectionLength)
    text = result
    if let range = Range(position, in: result) { selection = TextSelection(range: range) }
  }
}

extension String {
  var editableNoteSource: String {
    // Keep the source intact when a plain-text conversion would discard links or embedded content.
    if range(of: #"<(?:a|img|video|audio|table|pre|code)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
      return self
    }
    return legacyNoteMarkdown.nonEmpty ?? self
  }

  var projectNoteSource: String {
    if beginsWithLegacyMarkup { return legacyNoteMarkdown }
    guard contains("</"), contains(where: \.isNewline), !contains("```"), !contains("~~~") else { return self }

    // A newer paragraph can precede a legacy block. Convert only the preview.
    let paragraphs = replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
    guard let start = paragraphs.firstIndex(where: {
      !$0.hasPrefix("    ") && !$0.hasPrefix("\t") && $0.beginsWithLegacyMarkup
    }) else { return self }
    let legacy = paragraphs[start...].joined(separator: "\n\n")
    return (paragraphs[..<start] + [legacy.legacyNoteMarkdown]).joined(separator: "\n\n")
  }

  private var beginsWithLegacyMarkup: Bool {
    trimmingCharacters(in: .whitespacesAndNewlines).range(
      of: #"^<(?:p|div|ul|ol|h[1-6]|strong|b|em|i|blockquote|span|u|a|s|strike|del)(?:\s|>)"#,
      options: [.regularExpression, .caseInsensitive]) != nil
  }

  private var legacyNoteMarkdown: String {
    guard beginsWithLegacyMarkup else { return self }
    var source = self
    for (tags, marker) in [("strong|b", "**"), ("em|i", "_"), ("s|strike|del", "~~")] {
      source = source.replacingOccurrences(of: "</?(?:" + tags + ")>",
        with: marker, options: [.regularExpression, .caseInsensitive])
    }
    return source.plainTextFromHTML
  }
}
