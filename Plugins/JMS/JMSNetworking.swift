import Foundation

enum JMSNetworking {
    static func parseUsagePayload(_ data: Data) -> Usage? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func toInt64(_ v: Any?) -> Int64? {
            if let n = v as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
                return n.int64Value
            }
            if let s = v as? String { return Int64(s) }
            return nil
        }
        guard let limit = toInt64(obj["monthly_bw_limit_b"]),
              let used = toInt64(obj["bw_counter_b"]),
              let day = toInt64(obj["bw_reset_day_of_month"]),
              limit > 0, used >= 0, (1...31).contains(Int(day)) else {
            return nil
        }
        return Usage(limitBytes: limit, usedBytes: used, resetDay: Int(day), fetchedAt: Date())
    }

    /// 整轮重试的总预算：避免最坏 3 域名 × 2 代理 × 9s 让卡片长时间停在加载态
    static let totalRetryBudget: TimeInterval = 15

    /// 依次尝试：系统代理 + 主域名 → 可选配置的回退代理 + 主域名 → 备用域名。
    static func fetchUsage(config: JMSConfig, completion: @escaping (Result<Usage, Error>) -> Void) {
        var hosts = ["justmysocks6.net", "justmysocks5.net", "justmysocks.net"]
        if let preferred = config.host, !preferred.isEmpty {
            hosts.removeAll { $0 == preferred }
            hosts.insert(preferred, at: 0)
        }
        var proxies: [(host: String, port: Int)?] = [nil]
        if let fallback = NetworkSecurity.configuredFallbackProxy(configValue: config.proxy) {
            proxies.append(fallback)
        }

        func makeURL(host: String) -> URL? {
            var c = URLComponents()
            c.scheme = "https"
            c.host = host
            c.path = "/members/getbwcounter.php"
            c.queryItems = [
                URLQueryItem(name: "service", value: config.service),
                URLQueryItem(name: "id", value: config.id),
            ]
            return c.url
        }

        let deadline = Date().addingTimeInterval(totalRetryBudget)

        func attempt(hostIndex: Int, proxyIndex: Int, lastError: Error?) {
            if hostIndex >= hosts.count {
                completion(.failure(lastError ?? JMSFetchError.badPayload))
                return
            }
            guard proxyIndex < proxies.count else {
                attempt(hostIndex: hostIndex + 1, proxyIndex: 0, lastError: lastError)
                return
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0.3 else {
                log("fetch budget exhausted host=\(hosts[hostIndex]) after \(Int(totalRetryBudget))s")
                completion(.failure(lastError ?? URLError(.timedOut)))
                return
            }
            guard let url = makeURL(host: hosts[hostIndex]), NetworkSecurity.isAllowedEndpointURL(url) else {
                attempt(hostIndex: hostIndex + 1, proxyIndex: 0, lastError: JMSFetchError.badPayload)
                return
            }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = min(9, remaining)
            cfg.timeoutIntervalForResource = min(12, max(1, remaining))
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.urlCache = nil
            NetworkSecurity.applyProxy(proxies[proxyIndex], to: cfg)

            let session = URLSession(configuration: cfg, delegate: SameOriginRedirectDelegate(), delegateQueue: nil)
            var req = URLRequest(url: url)
            req.setValue("JMSUsageWidget/1.0", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")

            func next(_ error: Error) {
                if proxyIndex + 1 < proxies.count {
                    attempt(hostIndex: hostIndex, proxyIndex: proxyIndex + 1, lastError: error)
                } else {
                    attempt(hostIndex: hostIndex + 1, proxyIndex: 0, lastError: error)
                }
            }

            let via = proxies[proxyIndex].map { "\($0.host):\($0.port)" } ?? "system"
            session.dataTask(with: req) { data, resp, err in
                defer { session.finishTasksAndInvalidate() }
                if let err = err {
                    log("fetch failed host=\(hosts[hostIndex]) via=\(via): \(err.localizedDescription)")
                    if (err as? URLError)?.code == .cancelled {
                        completion(.failure(err))
                        return
                    }
                    next(err)
                    return
                }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200, let data = data else {
                    log("bad response host=\(hosts[hostIndex]) via=\(via) code=\(code)")
                    next(JMSFetchError.badStatus(code))
                    return
                }
                guard let usage = parseUsagePayload(data) else {
                    log("payload missing or invalid fields host=\(hosts[hostIndex]) via=\(via)")
                    next(JMSFetchError.badPayload)
                    return
                }
                log("fetch ok host=\(hosts[hostIndex]) via=\(via) used=\(usage.usedBytes) limit=\(usage.limitBytes) resetDay=\(usage.resetDay)")
                completion(.success(usage))
            }.resume()
        }

        attempt(hostIndex: 0, proxyIndex: 0, lastError: nil)
    }
}
