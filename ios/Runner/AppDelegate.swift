import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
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
  }
}
