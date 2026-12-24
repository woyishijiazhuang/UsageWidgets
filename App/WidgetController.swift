import AppKit

final class ClosureBox: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}

/// 一个小组件插件的宿主窗口控制器：窗口、玻璃、吸附、位置/尺寸、缓存、刷新和右键菜单都在这里。
final class WidgetController: NSObject {
    /// 网格吸附步距与默认槽位步距分开命名：两者都是 180 的倍数，但含义不同
    static let snapGridPitch: CGFloat = 180
    static let defaultSlotPitch: CGFloat = WidgetSize.large.width + 16

    let plugin: WidgetPlugin
    weak var appDelegate: AppDelegate?
    let defaults = UserDefaults.standard
    let slotIndex: Int
    /// 屏幕暂时不可用时只把窗口停到主屏，不覆盖已保存的原位置
    private var parkedForMissingScreen = false

    var window: NSWindow!
    var view: WidgetView!
    var glassView: NSView?
    var fallbackEffect: NSVisualEffectView?
    var previewWindow: NSWindow!
    var previewView: PreviewView!

    var snapTimer: Timer?
    var snapStartTime: CFTimeInterval = 0
    var snapFrom: NSPoint = .zero
    var snapTo: NSPoint = .zero
    let snapDuration: CFTimeInterval = 0.18

    var cache: WidgetCache?
    var loading = false
    var errorText: String?
    var errorBrief: String?
    var layoutSize: WidgetSize
    private var menuBoxes: [ClosureBox] = []

    init(plugin: WidgetPlugin, appDelegate: AppDelegate, slotIndex: Int) {
        self.plugin = plugin
        self.appDelegate = appDelegate
        self.slotIndex = slotIndex
        if let raw = defaults.string(forKey: "plugin.\(plugin.id).size"),
           let s = WidgetSize(rawValue: raw), plugin.supportedSizes.contains(s) {
            self.layoutSize = s
        } else {
            self.layoutSize = plugin.defaultSize
        }
        super.init()
        if let data = defaults.data(forKey: "plugin.\(plugin.id).cache"),
           let env = try? JSONDecoder().decode(WidgetCache.self, from: data) {
            self.cache = env
        }
    }

    var W: CGFloat { layoutSize.width }
    var H: CGFloat { layoutSize.height }

    // MARK: Show / window setup

    func show() {
        setupWindow()
        applyTheme(appDelegate?.currentTheme ?? .dark)
        window.orderFrontRegardless()
    }

    private func setupWindow() {
        let rect = NSRect(x: 0, y: 0, width: W, height: H)
        window = JMSMakeWidgetWindow(rect)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = false

        let container = NSView(frame: rect)
        container.autoresizingMask = [.width, .height]
        window.contentView = container

        view = WidgetView(frame: rect)
        view.autoresizingMask = [.width, .height]
        view.controller = self
        view.layoutSize = layoutSize
        view.onRefresh = { [weak self] in self?.refresh() }
        view.onMoveEnded = { [weak self] in self?.snapAndSavePosition() }
        view.onMenu = { [weak self] in self?.makeMenu() ?? NSMenu() }
        view.snapOrigin = { [weak self] free in self?.snappedOrigin(free) ?? free }
        view.onPreview = { [weak self] target in self?.showPreview(at: target) }
        view.onDragStart = { [weak self] in self?.cancelSnapAnimation() }
        container.addSubview(view)

        previewWindow = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        previewWindow.isOpaque = false
        previewWindow.backgroundColor = .clear
        previewWindow.hasShadow = false
        previewWindow.level = window.level
        previewWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        previewWindow.hidesOnDeactivate = false
        previewWindow.isReleasedWhenClosed = false
        previewWindow.ignoresMouseEvents = true
        previewView = PreviewView(frame: rect)
        previewView.autoresizingMask = [.width, .height]
        previewWindow.contentView = previewView

        restorePosition()
    }

    func applyTheme(_ theme: Theme) {
        guard view != nil else { return }
        view.theme = theme
        if theme == .glass {
            ensureGlassBackdrop()
            glassView?.isHidden = false
            fallbackEffect?.isHidden = false
        } else {
            removeGlassBackdrop()
        }
        view.needsDisplay = true
    }

