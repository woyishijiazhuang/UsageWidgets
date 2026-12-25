import Foundation
import IOKit.hid

enum PeripheralReadError: LocalizedError {
    case inputMonitoring
    case exclusiveAccess(String)
    case openFailed(String, IOReturn)
    case sendFailed(IOReturn)

    var errorDescription: String? {
        switch self {
        case .inputMonitoring:
            return "无法读取外设：请在系统设置 → 隐私与安全性 → 输入监控中允许 UsageWidgets，然后重新打开应用"
        case .exclusiveAccess(let name):
            return "\(name) 正被其他程序独占"
        case .openFailed(let name, let code):
            return "无法打开 \(name)（错误 0x\(String(UInt32(bitPattern: code), radix: 16))）"
        case .sendFailed(let code):
            return "外设查询失败（错误 0x\(String(UInt32(bitPattern: code), radix: 16))）"
        }
    }
}

/// 通过 USB 只读查询外设电量（不修改设备配置）。
/// - ATK 蜻蜓 A9 2.4G 接收器（373B:10C9）：Report 0x08，命令 0x04，17 字节帧（Output Report）
/// - ATK 蜻蜓 A9 USB 有线（373B:1116，ATK A9 2.0 NK）：同一套 17 字节帧，直接发给鼠标本体
/// - 迈从 G75 Pro 2.4G 接收器（3554:FA09）：Report 0x13，命令 0x4A，20 字节帧（Output Report）
/// - 迈从 G75 Pro USB 有线（258A:010C，Gaming Keyboard）：Feature Report 0x06，命令 0x87，520 字节帧
enum HIDBatteryReader {
    static let atkID = "atk-a9"
    static let mchoseID = "mchose-g75pro"

    private static let atkVID = 0x373B
    private static let atkReceiverPID = 0x10C9
    private static let atkWiredPID = 0x1116
    private static let mchoseWiredVID = 0x258A
    private static let mchoseWiredPID = 0x010C
    private static let mchoseReceiverVID = 0x3554
    private static let mchoseReceiverPID = 0xFA09

    static func readAll(previous: [String: PeripheralDevice]) throws -> PeripheralSnapshot {
        var devices: [PeripheralDevice] = []
        var permissionDenied = false
        var permissionError: Error?
        var anySuccess = false

        // 鼠标：ATK 蜻蜓 A9（USB 有线优先，2.4G 接收器回退）
        let atk = preferWired(readATK(vid: atkVID, pid: atkWiredPID),
                              wireless: { readATK(vid: atkVID, pid: atkReceiverPID) })
        if let atk {
            switch atk.result {
            case .success(let reading):
                anySuccess = true
                devices.append(PeripheralDevice(
                    id: atkID, name: "ATK 蜻蜓 A9", kind: "鼠标",
                    percent: reading.percent, charging: reading.charging,
                    voltageMV: reading.millivolts, sleeping: false, readingAt: Date(),
                    connection: atk.connection))
            case .failure(let error):
                if isPermissionError(error) { permissionDenied = true; permissionError = error }
                devices.append(failedDevice(
                    id: atkID, name: "ATK 蜻蜓 A9", kind: "鼠标", connection: atk.connection,
                    error: error, previous: previous[atkID]))
            }
        }

        // 键盘：迈从 G75 Pro（USB 有线优先，2.4G 接收器回退）
        let mchose = preferWired(readMCHOSEWired(),
                                 wireless: { readMCHOSE() })
        if let mchose {
            switch mchose.result {
            case .success(let reading):
                anySuccess = true
                devices.append(PeripheralDevice(
                    id: mchoseID, name: "迈从 G75 Pro", kind: "键盘",
                    percent: reading.percent,
                    charging: reading.charging ?? previous[mchoseID]?.charging ?? false,
                    voltageMV: nil, sleeping: false, readingAt: Date(),
                    connection: mchose.connection))
            case .failure(let error):
                if isPermissionError(error) { permissionDenied = true; permissionError = error }
                devices.append(failedDevice(
                    id: mchoseID, name: "迈从 G75 Pro", kind: "键盘", connection: mchose.connection,
                    error: error, previous: previous[mchoseID]))
            }
        }

        if permissionDenied, !anySuccess {
            throw permissionError ?? PeripheralReadError.inputMonitoring
        }
        return PeripheralSnapshot(devices: devices)
    }

