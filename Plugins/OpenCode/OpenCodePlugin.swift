import AppKit

final class OpenCodePlugin: WidgetPlugin {
    override var id: String { "opencode" }
    override var displayName: String { "OpenCode Go" }
    override var supportedSizes: [WidgetSize] { [.small, .medium, .large] }
    override var defaultSize: WidgetSize { .medium }
    override var refreshInterval: TimeInterval { 300 }
    override var unconfiguredMessage: String { OCFetchError.noCredential.errorDescription ?? "未配置凭证" }
    override var unconfiguredBrief: String { "未配置凭证" }

    override func isConfigured() -> Bool {
        OpenCodeCredentials.hasCredentialSource()
    }

    override func briefErrorText(_ error: Error) -> String {
        if let err = error as? OCFetchError {
            switch err {
            case .badConfig: return "服务器地址无效"
            case .unauthorized: return "登录已过期"
            case .forbidden: return "无套餐权限"
            case .badStatus(let code): return "HTTP \(code)"
            case .badPayload: return "数据格式异常"
            case .noCredential: return "未找到凭证"
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "请求超时"
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "网络不可用"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "无法连接服务器"
            default: break
            }
        }
        return super.briefErrorText(error)
    }

    /// 必须在后台解析凭证（SQLite 打开/查询可能被 OpenCode 写锁阻塞）。
    override func fetch(previousPayload: Data?, completion: @escaping (Result<Data, Error>) -> Void) {
        var previousDays: [DayCost] = []
        if let data = previousPayload, let previous = try? JSONDecoder().decode(UsageSnapshot.self, from: data) {
            previousDays = previous.days
        }
        DispatchQueue.global(qos: .utility).async {
            guard let credential = OpenCodeCredentials.resolveCredential() else {
                DispatchQueue.main.async { completion(.failure(OCFetchError.noCredential)) }
                return
            }
            let proxy = OpenCodeCredentials.loadUserConfig().proxy
            OpenCodeNetworking.fetchSnapshot(credential: credential, previousDays: previousDays, configProxy: proxy) { result in
                switch result {
                case .success(let snap):
                    if let data = try? JSONEncoder().encode(snap) {
                        completion(.success(data))
                    } else {
                        completion(.failure(OCFetchError.badPayload))
                    }
                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
    }

    override func render(view: WidgetView, state: PluginRenderState) {
        renderSnapshot(view: view, state: state)
    }

    override func menuItems(controller: WidgetController) -> [PluginMenuItem] {
        [
            PluginMenuItem(title: "打开 OpenCode 控制台") {
                if let url = URL(string: "https://opencode.ai/console/go") {
                    NSWorkspace.shared.open(url)
                }
            },
            PluginMenuItem(title: "凭证设置…") { [weak self, weak controller] in
                self?.openCredentialSettings(controller: controller)
            },
        ]
    }

    // MARK: Credential settings

    private func openCredentialSettings(controller: WidgetController?) {
        let cfg = OpenCodeCredentials.loadUserConfig()
        let alert = NSAlert()
        alert.messageText = "OpenCode 凭证设置"
        alert.informativeText = "默认自动读取本机 OpenCode 登录状态，无需填写。若想脱离 OpenCode 独立使用，可填写 OpenCode API Key（oc_sk_...，具备 Usage 读取权限）；留空保存则恢复自动读取。"
        alert.alertStyle = .informational

        let width: CGFloat = 420
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 62))
        let label = NSTextField(labelWithString: "API Key（可选）")
        label.frame = NSRect(x: 0, y: 38, width: width, height: 18)
        acc.addSubview(label)
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 12, width: width, height: 24))
        field.placeholderString = "留空自动使用本机 OpenCode 登录状态"
        field.stringValue = cfg.apiKey ?? ""
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        acc.addSubview(field)

        alert.accessoryView = acc
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OpenCodeCredentials.saveUserConfig(apiKey: key.isEmpty ? nil : key) else {
            let warn = NSAlert()
            warn.messageText = "保存失败"
            warn.informativeText = "无法写入 ~/.config/ocusage/config.json，请检查目录权限。"
            warn.runModal()
            return
        }
        log("credential settings saved plugin=opencode manualKey=\(!key.isEmpty)")
        controller?.refresh()
    }
}
