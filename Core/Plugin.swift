import AppKit

/// 右键菜单里由插件提供的一项
struct PluginMenuItem {
    let title: String
    let handler: () -> Void
}

/// 小组件插件基类：宿主负责窗口、玻璃、主题、吸附、刷新调度、缓存与状态显示；
/// 插件只负责自己的账号配置、数据抓取/解析，以及用宿主提供的绘制工具画内容。
class WidgetPlugin {
    var id: String { fatalError("subclass must override id") }
    var displayName: String { fatalError("subclass must override displayName") }
    var supportedSizes: [WidgetSize] { [.medium] }
    var defaultSize: WidgetSize { .medium }
    var refreshInterval: TimeInterval { 300 }

    /// 是否已完成账号/凭证配置（未配置时宿主显示提示）
    func isConfigured() -> Bool { true }
    var unconfiguredMessage: String { "尚未配置账号" }
    /// 未配置时在 footer/标题栏显示的一句话摘要
    var unconfiguredBrief: String { "未配置" }

    /// 把错误转成适合 footer/标题栏的一句话摘要；插件可按自己的错误类型覆盖
    func briefErrorText(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "未知错误" : String(text.prefix(12))
    }

    /// 抓取数据，返回插件自己的 Codable payload（Data）
    func fetch(previousPayload: Data?, completion: @escaping (Result<Data, Error>) -> Void) {
        completion(.failure(NSError(domain: "WidgetPlugin", code: -1)))
    }

    /// 使用宿主 WidgetView 的绘制工具画出内容
    func render(view: WidgetView, state: PluginRenderState) {
        fatalError("subclass must override render")
    }

    /// 插件自己的右键菜单项（插件账号设置、打开后台等）
    func menuItems(controller: WidgetController) -> [PluginMenuItem] { [] }
}
