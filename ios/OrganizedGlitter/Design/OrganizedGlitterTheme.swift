import SwiftUI
import UIKit
import Observation

extension Font {
  /// Caveat is the large-title face and the generated-cover title, never body
  /// text or controls (docs/design.md). `relativeTo` keeps Dynamic Type scaling.
  static func caveat(size: CGFloat, relativeTo textStyle: Font.TextStyle = .largeTitle) -> Font {
    .custom("Caveat", size: size, relativeTo: textStyle)
  }
}

extension UINavigationBar {
  /// Caveat large titles, once per screen. The legacy proxy attribute alone is
  /// lost after a pop, so every appearance carries it. Backgrounds keep the
  /// system defaults: Liquid Glass and the scroll edge effect draw the
  /// transparent bar.
  static func applyCaveatLargeTitles() {
    guard let caveat = UIFont(name: "Caveat", size: 44) else { return }
    let scaledFont = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: caveat)
    let titleStrokeClearance = scaledFont.pointSize / 11
    let attributes: [NSAttributedString.Key: Any] = [
      .font: scaledFont,
      .kern: titleStrokeClearance,
      .foregroundColor: UIColor { traits in
        UIColor(traits.userInterfaceStyle == .dark ? Theme.dark.foreground : Theme.light.foreground)
      },
    ]
    let standard = UINavigationBarAppearance()
    let scrollEdge = UINavigationBarAppearance()
    scrollEdge.configureWithTransparentBackground()
    standard.configureWithTransparentBackground()
    var inlineAttributes = attributes
    inlineAttributes.removeValue(forKey: .kern)
    inlineAttributes[.font] = KarlaTypography.nativeFont(size: 17, relativeTo: .headline)
    standard.titleTextAttributes = inlineAttributes
    scrollEdge.titleTextAttributes = inlineAttributes
    standard.largeTitleTextAttributes = attributes
    scrollEdge.largeTitleTextAttributes = attributes
    appearance().standardAppearance = standard
    appearance().compactAppearance = standard
    appearance().scrollEdgeAppearance = scrollEdge
  }
}

/// The bar's Caveat large title truncates at accessibility sizes, so those
/// sizes draw a one-line title that shrinks to fit in the iOS 26 large-title
/// slot instead. The slot caps Dynamic Type, so the size is scaled the same
/// way as the bar's. A two-line title collapses the slot.
struct FittingLargeTitle: ViewModifier {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let title: String

  func body(content: Content) -> some View {
    content
      .navigationTitle(title)
      .toolbar {
        if dynamicTypeSize.isAccessibilitySize {
          ToolbarItem(placement: .largeTitle) {
            // Caveat's final stroke can extend beyond the measured text width.
            Text(title + "\u{2002}")
              .font(.custom("Caveat", fixedSize: UIFontMetrics(forTextStyle: .largeTitle).scaledValue(for: 44)))
              .foregroundStyle(theme.foreground)
              .lineLimit(1)
              .minimumScaleFactor(0.5)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityAddTraits(.isHeader)
          }
        }
      }
  }
}

extension View {
  func fittingLargeTitle(_ title: String) -> some View {
    modifier(FittingLargeTitle(title: title))
  }
}

/// The page background. Light paints the palette's `backgroundGradient`.
/// Dark paints a flat navy base with the palette's `backgroundBloom` over it. The opaque base keeps nested
/// backgrounds from doubling up the bloom.
struct ThemeBackground: View {
  let theme: Theme

  var body: some View {
    if let bloom = theme.backgroundBloom {
      GeometryReader { geo in
        let radiusX = max(geo.size.width * bloom.radiusFraction.width, 1)
        let radiusY = geo.size.height * bloom.radiusFraction.height

        RadialGradient(
          stops: bloom.stops.map { Gradient.Stop(color: $0.color, location: $0.location) },
          center: .center,
          startRadius: 0,
          endRadius: radiusX
        )
        .frame(width: radiusX * 2, height: radiusX * 2)
        .scaleEffect(x: 1, y: radiusY / radiusX)
        .position(x: geo.size.width * bloom.center.x, y: geo.size.height * bloom.center.y)
      }
      .background(theme.background)
      .clipped()
    } else {
      theme.backgroundGradient
    }
  }
}

