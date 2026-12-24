import AppKit

// MARK: - JustMySocks formatting helpers

private func trimNumber(_ v: Double) -> String {
    if v >= 100 { return String(format: "%.0f", v) }
    if v >= 10 { return String(format: "%.1f", v) }
    return String(format: "%.2f", v)
}

private func humanParts(_ bytes: Int64) -> (String, String) {
    let clamped = max(0, bytes)
    let b = Double(clamped)
    if b >= 1_000_000_000 { return (trimNumber(b / 1_000_000_000), "GB") }
    if b >= 1_000_000 { return (trimNumber(b / 1_000_000), "MB") }
    if b >= 1_000 { return (trimNumber(b / 1_000), "KB") }
    return ("\(clamped)", "B")
}

private func human(_ bytes: Int64) -> String {
    let (n, u) = humanParts(bytes)
    return "\(n) \(u)"
}

private let laCalendar: Calendar = {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
    return cal
}()

/// 下一个重置日（洛杉矶时间）以及距离今天还有几天
private func nextResetInfo(day: Int, now: Date = Date()) -> (date: Date, days: Int)? {
    guard (1...31).contains(day) else { return nil }
    let cal = laCalendar
    let today = cal.dateComponents([.year, .month, .day], from: now)
    guard var y = today.year, var m = today.month, let d = today.day else { return nil }
    if d >= day {
        m += 1
        if m > 12 { m = 1; y += 1 }
    }
    guard let monthStart = cal.date(from: DateComponents(year: y, month: m, day: 1)),
          let range = cal.range(of: .day, in: .month, for: monthStart) else { return nil }
    let dd = min(day, range.count)
    guard let target = cal.date(from: DateComponents(year: y, month: m, day: dd)) else { return nil }
    let days = cal.dateComponents([.day],
                                  from: cal.startOfDay(for: now),
                                  to: cal.startOfDay(for: target)).day ?? 0
    return (target, days)
}

// MARK: - Plugin

private enum JMSPluginError: LocalizedError {
    case notConfigured
    var errorDescription: String? { "尚未配置账号，请在右键菜单「账号设置…」里粘贴订阅链接" }
}

final class JMSPlugin: WidgetPlugin {
    override var id: String { "jms" }
    override var displayName: String { "JustMySocks" }
    override var supportedSizes: [WidgetSize] { [.medium] }
    override var defaultSize: WidgetSize { .medium }
    override var refreshInterval: TimeInterval { 300 }
    override var unconfiguredMessage: String { "尚未配置账号，请在右键菜单「账号设置…」里粘贴订阅链接" }

    override func isConfigured() -> Bool {
        JMSAccount.loadConfig() != nil
    }

