import Foundation

// MARK: - Shared formatting helpers

private let shortDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "M月d日"
    return f
}()

private let longDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "yyyy年M月d日"
    return f
}()

private let clockFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()

func percentText(_ v: Double) -> String {
    let clamped = v.isFinite ? min(max(v, 0), 99999) : 0
    return "\(Int(clamped.rounded()))%"
}

func shortDate(_ date: Date) -> String {
    shortDateFormatter.string(from: date)
}

func longDate(_ date: Date) -> String {
    longDateFormatter.string(from: date)
}

func clockText(_ date: Date) -> String {
    clockFormatter.string(from: date)
}

func shortResetText(for meter: Meter, now: Date = Date()) -> String {
    if meter.limited { return "已达限额" }
    let sec = meter.resetsAt.timeIntervalSince(now)
    if sec <= 0 { return "即将重置" }
    if sec < 3600 { return "\(max(1, Int(sec / 60))) 分钟后重置" }
    if sec < 86400 { return "\(Int(sec / 3600)) 小时后重置" }
    return "\(Int(sec / 86400)) 天后重置"
}

/// 数据超过 15 分钟没更新时提示
let dataStaleInterval: TimeInterval = 15 * 60

func isDataStale(_ date: Date, now: Date = Date()) -> Bool {
    now.timeIntervalSince(date) > dataStaleInterval
}