    /// 同一外设的 USB 有线与 2.4G 接收器两条读取路径：
    /// 有线成功优先；有线失败时若接收器成功则用接收器；都失败时保留有线错误。
    /// 两条路径都没有设备时返回 nil。
    private static func preferWired<T>(_ wired: Result<T, Error>?,
                                       wireless: () -> Result<T, Error>?)
        -> (result: Result<T, Error>, connection: String)? {
        switch wired {
        case .some(.success(let value)):
            return (result: .success(value), connection: "USB")
        case .some(.failure(let wiredError)):
            if let wirelessResult = wireless(), case .success = wirelessResult {
                return (result: wirelessResult, connection: "2.4G")
            }
            return (result: .failure(wiredError), connection: "USB")
        case .none:
            return wireless().map { (result: $0, connection: "2.4G") }
        }
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        if case PeripheralReadError.inputMonitoring = error { return true }
        return false
    }

    private static func failureNote(_ error: Error) -> String {
        guard let err = error as? PeripheralReadError else { return "读取失败" }
        switch err {
        case .inputMonitoring:
            return "需要输入监控权限"
        case .exclusiveAccess:
            return "被其他程序占用"
        case .openFailed:
            return "无法打开设备"
        case .sendFailed(let code):
            return code == kIOReturnTimeout ? "休眠或未响应" : "查询失败"
        }
    }

    private static func failedDevice(id: String, name: String, kind: String, connection: String = "2.4G",
                                     error: Error, previous: PeripheralDevice?) -> PeripheralDevice {
        PeripheralDevice(
            id: id, name: name, kind: kind,
            percent: previous?.percent,
            charging: previous?.charging ?? false,
            voltageMV: previous?.voltageMV,
            sleeping: false,
            readingAt: previous?.readingAt,
            errorNote: failureNote(error),
            connection: previous?.connection ?? connection)
    }

    // MARK: ATK A9 (Compx 17-byte)

    private struct ATKReading {
        let percent: Int
        let charging: Bool
        let millivolts: Int?
    }

    static func parseATKReport(_ bytes: [UInt8]) -> (percent: Int, charging: Bool, millivolts: Int?)? {
        guard bytes.count == 17,
              bytes[0] == 0x08, bytes[1] == 0x04, bytes[2] == 0x00 else { return nil }
        guard bytes[1...16].reduce(0, { $0 + Int($1) }) & 0xFF == 0x4D else { return nil }
        let percent = Int(bytes[6])
        guard percent <= 100 else { return nil }
        let charging = bytes[7] == 1 || bytes[7] == 2
        let mv = (Int(bytes[8]) << 8) | Int(bytes[9])
        return (percent: percent, charging: charging, millivolts: mv > 0 ? mv : nil)
    }

    private static func readATK(vid: Int, pid: Int) -> Result<ATKReading, Error>? {
        var frame = [UInt8](repeating: 0, count: 17)
        frame[0] = 0x08
        frame[1] = 0x04
        frame[16] = UInt8((0x4D - frame[1..<16].reduce(0) { $0 + Int($1) }) & 0xFF)

        return readDevice(vid: vid, pid: pid, frame: frame, timeout: 0.7) { bytes in
            guard let parsed = parseATKReport(bytes) else { return nil }
            return ATKReading(percent: parsed.percent, charging: parsed.charging,
                              millivolts: parsed.millivolts)
        }
    }

