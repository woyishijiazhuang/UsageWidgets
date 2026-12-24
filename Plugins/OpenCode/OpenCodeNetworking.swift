import Foundation

enum OpenCodeNetworking {
    typealias ProxySpec = (host: String, port: Int)

    private static let isoLock = NSLock()
    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoBasicFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func makeSession(proxy: ProxySpec?) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 18
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        NetworkSecurity.applyProxy(proxy, to: cfg)
        return URLSession(configuration: cfg, delegate: SameOriginRedirectDelegate(), delegateQueue: nil)
    }

    private static func asyncGet(
        url: URL,
        headers: [String: String],
        proxies: [ProxySpec?],
        completion: @escaping (Result<(Int, Data), Error>, ProxySpec?) -> Void
    ) {
        func attempt(index: Int, lastError: Error) {
            guard index < proxies.count else {
                completion(.failure(lastError), nil)
                return
            }
            let proxy = proxies[index]
            let session = makeSession(proxy: proxy)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            session.dataTask(with: req) { data, resp, err in
                defer { session.finishTasksAndInvalidate() }
                if let err = err {
                    if (err as? URLError)?.code == .cancelled {
                        completion(.failure(err), nil)
                        return
                    }
                    attempt(index: index + 1, lastError: err)
                    return
                }
                guard let http = resp as? HTTPURLResponse, let data = data else {
                    attempt(index: index + 1, lastError: OCFetchError.badPayload)
                    return
                }
                completion(.success((http.statusCode, data)), proxy)
            }.resume()
        }
        attempt(index: 0, lastError: OCFetchError.badStatus(-1))
    }

    static func parseISO(_ s: String) -> Date? {
        isoLock.lock()
        defer { isoLock.unlock() }
        if let d = isoFractionalFormatter.date(from: s) { return d }
        return isoBasicFormatter.date(from: s)
    }

    /// RFC 4180 compatible CSV parser (handles quoted newlines, escaped quotes, and trailing chars after quotes).
    static func parseCSVRows(_ csv: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var fieldStart = true
        var i = csv.startIndex

        while i < csv.endIndex {
            let ch = csv[i]
            let nextIdx = csv.index(after: i)
            if inQuotes {
                if ch == "\"" {
                    if nextIdx < csv.endIndex, csv[nextIdx] == "\"" {
                        field.append("\"")
                        i = csv.index(after: nextIdx)
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                if ch == "\"" && fieldStart {
                    inQuotes = true
                    fieldStart = false
                } else if ch == "," {
                    row.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
                    field = ""
                    fieldStart = true
                } else if ch.isNewline {
                    row.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
                    if row.contains(where: { !$0.isEmpty }) {
                        rows.append(row)
                    }
                    row = []
                    field = ""
                    fieldStart = true
                } else {
                    if !ch.isWhitespace { fieldStart = false }
                    field.append(ch)
                }
            }
            i = csv.index(after: i)
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
            if row.contains(where: { !$0.isEmpty }) {
                rows.append(row)
            }
        }
        return rows
    }

    static func parseMeter(_ raw: Any?) -> Meter? {
        guard let d = raw as? [String: Any],
              let n = d["percent"] as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID(),
              let resetsStr = d["resetsAt"] as? String,
              let resets = parseISO(resetsStr) else { return nil }
        let percent = n.doubleValue
        guard percent.isFinite, percent >= 0, percent <= 1_000_000 else { return nil }
        let status = d["status"] as? String ?? "ok"
        return Meter(percent: percent, limited: status == "rate-limited" || percent >= 100, resetsAt: resets)
    }

    static func parseUsage(_ data: Data) -> GoUsage? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = obj["usage"] as? [String: Any],
              let rolling = parseMeter(usage["rolling"]),
              let weekly = parseMeter(usage["weekly"]),
              let monthly = parseMeter(usage["monthly"]) else { return nil }
        return GoUsage(rolling: rolling, weekly: weekly, monthly: monthly)
    }

    static func parseProviderDailyCosts(csv: String) -> [DayCost] {
        let rows = parseCSVRows(csv)
        guard let header = rows.first else { return [] }
        guard let di = header.firstIndex(of: "day"),
              let pi = header.firstIndex(of: "provider"),
              let ci = header.firstIndex(of: "cost_usd") else { return [] }
        var map: [String: Double] = [:]
        for cols in rows.dropFirst() {
            guard cols.count > max(di, pi, ci) else { continue }
            guard cols[pi] == "opencode-go" else { continue }
            let day = cols[di]
            guard day.count == 10, let cost = Double(cols[ci]), cost.isFinite, cost >= 0 else { continue }
            map[day, default: 0] += cost
        }
        return map.map { DayCost(date: $0.key, cost: $0.value) }.sorted { $0.date < $1.date }
    }

    static func parseCostByDay(_ data: Data) -> [DayCost]? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var map: [String: Double] = [:]
        for item in arr {
            guard let dateStr = item["date"] as? String else { continue }
            let day = String(dateStr.prefix(10))
            var raw: Double
            if let s = item["totalCostMicroCents"] as? String {
                guard let v = Double(s) else { continue }
                raw = v
            } else if let n = item["totalCostMicroCents"] as? NSNumber,
                      CFGetTypeID(n) != CFBooleanGetTypeID() {
                raw = n.doubleValue
            } else {
                continue
            }
            guard raw.isFinite, raw >= 0 else { continue }
            map[day, default: 0] += raw / 100_000_000.0
        }
        return map.map { DayCost(date: $0.key, cost: $0.value) }.sorted { $0.date < $1.date }
    }

    static func fetchSnapshot(
        credential: ResolvedCredential,
        previousDays: [DayCost],
        configProxy: String? = nil,
        completion: @escaping (Result<UsageSnapshot, Error>) -> Void
    ) {
        guard let serverURL = URL(string: credential.server),
              NetworkSecurity.isAllowedEndpointURL(serverURL),
              let scheme = serverURL.scheme?.lowercased(),
              let host = serverURL.host else {
            DispatchQueue.main.async { completion(.failure(OCFetchError.badConfig)) }
            return
        }
        let origin = "\(scheme)://\(host)" + (serverURL.port.map { ":\($0)" } ?? "")
        guard let usageURL = URL(string: origin + "/inference/go/v1/usage") else {
            DispatchQueue.main.async { completion(.failure(OCFetchError.badConfig)) }
            return
        }

        var usageHeaders = [
            "Authorization": "Bearer \(credential.secret)",
            "Accept": "application/json",
            "User-Agent": "OCUsageWidget/1.0",
        ]
        if let org = credential.orgID, !org.isEmpty { usageHeaders["x-opencode-org-id"] = org }

        var defaultProxies: [ProxySpec?] = [nil]
        if let fallback = NetworkSecurity.configuredFallbackProxy(configValue: configProxy) {
            defaultProxies.append(fallback)
        }

        let finish: (Result<UsageSnapshot, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }

        asyncGet(url: usageURL, headers: usageHeaders, proxies: defaultProxies) { usageResult, workingProxy in
            let usageData: Data
            switch usageResult {
            case .failure(let err):
                finish(.failure(err))
                return
            case .success(let (code, data)):
                if code == 401 { finish(.failure(OCFetchError.unauthorized)); return }
                if code == 403 { finish(.failure(OCFetchError.forbidden)); return }
                guard code == 200 else { finish(.failure(OCFetchError.badStatus(code))); return }
                usageData = data
            }
            guard let usage = parseUsage(usageData) else {
                finish(.failure(OCFetchError.badPayload))
                return
            }

            let historyProxies: [ProxySpec?] = workingProxy == nil ? defaultProxies : [workingProxy, nil]
            let server = credential.server.hasSuffix("/") ? String(credential.server.dropLast()) : credential.server

            func fetchFallbackCostByDay() {
                guard let cbURL = URL(string: server + "/api/usage/cost-by-day?range=30d&bucket=day"),
                      NetworkSecurity.isAllowedEndpointURL(cbURL) else {
                    finish(.success(UsageSnapshot(usage: usage, days: previousDays, fetchedAt: Date())))
                    return
                }
                var h = [
                    "Authorization": "Bearer \(credential.secret)",
                    "Accept": "application/json",
                    "User-Agent": "OCUsageWidget/1.0",
                ]
                if credential.kind == "oauth", let org = credential.orgID, !org.isEmpty { h["x-org-id"] = org }
                asyncGet(url: cbURL, headers: h, proxies: historyProxies) { result, _ in
                    if case .success(let (code, data)) = result, code == 200,
                       let parsed = parseCostByDay(data), !parsed.isEmpty {
                        finish(.success(UsageSnapshot(usage: usage, days: parsed, fetchedAt: Date())))
                    } else {
                        finish(.success(UsageSnapshot(usage: usage, days: previousDays, fetchedAt: Date())))
                    }
                }
            }

            guard let csvURL = URL(string: server + "/api/v2/usage/export?range=30d"),
                  NetworkSecurity.isAllowedEndpointURL(csvURL) else {
                fetchFallbackCostByDay()
                return
            }
            var h = [
                "Authorization": "Bearer \(credential.secret)",
                "Accept": "text/csv",
                "User-Agent": "OCUsageWidget/1.0",
            ]
            if credential.kind == "oauth", let org = credential.orgID, !org.isEmpty { h["x-org-id"] = org }
            asyncGet(url: csvURL, headers: h, proxies: historyProxies) { result, _ in
                if case .success(let (code, data)) = result, code == 200,
                   let text = String(data: data, encoding: .utf8) {
                    let parsed = parseProviderDailyCosts(csv: text)
                    if !parsed.isEmpty {
                        finish(.success(UsageSnapshot(usage: usage, days: parsed, fetchedAt: Date())))
                        return
                    }
                }
                fetchFallbackCostByDay()
            }
        }
    }
}
