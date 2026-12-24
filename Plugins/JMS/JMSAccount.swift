import Foundation

enum JMSAccount {
    private static func isValidHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63,
                  !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
        }
        return true
    }

    /// 把用户填的前缀（如 "justmysocks5.net" 或 "https://justmysocks5.net/"）规范成纯域名
    static func normalizePrefixHost(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(), scheme == "https" || scheme == "http",
              comps.user == nil, comps.password == nil,
              let host = comps.host?.lowercased(), isValidHostname(host) else {
            return nil
        }
        return host
    }

    /// 从 JustMySocks 订阅链接里解析 service / id，并在域名本身是 justmysocks*.net 时把它作为首选域名
    static func parseSubscription(_ raw: String) -> (service: String, id: String, host: String?)? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&amp;", with: "&")
        guard let comps = URLComponents(string: cleaned),
              let scheme = comps.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let rawHost = comps.host?.lowercased(), isValidHostname(rawHost) else {
            return nil
        }
        let items = comps.queryItems ?? []
        guard let service = items.first(where: { $0.name == "service" })?.value, !service.isEmpty,
              let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
        var host: String? = rawHost
        if let h = host, !(h.hasPrefix("justmysocks") && h.hasSuffix(".net")) {
            host = nil // jmssub.net 之类只提供订阅内容，流量 API 在 justmysocksX.net 上
        }
        return (service, id, host)
    }

    /// 从 ~/.config/jms-widget/config.json 读取账号配置（支持 url 或旧格式 service/id）。
    static func loadConfig() -> JMSConfig? {
        let cfgURL = AppPaths.home.appendingPathComponent(".config/jms-widget/config.json")
        guard let data = try? Data(contentsOf: cfgURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let prefixHost = (obj["prefix"] as? String).flatMap { normalizePrefixHost($0) }
        var proxy = (obj["proxy"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = proxy, p.isEmpty { proxy = nil }
        if let urlStr = obj["url"] as? String, let parsed = parseSubscription(urlStr) {
            return JMSConfig(service: parsed.service, id: parsed.id,
                             host: prefixHost ?? parsed.host,
                             explicitPrefix: prefixHost,
                             urlString: urlStr,
                             proxy: proxy)
        }
        if let service = obj["service"] as? String, let id = obj["id"] as? String,
           !service.isEmpty, !id.isEmpty {
            let fallbackURL = "https://jmssub.net/members/getsub.php?service=\(service)&id=\(id)&format=clash"
            return JMSConfig(service: service, id: id,
                             host: prefixHost,
                             explicitPrefix: prefixHost,
                             urlString: fallbackURL,
                             proxy: proxy)
        }
        return nil
    }

    static func saveAccountConfig(urlString: String, prefixHost: String?) -> Bool {
        let dir = AppPaths.home.appendingPathComponent(".config/jms-widget", isDirectory: true)
        let url = dir.appendingPathComponent("config.json")
        var obj: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj = existing
        }
        obj["url"] = urlString
        if let prefixHost = prefixHost, !prefixHost.isEmpty {
            obj["prefix"] = "https://\(prefixHost)"
        } else {
            obj.removeValue(forKey: "prefix")
        }
        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
            let tmp = dir.appendingPathComponent(".config.json.tmp.\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError)
            }
            defer { try? fm.removeItem(at: tmp) }
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
            return true
        } catch {
            log("save config failed: \(error.localizedDescription)")
            return false
        }
    }
}
