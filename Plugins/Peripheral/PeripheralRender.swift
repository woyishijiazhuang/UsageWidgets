import AppKit

private let peripheralClockFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()

private func peripheralClock(_ date: Date) -> String {
    peripheralClockFormatter.string(from: date)
}

extension PeripheralPlugin {
    func renderPeripheral(view: WidgetView, state: PluginRenderState) {
        let p = palette(for: view.theme)
        guard let payload = state.snapshot,
              let snap = try? JSONDecoder().decode(PeripheralSnapshot.self, from: payload) else {
            view.drawEmptyState(title: displayName, state: state, palette: p)
            return
        }

        if snap.devices.isEmpty {
            if state.loading || state.errorText != nil {
                view.drawEmptyState(title: displayName, state: state, palette: p)
            } else {
                drawNoDevices(view: view, state: state, palette: p)
            }
            return
        }

        let dot = view.statusDotColor(palette: p, loading: state.loading,
                                      errorText: state.errorText,
                                      hasSnapshot: true, stale: state.stale)
        switch view.layoutSize {
        case .small:
            drawSmall(snap, state: state, view: view, palette: p, dotColor: dot)
        case .medium:
            drawMedium(snap, state: state, view: view, palette: p, dotColor: dot)
        case .large:
            drawLarge(snap, state: state, view: view, palette: p, dotColor: dot)
        }
    }

    // MARK: Shared helpers

    private func freshness(state: PluginRenderState, palette p: Palette) -> (text: String, color: NSColor) {
        let t = state.fetchedAt.map(peripheralClock) ?? "--:--"
        if state.errorText != nil {
            return ("更新失败（\(state.errorBrief ?? "未知错误")）· 上次 \(t)", p.warn)
        }
        if state.loading {
            return ("正在刷新…", p.tertiaryText)
        }
        if state.stale {
            return ("超过 15 分钟未更新 · \(t)", p.warn)
        }
        return ("更新于 \(t)", p.tertiaryText)
    }

    /// 电量条颜色：充电绿、低电量警示、正常用强调色
    private func barColor(_ device: PeripheralDevice, palette p: Palette) -> NSColor {
        guard let pct = device.percent else { return p.tertiaryText }
        if device.errorNote != nil { return p.tertiaryText }
        if !device.sleeping && device.charging { return p.okDot }
        if pct <= 15 { return p.danger }
        if pct <= 30 { return p.warn }
        return p.accent
    }

    /// 百分比文字颜色：主数字用前景色，低电量/充电才用状态色
    private func percentColor(_ device: PeripheralDevice, palette p: Palette) -> NSColor {
        guard let pct = device.percent else { return p.tertiaryText }
        if device.sleeping || device.errorNote != nil { return p.secondaryText }
        if device.charging { return p.okDot }
        if pct <= 15 { return p.danger }
        if pct <= 30 { return p.warn }
        return p.primaryText
    }

    private func percentText(_ device: PeripheralDevice) -> String {
        device.percent.map { "\($0)%" } ?? "--"
    }

    private func detailText(_ device: PeripheralDevice) -> String {
        if let note = device.errorNote {
            if let pct = device.percent, let at = device.readingAt {
                return "\(note) · 上次 \(pct)%（\(peripheralClock(at))）"
            }
            return note
        }
        if device.sleeping {
            if let pct = device.percent, let at = device.readingAt {
                return "休眠 · 上次 \(pct)%（\(peripheralClock(at))）"
            }
            return "休眠 · 未响应"
        }
        var parts = [device.kind, device.connection ?? "2.4G"]
        if let mv = device.voltageMV {
            parts.append(String(format: "%.2f V", Double(mv) / 1000.0))
        }
        if device.charging { parts.append("充电中") }
        return parts.joined(separator: " · ")
    }

