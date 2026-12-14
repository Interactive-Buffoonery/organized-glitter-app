import AppKit
import PhotosUI
import UniformTypeIdentifiers

@main
@MainActor
final class PhotoPicker: NSObject, NSApplicationDelegate, NSWindowDelegate, PHPickerViewControllerDelegate {
  private var window: NSWindow?

  static func main() {
    let delegate = PhotoPicker()
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selectionLimit = 1
    configuration.preferredAssetRepresentationMode = .compatible
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    let window = NSWindow(contentViewController: picker)
    window.title = "Choose from Apple Photos"
    window.styleMask = [.titled, .closable, .resizable]
    window.setContentSize(NSSize(width: 860, height: 600))
    window.center()
    window.delegate = self
    self.window = window
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func windowWillClose(_ notification: Notification) { exit(0) }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard let provider = results.first?.itemProvider else { exit(0) }
    window?.title = "Loading photo…"
    picker.view.isHidden = true
    let types: [UTType] = [.jpeg, .png, .webP, .gif, .heic, .heif]
    guard let type = types.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }),
      let mime = type.preferredMIMEType else { exit(1) }

    // The provider only guarantees access to the file inside this callback.
    provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
      guard let url, let file = try? FileHandle(forReadingFrom: url),
        let data = try? file.read(upToCount: 50 * 1024 * 1024 + 1),
        !data.isEmpty, data.count <= 50 * 1024 * 1024 else { exit(1) }
      let output = FileHandle.standardOutput
      output.write(Data((mime + "\n").utf8))
      output.write(data)
      exit(0)
    }
  }
}
