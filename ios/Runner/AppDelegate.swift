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

    let channel = FlutterMethodChannel(
      name: "dev.sona.player/native_http",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "postJson",
            let args = call.arguments as? [String: Any],
            let urlStr = args["url"] as? String,
            let url = URL(string: urlStr),
            let bodyStr = args["body"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      var request = URLRequest(url: url, timeoutInterval: 8.0)
      request.httpMethod = "POST"
      request.httpBody = bodyStr.data(using: .utf8)
      if let headers = args["headers"] as? [String: String] {
        for (k, v) in headers {
          request.setValue(v, forHTTPHeaderField: k)
        }
      }
      URLSession.shared.dataTask(with: request) { data, _, error in
        DispatchQueue.main.async {
          if let error = error {
            result(FlutterError(code: "HTTP_ERROR", message: error.localizedDescription, details: nil))
            return
          }
          let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
          result(text)
        }
      }.resume()
    }
  }
}
