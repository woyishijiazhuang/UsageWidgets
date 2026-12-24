import AppKit

extension OpenCodePlugin {

    func renderSnapshot(view: WidgetView, state: PluginRenderState) {
        let p = palette(for: view.theme)
        guard let payload = state.snapshot, let snap = try? JSONDecoder().decode(UsageSnapshot.self, from: payload) else {
            view.drawEmptyState(title: displayName, state: state, palette: p)
            return
        }
        let dot = view.statusDotColor(palette: p, loading: state.loading, errorText: state.errorText,
                                      hasSnapshot: true, stale: state.stale)
        let forecast = OpenCodeForecast.buildForecast(meter: snap.usage.monthly, days: snap.days)
        switch view.layoutSize {
        case .small:
            drawSmall(snap, state: state, view: view, forecast: forecast, palette: p, dotColor: dot)
        case .medium:
            drawMedium(snap, state: state, view: view, forecast: forecast, palette: p, dotColor: dot)
        case .large:
            drawLarge(snap, state: state, view: view, forecast: forecast, palette: p, dotColor: dot)
        }
    }

    func freshnessInfo(for snap: UsageSnapshot, state: PluginRenderState, palette p: Palette) -> (text: String, color: NSColor) {
        let t = clockText(state.fetchedAt ?? snap.fetchedAt)
        if state.errorText != nil {
            return ("更新失败（\(state.errorBrief ?? "未知错误")）· 上次 \(t)", p.warn)
        }
        if state.loading {
            return ("正在刷新…", p.tertiaryText)
        }
        if state.stale {
            return ("已超过 15 分钟未更新 · \(t)", p.warn)
        }
        return ("更新于 \(t)", p.tertiaryText)
    }

