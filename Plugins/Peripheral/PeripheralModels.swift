import Foundation

/// 单个外设的电量快照
struct PeripheralDevice: Codable {
    let id: String
    let name: String
    let kind: String
    var percent: Int?
    var charging: Bool
    var voltageMV: Int?
    var sleeping: Bool
    var readingAt: Date?
    /// 读取失败原因（如被独占、休眠或未响应）；nil 表示读取正常
    var errorNote: String? = nil
}

/// 外设电量插件的完整快照
struct PeripheralSnapshot: Codable {
    var devices: [PeripheralDevice]
}
