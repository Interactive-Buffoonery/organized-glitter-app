import UIKit

private enum Tool: String, CaseIterable {
  case pen = "Pen"
  case circle = "Circle"
  case arrow = "Arrow"
  case highlight = "Highlight"
  case text = "Text"
  var icon: String {
    switch self {
    case .pen: "pencil.tip"
    case .circle: "circle"
    case .arrow: "arrow.up.right"
    case .highlight: "highlighter"
    case .text: "textformat"
    }
  }
}

private struct Stroke {
  let tool: Tool
  let color: UIColor
  let label: String
  var points: [CGPoint]

  func paint() {
    guard let a = points.first, let b = points.last else { return }
    let path = UIBezierPath()
    path.lineWidth = tool == .highlight ? 19 : 4
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    switch tool {
    case .circle:
      path.append(
        UIBezierPath(
          ovalIn: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized))
    case .arrow:
      path.move(to: a)
      path.addLine(to: b)
      let angle = atan2(b.y - a.y, b.x - a.x)
      for offset in [-0.52, 0.52] as [CGFloat] {
        path.move(to: b)
        path.addLine(
          to: CGPoint(x: b.x - 15 * cos(angle + offset), y: b.y - 15 * sin(angle + offset)))
      }
    case .text:
      let attributes: [NSAttributedString.Key: Any] = [
        .font: UIFont.boldSystemFont(ofSize: 18), .foregroundColor: color,
        .backgroundColor: UIColor.black.withAlphaComponent(0.78),
      ]
      (label as NSString).draw(at: b, withAttributes: attributes)
      return
    default:
      path.move(to: a)
      for p in points.dropFirst() { path.addLine(to: p) }
      if points.count == 1 { path.addLine(to: CGPoint(x: a.x + 0.1, y: a.y)) }
    }
    color.withAlphaComponent(tool == .highlight ? 0.42 : 1).setStroke()
    path.stroke()
  }
}

private struct ShareReport: UIViewControllerRepresentable {
  let items: [Any]
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct MarkupEditor: View {
  let original: UIImage
  let screen: String
  @Environment(\.dismiss) private var dismiss
  @State private var marks: [Stroke] = []
  @State private var current: Stroke?
  @State private var tool: Tool = .pen
  @State private var ink = Color(red: 1, green: 0.17, blue: 0.23)
  @State private var label = ""
  @State private var note = ""
  @State private var sending = false
  @State private var error = false
  @State private var sharing = false
  @State private var sent = false
  @State private var reportID = UUID()
  @FocusState private var typing: Bool

  private func render() -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = original.scale
    return UIGraphicsImageRenderer(size: original.size, format: format).image { _ in
      original.draw(at: .zero)
      for mark in marks { mark.paint() }
    }
  }

  private var stage: some View {
    Image(uiImage: original).resizable().scaledToFit()
      .overlay {
        GeometryReader { geometry in
          let scale = geometry.size.width / original.size.width
          Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)
            context.withCGContext { cg in
              UIGraphicsPushContext(cg)
              for mark in marks { mark.paint() }
              current?.paint()
              UIGraphicsPopContext()
            }
          }
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0)
              .onChanged { value in
                guard scale > 0, !typing else { return }
                if current == nil {
                  current = Stroke(tool: tool, color: UIColor(ink), label: label, points: [])
                }
                current?.points.append(
                  CGPoint(x: value.location.x / scale, y: value.location.y / scale))
              }
              .onEnded { _ in
                typing = false
                if let current, current.tool != .text || !current.label.isEmpty {
                  marks.append(current)
                }
                current = nil
              })
        }.clipped()
      }
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 8) {
        stage.frame(maxWidth: .infinity, maxHeight: .infinity)
        HStack(spacing: 0) {
          ForEach(Tool.allCases, id: \.self) { option in
            Button {
              tool = option
              typing = option == .text
            } label: {
              Image(systemName: option.icon)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                  tool == option ? Color.accentColor.opacity(0.22) : Color.clear, in: Circle())
            }
            .accessibilityLabel(option.rawValue)
            .accessibilityAddTraits(tool == option ? .isSelected : [])
          }
          ColorPicker("Ink", selection: $ink, supportsOpacity: false).labelsHidden().frame(
            width: 44)
          Button("Undo", systemImage: "arrow.uturn.backward") { _ = marks.popLast() }
            .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(marks.isEmpty)
        }.font(.title3)
        if tool == .text {
          TextField("Type a label, then tap the image", text: $label)
            .textFieldStyle(.roundedBorder).focused($typing).submitLabel(.done)
        }
        HStack {
          TextField("What should change?", text: $note, axis: .vertical)
            .lineLimit(1...3).textFieldStyle(.roundedBorder)
            .onChange(of: note) { _, value in note = String(value.prefix(1000)) }
          Button("Share", systemImage: "square.and.arrow.up") { sharing = true }
            .labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 6)
      .background(Color(uiColor: .secondarySystemBackground))
      .navigationTitle("Feedback")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(sending ? "Sending…" : "Send to T3") {
            sending = true
            Task { await send() }
          }.buttonStyle(.borderedProminent)
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") {
            UIApplication.shared.sendAction(
              #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          }
        }
      }
      .disabled(sending)
      .sheet(isPresented: $sharing) { ShareReport(items: [render(), note]) }
      .alert("Couldn’t send feedback", isPresented: $error) {
        Button("Keep editing", role: .cancel) {}
        Button("Share instead") { sharing = true }
      } message: {
        Text(
          "Check that Tailscale is connected and the feedback relay is running on your Mac. Your markup is still here."
        )
      }
      .alert("Sent to T3", isPresented: $sent) { Button("Done") { dismiss() } }
    }
  }

  private var deviceModel: String {
    var system = utsname()
    uname(&system)
    let hardware = withUnsafeBytes(of: system.machine) {
      String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return hardware + " / iOS " + UIDevice.current.systemVersion
  }

  private func send() async {
    defer { sending = false }
    guard let url = URL(string: reportEndpoint),
      let data = render().jpegData(compressionQuality: 0.9)
    else {
      error = true
      return
    }
    var request = URLRequest(url: url, timeoutInterval: 35)
    request.httpMethod = "POST"
    request.setValue("Bearer " + reportKey, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let payload = [
      "id": reportID.uuidString, "note": note, "image": data.base64EncodedString(),
      "screen": screen, "build": previewBuild,
      "device": deviceModel,
      "dimensions": "\(Int(original.size.width)) x \(Int(original.size.height)) pt",
    ]
    do {
      request.httpBody = try JSONEncoder().encode(payload)
      let (_, response) = try await URLSession.shared.data(for: request)
      guard let status = (response as? HTTPURLResponse)?.statusCode, status == 201 || status == 200
      else {
        error = true
        return
      }
      sent = true
    } catch { self.error = true }
  }
}