    // MARK: MCHOSE G75 Pro (20-byte)

    private struct MCHOSEReading {
        let percent: Int
        let charging: Bool?
    }

    static func parseMCHOSEReport(_ bytes: [UInt8]) -> (percent: Int, charging: Bool?)? {
        guard bytes.count >= 2, bytes[0] == 0x13 else { return nil }

        // 标准电量应答 13 4A 01 00 02 <percent> <flags> ...
        if bytes.count == 20, bytes[1] == 0x4A {
            guard bytes[2] == 0x01, bytes[3] == 0x00, bytes[4] == 0x02 else { return nil }
            let sum = bytes[0..<19].reduce(0) { $0 + Int($1) } & 0xFF
            guard Int(bytes[19]) == sum else { return nil }
            let percent = Int(bytes[5])
            guard percent <= 100 else { return nil }
            let charging = (bytes[6] >> 4) == 1
            return (percent: percent, charging: charging)
        }

        // 部分固件/状态会回 13 0A 01 00 04 05 <percent> <flags> 电量通知
        if bytes[1] == 0x0A, bytes.count >= 7,
           bytes[2] == 0x01, bytes[3] == 0x00 {
            if bytes.count == 20 {
                let sum = bytes[0..<19].reduce(0) { $0 + Int($1) } & 0xFF
                guard Int(bytes[19]) == sum else { return nil }
            }
            let percent = Int(bytes[6])
            guard percent <= 100 else { return nil }
            // 通知帧不含可靠充电标志，返回 nil 由上层保留上次状态
            return (percent: percent, charging: nil)
        }
        return nil
    }

    private static func readMCHOSE() -> Result<MCHOSEReading, Error>? {
        var frame = [UInt8](repeating: 0, count: 20)
        frame[0] = 0x13
        frame[1] = 0x4A
        frame[2] = 0x01
        frame[3] = 0x00
        frame[19] = UInt8(frame[0..<19].reduce(0) { $0 + Int($1) } & 0xFF)

        return readDevice(vid: mchoseReceiverVID, pid: mchoseReceiverPID, frame: frame, timeout: 0.7) { bytes in
            guard let parsed = parseMCHOSEReport(bytes) else { return nil }
            return MCHOSEReading(percent: parsed.percent, charging: parsed.charging)
        }
    }

    // MARK: MCHOSE G75 Pro wired (258A:010C, 520-byte feature report)

    /// 有线模式只读电量应答（Feature Report 0x06）：
    /// `06 87 00 00 01 00 02 00 <batteryLevel> <flags> ...`
    /// - byte 8：电量百分比
    /// - byte 9：高 4 位 chargeStatus（1 = 充电中）、低 4 位 fullStatus
    static func parseMCHOSEWiredReport(_ bytes: [UInt8]) -> (percent: Int, charging: Bool)? {
        guard bytes.count >= 10, bytes[0] == 0x06, bytes[1] == 0x87 else { return nil }
        let percent = Int(bytes[8])
        guard percent <= 100 else { return nil }
        return (percent: percent, charging: (bytes[9] >> 4) == 1)
    }