    override func fetch(previousPayload: Data?, completion: @escaping (Result<Data, Error>) -> Void) {
        guard let config = JMSAccount.loadConfig() else {
            completion(.failure(JMSPluginError.notConfigured))
            return
        }
        JMSNetworking.fetchUsage(config: config) { result in
            switch result {
            case .success(let usage):
                if let data = try? JSONEncoder().encode(usage) {
                    completion(.success(data))
                } else {
                    completion(.failure(JMSFetchError.badPayload))
                }
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    override func menuItems(controller: WidgetController) -> [PluginMenuItem] {
        [
            PluginMenuItem(title: "打开 JustMySocks 后台") {
                let host = JMSAccount.loadConfig()?.host ?? "justmysocks6.net"
                var comps = URLComponents()
                comps.scheme = "https"
                comps.host = host
                comps.path = "/members/clientarea.php"
                comps.queryItems = [URLQueryItem(name: "action", value: "services")]
                if let url = comps.url, NetworkSecurity.isAllowedEndpointURL(url) {
                    NSWorkspace.shared.open(url)
                }
            },
            PluginMenuItem(title: "账号设置…") { [weak self, weak controller] in
                self?.openAccountSettings(controller: controller)
            },
        ]
    }

    // MARK: Render

    override func render(view: WidgetView, state: PluginRenderState) {
        let p = palette(for: view.theme)
        guard let payload = state.snapshot, let usage = try? JSONDecoder().decode(Usage.self, from: payload) else {
            view.drawEmptyState(title: displayName, state: state, palette: p)
            return
        }
        let W = view.bounds.width
        let dot = view.statusDotColor(palette: p, loading: state.loading, errorText: state.errorText,
                                      hasSnapshot: true, stale: state.stale)
        dot.setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: 16.5, width: 7, height: 7)).fill()
        view.drawText("JustMySocks", at: NSPoint(x: 29, y: 12),
                      font: .systemFont(ofSize: 13, weight: .semibold), color: p.primaryText)
        drawData(usage, state: state, view: view, width: W, palette: p)
    }

    // 版式对照 macOS 桌面原生小组件实测：Medium 344×164pt，边距 16pt，圆角 28pt，最小字号 11pt
    private func drawData(_ usage: Usage, state: PluginRenderState, view: WidgetView, width W: CGFloat, palette p: Palette) {
        let pad: CGFloat = 16
        let rightEdge = W - pad

        view.drawRightText("\(human(usage.limitBytes)) / 月", rightX: rightEdge, y: 13,
                           font: .systemFont(ofSize: 11.5, weight: .medium), color: p.secondaryText)

        let (num, unit) = humanParts(usage.usedBytes)
        let bigFont = NSFont.monospacedDigitSystemFont(ofSize: 32, weight: .bold)
        let bigAttrs = view.textAttributes(font: bigFont, color: p.primaryText)
        (num as NSString).draw(at: NSPoint(x: pad, y: 30), withAttributes: bigAttrs)
        let numW = (num as NSString).size(withAttributes: bigAttrs).width
        let unitFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        view.drawText(unit, at: NSPoint(x: pad + numW + 6, y: 47.5),
                      font: unitFont, color: p.secondaryText)
        let unitW = view.textWidth(unit, font: unitFont)
        view.drawText("已用", at: NSPoint(x: pad + numW + 6 + unitW + 6, y: 47.5),
                      font: .systemFont(ofSize: 13, weight: .regular), color: p.tertiaryText)

        let pct: Double = usage.limitBytes > 0
            ? min(max(Double(usage.usedBytes) / Double(usage.limitBytes), 0), 1)
            : 0
        let pctText = pct * 100 < 1
            ? String(format: "%.2f%%", pct * 100)
            : String(format: "%.1f%%", pct * 100)
        view.drawRightText(pctText, rightX: rightEdge, y: 48,
                           font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                           color: pct >= 0.95 ? p.danger : (pct >= 0.8 ? p.warn : p.secondaryText))

        // 进度条
        let barX = pad, barY: CGFloat = 84, barW = W - pad * 2, barH: CGFloat = 7
        let track = NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: barW, height: barH),
                                 xRadius: 3.5, yRadius: 3.5)
        p.track.setFill()
        track.fill()
        if pct > 0 {
            let fw = min(barW, max(barH, barW * CGFloat(pct)))
            let fill = NSBezierPath(roundedRect: NSRect(x: barX, y: barY, width: fw, height: barH),
                                    xRadius: 3.5, yRadius: 3.5)
            let barColor: NSColor = pct >= 0.95 ? p.danger : (pct >= 0.8 ? p.warn : p.accent)
            barColor.setFill()
            fill.fill()
        }

        let remaining = max(0, usage.limitBytes - usage.usedBytes)
        let remainingText: String
        if remaining >= 100_000_000_000 && remaining < 1_000_000_000_000 {
            remainingText = String(format: "剩余 %.1f GB", Double(remaining) / 1_000_000_000)
        } else {
            remainingText = "剩余 \(human(remaining))"
        }
        view.drawText(remainingText, at: NSPoint(x: pad, y: 98),
                      font: .systemFont(ofSize: 12.5, weight: .medium),
                      color: pct >= 0.9 ? p.warn : p.secondaryText)

        var resetText = "每月 \(usage.resetDay) 日重置"
        if let info = nextResetInfo(day: usage.resetDay) {
            resetText += " · \(info.days) 天后"
        }
        view.drawRightText(resetText, rightX: rightEdge, y: 99.5,
                           font: .systemFont(ofSize: 12, weight: .regular), color: p.secondaryText)

        p.divider.setFill()
        NSRect(x: pad, y: 124, width: W - pad * 2, height: 1).fill()

