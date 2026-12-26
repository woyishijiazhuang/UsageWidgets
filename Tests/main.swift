import Foundation
import CoreGraphics

private var passed = 0
private var failed = 0

private func check(_ condition: Bool, _ name: String) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name)")
    }
}

private func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    if actual == expected {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name) — got \(actual), expected \(expected)")
    }
}

private func approx(_ a: Double, _ b: Double, tolerance: Double = 1e-6) -> Bool {
    a.isFinite && b.isFinite && abs(a - b) <= tolerance
}

private func checkPoint(_ actual: CGPoint, _ expected: CGPoint, _ name: String) {
    if approx(Double(actual.x), Double(expected.x), tolerance: 1e-4)
        && approx(Double(actual.y), Double(expected.y), tolerance: 1e-4) {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name) — got (\(actual.x), \(actual.y)), expected (\(expected.x), \(expected.y))")
    }
}

private let utcCalendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

// MARK: - OpenCodeForecast

private func testForecast() {
    let reset = utcDate(2027, 1, 1)
    let start = Calendar.current.date(byAdding: .month, value: -1, to: reset)!
    let totalDays = reset.timeIntervalSince(start) / 86400

    // 周期开始 5 分钟：样本不足，不应给出外推
    let early = OpenCodeForecast.buildForecast(
        meter: Meter(percent: 5, limited: false, resetsAt: reset),
        days: [],
        now: start.addingTimeInterval(5 * 60)
    )
    check(!early.available, "forecast unavailable within first day")
    check(approx(early.projected, 5), "early forecast falls back to current usage")
    check(early.dailyAvg == 0, "early forecast has no daily average")
    check(early.exhaustDate == nil, "early forecast has no exhaust date")
    check(early.projectedPoints.isEmpty, "early forecast has no projected points")
    check(early.actualPoints.count >= 2, "early forecast still has actual points")

    // 周期第 2 天：50% 用量 → 日均约 25%，预计约 775%（不再是指数级放大）
    let twoDays = start.addingTimeInterval(2 * 86400)
    let mid = OpenCodeForecast.buildForecast(
        meter: Meter(percent: 50, limited: false, resetsAt: reset),
        days: [],
        now: twoDays
    )
    check(mid.available, "forecast available after one day")
    check(approx(mid.dailyAvg, 25, tolerance: 0.1), "daily average after two days")
    check(approx(mid.projected, 25 * totalDays, tolerance: 1.0), "projected usage after two days")
    check(mid.projected < 1000, "projected usage stays within a sane range")
    if let exhaust = mid.exhaustDate {
        check(exhaust > twoDays && exhaust < reset, "exhaust date within the cycle")
    } else {
        check(false, "exhaust date should exist when projected >= 100%")
    }

    // 刚好满 1 天多一点：开始给出预测
    let afterOneDay = OpenCodeForecast.buildForecast(
        meter: Meter(percent: 10, limited: false, resetsAt: reset),
        days: [],
        now: start.addingTimeInterval(86400 + 3600)
    )
    check(afterOneDay.available, "forecast available after one day plus one hour")

    // 零用量：不预测
    let zero = OpenCodeForecast.buildForecast(
        meter: Meter(percent: 0, limited: false, resetsAt: reset),
        days: [],
        now: twoDays
    )
    check(!zero.available, "zero usage has no forecast")
    check(zero.exhaustDate == nil, "zero usage has no exhaust date")

    // 非有限百分比：按 0 处理
    let nan = OpenCodeForecast.buildForecast(
        meter: Meter(percent: .nan, limited: false, resetsAt: reset),
        days: [],
        now: twoDays
    )
    check(approx(nan.current, 0), "non-finite percent is clamped to zero")
    check(!nan.available, "non-finite percent has no forecast")

    // 极端百分比：预测值必须收敛为有限数，避免渲染/格式化崩溃
    let huge = OpenCodeForecast.buildForecast(
        meter: Meter(percent: .greatestFiniteMagnitude, limited: false, resetsAt: reset),
        days: [],
        now: twoDays
    )
    check(huge.projected.isFinite, "huge percent projection stays finite")

    // 历史日花费参与实际曲线
    let days = [
        DayCost(date: OpenCodeForecast.utcDayKey(start), cost: 1),
        DayCost(date: OpenCodeForecast.utcDayKey(start.addingTimeInterval(86400)), cost: 3),
        DayCost(date: OpenCodeForecast.utcDayKey(start.addingTimeInterval(2 * 86400)), cost: .nan),
    ]
    let charted = OpenCodeForecast.buildForecast(
        meter: Meter(percent: 40, limited: false, resetsAt: reset),
        days: days,
        now: twoDays
    )
    check(charted.actualPoints.count >= 2, "actual chart points built from history")
    check(charted.actualPoints.allSatisfy { $0.v.isFinite && $0.t.isFinite }, "chart points are finite")
    check(charted.actualPoints.last.map { approx($0.v, 40) } ?? false, "last actual point equals current usage")
}

