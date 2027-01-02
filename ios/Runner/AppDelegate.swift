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
      guard let args = call.arguments as? [String: Any],
            let urlStr = args["url"] as? String,
            let url = URL(string: urlStr) else {
        result(FlutterMethodNotImplemented)
        return
      }

      if call.method == "postJson" {
        guard let bodyStr = args["body"] as? String else {
          result(FlutterMethodNotImplemented)
          return
        }
        let timeoutMs = args["timeoutMs"] as? Int ?? 3000
        var request = URLRequest(url: url, timeoutInterval: TimeInterval(timeoutMs) / 1000.0)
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
      } else if call.method == "getText" {
        let timeoutMs = args["timeoutMs"] as? Int ?? 3000
        var request = URLRequest(url: url, timeoutInterval: TimeInterval(timeoutMs) / 1000.0)
        request.httpMethod = "GET"
        if let headers = args["headers"] as? [String: String] {
          for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
          }
        }
        URLSession.shared.dataTask(with: request) { data, response, error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(code: "HTTP_ERROR", message: error.localizedDescription, details: nil))
              return
            }
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            var statusCode = 0
            var cookies: [String] = []
            if let httpResp = response as? HTTPURLResponse {
              statusCode = httpResp.statusCode
              var stringHeaders: [String: String] = [:]
              for (k, v) in httpResp.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                  stringHeaders[ks] = vs
                }
              }
              let respUrl = httpResp.url ?? url
              let parsedCookies = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: respUrl)
              cookies = parsedCookies.map { "\($0.name)=\($0.value)" }
            }
            result([
              "body": text,
              "setCookies": cookies,
              "statusCode": statusCode,
            ])
          }
        }.resume()
      } else if call.method == "probeStream" {
        let isHls = args["isHls"] as? Bool ?? false
        let timeoutMs = args["timeoutMs"] as? Int ?? 2000
        var request = URLRequest(url: url, timeoutInterval: TimeInterval(timeoutMs) / 1000.0)
        request.httpMethod = "GET"
        if let headers = args["headers"] as? [String: String] {
          for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
          }
        }
        if !isHls {
          request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        URLSession.shared.dataTask(with: request) { data, response, error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(code: "HTTP_ERROR", message: error.localizedDescription, details: nil))
              return
            }
            var statusCode = 0
            var contentRange = ""
            var contentLength = ""
            var contentType = ""
            if let httpResp = response as? HTTPURLResponse {
              statusCode = httpResp.statusCode
              contentRange = httpResp.value(forHTTPHeaderField: "Content-Range") ?? ""
              contentLength = httpResp.value(forHTTPHeaderField: "Content-Length") ?? ""
              contentType = httpResp.value(forHTTPHeaderField: "Content-Type") ?? ""
            }
            var bodyPreview = ""
            if isHls, let data = data, (200...299).contains(statusCode) {
              let prefix = data.prefix(65536)
              bodyPreview = String(data: prefix, encoding: .utf8) ?? ""
            }
            result([
              "statusCode": statusCode,
              "contentRange": contentRange,
              "contentLength": contentLength,
              "contentType": contentType,
              "bodyPreview": bodyPreview,
            ])
          }
        }.resume()
      } else if call.method == "fetchRange" {
        let startByte = (args["startByte"] as? NSNumber)?.int64Value ?? 0
        let endByte = (args["endByte"] as? NSNumber)?.int64Value ?? (startByte + 524287)
        let timeoutMs = args["timeoutMs"] as? Int ?? 6000
        var request = URLRequest(url: url, timeoutInterval: TimeInterval(timeoutMs) / 1000.0)
        request.httpMethod = "GET"
        if let headers = args["headers"] as? [String: String] {
          for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
          }
        }
        request.setValue("bytes=\(startByte)-\(endByte)", forHTTPHeaderField: "Range")
        URLSession.shared.dataTask(with: request) { data, response, error in
          DispatchQueue.main.async {
            if let error = error {
              result(FlutterError(code: "HTTP_ERROR", message: error.localizedDescription, details: nil))
              return
            }
            var statusCode = 0
            var contentRange = ""
            var contentLength = ""
            var contentType = ""
            if let httpResp = response as? HTTPURLResponse {
              statusCode = httpResp.statusCode
              contentRange = httpResp.value(forHTTPHeaderField: "Content-Range") ?? ""
              contentLength = httpResp.value(forHTTPHeaderField: "Content-Length") ?? ""
              contentType = httpResp.value(forHTTPHeaderField: "Content-Type") ?? ""
            }
            let payload = (200...299).contains(statusCode) ? (data ?? Data()) : Data()
            result([
              "statusCode": statusCode,
              "bytes": FlutterStandardTypedData(bytes: payload),
              "contentRange": contentRange,
              "contentLength": contentLength,
              "contentType": contentType,
            ])
          }
        }.resume()
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let updaterChannel = FlutterMethodChannel(
      name: "dev.sona.player/updater",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    updaterChannel.setMethodCallHandler { call, result in
      if call.method == "openUrl",
         let args = call.arguments as? [String: Any],
         let urlStr = args["url"] as? String,
         let url = URL(string: urlStr),
         ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:]) { success in
            result(success)
          }
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
