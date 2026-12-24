import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let defaults = UserDefaults.standard
    var controllers: [WidgetController] = []
    var refreshTimers: [String: Timer] = [:]

    // 休眠 / 熄屏 / 锁屏 / 屏保状态：任一为真时暂停定时刷新并释放 Timer
    private var systemSleeping = false
    private var displayAsleep = false
    private var screenLocked = false
    private var screenSaverActive = false
    private var updatesPaused: Bool {
        systemSleeping || displayAsleep || screenLocked || screenSaverActive
    }

    let launchAgentLabel = "com.usagewidgets.app"
    /// 当前进程是否由 LaunchAgent 拉起
    private var isManagedByLaunchd: Bool { CommandLine.arguments.contains("--launchd") }
    var launchAgentURL: URL {
        AppPaths.home.appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    var currentTheme: Theme {
        if let raw = defaults.string(forKey: "theme"), let t = Theme(rawValue: raw) { return t }
        return .dark
    }

    var gridSnapEnabled: Bool {
        defaults.object(forKey: "gridSnap") as? Bool ?? true
    }

    var autostartEnabled: Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        migrateLegacyDefaultsIfNeeded()

        let plugins: [WidgetPlugin] = [JMSPlugin(), OpenCodePlugin(), PeripheralPlugin()]
        for (index, plugin) in plugins.enumerated() {
            controllers.append(WidgetController(plugin: plugin, appDelegate: self, slotIndex: index))
        }
        for controller in controllers { controller.show() }
        applyTheme(currentTheme)

        systemSleeping = false
        displayAsleep = (CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        screenLocked = screenIsLockedNow()
        screenSaverActive = screenSaverRunningNow()
        registerPowerObservers()
        if updatesPaused {
            log("refresh paused at launch")
        } else {
            for controller in controllers { controller.refresh() }
            startRefreshTimers()
        }
        log("app launched plugins=\(plugins.map { $0.id }.joined(separator: ",")) theme=\(currentTheme.rawValue) grid=\(gridSnapEnabled)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        invalidateRefreshTimers()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        saveAllPositions()
    }

    // MARK: Power / lock coordination

    private func registerPowerObservers() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )

        let wc = NSWorkspace.shared.notificationCenter
        wc.addObserver(self, selector: #selector(handleWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wc.addObserver(self, selector: #selector(handleDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        wc.addObserver(self, selector: #selector(handleScreensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        wc.addObserver(self, selector: #selector(handleScreensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)

        let dc = DistributedNotificationCenter.default()
        dc.addObserver(self, selector: #selector(handleScreenLocked),
                       name: NSNotification.Name("com.apple.screenIsLocked"), object: nil,
                       suspensionBehavior: .deliverImmediately)
        dc.addObserver(self, selector: #selector(handleScreenUnlocked),
                       name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil,
                       suspensionBehavior: .deliverImmediately)
        dc.addObserver(self, selector: #selector(handleScreenSaverStart),
                       name: NSNotification.Name("com.apple.screensaver.didstart"), object: nil,
                       suspensionBehavior: .deliverImmediately)
        dc.addObserver(self, selector: #selector(handleScreenSaverStop),
                       name: NSNotification.Name("com.apple.screensaver.didstop"), object: nil,
                       suspensionBehavior: .deliverImmediately)
    }

    private func screenIsLockedNow() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let locked = session["CGSSessionScreenIsLocked"] as? NSNumber else { return false }
        return locked.boolValue
    }

    private func screenSaverRunningNow() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty
    }

    private func invalidateRefreshTimers() {
        for timer in refreshTimers.values { timer.invalidate() }
        refreshTimers.removeAll()
    }

    private func startRefreshTimers() {
        invalidateRefreshTimers()
        guard !updatesPaused else { return }
        for controller in controllers {
            let interval = max(15, controller.plugin.refreshInterval)
            let pluginID = controller.plugin.id
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self, weak controller] _ in
                guard let self, !self.updatesPaused, let controller else { return }
                controller.refresh()
            }
            RunLoop.main.add(timer, forMode: .common)
            refreshTimers[pluginID] = timer
        }
    }

    private func mutatePowerState(reason: String, _ mutate: () -> Void) {
        let wasPaused = updatesPaused
        mutate()
        let nowPaused = updatesPaused
        guard nowPaused != wasPaused else { return }
        if nowPaused {
            invalidateRefreshTimers()
            for controller in controllers { controller.cancelDragPreview() }
            log("refresh paused (\(reason))")
        } else {
            log("refresh resumed (\(reason))")
            refreshAll()
            startRefreshTimers()
        }
    }

    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    @objc private func handleScreenParametersChanged() {
        onMain { [weak self] in
            guard let self else { return }
            for controller in self.controllers {
                controller.ensureVisiblePosition()
            }
            log("screen parameters changed; repositioned widgets")
        }
    }

    @objc private func handleWillSleep() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "system sleep") { self.systemSleeping = true }
        }
    }

    @objc private func handleDidWake() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "system wake") {
                self.systemSleeping = false
                self.displayAsleep = (CGDisplayIsAsleep(CGMainDisplayID()) != 0)
                self.screenLocked = self.screenIsLockedNow()
                if !self.screenLocked && !self.screenSaverRunningNow() {
                    self.screenSaverActive = false
                }
            }
        }
    }

    @objc private func handleScreensDidSleep() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "display sleep") { self.displayAsleep = true }
        }
    }

    @objc private func handleScreensDidWake() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "display wake") {
                self.displayAsleep = false
                self.screenLocked = self.screenIsLockedNow()
                if !self.screenLocked && !self.screenSaverRunningNow() {
                    self.screenSaverActive = false
                }
            }
        }
    }

    @objc private func handleScreenLocked() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "screen lock") { self.screenLocked = true }
        }
    }

    @objc private func handleScreenUnlocked() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "screen unlock") {
                self.screenLocked = false
                if !self.screenSaverRunningNow() {
                    self.screenSaverActive = false
                }
            }
        }
    }

    @objc private func handleScreenSaverStart() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "screensaver") { self.screenSaverActive = true }
        }
    }

    @objc private func handleScreenSaverStop() {
        onMain { [weak self] in
            guard let self else { return }
            self.mutatePowerState(reason: "screensaver stop") { self.screenSaverActive = false }
        }
    }

    func refreshAll() {
        guard !updatesPaused else { return }
        for controller in controllers { controller.refresh() }
    }

    func saveAllPositions() {
        for controller in controllers { controller.saveCurrentPosition() }
    }

    func quitAll() {
        saveAllPositions()
        NSApp.terminate(nil)
    }

    func applyTheme(_ theme: Theme) {
        defaults.set(theme.rawValue, forKey: "theme")
        for controller in controllers { controller.applyTheme(theme) }
        log("theme set to \(theme.rawValue)")
    }

    func toggleGridSnap() {
        defaults.set(!gridSnapEnabled, forKey: "gridSnap")
        log("grid snap = \(gridSnapEnabled)")
    }

    func toggleAutostart() {
        setAutostart(!autostartEnabled)
    }

    // MARK: Autostart

    private func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    @discardableResult
    private func runLaunchctl(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        do {
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                log("launchctl \(args.first ?? "") failed status=\(p.terminationStatus)")
                return false
            }
            return true
        } catch {
            log("launchctl error: \(error.localizedDescription)")
            return false
        }
    }

    private func setAutostart(_ enabled: Bool) {
        let fm = FileManager.default
        let uid = getuid()
        if enabled {
            let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>\(launchAgentLabel)</string>
                <key>ProgramArguments</key>
                <array>
                    <string>\(xmlEscape(exe))</string>
                    <string>--launchd</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>KeepAlive</key>
                <dict>
                    <key>SuccessfulExit</key>
                    <false/>
                </dict>
                <key>ProcessType</key>
                <string>Interactive</string>
                <key>LimitLoadToSessionType</key>
                <string>Aqua</string>
            </dict>
            </plist>
            """
            do {
                try fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
            } catch {
                log("autostart write failed: \(error.localizedDescription)")
                return
            }
            if !isManagedByLaunchd {
                runLaunchctl(["bootout", "gui/\(uid)", launchAgentURL.path])
            }
            // 不再在当前会话立即 bootstrap：bootstrap 配合 RunAtLoad 会马上拉起
            // 带 --launchd 的新实例并终止当前进程，表现为界面闪断重启。
            // 写入 ~/Library/LaunchAgents 的 plist 会在下次登录时由 launchd 自动加载。
            _ = runLaunchctl(["enable", "gui/\(uid)/\(launchAgentLabel)"])
            log("autostart enabled (takes effect at next login) exe=\(exe)")
        } else {
            // 先删除 plist，避免当前进程由 launchd 托管时被 bootout 直接终止而来不及删除
            try? fm.removeItem(at: launchAgentURL)
            // 仅释放当前会话残留的已加载任务；由 launchd 拉起的实例跳过 bootout，避免取消开机启动时把 App 自己杀掉
            if !isManagedByLaunchd {
                runLaunchctl(["bootout", "gui/\(uid)", launchAgentURL.path])
            }
            log("autostart disabled")
        }
    }

    // MARK: Legacy migration (from the two standalone apps)

    private func migrateLegacyDefaultsIfNeeded() {
        guard !defaults.bool(forKey: "legacyMigrated") else { return }
        defaults.set(true, forKey: "legacyMigrated")
        let jms = UserDefaults(suiteName: "com.jmsusage.widget")
        let oc = UserDefaults(suiteName: "com.ocusage.widget")

        if defaults.string(forKey: "theme") == nil,
           let theme = oc?.string(forKey: "theme") ?? jms?.string(forKey: "theme") {
            defaults.set(theme, forKey: "theme")
        }
        if defaults.object(forKey: "gridSnap") == nil {
            if let g = jms?.object(forKey: "gridSnap") {
                defaults.set(g, forKey: "gridSnap")
            } else if let g = oc?.object(forKey: "gridSnap") {
                defaults.set(g, forKey: "gridSnap")
            }
        }
        if let xs = jms?.object(forKey: "originX") as? Double, let ys = jms?.object(forKey: "originY") as? Double {
            defaults.set(xs, forKey: "plugin.jms.originX")
            defaults.set(ys, forKey: "plugin.jms.originY")
        }
        if let xs = oc?.object(forKey: "originX") as? Double, let ys = oc?.object(forKey: "originY") as? Double {
            defaults.set(xs, forKey: "plugin.opencode.originX")
            defaults.set(ys, forKey: "plugin.opencode.originY")
        }
        if let size = oc?.string(forKey: "size") {
            defaults.set(size, forKey: "plugin.opencode.size")
        }
        log("legacy defaults migrated")
    }
}
