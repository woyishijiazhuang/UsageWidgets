import Foundation


func makeSession(proxy: String?) -> URLSession {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 12
    cfg.timeoutIntervalForResource = 18
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    cfg.urlCache = nil
    if let proxy = proxy, let colon = proxy.lastIndex(of: ":") {
        let host = String(proxy[..<colon])
        let portStr = String(proxy[proxy.index(after: colon)...])
        if let port = Int(portStr) {
            cfg.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": port,
                "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": port,
            ]
        }
    }
    return URLSession(configuration: cfg)
}

private func syncGet(url: URL, headers: [String: String], proxies: [String?]) -> (result: Result<(Int, Data), Error>, proxy: String?) {
    var lastError: Error = OCFetchError.badStatus(-1)
    for proxy in proxies {
        let session = makeSession(proxy: proxy)
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let sem = DispatchSemaphore(value: 0)
        var result: Result<(Int, Data), Error>?
        session.dataTask(with: req) { data, resp, err in
            if let err = err {
                result = .failure(err)
            } else if let http = resp as? HTTPURLResponse, let data = data {
                result = .success((http.statusCode, data))
            } else {
                result = .failure(OCFetchError.badPayload)
            }
            sem.signal()
        }.resume()
        sem.wait()
        session.finishTasksAndInvalidate()
        if let r = result {
            switch r {
            case .success:
                return (r, proxy)
            case .failure(let e):
                lastError = e
                if (e as? URLError)?.code == .cancelled {
                    return (.failure(e), nil)
                }
            }
        }
    }
    return (.failure(lastError), nil)
}

/// Synchronous GET: system proxy first, then local 7897 proxy. Must be called off the main thread.
func syncGet(url: URL, headers: [String: String]) -> Result<(Int, Data), Error> {
    syncGet(url: url, headers: headers, proxies: [nil, "127.0.0.1:7897"]).result
}


private let isoLock = NSLock()
private let isoFractionalFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
private let isoBasicFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

func parseISO(_ s: String) -> Date? {
    isoLock.lock()
    defer { isoLock.unlock() }
    if let d = isoFractionalFormatter.date(from: s) { return d }
    return isoBasicFormatter.date(from: s)
}

