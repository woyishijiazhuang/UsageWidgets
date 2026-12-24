import Foundation

struct Meter: Codable {
    var percent: Double
    var limited: Bool
    var resetsAt: Date
}

struct GoUsage: Codable {
    var rolling: Meter
    var weekly: Meter
    var monthly: Meter
}

struct DayCost: Codable {
    var date: String // YYYY-MM-DD (UTC)
    var cost: Double
}

struct UsageSnapshot: Codable {
    var usage: GoUsage
    var days: [DayCost]
    var fetchedAt: Date
}

struct ResolvedCredential {
    let secret: String
    let kind: String // "oauth" or "key"
    let orgID: String?
    let server: String
    let source: String
}

struct UserConfig {
    let apiKey: String?
    let server: String
    let proxy: String?
}

enum OCFetchError: LocalizedError {
    case badConfig
    case unauthorized
    case forbidden
    case badStatus(Int)
    case badPayload
    case noCredential

    var errorDescription: String? {
        switch self {
        case .badConfig: return "服务器地址无效"
        case .unauthorized: return "OpenCode 登录已过期，请重新登录 OpenCode 或填写 API Key"
        case .forbidden: return "当前凭证没有 OpenCode Go 套餐或权限"
        case .badStatus(let code): return "服务器返回 HTTP \(code)"
        case .badPayload: return "返回数据格式异常"
        case .noCredential: return "未找到 OpenCode 登录状态，请在右键菜单「凭证设置…」里填写 API Key"
        }
    }
}
