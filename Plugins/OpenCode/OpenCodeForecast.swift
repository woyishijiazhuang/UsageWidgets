import Foundation


struct ChartPoint {
    let t: TimeInterval
    let v: Double
}

struct Forecast {
    let current: Double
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

private let utcCalendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC") ?? .current
    return c
}()

func utcDayKey(_ date: Date) -> String {
    let c = utcCalendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

func buildForecast(meter: Meter, days: [DayCost], now: Date = Date()) -> Forecast {
    let reset = meter.resetsAt
    let cal = Calendar.current
    let start = cal.date(byAdding: .month, value: -1, to: reset) ?? reset.addingTimeInterval(-30 * 86400)
    let totalDays = max(1, reset.timeIntervalSince(start) / 86400)
    let elapsed = max(0.01, min(totalDays, now.timeIntervalSince(start) / 86400))
    let current = max(0, meter.percent)
    let dailyAvg = current / elapsed
    let projected = dailyAvg * totalDays
    let exhaust: Date? = (projected >= 100 && dailyAvg > 0) ? start.addingTimeInterval(100 / dailyAvg * 86400) : nil

    let costMap = Dictionary(days.map { ($0.date, $0.cost) }, uniquingKeysWith: +)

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

    let projectedPoints = [
        ChartPoint(t: now.timeIntervalSince1970, v: current),
        ChartPoint(t: reset.timeIntervalSince1970, v: projected),
    ]
    return Forecast(current: current, cycleStart: start, resetAt: reset, elapsedDays: elapsed,
                    totalDays: totalDays, dailyAvg: dailyAvg, projected: projected,
                    exhaustDate: exhaust, actualPoints: actual, projectedPoints: projectedPoints)
}
