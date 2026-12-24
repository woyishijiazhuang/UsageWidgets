import AppKit

final class PeripheralPlugin: WidgetPlugin {
    override var id: String { "peripheral" }
    override var displayName: String { "外设电量" }
    override var supportedSizes: [WidgetSize] { [.small, .medium, .large] }
    override var defaultSize: WidgetSize { .medium }
    override var refreshInterval: TimeInterval { 300 }
    override var unconfiguredMessage: String { "未检测到受支持的无线外设" }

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
