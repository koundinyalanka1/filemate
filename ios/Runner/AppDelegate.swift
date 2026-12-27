import Flutter
import UIKit
import UniformTypeIdentifiers

/// iOS opens only the folders the user picks. A bookmark keeps each choice
/// after a restart.
private final class FolderAccess: NSObject, UIDocumentPickerDelegate {
  private let key = "access.folders"
  private let limit = 20
  private var library: String?
  private var restored = false
  private var pending: (result: FlutterResult, library: Bool)?

  private var folders: [[String: Any]] {
    get { UserDefaults.standard.array(forKey: key) as? [[String: Any]] ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: key) }
  }

  /// Reopens remembered folders. Returns the latest one used as the library.
  func restore() -> String? {
    if restored { return library }
    restored = true
    folders = folders.map { folder in
      var stale = false
      guard let bookmark = folder["bookmark"] as? Data,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
            url.startAccessingSecurityScopedResource() else { return folder }
      let main = folder["library"] as? Bool == true
      if main { library = url.path }
      // A renamed folder keeps its place, because the latest library wins.
      return stale ? record(url, library: main) ?? folder : folder
    }
    return library
  }

  private func record(_ url: URL, library: Bool) -> [String: Any]? {
    guard let bookmark = try? url.bookmarkData() else { return nil }
    return ["path": url.path, "bookmark": bookmark, "library": library]
  }

  private func remember(_ url: URL, library: Bool) {
    let earlier = folders.filter { $0["path"] as? String == url.path }
    let used = library || earlier.contains { $0["library"] as? Bool == true }
    guard let folder = record(url, library: used) else { return }
    folders = (folders.filter { $0["path"] as? String != url.path } + [folder]).suffix(limit)
  }

  func request(_ folder: String?, result: @escaping FlutterResult) {
    let window = UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow) }.first
    guard pending == nil, var top = window?.rootViewController else {
      result(FlutterError(code: "storage", message: "The folder picker is already open.", details: nil))
      return
    }
    while let next = top.presentedViewController { top = next }
    pending = (result, folder == nil)
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.directoryURL = folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
    picker.delegate = self
    top.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first, url.startAccessingSecurityScopedResource() else {
      finish(nil)
      return
    }
    let main = pending?.library == true
    remember(url, library: main)
    if main { library = url.path }
    finish(url.path)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(nil)
  }

  private func finish(_ path: String?) {
    pending?.result(path)
    pending = nil
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let access = FolderAccess()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FilemateStorage") else { return }
    let storage = FlutterMethodChannel(name: "filemate/storage", binaryMessenger: registrar.messenger())
    storage.setMethodCallHandler { [access] call, result in
      if call.method == "restoreAccess" {
        result(access.restore())
        return
      }
      if call.method == "requestAccess" {
        access.request(call.arguments as? String, result: result)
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
  }
}
