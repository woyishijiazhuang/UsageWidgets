import Foundation


struct ChartPoint {
    let t: TimeInterval
    let v: Double
}

struct Forecast {
    let current: Double
    /// 周期刚开始、样本不足时为 false，此时 projected / exhaustDate 等预测字段不应展示
    let available: Bool
    let cycleStart: Date
    let resetAt: Date
    let elapsedDays: Double
    let totalDays: Double
    let dailyAvg: Double
    let projected: Double
    let exhaustDate: Date?
    let actualPoints: [ChartPoint]
    let projectedPoints: [ChartPoint]
}

enum OpenCodeForecast {
    /// 周期内至少累积满 1 天的数据才给出线性预测：否则刚重置的十几分钟会把少量用量放大成几千甚至几十万 %
    static let minimumForecastElapsedDays: Double = 1.0

    private static let utcCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .current
        return c
    }()

    static func utcDayKey(_ date: Date) -> String {
        let c = utcCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func buildForecast(meter: Meter, days: [DayCost], now: Date = Date()) -> Forecast {
        let reset = meter.resetsAt
        let cal = Calendar.current
        let start = cal.date(byAdding: .month, value: -1, to: reset) ?? reset.addingTimeInterval(-30 * 86400)
        let totalDays = max(1, reset.timeIntervalSince(start) / 86400)
        let rawElapsed = now.timeIntervalSince(start) / 86400
        let elapsed = max(0.01, min(totalDays, rawElapsed))
        let current = meter.percent.isFinite ? max(0, meter.percent) : 0
        let available = current > 0 && rawElapsed >= minimumForecastElapsedDays
        let dailyAvg = available ? current / elapsed : 0
        let rawProjected = available ? dailyAvg * totalDays : current
        let projected = rawProjected.isFinite ? rawProjected : current
        let exhaust: Date? = (available && projected >= 100 && dailyAvg > 0 && dailyAvg.isFinite)
            ? start.addingTimeInterval(100 / dailyAvg * 86400)
            : nil

        let costMap = Dictionary(
            days.compactMap { item -> (String, Double)? in
                guard item.cost.isFinite, item.cost >= 0 else { return nil }
                return (item.date, item.cost)
            },
            uniquingKeysWith: +
        )

        var dateList: [Date] = []
        var d = utcCalendar.startOfDay(for: start)
        let todayStart = utcCalendar.startOfDay(for: now)
        while d <= todayStart && dateList.count < 70 {
            dateList.append(d)
            guard let next = utcCalendar.date(byAdding: .day, value: 1, to: d) else { break }
            d = next
        }
        let totalCost = dateList.reduce(0.0) { $0 + max(0, costMap[utcDayKey($1)] ?? 0) }

        var actual: [ChartPoint] = [ChartPoint(t: start.timeIntervalSince1970, v: 0)]
        if totalCost > 0 {
            var cum = 0.0
            for (idx, day) in dateList.enumerated() {
                cum += max(0, costMap[utcDayKey(day)] ?? 0)
                let isToday = idx == dateList.count - 1
                let t = isToday ? now.timeIntervalSince1970 : min(now.timeIntervalSince1970, day.addingTimeInterval(86400).timeIntervalSince1970)
                let v = isToday ? current : current * cum / totalCost
                if let last = actual.last, t <= last.t + 0.5 {
                    actual[actual.count - 1] = ChartPoint(t: max(t, last.t), v: v)
                } else {
                    actual.append(ChartPoint(t: t, v: v))
                }
            }
        }
        if actual.count < 2 {
            actual.append(ChartPoint(t: now.timeIntervalSince1970, v: current))
        } else if let last = actual.last, abs(last.t - now.timeIntervalSince1970) > 60 {
            actual.append(ChartPoint(t: now.timeIntervalSince1970, v: current))
        }

        let projectedPoints: [ChartPoint]
        if available {
            projectedPoints = [
                ChartPoint(t: now.timeIntervalSince1970, v: current),
                ChartPoint(t: reset.timeIntervalSince1970, v: projected),
            ]
        } else {
            projectedPoints = []
        }
        return Forecast(current: current, available: available, cycleStart: start, resetAt: reset, elapsedDays: elapsed,
                        totalDays: totalDays, dailyAvg: dailyAvg, projected: projected,
                        exhaustDate: exhaust, actualPoints: actual, projectedPoints: projectedPoints)
    }
}
