import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let storage = FlutterMethodChannel(name: "filemate/storage", binaryMessenger: flutterViewController.engine.binaryMessenger)
    storage.setMethodCallHandler { call, result in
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
