import AppKit

private func shortDeviceName(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "设备" }
    return trimmed.count <= 6 ? trimmed : String(trimmed.prefix(6)) + "…"
}

final class PeripheralPlugin: WidgetPlugin {
    override var id: String { "peripheral" }
    override var displayName: String { "外设电量" }
    override var supportedSizes: [WidgetSize] { [.small, .medium, .large] }
    override var defaultSize: WidgetSize { .medium }
    override var refreshInterval: TimeInterval { 300 }
    override var unconfiguredMessage: String { "未检测到受支持的外设" }

    override func briefErrorText(_ error: Error) -> String {
        if let err = error as? PeripheralReadError {
            switch err {
            case .inputMonitoring: return "需要输入监控权限"
            case .exclusiveAccess(let name): return "\(shortDeviceName(name)) 被占用"
            case .openFailed: return "无法打开设备"
            case .sendFailed: return "外设未响应"
            }
        }
        return super.briefErrorText(error)
    }

    override func isConfigured() -> Bool { true }

    override func fetch(previousPayload: Data?, completion: @escaping (Result<Data, Error>) -> Void) {
        var previous: [String: PeripheralDevice] = [:]
        if let data = previousPayload,
           let snapshot = try? JSONDecoder().decode(PeripheralSnapshot.self, from: data) {
            for device in snapshot.devices { previous[device.id] = device }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let snapshot = try HIDBatteryReader.readAll(previous: previous)
                let summary = snapshot.devices.map { d -> String in
                    let pct = d.percent.map { "\($0)%" } ?? "nil"
                    let mv = d.voltageMV.map { " \($0)mV" } ?? ""
                    let err = d.errorNote.map { " err=\($0)" } ?? ""
                    return "\(d.id)[\(d.connection ?? "?")] \(pct) charging=\(d.charging)\(mv)\(err)"
                }.joined(separator: "; ")
                log("peripheral snapshot: \(summary)")
                let data = try JSONEncoder().encode(snapshot)
                completion(.success(data))
            } catch {
                completion(.failure(error))
            }
        }
    }

    override func render(view: WidgetView, state: PluginRenderState) {
        renderPeripheral(view: view, state: state)
    }

    override func menuItems(controller: WidgetController) -> [PluginMenuItem] {
        [PluginMenuItem(title: "输入监控权限设置…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        }]
    }
}
