import Foundation
import SQLite3

enum OpenCodeCredentials {
    static let defaultServer = "https://opencode.ai/console"

    static func loadUserConfig() -> UserConfig {
        let path = AppPaths.home.appendingPathComponent(".config/ocusage/config.json")
        guard let data = try? Data(contentsOf: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return UserConfig(apiKey: nil, server: defaultServer, proxy: nil)
        }
        var key = (obj["apiKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let k = key, k.isEmpty { key = nil }
        var server = (obj["server"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? defaultServer
        if server.isEmpty { server = defaultServer }
        var proxy = (obj["proxy"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = proxy, p.isEmpty { proxy = nil }
        return UserConfig(apiKey: key, server: server, proxy: proxy)
    }

    static func saveUserConfig(apiKey: String?) -> Bool {
        let dir = AppPaths.home.appendingPathComponent(".config/ocusage", isDirectory: true)
        let url = dir.appendingPathComponent("config.json")
        var obj: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj = existing
        }
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            obj["apiKey"] = key
        } else {
            obj.removeValue(forKey: "apiKey")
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
            invalidateCredentialSourceCache()
            return true
        } catch {
            log("save user config failed: \(error.localizedDescription)")
            return false
        }
    }

    static func normalizeServer(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = defaultServer }
        if s.hasPrefix("https://console.opencode.ai") {
            s = s.replacingOccurrences(of: "https://console.opencode.ai", with: "https://opencode.ai/console")
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func candidateOpenCodeDBs() -> [String] {
        var paths: [String] = []
        let env = ProcessInfo.processInfo.environment
        if let p = env["OPENCODE_DB"], !p.isEmpty { paths.append(p) }
        var dirs: [URL] = []
        if let d = env["OPENCODE_DATA_DIR"], !d.isEmpty { dirs.append(URL(fileURLWithPath: d)) }
        if let xdg = env["XDG_DATA_HOME"], !xdg.isEmpty {
            dirs.append(URL(fileURLWithPath: xdg).appendingPathComponent("opencode"))
        }
        dirs.append(AppPaths.home.appendingPathComponent(".local/share/opencode"))
        for dir in dirs {
            if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
                let dbs = items.filter { $0.pathExtension == "db" }.sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da > db
                }
                paths.append(contentsOf: dbs.map { $0.path })
            }
        }
        return paths
    }

    static func queryOpenCodeCredential(from path: String) -> ResolvedCredential? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let db = db else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        let sql = "SELECT value FROM credential WHERE integration_id = 'opencode' ORDER BY (CASE WHEN active = 1 THEN 0 ELSE 1 END), time_updated DESC LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let cstr = sqlite3_column_text(stmt, 0) else { return nil }
        let value = String(cString: cstr)
        guard let data = value.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let type = obj["type"] as? String ?? ""
        let md = obj["metadata"] as? [String: Any] ?? [:]
        let server = normalizeServer(md["server"] as? String ?? defaultServer)
        let orgID = md["orgID"] as? String
        if type == "oauth", let access = obj["access"] as? String, !access.isEmpty {
            return ResolvedCredential(secret: access, kind: "oauth", orgID: orgID, server: server, source: "OpenCode OAuth")
        }
        if type == "key", let key = obj["key"] as? String, !key.isEmpty {
            return ResolvedCredential(secret: key, kind: "key", orgID: orgID, server: server, source: "OpenCode API Key")
        }
        return nil
    }

    private static let credentialSourceLock = NSLock()
    private static var credentialSourceCache: (value: Bool, expiresAt: Date)?

    static func invalidateCredentialSourceCache() {
        credentialSourceLock.lock()
        credentialSourceCache = nil
        credentialSourceLock.unlock()
    }

    /// 主线程可安全调用的轻量检查：只看是否存在手动 API Key 或候选 DB 文件，不打开 SQLite。
    /// 结果缓存 30 秒，避免每 5 分钟刷新时在主线程重复读配置文件/列目录。
    static func hasCredentialSource() -> Bool {
        credentialSourceLock.lock()
        if let cache = credentialSourceCache, cache.expiresAt > Date() {
            let value = cache.value
            credentialSourceLock.unlock()
            return value
        }
        credentialSourceLock.unlock()

        let value: Bool
        if loadUserConfig().apiKey != nil {
            value = true
        } else {
            value = !candidateOpenCodeDBs().isEmpty
        }
        credentialSourceLock.lock()
        credentialSourceCache = (value, Date().addingTimeInterval(30))
        credentialSourceLock.unlock()
        return value
    }

    static func resolveCredential() -> ResolvedCredential? {
        let cfg = loadUserConfig()
        if let key = cfg.apiKey, !key.isEmpty {
            return ResolvedCredential(secret: key, kind: "key", orgID: nil, server: normalizeServer(cfg.server), source: "API Key")
        }
        for path in candidateOpenCodeDBs() {
            if let cred = queryOpenCodeCredential(from: path) { return cred }
        }
        return nil
    }
}