// MARK: - JMS parsing

private func testJMS() {
    let good = JMSAccount.parseSubscription("https://justmysocks6.net/members/getsub.php?service=12345&amp;id=abcdef")
    checkEqual(good?.service, "12345", "JMS service parsed")
    checkEqual(good?.id, "abcdef", "JMS id parsed")
    checkEqual(good?.host, "justmysocks6.net", "JMS preferred host detected")

    let subHost = JMSAccount.parseSubscription("https://jmssub.net/members/getsub.php?service=1&id=2")
    check(subHost?.service == "1" && subHost?.id == "2", "JMS subscription link parsed")
    check(subHost?.host == nil, "JMS non-justmysocks host is not used as API host")

    check(JMSAccount.parseSubscription("https://justmysocks6.net/path?service=&id=2") == nil, "JMS empty service rejected")
    check(JMSAccount.parseSubscription("ftp://justmysocks6.net/?service=1&id=2") == nil, "JMS non-http scheme rejected")
    check(JMSAccount.parseSubscription("https://bad_host.net/?service=1&id=2") == nil, "JMS invalid hostname rejected")
    check(JMSAccount.parseSubscription("not a url") == nil, "JMS garbage rejected")

    checkEqual(JMSAccount.normalizePrefixHost("justmysocks5.net"), "justmysocks5.net", "prefix without scheme")
    checkEqual(JMSAccount.normalizePrefixHost(" https://JustMySocks6.net/ "), "justmysocks6.net", "prefix with path and case")
    checkEqual(JMSAccount.normalizePrefixHost("http://justmysocks6.net"), "justmysocks6.net", "prefix http accepted")
    check(JMSAccount.normalizePrefixHost("") == nil, "empty prefix rejected")
    check(JMSAccount.normalizePrefixHost("https://user:pass@justmysocks6.net") == nil, "prefix with credentials rejected")
    check(JMSAccount.normalizePrefixHost("https://-bad.net") == nil, "prefix with leading hyphen rejected")
    check(JMSAccount.normalizePrefixHost("https://bad_host.net") == nil, "prefix with underscore rejected")

    let payload = Data("""
    {"monthly_bw_limit_b": 500000000000, "bw_counter_b": "1234567890", "bw_reset_day_of_month": 20}
    """.utf8)
    let usage = JMSNetworking.parseUsagePayload(payload)
    checkEqual(usage?.limitBytes, 500_000_000_000, "JMS limit parsed")
    checkEqual(usage?.usedBytes, 1_234_567_890, "JMS used parsed from string")
    checkEqual(usage?.resetDay, 20, "JMS reset day parsed")

    let boolPayload = Data("""
    {"monthly_bw_limit_b": true, "bw_counter_b": 1, "bw_reset_day_of_month": 20}
    """.utf8)
    check(JMSNetworking.parseUsagePayload(boolPayload) == nil, "JMS boolean limit rejected")

    let negativePayload = Data("""
    {"monthly_bw_limit_b": 100, "bw_counter_b": -1, "bw_reset_day_of_month": 20}
    """.utf8)
    check(JMSNetworking.parseUsagePayload(negativePayload) == nil, "JMS negative usage rejected")

    let badDayPayload = Data("""
    {"monthly_bw_limit_b": 100, "bw_counter_b": 10, "bw_reset_day_of_month": 32}
    """.utf8)
    check(JMSNetworking.parseUsagePayload(badDayPayload) == nil, "JMS out-of-range reset day rejected")

    let zeroLimitPayload = Data("""
    {"monthly_bw_limit_b": 0, "bw_counter_b": 10, "bw_reset_day_of_month": 20}
    """.utf8)
    check(JMSNetworking.parseUsagePayload(zeroLimitPayload) == nil, "JMS zero limit rejected")
}