    /// 仅在透明玻璃主题时创建 NSGlassEffectView；普通主题不触发这套 Metal/SwiftUI 初始化。
    private func ensureGlassBackdrop() {
        guard glassView == nil, fallbackEffect == nil,
              let container = window.contentView, let hostView = view else { return }
        let rect = container.bounds
        if let g = JMSMakeGlassView(rect, 1, 28) {
            g.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(g, positioned: .below, relativeTo: hostView)
            NSLayoutConstraint.activate([
                g.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                g.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                g.topAnchor.constraint(equalTo: container.topAnchor),
                g.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            glassView = g
        } else {
            let ev = NSVisualEffectView(frame: rect)
            ev.translatesAutoresizingMaskIntoConstraints = false
            ev.material = .underWindowBackground
            ev.blendingMode = .behindWindow
            ev.state = .active
            ev.appearance = NSAppearance(named: .darkAqua)
            ev.isEmphasized = true
            ev.wantsLayer = true
            ev.layer?.cornerRadius = 28
            ev.layer?.cornerCurve = .continuous
            ev.layer?.masksToBounds = true
            container.addSubview(ev, positioned: .below, relativeTo: hostView)
            NSLayoutConstraint.activate([
                ev.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 1),
                ev.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -1),
                ev.topAnchor.constraint(equalTo: container.topAnchor, constant: 1),
                ev.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -1),
            ])
            fallbackEffect = ev
        }
    }

    /// 切到普通主题时移除并释放玻璃视图（同时去掉它的图层/图形缓冲）。
    private func removeGlassBackdrop() {
        glassView?.removeFromSuperview()
        glassView = nil
        fallbackEffect?.removeFromSuperview()
        fallbackEffect = nil
    }

    func drawContent(into view: WidgetView) {
        let state = PluginRenderState(
            snapshot: cache?.payload,
            errorText: errorText,
            errorBrief: errorBrief,
            loading: loading,
            fetchedAt: cache?.fetchedAt,
            stale: cache.map { isDataStale($0.fetchedAt) } ?? false
        )
        plugin.render(view: view, state: state)
    }

    // MARK: Data

    func refresh() {
        guard !loading else { return }
        guard plugin.isConfigured() else {
            errorText = plugin.unconfiguredMessage
            errorBrief = plugin.unconfiguredBrief
            view.needsDisplay = true
            log("plugin=\(plugin.id) not configured")
            return
        }
        loading = true
        errorText = nil
        errorBrief = nil
        view.needsDisplay = true
        let previous = cache?.payload
        plugin.fetch(previousPayload: previous) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loading = false
                switch result {
                case .success(let payload):
                    let env = WidgetCache(fetchedAt: Date(), payload: payload)
                    self.cache = env
                    self.errorText = nil
                    self.errorBrief = nil
                    self.saveCache(env)
                    log("fetch ok plugin=\(self.plugin.id) bytes=\(payload.count)")
                case .failure(let err):
                    self.errorText = err.localizedDescription
                    self.errorBrief = self.plugin.briefErrorText(err)
                    log("fetch failed plugin=\(self.plugin.id): \(err.localizedDescription)")
                }
                self.view.needsDisplay = true
            }
        }
    }

    func saveCache(_ env: WidgetCache) {
        if let data = try? JSONEncoder().encode(env) {
            defaults.set(data, forKey: "plugin.\(plugin.id).cache")
        }
    }

    // MARK: Layout: size / preview / snapping / animation

    func setLayoutSize(_ size: WidgetSize) {
        guard plugin.supportedSizes.contains(size), size != layoutSize else { return }
        cancelDragPreview()
        let oldFrame = window.frame
        let topLeft = NSPoint(x: oldFrame.minX, y: oldFrame.maxY)
        defaults.set(size.rawValue, forKey: "plugin.\(plugin.id).size")
        let newSize = NSSize(width: size.width, height: size.height)
        view.layoutSize = size
        layoutSize = size
        let candidateOrigin = NSPoint(x: topLeft.x, y: topLeft.y - newSize.height)
        let snapped = snappedOrigin(candidateOrigin)
        let newRect = NSRect(origin: snapped, size: newSize)
        window.setFrame(newRect, display: true)
        previewWindow.setFrame(NSRect(origin: previewWindow.frame.origin, size: newSize), display: false)
        previewView.frame = NSRect(origin: .zero, size: newSize)
        previewView.needsDisplay = true
        savePosition(snapped)
        view.needsDisplay = true
        log("plugin=\(plugin.id) size set to \(size.rawValue)")
    }

    func cancelDragPreview() {
        cancelSnapAnimation()
        hidePreview()
        view?.resetDragState()
    }

    private func isFrameOnVisibleScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -40, dy: -40).intersects(frame) }
    }

    func savedPosition() -> NSPoint? {
        guard let xs = defaults.object(forKey: "plugin.\(plugin.id).originX") as? Double,
              let ys = defaults.object(forKey: "plugin.\(plugin.id).originY") as? Double else { return nil }
        return NSPoint(x: xs, y: ys)
    }

    func ensureVisiblePosition() {
        guard window != nil else { return }
        cancelDragPreview()
        // 优先按已保存位置恢复：副屏断开期间保留原坐标，副屏回来后卡片能回到原处
        if let saved = savedPosition() {
            let savedFrame = NSRect(origin: saved, size: NSSize(width: W, height: H))
            if isFrameOnVisibleScreen(savedFrame) {
                let snapped = snappedOrigin(saved)
                if window.frame.origin != snapped { window.setFrameOrigin(snapped) }
                if snapped != saved { savePosition(snapped) }
                return
            }
            parkedForMissingScreen = true
            let current = window.frame.origin
            let frame = NSRect(origin: current, size: NSSize(width: W, height: H))
            if !isFrameOnVisibleScreen(frame) {
                positionDefault(save: false)
            }
            return
        }
        let current = window.frame.origin
        let frame = NSRect(origin: current, size: NSSize(width: W, height: H))
        if isFrameOnVisibleScreen(frame) {
            let snapped = snappedOrigin(current)
            if snapped != current {
                window.setFrameOrigin(snapped)
                savePosition(snapped)
            }
        } else {
            positionDefault()
        }
    }

    func showPreview(at origin: NSPoint) {
        guard let previewWindow = previewWindow else { return }
        previewWindow.setFrameOrigin(origin)
        if !previewWindow.isVisible {
            previewWindow.orderFrontRegardless()
            previewWindow.order(.below, relativeTo: window.windowNumber)
        }
    }

    func hidePreview() {
        previewWindow?.orderOut(nil)
    }

    func restorePosition() {
        if let p = savedPosition() {
            let frame = NSRect(origin: p, size: NSSize(width: W, height: H))
            if isFrameOnVisibleScreen(frame) {
                let snapped = snappedOrigin(p)
                window.setFrameOrigin(snapped)
                savePosition(snapped)
            } else {
                // 启动时所在屏幕未连接：先停到主屏默认位置，但保留原坐标等待屏幕回来
                positionDefault(save: false)
            }
            return
        }
        positionDefault()
    }

    func positionDefault(save: Bool = true) {
        cancelSnapAnimation()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        // 固定槽位步距，避免不同宽度的插件（344 与 164）用各自宽度计算时落到同一位置
        let candidate = NSPoint(
            x: max(vf.minX + 16, vf.maxX - W - 16 - CGFloat(slotIndex) * Self.defaultSlotPitch),
            y: vf.maxY - H - 16
        )
        let origin = snappedOrigin(candidate)
        window.setFrameOrigin(origin)
        if save {
            savePosition(origin)
        } else {
            parkedForMissingScreen = true
        }
    }

    func saveCurrentPosition() {
        // 屏幕暂时不可用期间停靠的临时位置不写回，避免覆盖原坐标
        guard !parkedForMissingScreen, let origin = window?.frame.origin else { return }
        savePosition(origin)
    }

    func savePosition(_ origin: NSPoint) {
        parkedForMissingScreen = false
        defaults.set(Double(origin.x), forKey: "plugin.\(plugin.id).originX")
        defaults.set(Double(origin.y), forKey: "plugin.\(plugin.id).originY")
    }

    func snappedOrigin(_ free: NSPoint) -> NSPoint {
        var origin = free
        let frame = NSRect(origin: origin, size: NSSize(width: W, height: H))
        var bestScreen: NSScreen?
        var bestArea: CGFloat = -1
        for s in NSScreen.screens {
            let inter = s.visibleFrame.intersection(frame)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > bestArea { bestArea = area; bestScreen = s }
        }
        guard let vf = (bestScreen ?? NSScreen.main)?.visibleFrame else { return origin }

        let margin: CGFloat = 16
        let minX = vf.minX + margin
        let maxX = vf.maxX - W - margin
        let minY = vf.minY + margin
        let maxY = vf.maxY - H - margin

        if appDelegate?.gridSnapEnabled ?? true {
            let pitch = Self.snapGridPitch
            origin.x = round((origin.x - minX) / pitch) * pitch + minX
            let row = round((maxY - origin.y) / pitch)
            origin.y = maxY - row * pitch
        }
        let edge: CGFloat = 24
        if abs(origin.x - minX) <= edge { origin.x = minX }
        if abs(origin.x - maxX) <= edge { origin.x = maxX }
        if abs(origin.y - minY) <= edge { origin.y = minY }
        if abs(origin.y - maxY) <= edge { origin.y = maxY }
        origin.x = min(max(origin.x, minX), maxX)
        origin.y = min(max(origin.y, minY), maxY)
        return origin
    }

    func snapAndSavePosition() {
        hidePreview()
        guard let win = window else { return }
        let current = win.frame.origin
        let origin = snappedOrigin(current)
        if origin != current {
            animateWindow(from: current, to: origin)
            log("plugin=\(plugin.id) snap (\(Int(current.x)),\(Int(current.y))) -> (\(Int(origin.x)),\(Int(origin.y)))")
        }
        savePosition(origin)
    }

    func animateWindow(from: NSPoint, to: NSPoint) {
        cancelSnapAnimation()
        snapFrom = from
        snapTo = to
        snapStartTime = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            self?.stepSnapAnimation()
        }
        RunLoop.main.add(timer, forMode: .common)
        snapTimer = timer
    }

    private func stepSnapAnimation() {
        guard let win = window else {
            cancelSnapAnimation()
            return
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - snapStartTime
        let progress = min(1.0, max(0.0, elapsed / snapDuration))
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let x = snapFrom.x + CGFloat(eased) * (snapTo.x - snapFrom.x)
        let y = snapFrom.y + CGFloat(eased) * (snapTo.y - snapFrom.y)
        if progress >= 1.0 {
            win.setFrameOrigin(snapTo)
            cancelSnapAnimation()
        } else {
            win.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }

    func cancelSnapAnimation() {
        snapTimer?.invalidate()
        snapTimer = nil
    }

    // MARK: Menu

    private func makeItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menuBoxes.removeAll()
        menu.addItem(makeItem("立即刷新", #selector(menuRefresh)))
        for pm in plugin.menuItems(controller: self) {
            let box = ClosureBox(pm.handler)
            menuBoxes.append(box)
            let item = NSMenuItem(title: pm.title, action: #selector(menuPluginAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = box
            menu.addItem(item)
        }

        menu.addItem(.separator())

        if plugin.supportedSizes.count > 1 {
            let sizeParent = NSMenuItem(title: "尺寸", action: nil, keyEquivalent: "")
            let sizeMenu = NSMenu()
            for s in plugin.supportedSizes {
                let item = makeItem(s.title, #selector(menuSetSize(_:)))
                item.representedObject = s.rawValue
                item.state = (s == layoutSize) ? .on : .off
                sizeMenu.addItem(item)
            }
            sizeParent.submenu = sizeMenu
            menu.addItem(sizeParent)
        }

        let themeParent = NSMenuItem(title: "主题", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu()
        let activeTheme = appDelegate?.currentTheme ?? .dark
        for t in Theme.allCases {
            let item = makeItem(t.title, #selector(menuSetTheme(_:)))
            item.representedObject = t.rawValue
            item.state = (t == activeTheme) ? .on : .off
            themeMenu.addItem(item)
        }
        themeParent.submenu = themeMenu
        menu.addItem(themeParent)

        let gridItem = makeItem("网格吸附", #selector(menuToggleGrid))
        gridItem.state = (appDelegate?.gridSnapEnabled ?? true) ? .on : .off
        menu.addItem(gridItem)

        let autoItem = makeItem("开机启动", #selector(menuToggleAutostart))
        autoItem.state = (appDelegate?.autostartEnabled ?? false) ? .on : .off
        menu.addItem(autoItem)

        menu.addItem(.separator())
        menu.addItem(makeItem("移回屏幕右上角", #selector(menuResetPosition)))
        menu.addItem(.separator())
        menu.addItem(makeItem("退出 UsageWidgets", #selector(menuQuit)))
        return menu
    }

    @objc private func menuRefresh() { refresh() }

    @objc private func menuPluginAction(_ sender: NSMenuItem) {
        (sender.representedObject as? ClosureBox)?.handler()
    }

    @objc private func menuSetSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let s = WidgetSize(rawValue: raw) else { return }
        setLayoutSize(s)
    }

    @objc private func menuSetTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let t = Theme(rawValue: raw) else { return }
        appDelegate?.applyTheme(t)
    }

    @objc private func menuToggleGrid() {
        appDelegate?.toggleGridSnap()
    }

    @objc private func menuToggleAutostart() {
        appDelegate?.toggleAutostart()
    }

    @objc private func menuResetPosition() {
        positionDefault()
    }

    @objc private func menuQuit() {
        appDelegate?.quitAll()
    }
}