    /// 官方 M HUB 网页驱动的有线 getBattery 指令（只读），Feature Report 0x06，共 520 字节
    static func mchoseWiredRequestFrame() -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 520)
        frame[0] = 0x06   // Feature Report ID
        frame[1] = 0x87   // getBattery
        frame[4] = 0x01
        frame[6] = 0x02
        return frame
    }

    private static func readMCHOSEWired() -> Result<MCHOSEReading, Error>? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: mchoseWiredVID,
            kIOHIDProductIDKey: mchoseWiredPID,
        ] as CFDictionary)
        let managerRes = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if managerRes != kIOReturnSuccess {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            if managerRes == kIOReturnNotPermitted { return .failure(PeripheralReadError.inputMonitoring) }
            return .failure(PeripheralReadError.openFailed("HID 管理器", managerRes))
        }
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return nil }

        let request = mchoseWiredRequestFrame()
        var foundAnyInterface = false
        var result: Result<MCHOSEReading, Error>?
        var permissionError: Error?
        for device in devices {
            // 只有复合接口（厂商 Feature Report 0x06）支持 520 字节 Feature Report
            guard let maxFeature = property(device, kIOHIDMaxFeatureReportSizeKey) as? Int,
                  maxFeature >= request.count else { continue }
            foundAnyInterface = true
            let name = property(device, kIOHIDProductKey) as? String ?? "HID 设备"
            let deviceRes = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard deviceRes == kIOReturnSuccess else {
                let error: Error
                switch deviceRes {
                case kIOReturnNotPermitted:
                    error = PeripheralReadError.inputMonitoring
                    permissionError = error
                case kIOReturnExclusiveAccess:
                    error = PeripheralReadError.exclusiveAccess(name)
                default:
                    error = PeripheralReadError.openFailed(name, deviceRes)
                }
                result = .failure(error)
                continue
            }
            defer { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }

            let setRes = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature,
                                              CFIndex(request[0]), request, request.count)
            if setRes != kIOReturnSuccess {
                let error: Error = setRes == kIOReturnNotPermitted
                    ? PeripheralReadError.inputMonitoring
                    : PeripheralReadError.sendFailed(setRes)
                if isPermissionError(error) { permissionError = error }
                result = .failure(error)
                continue
            }

            var lastError: Error = PeripheralReadError.sendFailed(kIOReturnTimeout)
            for attempt in 0..<2 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
                var reply = [UInt8](repeating: 0, count: request.count)
                var length = reply.count
                reply[0] = request[0]
                let getRes = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature,
                                                  CFIndex(request[0]), &reply, &length)
                if getRes == kIOReturnSuccess {
                    if let parsed = parseMCHOSEWiredReport(Array(reply.prefix(length))) {
                        return .success(MCHOSEReading(percent: parsed.percent, charging: parsed.charging))
                    }
                    lastError = PeripheralReadError.sendFailed(kIOReturnTimeout)
                } else {
                    if getRes == kIOReturnNotPermitted {
                        let error: Error = PeripheralReadError.inputMonitoring
                        permissionError = error
                        lastError = error
                        break
                    }
                    lastError = PeripheralReadError.sendFailed(getRes)
                }
            }
            result = .failure(lastError)
        }
        guard foundAnyInterface else { return nil }
        if let permissionError { return .failure(permissionError) }
        return result
    }

    // MARK: IOKit HID transport

    private static func readDevice<T>(vid: Int, pid: Int, frame: [UInt8],
                                      timeout: TimeInterval,
                                      parse: @escaping ([UInt8]) -> T?) -> Result<T, Error>? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: vid,
            kIOHIDProductIDKey: pid,
        ] as CFDictionary)
        let openRes = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openRes != kIOReturnSuccess {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            if openRes == kIOReturnNotPermitted { return .failure(PeripheralReadError.inputMonitoring) }
            return .failure(PeripheralReadError.openFailed("HID 管理器", openRes))
        }
        defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return nil }

        var foundAnyInterface = false
        var result: Result<T, Error>?
        var permissionError: Error?
        for device in devices {
            guard let maxOut = property(device, kIOHIDMaxOutputReportSizeKey) as? Int,
                  maxOut >= frame.count else { continue }
            foundAnyInterface = true
            let name = property(device, kIOHIDProductKey) as? String ?? "HID 设备"
            do {
                let session = try HIDExchangeSession(device: device, product: name, expectedLength: frame.count)
                defer { session.close() }
                for attempt in 0..<2 {
                    try session.send(frame)
                    if let reply = session.wait(timeout: timeout, parse: parse) {
                        return .success(reply)
                    }
                    if attempt == 0 { Thread.sleep(forTimeInterval: 0.12) }
                }
                result = .failure(PeripheralReadError.sendFailed(kIOReturnTimeout))
            } catch {
                if isPermissionError(error) { permissionError = error }
                result = .failure(error)
            }
        }
        guard foundAnyInterface else { return nil }
        if let permissionError { return .failure(permissionError) }
        return result
    }

    private static func property(_ device: IOHIDDevice, _ key: String) -> Any? {
        IOHIDDeviceGetProperty(device, key as CFString)
    }

    static func normalizeReportBytes(reportID: UInt32, report: [UInt8], expectedLength: Int) -> [UInt8] {
        var bytes = report
        let rid = UInt8(truncatingIfNeeded: reportID)
        if bytes.count == expectedLength - 1 {
            bytes.insert(rid, at: 0)
        } else if bytes.count == expectedLength && bytes.first == rid {
            // already prefixed with reportID
        } else if bytes.first != rid {
            bytes.insert(rid, at: 0)
        }
        return bytes
    }

    private final class HIDExchangeSession {
        let device: IOHIDDevice
        let name: String
        let expectedLength: Int
        private let buffer: UnsafeMutablePointer<UInt8>
        private let runLoop: CFRunLoop
        private let mode = CFRunLoopMode("com.usagewidgets.peripheral.reply" as CFString)
        private var reports: [[UInt8]] = []
        private var closed = false

        init(device: IOHIDDevice, product: String, expectedLength: Int) throws {
            guard let rl = CFRunLoopGetCurrent() else {
                throw PeripheralReadError.openFailed(product, kIOReturnInternalError)
            }
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
            var keepBuffer = false
            defer {
                if !keepBuffer {
                    buf.deallocate()
                }
            }
            let res = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            if res == kIOReturnNotPermitted {
                throw PeripheralReadError.inputMonitoring
            }
            if res == kIOReturnExclusiveAccess {
                throw PeripheralReadError.exclusiveAccess(product)
            }
            guard res == kIOReturnSuccess else {
                throw PeripheralReadError.openFailed(product, res)
            }
            self.device = device
            self.name = product
            self.expectedLength = expectedLength
            self.buffer = buf
            self.runLoop = rl
            keepBuffer = true
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, _, _, _, reportID, report, length in
                guard let context else { return }
                let session = Unmanaged<HIDExchangeSession>.fromOpaque(context).takeUnretainedValue()
                let raw = Array(UnsafeBufferPointer(start: report, count: length))
                let bytes = HIDExchangeSession.normalize(reportID: reportID, report: raw, expectedLength: session.expectedLength)
                session.reports.append(bytes)
            }, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, runLoop, mode.rawValue)
        }

        private static func normalize(reportID: UInt32, report: [UInt8], expectedLength: Int) -> [UInt8] {
            HIDBatteryReader.normalizeReportBytes(reportID: reportID, report: report, expectedLength: expectedLength)
        }

        func send(_ frame: [UInt8]) throws {
            reports.removeAll()
            let res = frame.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(frame[0]),
                                     $0.baseAddress!, $0.count)
            }
            guard res == kIOReturnSuccess else {
                if res == kIOReturnNotPermitted { throw PeripheralReadError.inputMonitoring }
                throw PeripheralReadError.sendFailed(res)
            }
        }

        func wait<T>(timeout: TimeInterval, parse: ([UInt8]) -> T?) -> T? {
            if let hit = reports.lazy.compactMap(parse).first { return hit }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                CFRunLoopRunInMode(mode, 0.02, true)
                if let hit = reports.lazy.compactMap(parse).first { return hit }
            }
            return nil
        }

        func close() {
            guard !closed else { return }
            closed = true
            // 先解除 RunLoop 调度并关闭设备，确保不会再派发回调，最后再释放 buffer
            IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, mode.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            buffer.deallocate()
        }

        deinit {
            if !closed { close() }
        }
    }
}