// MARK: - OpenCode parsing

private func testOpenCodeParsing() {
    let rows = OpenCodeNetworking.parseCSVRows("a,b\n\"x,y\",\"he said \"\"hi\"\"\"\r\n")
    checkEqual(rows.count, 2, "CSV row count")
    checkEqual(rows.first ?? [], ["a", "b"], "CSV simple header")
    checkEqual(rows.last ?? [], ["x,y", "he said \"hi\""], "CSV quoted comma, escaped quote, CRLF")

    let quotedNewline = OpenCodeNetworking.parseCSVRows("a,\"line1\nline2\"\n")
    checkEqual(quotedNewline.count, 1, "CSV quoted newline stays in one row")
    checkEqual(quotedNewline.first ?? [], ["a", "line1\nline2"], "CSV quoted newline field")

    let csv = [
        "day,provider,cost_usd,note",
        "2026-12-01,opencode-go,1.25,\"hello, world\"",
        "2026-12-01,opencode-go,0.75,\"line1\nline2\"",
        "2026-12-01,other,9.0,x",
        "2026-12-02,opencode-go,-1,bad",
        "2026-12-02,opencode-go,nan,bad",
        "2026-12-02,opencode-go,2.0,\"quoted \"\"value\"\"\"",
    ].joined(separator: "\r\n")
    let daily = OpenCodeNetworking.parseProviderDailyCosts(csv: csv)
    checkEqual(daily.map { $0.date }, ["2026-12-01", "2026-12-02"], "provider daily cost dates")
    checkEqual(daily.count, 2, "provider daily cost row count")
    if daily.count == 2 {
        check(approx(daily[0].cost, 2.0), "provider daily cost summed for duplicate day")
        check(approx(daily[1].cost, 2.0), "provider daily cost keeps only valid opencode-go rows")
    }

    let meter = OpenCodeNetworking.parseMeter([
        "percent": 42.5,
        "resetsAt": "2026-12-31T00:00:00Z",
        "status": "ok",
    ])
    check(meter.map { approx($0.percent, 42.5) } ?? false, "meter percent parsed")
    check(meter.map { !$0.limited } ?? false, "meter not limited below 100")
    check(meter.map { $0.resetsAt == OpenCodeNetworking.parseISO("2026-12-31T00:00:00Z") } ?? false, "meter resetsAt parsed")
    check(OpenCodeNetworking.parseMeter([
        "percent": true,
        "resetsAt": "2026-12-31T00:00:00Z",
    ]) == nil, "meter boolean percent rejected")
    check(OpenCodeNetworking.parseMeter([
        "percent": 100.0,
        "resetsAt": "2026-12-31T00:00:00Z",
    ])?.limited == true, "meter at 100% is limited")
    check(OpenCodeNetworking.parseMeter([
        "percent": 10.0,
        "resetsAt": "2026-12-31T00:00:00Z",
        "status": "rate-limited",
    ])?.limited == true, "meter rate-limited status")
    check(OpenCodeNetworking.parseMeter([
        "percent": 10.0,
        "resetsAt": "not a date",
    ]) == nil, "meter bad resetsAt rejected")
    check(OpenCodeNetworking.parseMeter([
        "percent": 1e300,
        "resetsAt": "2026-12-31T00:00:00Z",
    ]) == nil, "meter absurd percent rejected")
    check(OpenCodeNetworking.parseMeter([
        "percent": -1.0,
        "resetsAt": "2026-12-31T00:00:00Z",
    ]) == nil, "meter negative percent rejected")

    checkEqual(percentText(1e300), "99999%", "percentText clamps huge values")
    checkEqual(percentText(.infinity), "0%", "percentText handles infinity")
    checkEqual(percentText(.nan), "0%", "percentText handles nan")
    checkEqual(percentText(-3), "0%", "percentText clamps negative values")
    checkEqual(percentText(42.6), "43%", "percentText rounds normal values")

    let usageJSON = """
    {"usage":{
      "rolling":{"percent":10,"resetsAt":"2026-12-25T05:00:00Z","status":"ok"},
      "weekly":{"percent":20,"resetsAt":"2026-12-28T00:00:00Z"},
      "monthly":{"percent":30,"resetsAt":"2027-01-01T00:00:00Z","status":"rate-limited"}
    }}
    """
    let usage = OpenCodeNetworking.parseUsage(Data(usageJSON.utf8))
    check(usage != nil, "usage payload parsed")
    checkEqual(usage?.rolling.percent, 10, "usage rolling percent")
    checkEqual(usage?.weekly.percent, 20, "usage weekly percent")
    check(usage?.monthly.limited == true, "usage monthly limited status")
    check(OpenCodeNetworking.parseUsage(Data("""
    {"usage":{"rolling":{"percent":1,"resetsAt":"2026-12-25T05:00:00Z"}}}
    """.utf8)) == nil, "usage payload missing meters rejected")

    let costJSON = """
    [
      {"date":"2026-12-01T12:00:00Z","totalCostMicroCents":"250000000"},
      {"date":"2026-12-01","totalCostMicroCents":50000000},
      {"date":"2026-12-02","totalCostMicroCents":true},
      {"date":"2026-12-03","totalCostMicroCents":"-100"}
    ]
    """
    let costByDay = OpenCodeNetworking.parseCostByDay(Data(costJSON.utf8))
    checkEqual(costByDay?.count, 1, "cost-by-day valid row count")
    checkEqual(costByDay?.first?.date, "2026-12-01", "cost-by-day date prefix")
    check(costByDay?.first.map { approx($0.cost, 3.0) } ?? false, "cost-by-day microcents summed")
    check(OpenCodeNetworking.parseCostByDay(Data("{\"not\":\"an array\"}".utf8)) == nil, "cost-by-day non-array rejected")

    check(OpenCodeNetworking.parseISO("2026-12-25T05:00:00Z") != nil, "ISO basic parsed")
    check(OpenCodeNetworking.parseISO("2026-12-25T05:00:00.123Z") != nil, "ISO fractional parsed")
    check(OpenCodeNetworking.parseISO("nonsense") == nil, "ISO garbage rejected")
}

