import AppKit

final class OpenCodePlugin: WidgetPlugin {
    override var id: String { "opencode" }
    override var displayName: String { "OpenCode Go" }
    override var supportedSizes: [WidgetSize] { [.small, .medium, .large] }
    override var defaultSize: WidgetSize { .medium }
    override var refreshInterval: TimeInterval { 300 }
    override var unconfiguredMessage: String { OCFetchError.noCredential.errorDescription ?? "未配置凭证" }

    override func isConfigured() -> Bool {
        resolveCredential() != nil
    }

    override func fetch(previousPayload: Data?, completion: @escaping (Result<Data, Error>) -> Void) {
        guard let credential = resolveCredential() else {
            completion(.failure(OCFetchError.noCredential))
            return
        }
        var previousDays: [DayCost] = []
        if let data = previousPayload, let previous = try? JSONDecoder().decode(UsageSnapshot.self, from: data) {
            previousDays = previous.days
        }
        fetchSnapshot(credential: credential, previousDays: previousDays) { result in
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
        let cfg = loadUserConfig()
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
        guard saveUserConfig(apiKey: key.isEmpty ? nil : key) else {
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
