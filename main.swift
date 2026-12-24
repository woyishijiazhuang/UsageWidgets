import AppKit

let myPID = ProcessInfo.processInfo.processIdentifier
let others = NSRunningApplication.runningApplications(withBundleIdentifier: "com.usagewidgets.app")
    .filter { $0.processIdentifier != myPID }

if !others.isEmpty {
    let launchedByAgent = CommandLine.arguments.contains("--launchd")
    if launchedByAgent {
        // 由 LaunchAgent 拉起（开机自启 / 崩溃重启）：接管前台正在运行的实例，
        // 这样之后的崩溃才能被 launchd 自动拉起。
        for app in others { app.terminate() }
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && others.contains(where: { !$0.isTerminated }) {
            usleep(50_000)
        }
        for app in others where !app.isTerminated {
            kill(app.processIdentifier, SIGTERM)
        }
        usleep(200_000)
    } else {
        // 手动再次打开（Finder / open 同样以 PID 1 为父进程）：保持单实例
        log("second launch ignored; existing pid=\(others[0].processIdentifier)")
        usleep(20_000)
        exit(0)
    }
}

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