    private func drawBatteryBar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
                                device: PeripheralDevice, palette p: Palette, view: WidgetView) {
        let track = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                                 xRadius: height / 2, yRadius: height / 2)
        p.track.setFill()
        track.fill()
        guard let pct = device.percent else { return }
        let frac = min(max(CGFloat(pct) / 100.0, 0), 1)
        guard frac > 0 else { return }
        let fillW = min(width, max(height, width * frac))
        let fill = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: fillW, height: height),
                                xRadius: height / 2, yRadius: height / 2)
        let color = barColor(device, palette: p)
        ((device.sleeping || device.errorNote != nil) ? color.withAlphaComponent(0.45) : color).setFill()
        fill.fill()
    }

    private func drawHeader(title: String, view: WidgetView,
                            palette p: Palette, dotColor: NSColor, pad: CGFloat,
                            titleSize: CGFloat, rightText: String? = nil, rightFontSize: CGFloat = 11) {
        let W = view.bounds.width
        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 16.5, width: 7, height: 7)).fill()
        view.drawText(title, at: NSPoint(x: pad + 13, y: 12),
                      font: .systemFont(ofSize: titleSize, weight: .semibold), color: p.primaryText)
        if let rightText = rightText {
            view.drawRightText(rightText, rightX: W - pad, y: 13,
                               font: .systemFont(ofSize: rightFontSize, weight: .regular),
                               color: p.secondaryText)
        }
    }

    // MARK: Small 164×164

    private func drawSmall(_ snap: PeripheralSnapshot, state: PluginRenderState, view: WidgetView,
                           palette p: Palette, dotColor: NSColor) {
        let W = view.bounds.width
        let pad: CGFloat = 14
        let right = W - pad

        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 17, width: 7, height: 7)).fill()
        view.drawText("外设电量", at: NSPoint(x: pad + 12, y: 12),
                      font: .systemFont(ofSize: 12, weight: .semibold), color: p.primaryText)

        let devices = Array(snap.devices.prefix(2))
        let rowTops: [CGFloat] = devices.count == 1 ? [64] : [38, 86]
        for (i, device) in devices.enumerated() {
            let y = rowTops[i]
            let nameRect = NSRect(x: pad, y: y, width: W - pad * 2 - 54, height: 16)
            view.drawSingleLineTruncated(device.name, in: nameRect,
                                         font: .systemFont(ofSize: 12, weight: .semibold),
                                         color: p.primaryText)
            view.drawRightText(percentText(device), rightX: right, y: y - 1.5,
                               font: .monospacedDigitSystemFont(ofSize: 17, weight: .semibold),
                               color: percentColor(device, palette: p))
            drawBatteryBar(x: pad, y: y + 22, width: W - pad * 2, height: 5,
                           device: device, palette: p, view: view)
        }

        let fresh = freshness(state: state, palette: p)
        view.drawSingleLineTruncated(fresh.text,
                                     in: NSRect(x: pad, y: 137, width: W - pad * 2, height: 16),
                                     font: .systemFont(ofSize: 11, weight: .regular),
                                     color: fresh.color)
    }

    // MARK: Medium 344×164

    private func drawMedium(_ snap: PeripheralSnapshot, state: PluginRenderState, view: WidgetView,
                            palette p: Palette, dotColor: NSColor) {
        let W = view.bounds.width
        let pad: CGFloat = 16
        let right = W - pad

        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 16.5, width: 7, height: 7)).fill()
        view.drawText("外设电量", at: NSPoint(x: pad + 13, y: 12),
                      font: .systemFont(ofSize: 13, weight: .semibold), color: p.primaryText)
        let fresh = freshness(state: state, palette: p)
        view.drawRightText(fresh.text, rightX: right, y: 13,
                           font: .systemFont(ofSize: 11, weight: .regular), color: fresh.color)

        let devices = Array(snap.devices.prefix(2))
        let rowTops: [CGFloat] = devices.count == 1 ? [64] : [38, 95]
        for (i, device) in devices.enumerated() {
            let y = rowTops[i]
            let nameRect = NSRect(x: pad, y: y, width: W - pad * 2 - 62, height: 18)
            view.drawSingleLineTruncated(device.name, in: nameRect,
                                         font: .systemFont(ofSize: 13.5, weight: .semibold),
                                         color: p.primaryText)
            view.drawRightText(percentText(device), rightX: right, y: y - 4,
                               font: .monospacedDigitSystemFont(ofSize: 22, weight: .semibold),
                               color: percentColor(device, palette: p))

            let detailRect = NSRect(x: pad, y: y + 21, width: W - pad * 2 - 62, height: 16)
            view.drawSingleLineTruncated(detailText(device), in: detailRect,
                                         font: .systemFont(ofSize: 11, weight: .regular),
                                         color: p.secondaryText)

            drawBatteryBar(x: pad, y: y + 40, width: W - pad * 2, height: 7,
                           device: device, palette: p, view: view)
        }
    }

    // MARK: Large 344×344

    private func drawLarge(_ snap: PeripheralSnapshot, state: PluginRenderState, view: WidgetView,
                           palette p: Palette, dotColor: NSColor) {
        let W = view.bounds.width
        let pad: CGFloat = 16
        let right = W - pad

        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 17, width: 7, height: 7)).fill()
        view.drawText("外设电量", at: NSPoint(x: pad + 13, y: 12),
                      font: .systemFont(ofSize: 13, weight: .semibold), color: p.primaryText)
        view.drawRightText("\(snap.devices.count) 台设备", rightX: right, y: 13,
                           font: .systemFont(ofSize: 11, weight: .regular), color: p.secondaryText)

        let devices = Array(snap.devices.prefix(4))
        let count = devices.count
        let rowTops: [CGFloat]
        let compact = count >= 3
        switch count {
        case 1: rowTops = [122]
        case 2: rowTops = [44, 174]
        case 3: rowTops = [44, 126, 208]
        default: rowTops = [42, 105, 168, 231]
        }
        let nameSize: CGFloat = compact ? 13.5 : 16
        let pctSize: CGFloat = compact ? 22 : 36
        let pctOffsetY: CGFloat = compact ? -4 : -10
        let detailOffsetY: CGFloat = compact ? 20 : 25
        let barOffsetY: CGFloat = compact ? 39 : 54
        let barHeight: CGFloat = compact ? 6 : 9
        let dividerOffsetY: CGFloat = count == 3 ? 64 : (count >= 4 ? 54 : 84)

        for (i, device) in devices.enumerated() where i < rowTops.count {
            let y = rowTops[i]
            let nameRect = NSRect(x: pad, y: y, width: W - pad * 2 - (compact ? 64 : 92), height: compact ? 18 : 22)
            view.drawSingleLineTruncated(device.name, in: nameRect,
                                         font: .systemFont(ofSize: nameSize, weight: .semibold),
                                         color: p.primaryText)
            view.drawRightText(percentText(device), rightX: right, y: y + pctOffsetY,
                               font: .monospacedDigitSystemFont(ofSize: pctSize, weight: compact ? .semibold : .bold),
                               color: percentColor(device, palette: p))
            view.drawSingleLineTruncated(detailText(device),
                                         in: NSRect(x: pad, y: y + detailOffsetY, width: W - pad * 2 - (compact ? 64 : 92), height: 16),
                                         font: .systemFont(ofSize: compact ? 11 : 12, weight: .regular),
                                         color: p.secondaryText)
            drawBatteryBar(x: pad, y: y + barOffsetY, width: W - pad * 2, height: barHeight,
                           device: device, palette: p, view: view)

            if i < count - 1 {
                p.divider.setFill()
                NSRect(x: pad, y: y + dividerOffsetY, width: W - pad * 2, height: 1).fill()
            }
        }

        let fresh = freshness(state: state, palette: p)
        view.drawText(fresh.text, at: NSPoint(x: pad, y: 300),
                      font: .systemFont(ofSize: 11, weight: .regular), color: fresh.color)
    }

    // MARK: Empty state

    private func drawNoDevices(view: WidgetView, state: PluginRenderState, palette p: Palette) {
        let W = view.bounds.width
        let H = view.bounds.height
        let pad: CGFloat = view.layoutSize == .small ? 14 : 16

        let dot = view.statusDotColor(palette: p, loading: false, errorText: state.errorText,
                                      hasSnapshot: true, stale: state.stale)
        drawHeader(title: "外设电量", view: view, palette: p,
                   dotColor: dot, pad: pad, titleSize: view.layoutSize == .small ? 12 : 13)
        view.drawCentered("未检测到受支持的外设", y: H / 2 - 16,
                          font: .systemFont(ofSize: 13, weight: .medium), color: p.primaryText, width: W)
        view.drawCentered(view.layoutSize == .small ? "请连接 ATK / 迈从外设" : "请连接 ATK / 迈从 2.4G 接收器或 USB 线",
                          y: H / 2 + 6,
                          font: .systemFont(ofSize: 11, weight: .regular), color: p.tertiaryText, width: W)
        let fresh = freshness(state: state, palette: p)
        if view.layoutSize != .small {
            let footerY: CGFloat = view.layoutSize == .large ? 300 : 137
            view.drawSingleLineTruncated(fresh.text,
                                         in: NSRect(x: pad, y: footerY, width: W - pad * 2, height: 16),
                                         font: .systemFont(ofSize: 11, weight: .regular),
                                         color: fresh.color)
        }
    }
}