    func drawSmall(_ snap: UsageSnapshot, state: PluginRenderState, view: WidgetView, forecast: Forecast, palette p: Palette, dotColor: NSColor) {
        let W = view.bounds.width
        let pad: CGFloat = 14
        let right = W - pad

        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 17, width: 7, height: 7)).fill()
        view.drawText("OpenCode Go", at: NSPoint(x: pad + 12, y: 12),
                 font: .systemFont(ofSize: 12, weight: .semibold), color: p.primaryText)

        let rows: [(String, Meter)] = [
            ("5 小时", snap.usage.rolling),
            ("本周", snap.usage.weekly),
            ("本月", snap.usage.monthly),
        ]
        for (i, row) in rows.enumerated() {
            let y = 38 + CGFloat(i) * 28
            view.drawText(row.0, at: NSPoint(x: pad, y: y),
                     font: .systemFont(ofSize: 11, weight: .medium), color: p.secondaryText)
            let color: NSColor = row.1.limited ? p.danger : (row.1.percent >= 80 ? p.warn : p.primaryText)
            view.drawRightText(percentText(row.1.percent), rightX: right, y: y - 0.5,
                          font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), color: color)
            view.drawBar(x: pad, y: y + 16, width: W - pad * 2, height: 5,
                    percent: row.1.percent, limited: row.1.limited, palette: p)
        }

        let footer: String
        let footerColor: NSColor
        if state.errorText != nil {
            footer = "更新失败 · \(state.errorBrief ?? "未知错误")"
            footerColor = p.warn
        } else if let exhaust = forecast.exhaustDate {
            footer = "预计 \(shortDate(exhaust)) 触顶"
            footerColor = p.chartGold
        } else if forecast.available {
            footer = "月底预计 \(percentText(forecast.projected))"
            footerColor = p.secondaryText
        } else if forecast.current > 0 {
            footer = "数据积累中，暂不预估"
            footerColor = p.tertiaryText
        } else {
            footer = "等待用量数据"
            footerColor = p.tertiaryText
        }
        view.drawSingleLineTruncated(
            footer,
            in: NSRect(x: pad, y: 137, width: W - pad * 2, height: 16),
            font: .systemFont(ofSize: 11, weight: .medium),
            color: footerColor
        )
    }

    func drawMedium(_ snap: UsageSnapshot, state: PluginRenderState, view: WidgetView, forecast: Forecast, palette p: Palette, dotColor: NSColor) {
        let W = view.bounds.width
        let pad: CGFloat = 16
        let right = W - pad

        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 16.5, width: 7, height: 7)).fill()
        view.drawText("OpenCode Go", at: NSPoint(x: pad + 13, y: 12),
                 font: .systemFont(ofSize: 13, weight: .semibold), color: p.primaryText)
        let fresh = freshnessInfo(for: snap, state: state, palette: p)
        view.drawRightText(fresh.text, rightX: right, y: 13,
                      font: .systemFont(ofSize: 10.5, weight: .regular), color: fresh.color)

        // Left: monthly headline + forecast
        let colX: CGFloat = pad
        view.drawText("月度额度", at: NSPoint(x: colX, y: 40),
                 font: .systemFont(ofSize: 11, weight: .medium), color: p.secondaryText)
        let bigColor: NSColor = snap.usage.monthly.limited ? p.danger : p.primaryText
        let bigFont = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .bold)
        view.drawText(percentText(snap.usage.monthly.percent), at: NSPoint(x: colX, y: 52),
                 font: bigFont, color: bigColor)

        if forecast.available {
            view.drawText("日均 \(String(format: "%.1f%%", forecast.dailyAvg))", at: NSPoint(x: colX, y: 94),
                     font: .systemFont(ofSize: 11.5, weight: .regular), color: p.secondaryText)
            let forecastText: String
            let forecastColor: NSColor
            if let exhaust = forecast.exhaustDate {
                forecastText = "\(shortDate(exhaust)) 触及上限"
                forecastColor = p.chartGold
            } else {
                forecastText = "月底预计 \(percentText(forecast.projected))"
                forecastColor = p.secondaryText
            }
            view.drawText(forecastText, at: NSPoint(x: colX, y: 112),
                     font: .systemFont(ofSize: 12, weight: .medium), color: forecastColor)
        } else {
            let hint = forecast.current > 0 ? "数据积累中，暂不预估" : "暂无足够数据预估"
            view.drawText(hint, at: NSPoint(x: colX, y: 100),
                     font: .systemFont(ofSize: 11.5, weight: .regular), color: p.tertiaryText)
        }
        view.drawText("\(shortDate(snap.usage.monthly.resetsAt)) 重置", at: NSPoint(x: colX, y: 131),
                 font: .systemFont(ofSize: 11, weight: .regular), color: p.tertiaryText)

        // Right: three meters
        let rows: [(String, Meter)] = [
            ("5 小时", snap.usage.rolling),
            ("本周", snap.usage.weekly),
            ("本月", snap.usage.monthly),
        ]
        let col2X: CGFloat = 178
        let col2W = right - col2X
        let labelFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let resetFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        for (i, row) in rows.enumerated() {
            let y = 38 + CGFloat(i) * 33
            view.drawText(row.0, at: NSPoint(x: col2X, y: y), font: labelFont, color: p.secondaryText)
            let pctStr = percentText(row.1.percent)
            let color: NSColor = row.1.limited ? p.danger : (row.1.percent >= 80 ? p.warn : p.primaryText)
            view.drawRightText(pctStr, rightX: right, y: y - 0.5, font: pctFont, color: color)
            if i < 2 {
                let hint = shortResetText(for: row.1)
                let labelW = view.textWidth(row.0, font: labelFont)
                let pctW = view.textWidth(pctStr, font: pctFont)
                let hintW = view.textWidth(hint, font: resetFont)
                if col2X + labelW + 5 + hintW + 6 <= right - pctW {
                    let hintColor = row.1.limited ? p.danger.withAlphaComponent(0.85) : p.tertiaryText
                    view.drawText(hint, at: NSPoint(x: col2X + labelW + 5, y: y + 1.5), font: resetFont, color: hintColor)
                }
            }
            view.drawBar(x: col2X, y: y + 17, width: col2W, height: 6,
                    percent: row.1.percent, limited: row.1.limited, palette: p)
        }
    }

    func drawLarge(_ snap: UsageSnapshot, state: PluginRenderState, view: WidgetView, forecast: Forecast, palette p: Palette, dotColor: NSColor) {
        let W = view.bounds.width
        let pad: CGFloat = 16
        let right = W - pad

        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 17, width: 7, height: 7)).fill()
        view.drawText("OpenCode Go", at: NSPoint(x: pad + 13, y: 12),
                 font: .systemFont(ofSize: 13, weight: .semibold), color: p.primaryText)
        let fresh = freshnessInfo(for: snap, state: state, palette: p)
        view.drawRightText(fresh.text, rightX: right, y: 13,
                      font: .systemFont(ofSize: 10.5, weight: .regular), color: fresh.color)

        // Headline
        let monthly = snap.usage.monthly
        let headColor: NSColor = monthly.limited ? p.danger : p.primaryText
        let headText = "月度额度已用 \(percentText(monthly.percent))"
        view.drawText(headText, at: NSPoint(x: pad, y: 35),
                 font: .systemFont(ofSize: 21, weight: .bold), color: headColor)

        // Sub lines
        view.drawText("Go 用量 · \(longDate(monthly.resetsAt))续费", at: NSPoint(x: pad, y: 67),
                 font: .systemFont(ofSize: 11.5, weight: .regular), color: p.secondaryText)
        if forecast.available {
            let line: String
            let color: NSColor
            if let exhaust = forecast.exhaustDate {
                line = "按当前速度，将于 \(longDate(exhaust)) 达到上限"
                color = p.chartGold
            } else {
                line = "按当前速度，月底预计使用 \(percentText(forecast.projected))"
                color = p.secondaryText
            }
            view.drawText(line, at: NSPoint(x: pad, y: 84),
                     font: .systemFont(ofSize: 11.5, weight: .medium), color: color)
        } else {
            let hint = forecast.current > 0 ? "数据积累中，暂不预估月底用量" : "暂无足够数据预估月底用量"
            view.drawText(hint, at: NSPoint(x: pad, y: 84),
                     font: .systemFont(ofSize: 11.5, weight: .regular), color: p.tertiaryText)
        }

        // Chart
        let chartLeft: CGFloat = 44
        let chartRight = W - pad
        let chartTop: CGFloat = 110
        let chartBottom: CGFloat = 268
        let chartW = chartRight - chartLeft
        let chartH = chartBottom - chartTop

        let reset = forecast.resetAt
        let start = forecast.cycleStart
        let span = max(1, reset.timeIntervalSince(start))
        let projectedValue = forecast.available ? forecast.projected : 0
        let safeProjected = projectedValue.isFinite ? max(0, projectedValue) : 0
        let rawMax = max(125.0, ceil(max(safeProjected, 100.0) / 50.0) * 50.0)
        let targetTicks = 4.0
        let rawStep = max(50.0, rawMax / targetTicks)
        let stepCandidates: [Double] = [50, 100, 200, 250, 500, 1000, 2000, 5000, 10000]
        let yStep = stepCandidates.first(where: { $0 >= rawStep }) ?? pow(10, ceil(log10(rawStep)))
        let yMax = max(125.0, ceil(max(safeProjected, 100.0) / yStep) * yStep)

        func xFor(_ t: TimeInterval) -> CGFloat {
            let ratio = CGFloat((t - start.timeIntervalSince1970) / span)
            return chartLeft + min(max(ratio, 0), 1) * chartW
        }
        func yFor(_ v: Double) -> CGFloat {
            let safeV = v.isFinite ? v : 0
            let ratio = CGFloat(min(max(safeV, 0), yMax) / yMax)
            return chartBottom - ratio * chartH
        }

        // Grid + y labels
        var tick = 0.0
        while tick <= yMax + 0.01 {
            let y = yFor(tick)
            p.chartGrid.setFill()
            NSRect(x: chartLeft, y: y - 0.5, width: chartW, height: 1).fill()
            view.drawRightText("\(Int(tick))%", rightX: chartLeft - 7, y: y - 6,
                          font: .monospacedDigitSystemFont(ofSize: 10, weight: .regular), color: p.secondaryText)
            tick += yStep
        }
        // 100% dashed limit line
        if yMax > 100 {
            let y100 = yFor(100)
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: chartLeft, y: y100))
            dash.line(to: NSPoint(x: chartRight, y: y100))
            dash.setLineDash([4, 4], count: 2, phase: 0)
            p.chartLimit.setStroke()
            dash.lineWidth = 1
            dash.stroke()
        }

        // Actual area + line
        if forecast.actualPoints.count >= 2 {
            let area = NSBezierPath()
            area.move(to: NSPoint(x: xFor(forecast.actualPoints[0].t), y: chartBottom))
            for pt in forecast.actualPoints {
                area.line(to: NSPoint(x: xFor(pt.t), y: yFor(pt.v)))
            }
            let lastX = xFor(forecast.actualPoints[forecast.actualPoints.count - 1].t)
            area.line(to: NSPoint(x: lastX, y: chartBottom))
            area.close()
            p.chartGreen.withAlphaComponent(0.10).setFill()
            area.fill()

            let line = NSBezierPath()
            line.move(to: NSPoint(x: xFor(forecast.actualPoints[0].t), y: yFor(forecast.actualPoints[0].v)))
            for pt in forecast.actualPoints.dropFirst() {
                line.line(to: NSPoint(x: xFor(pt.t), y: yFor(pt.v)))
            }
            line.lineJoinStyle = .round
            line.lineCapStyle = .round
            p.chartGreen.setStroke()
            line.lineWidth = 2
            line.stroke()
        }

        // Projected area + line
        if forecast.available, let lastActual = forecast.actualPoints.last {
            let nowPt = NSPoint(x: xFor(lastActual.t), y: yFor(lastActual.v))
            let endPt = NSPoint(x: chartRight, y: yFor(forecast.projected))
            let pArea = NSBezierPath()
            pArea.move(to: NSPoint(x: nowPt.x, y: chartBottom))
            pArea.line(to: nowPt)
            pArea.line(to: endPt)
            pArea.line(to: NSPoint(x: chartRight, y: chartBottom))
            pArea.close()
            p.chartGold.withAlphaComponent(0.09).setFill()
            pArea.fill()

            let pLine = NSBezierPath()
            pLine.move(to: nowPt)
            pLine.line(to: endPt)
            p.chartGold.setStroke()
            pLine.lineWidth = 2
            pLine.stroke()

            // Marker at current point
            let r: CGFloat = 4
            let marker = NSBezierPath(ovalIn: NSRect(x: nowPt.x - r, y: nowPt.y - r, width: r * 2, height: r * 2))
            p.chartGreen.setStroke()
            p.chartGreen.withAlphaComponent(0.25).setFill()
            marker.fill()
            marker.lineWidth = 2
            marker.stroke()

            // Marker + label at projected end
            let endMarker = NSBezierPath(ovalIn: NSRect(x: endPt.x - r, y: endPt.y - r, width: r * 2, height: r * 2))
            p.chartGold.setStroke()
            p.chartGold.withAlphaComponent(0.25).setFill()
            endMarker.fill()
            endMarker.lineWidth = 2
            endMarker.stroke()

            let pctLabel = percentText(forecast.projected)
            view.drawRightText(pctLabel, rightX: chartRight, y: max(chartTop - 2, endPt.y - 20),
                          font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold), color: p.chartGold)
        }

        // X labels
        let labelDates: [(Double, String)] = [
            (0, shortDate(start)),
            (0.33, shortDate(start.addingTimeInterval(span * 0.33))),
            (0.66, shortDate(start.addingTimeInterval(span * 0.66))),
            (1, shortDate(reset)),
        ]
        for (idx, item) in labelDates.enumerated() {
            let x = chartLeft + CGFloat(item.0) * chartW
            let w = view.textWidth(item.1, font: .systemFont(ofSize: 10, weight: .regular))
            var px = x - w / 2
            if idx == 0 { px = chartLeft }
            if idx == labelDates.count - 1 { px = chartRight - w }
            view.drawText(item.1, at: NSPoint(x: px, y: 276),
                     font: .systemFont(ofSize: 10, weight: .regular), color: p.secondaryText)
        }

        // Footer: daily average + legend
        let avgText = forecast.available ? "日均 \(String(format: "%.1f%%", forecast.dailyAvg))" : "日均 --"
        view.drawText(avgText, at: NSPoint(x: pad, y: 300),
                 font: .systemFont(ofSize: 12, weight: .medium), color: p.secondaryText)

        let legendFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        var lx = right
        // 月度上限
        let capW = view.textWidth("月度上限", font: legendFont)
        lx -= capW
        view.drawText("月度上限", at: NSPoint(x: lx, y: 301), font: legendFont, color: p.secondaryText)
        lx -= 10
        let dashL = NSBezierPath()
        dashL.move(to: NSPoint(x: lx - 7, y: 308))
        dashL.line(to: NSPoint(x: lx, y: 308))
        dashL.setLineDash([2, 2], count: 2, phase: 0)
        p.chartLimit.setStroke()
        dashL.lineWidth = 1.5
        dashL.stroke()
        lx -= 20
        // 预测
        let goldW = view.textWidth("预测", font: legendFont)
        lx -= goldW
        view.drawText("预测", at: NSPoint(x: lx, y: 301), font: legendFont, color: p.secondaryText)
        lx -= 10
        p.chartGold.setFill()
        NSBezierPath(ovalIn: NSRect(x: lx - 5, y: 304, width: 5, height: 5)).fill()
        lx -= 18
        // 用量
        let greenW = view.textWidth("用量", font: legendFont)
        lx -= greenW
        view.drawText("用量", at: NSPoint(x: lx, y: 301), font: legendFont, color: p.secondaryText)
        lx -= 10
        p.chartGreen.setFill()
        NSBezierPath(ovalIn: NSRect(x: lx - 5, y: 304, width: 5, height: 5)).fill()
    }
}
