import Foundation

enum NetworkSecurity {
    static func isLoopbackHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "[::1]"
    }

    static func isAllowedEndpointURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        return scheme == "http" && isLoopbackHost(host)
    }

    /// Parse explicit HTTP/HTTPS proxy strings such as "127.0.0.1:7897" or "http://127.0.0.1:7897".
    static func parseProxy(_ raw: String?) -> (host: String, port: Int)? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        if !s.contains("://") {
            s = "http://" + s
        }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              let host = comps.host, !host.isEmpty,
              let port = comps.port, (1...65535).contains(port) else {
            return nil
        }
        return (host, port)
    }

    /// Optional fallback proxy: explicit config value takes precedence over USAGE_WIDGETS_PROXY env var.
    static func configuredFallbackProxy(configValue: String?) -> (host: String, port: Int)? {
        if let p = parseProxy(configValue) { return p }
        if let env = ProcessInfo.processInfo.environment["USAGE_WIDGETS_PROXY"],
           let p = parseProxy(env) {
            return p
        }
        return nil
    }

    static func applyProxy(_ proxy: (host: String, port: Int)?, to configuration: URLSessionConfiguration) {
        guard let proxy else { return }
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 1, "HTTPProxy": proxy.host, "HTTPPort": proxy.port,
            "HTTPSEnable": 1, "HTTPSProxy": proxy.host, "HTTPSPort": proxy.port,
        ]
    }

    /// 未显式写端口时按 scheme 补全默认端口（https=443, http=80）
    static func effectivePort(of url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}

/// Blocks HTTP redirects that downgrade HTTPS or leave the original origin so credentials are never forwarded cross-origin.
final class SameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url,
              let target = request.url,
              NetworkSecurity.isAllowedEndpointURL(target),
              original.scheme?.lowercased() == target.scheme?.lowercased(),
              original.host?.lowercased() == target.host?.lowercased(),
              NetworkSecurity.effectivePort(of: original) == NetworkSecurity.effectivePort(of: target) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
