import Cocoa
import FlutterMacOS
import Security

/// The sandbox hides every folder the user has not chosen in the system's own
/// window. A security-scoped bookmark keeps each choice after a restart.
private enum FolderAccess {
  private static let key = "access.folders"
  private static let limit = 20
  private static var library: String?
  private static var restored = false

  private static var folders: [[String: Any]] {
    get { UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: key) }
  }

  /// Reopens remembered folders. Returns the latest one used as the library.
  static func restore() -> String? {
    if restored { return library }
    restored = true
    folders = folders.map { folder in
      var stale = false
      guard let bookmark = folder["bookmark"] as? Data,
            let url = try? URL(
              resolvingBookmarkData: bookmark,
              options: [.withSecurityScope, .withoutUI, .withoutMounting],
              relativeTo: nil,
              bookmarkDataIsStale: &stale),
            url.startAccessingSecurityScopedResource() else { return folder }
      let main = folder["library"] as? Bool == true
      if main { library = url.path }
      // A renamed folder keeps its place, because the latest library wins.
      return stale ? record(url, library: main) ?? folder : folder
    }
    return library
  }

  private static func record(_ url: URL, library: Bool) -> [String: Any]? {
    guard let bookmark = try? url.bookmarkData(
      options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
    return ["path": url.path, "bookmark": bookmark, "library": library]
  }

  private static func remember(_ url: URL, library: Bool) {
    let earlier = folders.filter { $0["path"] as? String == url.path }
    let used = library || earlier.contains { $0["library"] as? Bool == true }
    guard let folder = record(url, library: used) else { return }
    folders = (folders.filter { $0["path"] as? String != url.path } + [folder]).suffix(limit)
  }

  /// Opens the system window. Only a folder chosen there becomes readable.
  static func request(_ folder: String?, in window: NSWindow, result: @escaping FlutterResult) {
    // Inside the sandbox NSHomeDirectory() is the app's own container.
    let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "/Users"
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Allow"
    panel.directoryURL = URL(fileURLWithPath: folder ?? home, isDirectory: true)
    panel.message = folder.map {
      "Choose Allow to let Filemate open “\(FileManager.default.displayName(atPath: $0))”."
    } ?? "Choose Allow to show this folder in Filemate. Your home folder includes Desktop, Documents and Downloads."
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let url = panel.url else {
        result(nil)
        return
      }
      remember(url, library: folder == nil)
      if folder == nil { library = url.path }
      result(url.path)
    }
  }
}

class MainFlutterWindow: NSWindow {
  private static func isAdHocSigned() -> Bool {
    var code: SecCode?
    var executable: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &executable) == errSecSuccess, let executable,
          SecCodeCopySigningInformation(executable, [], &info) == errSecSuccess,
          let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32 else {
      return false
    }
    return SecCodeSignatureFlags(rawValue: flags).contains(.adhoc)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let storage = FlutterMethodChannel(name: "filemate/storage", binaryMessenger: flutterViewController.engine.binaryMessenger)
    storage.setMethodCallHandler { call, result in
      if call.method == "isAdHocSigned" {
        result(MainFlutterWindow.isAdHocSigned())
        return
      }
      if call.method == "restoreAccess" {
        result(FolderAccess.restore())
        return
      }
      if call.method == "requestAccess" {
        FolderAccess.request(call.arguments as? String, in: self, result: result)
        return
      }
      guard call.method == "capacity", let path = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      DispatchQueue.global(qos: .utility).async {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
        DispatchQueue.main.async {
          guard let total = attributes?[.systemSize] as? NSNumber,
                let available = attributes?[.systemFreeSize] as? NSNumber else {
            result(nil)
            return
          }
          result([total.int64Value, available.int64Value])
        }
      }
    }

    let bluetooth = FlutterMethodChannel(
      name: "filemate/bluetooth",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    bluetooth.setMethodCallHandler { call, result in
      let workspace = NSWorkspace.shared
      let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.BluetoothFileExchange")
      if call.method == "available" {
        result(app != nil)
        return
      }
      guard call.method == "send",
        let app = app,
        let values = call.arguments as? [String: Any],
        let paths = values["paths"] as? [String],
        !paths.isEmpty else {
        result(FlutterError(code: "bluetooth", message: "Bluetooth File Exchange is unavailable.", details: nil))
        return
      }
      let urls = paths.map { URL(fileURLWithPath: $0) }
      workspace.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        DispatchQueue.main.async {
          if let error = error {
            result(FlutterError(code: "bluetooth", message: error.localizedDescription, details: nil))
          } else {
            result(true)
          }
        }
      }
    }

    super.awakeFromNib()
  }
}