// MARK: - Network security helpers

private func testNetworkSecurity() {
    check(NetworkSecurity.isAllowedEndpointURL(URL(string: "https://opencode.ai/console")!), "https endpoint allowed")
    check(NetworkSecurity.isAllowedEndpointURL(URL(string: "http://127.0.0.1:8080/api")!), "loopback http allowed")
    check(NetworkSecurity.isAllowedEndpointURL(URL(string: "http://localhost:8080/api")!), "localhost http allowed")
    check(!NetworkSecurity.isAllowedEndpointURL(URL(string: "http://example.com/api")!), "remote http rejected")
    check(!NetworkSecurity.isAllowedEndpointURL(URL(string: "file:///etc/passwd")!), "file scheme rejected")
    check(!NetworkSecurity.isAllowedEndpointURL(URL(string: "https://")!), "empty host rejected")

    check(NetworkSecurity.parseProxy("127.0.0.1:7897")?.host == "127.0.0.1", "proxy host without scheme")
    check(NetworkSecurity.parseProxy("127.0.0.1:7897")?.port == 7897, "proxy port without scheme")
    check(NetworkSecurity.parseProxy("http://127.0.0.1:7897")?.port == 7897, "proxy with http scheme")
    check(NetworkSecurity.parseProxy("https://proxy.local:8443")?.host == "proxy.local", "proxy with https scheme")
    check(NetworkSecurity.parseProxy("127.0.0.1") == nil, "proxy without port rejected")
    check(NetworkSecurity.parseProxy("127.0.0.1:70000") == nil, "proxy with invalid port rejected")
    check(NetworkSecurity.parseProxy("socks5://127.0.0.1:1080") == nil, "non-http proxy scheme rejected")
    check(NetworkSecurity.parseProxy("") == nil, "empty proxy rejected")
    check(NetworkSecurity.parseProxy(nil) == nil, "nil proxy rejected")

    check(NetworkSecurity.effectivePort(of: URL(string: "https://example.com/x")!) == 443, "https default port")
    check(NetworkSecurity.effectivePort(of: URL(string: "https://example.com:443/x")!) == 443, "https explicit default port")
    check(NetworkSecurity.effectivePort(of: URL(string: "http://example.com/x")!) == 80, "http default port")
    check(NetworkSecurity.effectivePort(of: URL(string: "http://example.com:8080/x")!) == 8080, "http explicit port")
}