/// Replaces the stock grouped-list grey with the themed background surface.
/// Section headers and footers draw in the secondary style directly over the
/// page, so it resolves to the page text color to stay readable on the gradient.
struct ThemedScrollBackground: ViewModifier {
  @Environment(\.theme) private var theme

  func body(content: Content) -> some View {
    content
      .scrollContentBackground(.hidden)
      .foregroundStyle(theme.foreground, theme.pageSecondaryForeground)
      .background(theme.themedBackground.ignoresSafeArea())
  }
}

extension View {
  func themedScrollBackground() -> some View {
    modifier(ThemedScrollBackground())
  }
}

@MainActor
@Observable
final class FormDrawer {
  struct Route {
    let id = UUID()
    let detents: Set<PresentationDetent>
    let content: AnyView
    let onDismiss: () -> Void
  }

  var route: Route?
  var isPresenting: Bool { route != nil }

  @discardableResult
  func present<Content: View>(
    detents: Set<PresentationDetent>,
    onDismiss: @escaping () -> Void = {},
    @ViewBuilder content: () -> Content
  ) -> Bool {
    guard route == nil else { return false }
    route = Route(detents: detents, content: AnyView(content()), onDismiss: onDismiss)
    return true
  }

  func dismiss() {
    let onDismiss = route?.onDismiss
    route = nil
    onDismiss?()
  }

}

private struct EditorCancellation: ViewModifier {
  let hasChanges: Bool
  let isSaving: Bool
  let dismiss: DismissAction
  @State private var confirmingDiscard = false

  func body(content: Content) -> some View {
    content
      .interactiveDismissDisabled(isSaving || hasChanges)
      .background {
        EditorDismissAttempt(onEscape: requestDismissal) {
          if hasChanges && !isSaving { confirmingDiscard = true }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
      .accessibilityAction(.escape, requestDismissal)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", action: requestDismissal)
            .disabled(isSaving)
        }
      }
      .alert("Discard unsaved changes?", isPresented: $confirmingDiscard) {
        Button("Keep editing", role: .cancel) {}
        Button("Discard changes", role: .destructive) {
          if !isSaving { dismiss() }
        }
      }
  }

  private func requestDismissal() {
    guard !isSaving else { return }
    if hasChanges { confirmingDiscard = true }
    else { dismiss() }
  }
}

/// Compact inspectors are sheets. SwiftUI blocks a swipe but only UIKit reports the attempt.
private struct EditorDismissAttempt: UIViewControllerRepresentable {
  let onEscape: @MainActor () -> Void
  let onAttempt: @MainActor () -> Void

  func makeUIViewController(context: Context) -> Observer { Observer() }

  func updateUIViewController(_ observer: Observer, context: Context) {
    observer.onEscape = onEscape
    observer.listener.onAttempt = onAttempt
    observer.observeSheet()
  }

  static func dismantleUIViewController(_ observer: Observer, coordinator: ()) {
    observer.stopObservingEscape()
    observer.stopObserving()
  }

  final class Observer: UIViewController {
    let listener = Listener()
    var onEscape: @MainActor () -> Void = {}
    private weak var escapeHost: UIView?
    private weak var sheet: UISheetPresentationController?

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      observeSheet()
      observeEscape()
    }

    // An escape from a UIKit text field can bypass the SwiftUI form's escape action.
    private func observeEscape() {
      guard let editor = parent?.viewIfLoaded, editor !== escapeHost,
        editor !== editor.window?.rootViewController?.viewIfLoaded
      else { return }
      stopObservingEscape()
      // On iOS 26 the hosting view can expose the setter without the getter.
      guard editor.responds(to: NSSelectorFromString("setAccessibilityPerformEscapeBlock:")) else { return }
      if editor.responds(to: NSSelectorFromString("accessibilityPerformEscapeBlock")),
        editor.accessibilityPerformEscapeBlock != nil { return }
      escapeHost = editor
      editor.accessibilityPerformEscapeBlock = { [weak self] in
        guard let self, viewIfLoaded?.window != nil, presentedViewController == nil else { return false }
        onEscape()
        return true
      }
    }

