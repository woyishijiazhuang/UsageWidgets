import Foundation

enum WidgetSize: String, CaseIterable {
    case small
    case medium
    case large

    var title: String {
        switch self {
        case .small: return "小（164×164）"
        case .medium: return "中（344×164）"
        case .large: return "大（344×344）"
        }
    }

    var width: CGFloat { self == .small ? 164 : 344 }
    var height: CGFloat { self == .large ? 344 : 164 }
}

/// 宿主交给插件的数据快照与刷新状态
struct PluginRenderState {
    let snapshot: Data?
    let errorText: String?
    /// 空间有限处显示的错误摘要（如 footer / 标题栏右侧）
    let errorBrief: String?
    let loading: Bool
    let fetchedAt: Date?
    let stale: Bool
}

/// 宿主在 UserDefaults 中保存的缓存信封
struct WidgetCache: Codable {
    var fetchedAt: Date
    var payload: Data
}