// MARK: - HID parsing

private func testHID() {
    var standard = [UInt8](repeating: 0, count: 20)
    standard[0] = 0x13
    standard[1] = 0x4A
    standard[2] = 0x01
    standard[3] = 0x00
    standard[4] = 0x02
    standard[5] = 80
    standard[6] = 0x10 // high nibble == 1 → charging
    standard[19] = UInt8(standard[0..<19].reduce(0) { $0 + Int($1) } & 0xFF)

    let parsed = HIDBatteryReader.parseMCHOSEReport(standard)
    check(parsed?.percent == 80, "MCHOSE standard percent")
    check(parsed?.charging == true, "MCHOSE standard charging flag")

    var notCharging = standard
    notCharging[6] = 0x00
    notCharging[19] = UInt8(notCharging[0..<19].reduce(0) { $0 + Int($1) } & 0xFF)
    check(HIDBatteryReader.parseMCHOSEReport(notCharging)?.charging == false, "MCHOSE not charging flag")

    var badChecksum = standard
    badChecksum[19] = badChecksum[19] &+ 1
    check(HIDBatteryReader.parseMCHOSEReport(badChecksum) == nil, "MCHOSE bad checksum rejected")

    var tooHigh = standard
    tooHigh[5] = 101
    tooHigh[19] = UInt8(tooHigh[0..<19].reduce(0) { $0 + Int($1) } & 0xFF)
    check(HIDBatteryReader.parseMCHOSEReport(tooHigh) == nil, "MCHOSE percent > 100 rejected")

    var notification = [UInt8](repeating: 0, count: 20)
    notification[0] = 0x13
    notification[1] = 0x0A
    notification[2] = 0x01
    notification[3] = 0x00
    notification[4] = 0x04
    notification[5] = 0x05
    notification[6] = 65
    notification[19] = UInt8(notification[0..<19].reduce(0) { $0 + Int($1) } & 0xFF)
    let notificationParsed = HIDBatteryReader.parseMCHOSEReport(notification)
    check(notificationParsed?.percent == 65, "MCHOSE notification percent")
    check(notificationParsed != nil && notificationParsed?.charging == nil, "MCHOSE notification keeps charging unknown")

    var badNotification = notification
    badNotification[19] = badNotification[19] &+ 1
    check(HIDBatteryReader.parseMCHOSEReport(badNotification) == nil, "MCHOSE bad notification checksum rejected")

    let payload = Array(standard.dropFirst())
    let normalized = HIDBatteryReader.normalizeReportBytes(reportID: 0x13, report: payload, expectedLength: 20)
    checkEqual(normalized, standard, "HID normalize inserts missing report id")
    let alreadyPrefixed = HIDBatteryReader.normalizeReportBytes(reportID: 0x13, report: standard, expectedLength: 20)
    checkEqual(alreadyPrefixed, standard, "HID normalize keeps existing report id")

    var atk = [UInt8](repeating: 0, count: 17)
    atk[0] = 0x08
    atk[1] = 0x04
    let atkPayload = Array(atk.dropFirst())
    checkEqual(HIDBatteryReader.normalizeReportBytes(reportID: 0x08, report: atkPayload, expectedLength: 17), atk,
               "HID normalize ATK report")

    // ATK 蜻蜓 A9 USB 有线（373B:1116，ATK A9 2.0 NK）实机应答：08 04 00 00 00 02 63 01 10 61 ... 72
    let wiredATK: [UInt8] = [0x08, 0x04, 0x00, 0x00, 0x00, 0x02, 0x63, 0x01, 0x10, 0x61,
                             0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x72]
    let wiredATKParsed = HIDBatteryReader.parseATKReport(wiredATK)
    check(wiredATKParsed?.percent == 99, "ATK wired percent")
    check(wiredATKParsed?.charging == true, "ATK wired charging flag")
    check(wiredATKParsed?.millivolts == 4193, "ATK wired millivolts")
    var badWiredATK = wiredATK
    badWiredATK[16] = 0
    check(HIDBatteryReader.parseATKReport(badWiredATK) == nil, "ATK wired bad checksum rejected")

    // 迈从 G75 Pro USB 有线（258A:010C）: 06 87 00 00 01 00 02 00 <percent> <flags>
    var wiredReply = [UInt8](repeating: 0, count: 10)
    wiredReply[0] = 0x06
    wiredReply[1] = 0x87
    wiredReply[4] = 0x01
    wiredReply[6] = 0x02
    wiredReply[8] = 64
    wiredReply[9] = 0x10 // 高 4 位 chargeStatus == 1 → 充电中
    let wiredParsed = HIDBatteryReader.parseMCHOSEWiredReport(wiredReply)
    check(wiredParsed?.percent == 64, "MCHOSE wired percent")
    check(wiredParsed?.charging == true, "MCHOSE wired charging flag")

    wiredReply[9] = 0x00
    check(HIDBatteryReader.parseMCHOSEWiredReport(wiredReply)?.charging == false, "MCHOSE wired not charging")

    wiredReply[8] = 101
    check(HIDBatteryReader.parseMCHOSEWiredReport(wiredReply) == nil, "MCHOSE wired percent > 100 rejected")

    wiredReply[8] = 64
    wiredReply[1] = 0x4A
    check(HIDBatteryReader.parseMCHOSEWiredReport(wiredReply) == nil, "MCHOSE wired wrong command rejected")
    wiredReply[1] = 0x87
    check(HIDBatteryReader.parseMCHOSEWiredReport(Array(wiredReply.prefix(9))) == nil, "MCHOSE wired short reply rejected")

    let wiredRequest = HIDBatteryReader.mchoseWiredRequestFrame()
    check(wiredRequest.count == 520, "MCHOSE wired request length 520")
    checkEqual(Array(wiredRequest.prefix(8)), [0x06, 0x87, 0x00, 0x00, 0x01, 0x00, 0x02, 0x00],
               "MCHOSE wired request header")

    // 旧缓存（无 connection 字段）兼容解码
    let legacyJSON = #"{"devices":[{"id":"mchose-g75pro","name":"迈从 G75 Pro","kind":"键盘","percent":64,"charging":true,"sleeping":false}]}"#
    let legacy = try? JSONDecoder().decode(PeripheralSnapshot.self, from: Data(legacyJSON.utf8))
    check(legacy?.devices.first?.connection == nil, "legacy cache without connection decodes")
}