    func stopObservingEscape() {
      escapeHost?.accessibilityPerformEscapeBlock = nil
      escapeHost = nil
    }

    func observeSheet() {
      guard viewIfLoaded?.window != nil else { return }
      var host: UIViewController = self
      while let parent = host.parent { host = parent }
      guard host.presentingViewController != nil, let presentation = host.sheetPresentationController else {
        stopObserving()
        return
      }
      guard presentation.delegate !== listener else { return }
      stopObserving()
      sheet = presentation
      listener.original = presentation.delegate
      presentation.delegate = listener
    }

    func stopObserving() {
      if sheet?.delegate === listener { sheet?.delegate = listener.original }
      sheet = nil
      listener.original = nil
    }
  }

  // Keep SwiftUI in charge of adaptation, detents and completed dismissals.
  nonisolated final class Listener: NSObject, UISheetPresentationControllerDelegate {
    weak var original: (any UISheetPresentationControllerDelegate)?
    @MainActor var onAttempt: () -> Void = {}

    override func responds(to selector: Selector!) -> Bool {
      super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
      original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    @MainActor func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
      original?.presentationControllerDidAttemptToDismiss?(presentationController)
      onAttempt()
    }
  }
}

extension View {
  func editorCancellation(hasChanges: Bool, isSaving: Bool, dismiss: DismissAction) -> some View {
    modifier(EditorCancellation(hasChanges: hasChanges, isSaving: isSaving, dismiss: dismiss))
  }

  func disabledWhileFormPresented(_ drawer: FormDrawer, or isDisabled: Bool = false) -> some View {
    disabled(isDisabled || drawer.isPresenting)
  }

  func formDrawerHost(_ drawer: FormDrawer, emailLinkWaiting: Bool) -> some View {
    inspector(isPresented: Binding(
      get: { drawer.route != nil },
      set: { if !$0 { drawer.dismiss() } }
    )) {
      if let route = drawer.route {
        VStack(spacing: 0) {
          if emailLinkWaiting {
            Label("Finish editing to open your email link.", systemImage: "envelope")
              .font(.karla(.subheadline))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding()
              .background(.bar)
          }
          route.content.id(route.id)
        }
        .inspectorColumnWidth(min: 320, ideal: 400, max: 480)
        .presentationDetents(route.detents)
        .presentationDragIndicator(.visible)
      }
    }
    .environment(drawer)
  }
}

/// Icon plus written label; hue is never the only signal (docs/design.md).
struct StatusBadge: View {
  @Environment(\.theme) private var theme

  let label: String
  let systemImage: String

  var body: some View {
    Label(label, systemImage: systemImage)
      // ponytail: .titleAndIcon is load-bearing inside a List row, which otherwise
      // supplies .iconOnly and drops the written status VoiceOver depends on.
      .labelStyle(.titleAndIcon)
      .font(.karla(.caption).weight(.semibold))
      .foregroundStyle(theme.pageSecondaryForeground)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct AccessibleErrorLabel: View {
  @Environment(\.theme) private var theme

  let message: String

  var body: some View {
    Label(message, systemImage: "exclamationmark.triangle")
      .foregroundStyle(theme.foreground)
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.card, in: .rect(cornerRadius: Theme.Radius.medium))
      .accessibilityLabel("Error: \(message)")
      .task(id: message) {
        AccessibilityNotification.Announcement("Error: \(message)").post()
      }
  }
}

/// A quiet native control without movement on press.
struct QuietActionStyle: ButtonStyle {
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .labelStyle(.titleAndIcon)
      .font(.karla(.body).weight(.medium))
      .foregroundStyle(theme.foreground)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .frame(minHeight: 44)
      .background(
        configuration.isPressed ? theme.secondary : theme.card,
        in: .rect(cornerRadius: 12)
      )
      .opacity(isEnabled ? 1 : 0.5)
  }
}

extension View {
  func glassButton() -> some View {
    buttonStyle(.glass)
  }

  func glassProminentButton() -> some View {
    buttonStyle(.glassProminent)
  }
}
