import Foundation

// MARK: - Logging

enum AppPaths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
}

private let logQueue = DispatchQueue(label: "usagewidgets.log")
private let logFormatter = ISO8601DateFormatter()

func log(_ message: String) {
    let now = Date()
    let url = AppPaths.home.appendingPathComponent("Library/Logs/UsageWidgets.log")
    logQueue.async {
        let line = "[\(logFormatter.string(from: now))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: url.path) {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 300_000 {
                // 轮转：旧文件改名为 .log.1 保留，再重新开始写当前日志
                let rotated = url.appendingPathExtension("1")
                try? fm.removeItem(at: rotated)
                if (try? fm.moveItem(at: url, to: rotated)) == nil {
                    try? fm.removeItem(at: url)
                }
                try? data.write(to: url)
                return
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
        } else {
            try? data.write(to: url)
        }
    }
}
