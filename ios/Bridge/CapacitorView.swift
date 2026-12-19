import AuthenticationServices
import Capacitor
import SwiftUI
import WebKit

public struct CapacitorView: UIViewControllerRepresentable {
  public func makeUIViewController(context: Context) -> CAPBridgeViewController {
    PreviewController()
  }

  public func updateUIViewController(_ vc: CAPBridgeViewController, context: Context) {}
}

private final class PreviewController: CAPBridgeViewController {
  private let refresh = UIRefreshControl()

  #if DEBUG
    private let pencil = UIButton(type: .system)
    private var placement = CGPoint(x: 1, y: 0.68)

    override func viewDidLoad() {
      super.viewDidLoad()
      var style = UIButton.Configuration.glass()
      style.image = UIImage(systemName: "pencil.tip.crop.circle")
      style.baseForegroundColor = .label
      style.cornerStyle = .capsule
      pencil.configuration = style
      pencil.accessibilityLabel = "Mark up for T3"
      pencil.accessibilityHint = "Drag to reposition"
      pencil.addTarget(self, action: #selector(markUp), for: .touchUpInside)
      pencil.addGestureRecognizer(
        UIPanGestureRecognizer(target: self, action: #selector(movePencil)))
      view.addSubview(pencil)
    }

    private var pencilArea: CGRect {
      view.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 30, dy: 90)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let area = pencilArea
      pencil.bounds.size = CGSize(width: 44, height: 44)
      pencil.center = CGPoint(
        x: area.minX + area.width * placement.x, y: area.minY + area.height * placement.y)
      view.bringSubviewToFront(pencil)
    }

    @objc private func movePencil(_ pan: UIPanGestureRecognizer) {
      let area = pencilArea
      let location = pan.location(in: view)
      placement = CGPoint(
        x: min(1, max(0, (location.x - area.minX) / max(1, area.width))),
        y: min(1, max(0, (location.y - area.minY) / max(1, area.height))))
      if pan.state == .ended { placement.x = placement.x > 0.5 ? 1 : 0 }
      view.setNeedsLayout()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
      if motion == .motionShake { markUp() } else { super.motionEnded(motion, with: event) }
    }

    @objc private func markUp() {
      guard presentedViewController == nil, let webView, webView.window != nil else { return }
      let section = webView.url?.pathComponents.dropFirst().first ?? ""
      let screens = [
        "overview", "dashboard", "search", "notes", "projects", "coloring", "stats", "profile",
        "options", "randomizer",
      ]
      let screen = screens.contains(section) ? section : "other"
      let format = UIGraphicsImageRendererFormat()
      format.scale = min(2, view.traitCollection.displayScale)
      pencil.isHidden = true
      defer { pencil.isHidden = false }
      let image = UIGraphicsImageRenderer(bounds: webView.bounds, format: format).image { _ in
        webView.drawHierarchy(in: webView.bounds, afterScreenUpdates: true)
      }
      let editor = UIHostingController(rootView: MarkupEditor(original: image, screen: screen))
      editor.modalPresentationStyle = .fullScreen
      present(editor, animated: true)
    }
  #endif

  override func capacitorDidLoad() {
    super.capacitorDidLoad()
    guard let webView else { return }
    webView.allowsBackForwardNavigationGestures = true
    webView.scrollView.keyboardDismissMode = .interactive
    webView.scrollView.alwaysBounceVertical = true
    refresh.addTarget(self, action: #selector(refreshLibrary), for: .valueChanged)
    webView.scrollView.refreshControl = refresh
    webView.configuration.userContentController.add(Feedback(), name: "previewFeedback")
    if Bundle.main.bundleIdentifier == "com.interactivebuffoonery.organizedglitter" {
      webView.configuration.userContentController.addScriptMessageHandler(
        LoginSheet(), contentWorld: .page, name: "glitterLogin")
    }
  }

  @objc private func refreshLibrary() {
    guard let webView else { return refresh.endRefreshing() }
    webView.callAsyncJavaScript(
      "await window.refreshLibrary?.()", arguments: [:], in: nil, in: .page
    ) {
      [weak self] _ in self?.refresh.endRefreshing()
    }
  }
}

private final class Feedback: NSObject, WKScriptMessageHandler {
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.frameInfo.isMainFrame,
      message.frameInfo.securityOrigin.protocol == "capacitor",
      message.frameInfo.securityOrigin.host == "localhost"
    else { return }
    switch message.body as? String {
    case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
    case "selection": UISelectionFeedbackGenerator().selectionChanged()
    default: break
    }
  }
}

@MainActor
private final class LoginSheet: NSObject, WKScriptMessageHandlerWithReply,
  ASWebAuthenticationPresentationContextProviding
{
  private var session: ASWebAuthenticationSession?
  private var anchor: UIWindow?

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor!
  }

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage,
    replyHandler: @escaping @MainActor (Any?, String?) -> Void
  ) {
    let origin = message.frameInfo.securityOrigin
    let host = "data.organizedglitter.app"
    let path = "/api/oauth2-redirect"
    guard session == nil, message.frameInfo.isMainFrame,
      origin.protocol == "capacitor", origin.host == "localhost",
      let window = message.webView?.window, let value = message.body as? String,
      let url = URL(string: value), url.scheme == "https", url.port == nil,
      url.user == nil, url.password == nil, url.fragment == nil,
      (url.host == "discord.com" && url.path == "/api/oauth2/authorize")
        || (url.host == "accounts.google.com" && url.path == "/o/oauth2/v2/auth"),
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      items.filter({ $0.name == "redirect_uri" }).map(\.value) == ["https://" + host + path]
    else { return replyHandler(nil, "Sign-in unavailable") }

    anchor = window
    let login = ASWebAuthenticationSession(url: url, callback: .https(host: host, path: path)) {
      [weak self] callback, error in
      Task { @MainActor in
        self?.session = nil
        self?.anchor = nil
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
          replyHandler(NSNull(), nil)
        } else if error == nil, let callback {
          replyHandler(callback.absoluteString, nil)
        } else {
          replyHandler(nil, "Sign-in failed")
        }
      }
    }
    session = login
    login.presentationContextProvider = self
    if !login.start() {
      session = nil
      anchor = nil
      replyHandler(nil, "Sign-in unavailable")
    }
  }
}