// MARK: - Widget layout

private func testWidgetLayout() {
    let large = CGSize(width: 344, height: 344)
    let medium = CGSize(width: 344, height: 164)
    // 正常桌面：2560×1440，顶部菜单栏 + 底部 Dock
    let normalScreen = CGRect(x: 0, y: 67, width: 2560, height: 1343)
    // 唤醒瞬间显示器短暂切到 1080p 的可用区域
    let wake1080 = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let wake1050 = CGRect(x: 0, y: 0, width: 1920, height: 1050)

    let openCode = CGPoint(x: 376, y: 1050)
    let peripheral = CGPoint(x: 736, y: 1050)
    let jms = CGPoint(x: 736, y: 1230)

    // 唤醒时临时低分辨率下，原位置不能被当成“仍在屏幕内”去贴边（旧实现会因此写回 690/870）
    for (name, origin, size) in [("opencode", openCode, large), ("peripheral", peripheral, medium), ("jms", jms, medium)] {
        let frame = CGRect(origin: origin, size: size)
        check(WidgetLayout.visibility(of: frame, visibleFrames: [wake1080]) < WidgetLayout.minVisibleFraction,
              "\(name) is offscreen on transient 1080p wake screen")
        check(WidgetLayout.visibility(of: frame, visibleFrames: [wake1050]) < WidgetLayout.minVisibleFraction,
              "\(name) is offscreen on transient 1050-high wake screen")
    }

    // 回到 2560×1440 后按保存位置精确恢复，网格吸附不改变已保存坐标
    checkPoint(WidgetLayout.snappedOrigin(openCode, size: large, visibleFrames: [normalScreen], gridEnabled: true), openCode,
               "opencode restored exactly after wake mode returns")
    checkPoint(WidgetLayout.snappedOrigin(peripheral, size: medium, visibleFrames: [normalScreen], gridEnabled: true), peripheral,
               "peripheral restored exactly after wake mode returns")
    checkPoint(WidgetLayout.snappedOrigin(jms, size: medium, visibleFrames: [normalScreen], gridEnabled: true), jms,
               "jms restored exactly after wake mode returns")

    check(approx(Double(WidgetLayout.visibility(of: CGRect(origin: openCode, size: large), visibleFrames: [normalScreen])), 1.0),
          "frame fully inside visible frame is 100% visible")

    // Dock 出现导致可用区域变小：仍算可见，可临时贴边，但保存坐标不被改写
    let shorterScreen = CGRect(x: 0, y: 67, width: 2560, height: 1293)
    check(WidgetLayout.visibility(of: CGRect(origin: jms, size: medium), visibleFrames: [shorterScreen]) >= WidgetLayout.minVisibleFraction,
          "mostly visible frame stays restorable when dock margin changes")
    let clamped = WidgetLayout.snappedOrigin(jms, size: medium, visibleFrames: [shorterScreen], gridEnabled: true)
    check(clamped.y <= shorterScreen.maxY - medium.height - WidgetLayout.screenMargin + 0.001,
          "snapped origin stays inside visible frame")
    checkPoint(jms, CGPoint(x: 736, y: 1230), "saved desired origin is not mutated by snapping")

    // 副屏断开：期望位置不可见；副屏回来后视为完全可见
    let secondScreen = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
    let onSecond = CGRect(x: 2700, y: 600, width: 344, height: 164)
    checkEqual(WidgetLayout.visibility(of: onSecond, visibleFrames: [normalScreen]), 0, "second-screen frame is not visible alone")
    check(approx(Double(WidgetLayout.visibility(of: onSecond, visibleFrames: [normalScreen, secondScreen])), 1.0),
          "second-screen frame is fully visible once screen returns")

    // 默认槽位：三个插件在右上角逐个向左排开，且都在可用区域内
    let slot0 = WidgetLayout.defaultSlotOrigin(size: medium, slotIndex: 0, visibleFrame: normalScreen, gridEnabled: true)
    let slot1 = WidgetLayout.defaultSlotOrigin(size: large, slotIndex: 1, visibleFrame: normalScreen, gridEnabled: true)
    let slot2 = WidgetLayout.defaultSlotOrigin(size: medium, slotIndex: 2, visibleFrame: normalScreen, gridEnabled: true)
    check(slot0.x > slot1.x && slot1.x > slot2.x, "default slots do not overlap horizontally")
    checkPoint(slot0, CGPoint(x: 2200, y: 1230), "slot 0 default origin")
    checkPoint(slot1, CGPoint(x: 1816, y: 1050), "slot 1 default origin")
    checkPoint(slot2, CGPoint(x: 1456, y: 1230), "slot 2 default origin")
    for (origin, size) in [(slot0, medium), (slot1, large), (slot2, medium)] {
        let frame = CGRect(origin: origin, size: size)
        check(normalScreen.contains(frame), "default slot frame stays inside visible frame")
    }
}

testForecast()
testJMS()
testOpenCodeParsing()
testNetworkSecurity()
testHID()
testWidgetLayout()

print("UsageWidgets tests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