func splitCSVLine(_ line: String) -> [String] {
    var result: [String] = []
    var current = ""
    var inQuotes = false
    var it = line.makeIterator()
    while let ch = it.next() {
        if inQuotes {
            if ch == "\"" {
                if let next = it.next() {
                    if next == "\"" {
                        current.append("\"")
                    } else if next == "," {
                        inQuotes = false
                        result.append(current)
                        current = ""
                    } else {
                        inQuotes = false
                    }
                } else {
                    inQuotes = false
                }
            } else {
                current.append(ch)
            }
        } else {
            if ch == "\"" && current.trimmingCharacters(in: .whitespaces).isEmpty {
                current = ""
                inQuotes = true
            } else if ch == "," {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
    }
    result.append(current)
    return result.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
}

func parseMeter(_ raw: Any?) -> Meter? {
    guard let d = raw as? [String: Any],
          let percent = (d["percent"] as? NSNumber)?.doubleValue,
          let resetsStr = d["resetsAt"] as? String,
          let resets = parseISO(resetsStr) else { return nil }
    let status = d["status"] as? String ?? "ok"
    return Meter(percent: percent, limited: status == "rate-limited" || percent >= 100, resetsAt: resets)
}

func parseUsage(_ data: Data) -> GoUsage? {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let usage = obj["usage"] as? [String: Any],
          let rolling = parseMeter(usage["rolling"]),
          let weekly = parseMeter(usage["weekly"]),
          let monthly = parseMeter(usage["monthly"]) else { return nil }
    return GoUsage(rolling: rolling, weekly: weekly, monthly: monthly)
}

func parseProviderDailyCosts(csv: String) -> [DayCost] {
    let lines = csv.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    guard let first = lines.first else { return [] }
    let header = splitCSVLine(first)
    guard let di = header.firstIndex(of: "day"),
          let pi = header.firstIndex(of: "provider"),
          let ci = header.firstIndex(of: "cost_usd") else { return [] }
    var map: [String: Double] = [:]
    for line in lines.dropFirst() {
        let cols = splitCSVLine(line)
        guard cols.count > max(di, pi, ci) else { continue }
        guard cols[pi] == "opencode-go" else { continue }
        let day = cols[di]
        guard day.count == 10, let cost = Double(cols[ci]) else { continue }
        map[day, default: 0] += cost
    }
    return map.map { DayCost(date: $0.key, cost: $0.value) }.sorted { $0.date < $1.date }
}

func parseCostByDay(_ data: Data) -> [DayCost]? {
    guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
    var map: [String: Double] = [:]
    for item in arr {
        guard let dateStr = item["date"] as? String else { continue }
        let day = String(dateStr.prefix(10))
        var cost = 0.0
        if let s = item["totalCostMicroCents"] as? String {
            cost = (Double(s) ?? 0) / 100_000_000.0
        } else if let n = item["totalCostMicroCents"] as? NSNumber {
            cost = n.doubleValue / 100_000_000.0
        }
        map[day, default: 0] += cost
    }
    return map.map { DayCost(date: $0.key, cost: $0.value) }.sorted { $0.date < $1.date }
}


func doFetchSnapshot(credential: ResolvedCredential, previousDays: [DayCost]) -> Result<UsageSnapshot, Error> {
    guard let serverURL = URL(string: credential.server), let scheme = serverURL.scheme, let host = serverURL.host else {
        return .failure(OCFetchError.badConfig)
    }
    let origin = "\(scheme)://\(host)" + (serverURL.port.map { ":\($0)" } ?? "")
    guard let usageURL = URL(string: origin + "/inference/go/v1/usage") else { return .failure(OCFetchError.badConfig) }

    var usageHeaders = [
        "Authorization": "Bearer \(credential.secret)",
        "Accept": "application/json",
        "User-Agent": "OCUsageWidget/1.0",
    ]
    if let org = credential.orgID, !org.isEmpty { usageHeaders["x-opencode-org-id"] = org }

    let defaultProxies: [String?] = [nil, "127.0.0.1:7897"]
    let (usageResult, workingProxy) = syncGet(url: usageURL, headers: usageHeaders, proxies: defaultProxies)
    let usageData: Data
    switch usageResult {
    case .failure(let err):
        return .failure(err)
    case .success(let (code, data)):
        if code == 401 { return .failure(OCFetchError.unauthorized) }
        if code == 403 { return .failure(OCFetchError.forbidden) }
        guard code == 200 else { return .failure(OCFetchError.badStatus(code)) }
        usageData = data
    }
    guard let usage = parseUsage(usageData) else { return .failure(OCFetchError.badPayload) }

    // Prefer the proxy that just succeeded so history calls skip a redundant failed attempt.
    let historyProxies: [String?] = workingProxy == nil ? defaultProxies : [workingProxy, nil]

    // History: CSV export first (documented, works for OAuth and API keys), fallback to cost-by-day.
    let server = credential.server.hasSuffix("/") ? String(credential.server.dropLast()) : credential.server
    var days: [DayCost] = []
    var historyOK = false

    if let csvURL = URL(string: server + "/api/v2/usage/export?range=30d") {
        var h = [
            "Authorization": "Bearer \(credential.secret)",
            "Accept": "text/csv",
            "User-Agent": "OCUsageWidget/1.0",
        ]
        if credential.kind == "oauth", let org = credential.orgID, !org.isEmpty { h["x-org-id"] = org }
        if case .success(let (code, data)) = syncGet(url: csvURL, headers: h, proxies: historyProxies).result, code == 200,
           let text = String(data: data, encoding: .utf8) {
            let parsed = parseProviderDailyCosts(csv: text)
            if !parsed.isEmpty {
                days = parsed
                historyOK = true
            }
        }
    }
    if !historyOK, let cbURL = URL(string: server + "/api/usage/cost-by-day?range=30d&bucket=day") {
        var h = [
            "Authorization": "Bearer \(credential.secret)",
            "Accept": "application/json",
            "User-Agent": "OCUsageWidget/1.0",
        ]
        if credential.kind == "oauth", let org = credential.orgID, !org.isEmpty { h["x-org-id"] = org }
        if case .success(let (code, data)) = syncGet(url: cbURL, headers: h, proxies: historyProxies).result, code == 200,
           let parsed = parseCostByDay(data), !parsed.isEmpty {
            days = parsed
            historyOK = true
        }
    }
    if !historyOK { days = previousDays }
    return .success(UsageSnapshot(usage: usage, days: days, fetchedAt: Date()))
}

func fetchSnapshot(credential: ResolvedCredential, previousDays: [DayCost],
                   completion: @escaping (Result<UsageSnapshot, Error>) -> Void) {
    DispatchQueue.global(qos: .utility).async {
        let result = doFetchSnapshot(credential: credential, previousDays: previousDays)
        DispatchQueue.main.async { completion(result) }
    }
}