        let footerFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        let footerRect = NSRect(x: pad, y: 131.5, width: W - pad * 2, height: 18)
        let timeText = clockText(state.fetchedAt ?? usage.fetchedAt)
        if let err = state.errorText {
            view.drawSingleLineTruncated("更新失败（\(err)）· 显示 \(timeText) 的数据", in: footerRect,
                                         font: footerFont, color: p.warn)
        } else if state.loading {
            view.drawSingleLineTruncated("正在刷新… · 上次 \(timeText)", in: footerRect,
                                         font: footerFont, color: p.tertiaryText)
        } else if state.stale {
            view.drawSingleLineTruncated("已超过 15 分钟未更新 · 上次 \(timeText)", in: footerRect,
                                         font: footerFont, color: p.warn)
        } else {
            view.drawSingleLineTruncated("更新于 \(timeText)", in: footerRect,
                                         font: footerFont, color: p.tertiaryText)
        }
    }

    // MARK: Account settings

    private func openAccountSettings(controller: WidgetController?) {
        let current = JMSAccount.loadConfig()
        let alert = NSAlert()
        alert.messageText = "JustMySocks 账号设置"
        alert.informativeText = "粘贴 JustMySocks 订阅链接即可，App 会自动提取账号信息。后台前缀地址可选，留空会自动尝试可用地址。重置 V2Ray 密码后订阅链接会变化，记得回来更新。"
        alert.alertStyle = .informational

        let width: CGFloat = 440
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 188))

        let urlLabel = NSTextField(labelWithString: "订阅链接")
        urlLabel.frame = NSRect(x: 0, y: 166, width: width, height: 18)
        acc.addSubview(urlLabel)

        let urlScroll = NSScrollView(frame: NSRect(x: 0, y: 100, width: width, height: 58))
        urlScroll.hasVerticalScroller = true
        urlScroll.autohidesScrollers = true
        urlScroll.borderType = .bezelBorder
        let urlTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 58))
        urlTextView.isEditable = true
        urlTextView.isRichText = false
        urlTextView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        urlTextView.string = current?.urlString ?? ""
        urlTextView.textContainerInset = NSSize(width: 4, height: 6)
        urlTextView.isHorizontallyResizable = false
        urlTextView.isVerticallyResizable = true
        urlTextView.autoresizingMask = [.width]
        urlTextView.textContainer?.widthTracksTextView = true
        urlTextView.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        urlTextView.isAutomaticQuoteSubstitutionEnabled = false
        urlTextView.isAutomaticDashSubstitutionEnabled = false
        urlTextView.isAutomaticTextReplacementEnabled = false
        urlTextView.isAutomaticSpellingCorrectionEnabled = false
        urlScroll.documentView = urlTextView
        acc.addSubview(urlScroll)

        let prefixLabel = NSTextField(labelWithString: "后台前缀地址（可选）")
        prefixLabel.frame = NSRect(x: 0, y: 78, width: width, height: 18)
        acc.addSubview(prefixLabel)

        let prefixField = NSTextField(frame: NSRect(x: 0, y: 52, width: width, height: 24))
        prefixField.placeholderString = "留空自动；例如 https://justmysocks6.net"
        prefixField.stringValue = current?.explicitPrefix.map { "https://\($0)" } ?? ""
        prefixField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        acc.addSubview(prefixField)

        let hint = NSTextField(wrappingLabelWithString: "订阅链接需包含 service= 和 id= 参数；前缀留空时自动依次尝试 justmysocks6.net → justmysocks5.net → justmysocks.net")
        hint.frame = NSRect(x: 0, y: 6, width: width, height: 36)
        hint.font = .systemFont(ofSize: 11, weight: .regular)
        hint.textColor = .secondaryLabelColor
        hint.isEditable = false
        hint.isSelectable = false
        hint.drawsBackground = false
        hint.isBordered = false
        acc.addSubview(hint)

        alert.accessoryView = acc
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = urlTextView

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        let urlString = urlTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard JMSAccount.parseSubscription(urlString) != nil else {
            let warn = NSAlert()
            warn.messageText = "订阅链接无效"
            warn.informativeText = "链接里需要包含 service= 和 id= 参数，请从 JustMySocks 后台复制完整的订阅链接。"
            warn.runModal()
            return
        }

        let prefixRaw = prefixField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var prefixHost: String?
        if !prefixRaw.isEmpty {
            guard let h = JMSAccount.normalizePrefixHost(prefixRaw) else {
                let warn = NSAlert()
                warn.messageText = "前缀地址无效"
                warn.informativeText = "请填写域名或完整地址，例如 https://justmysocks6.net。"
                warn.runModal()
                return
            }
            prefixHost = h
        }

        guard JMSAccount.saveAccountConfig(urlString: urlString, prefixHost: prefixHost) else {
            let warn = NSAlert()
            warn.messageText = "保存失败"
            warn.informativeText = "无法写入 ~/.config/jms-widget/config.json，请检查目录权限。"
            warn.runModal()
            return
        }
        log("account settings saved plugin=jms prefix=\(prefixHost ?? "auto")")
        controller?.refresh()
    }
}
