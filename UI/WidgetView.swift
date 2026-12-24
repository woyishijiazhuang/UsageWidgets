import AppKit

final class WidgetView: NSView {
    weak var controller: WidgetController?
    var theme: Theme = .dark {
        didSet {
            activePalette = palette(for: theme)
            needsDisplay = true
        }
    }
    private var activePalette: Palette = palette(for: .dark)
    var layoutSize: WidgetSize = .medium { didSet { needsDisplay = true } }

    var onRefresh: (() -> Void)?
    var onMoveEnded: (() -> Void)?
    var onMenu: (() -> NSMenu)?
    var snapOrigin: ((NSPoint) -> NSPoint)?
    var onPreview: ((NSPoint) -> Void)?
    var onDragStart: (() -> Void)?

    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didDrag = false
    private var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    // MARK: Events

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            dragStartMouse = nil
            onRefresh?()
            return
        }
        onDragStart?()
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window?.frame.origin
        didDrag = false
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin, let win = window else { return }
        let current = NSEvent.mouseLocation
        let free = NSPoint(x: startOrigin.x + (current.x - startMouse.x),
                           y: startOrigin.y + (current.y - startMouse.y))
        didDrag = true
        if !isDragging {
            isDragging = true
            needsDisplay = true
        }
        win.setFrameOrigin(free)
        let target = snapOrigin?(free) ?? free
        onPreview?(target)
    }

    func resetDragState() {
        dragStartMouse = nil
        dragStartOrigin = nil
        didDrag = false
        if isDragging {
            isDragging = false
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let moved = didDrag
        resetDragState()
        if moved { onMoveEnded?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = onMenu?() else { return }
        let pt = convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: pt, in: self)
    }

    // MARK: Drawing

    /// 不用 NSView.draw(_:)（macOS 27 的延迟重绘会走 CA::CG::Queue，首次会加载约 180 MB 的
    /// Metal binary archive），而是自己用 CPU 位图上下文渲染成 CGImage，再赋给 layer.contents。
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer = layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderImage(scale: scale) else { return }
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.contents = image
    }

    private func renderImage(scale: CGFloat) -> CGImage? {
        let size = bounds.size
        let pw = Int(ceil(size.width * scale))
        let ph = Int(ceil(size.height * scale))
        guard pw > 0, ph > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        drawContents()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private func drawContents() {
        let p = palette(for: theme)
        let card = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: card, xRadius: 28, yRadius: 28)

        if p.drawsCard, let grad = NSGradient(colors: [p.cardTop, p.cardBottom]) {
            grad.draw(in: path, angle: -90)
        }
        (isDragging ? p.accent.withAlphaComponent(0.75) : p.cardStroke).setStroke()
        path.lineWidth = isDragging ? 1.5 : 1
        path.stroke()

        controller?.drawContent(into: self)
    }

    // MARK: Shared drawing helpers

    func statusDotColor(palette p: Palette, loading: Bool, errorText: String?, hasSnapshot: Bool, stale: Bool) -> NSColor {
        if loading { return p.warn }
        if errorText != nil { return hasSnapshot ? p.warn : p.danger }
        if stale { return p.warn }
        return p.okDot
    }

    func drawBar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, percent: Double, limited: Bool, palette p: Palette) {
        let track = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                                 xRadius: height / 2, yRadius: height / 2)
        p.track.setFill()
        track.fill()
        let pct = min(max(percent / 100.0, 0), 1)
        guard pct > 0 else { return }
        let fillW = min(width, max(height, width * CGFloat(pct)))
        let fill = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: fillW, height: height),
                                xRadius: height / 2, yRadius: height / 2)
        let color: NSColor = limited ? p.danger : (percent >= 80 ? p.warn : p.accent)
        color.setFill()
        fill.fill()
    }

    func drawEmptyState(title: String, state: PluginRenderState, palette p: Palette) {
        let W = bounds.width
        let H = bounds.height
        let pad: CGFloat = layoutSize == .small ? 14 : 16
        let dotColor = statusDotColor(palette: p, loading: state.loading, errorText: state.errorText,
                                      hasSnapshot: state.snapshot != nil, stale: state.stale)
        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: 17, width: 7, height: 7)).fill()
        drawText(title, at: NSPoint(x: pad + 13, y: 12.5),
                 font: .systemFont(ofSize: layoutSize == .small ? 12 : 13, weight: .semibold), color: p.primaryText)
        if state.loading {
            drawCentered("正在获取数据…", y: H / 2 - 18,
                         font: .systemFont(ofSize: 13, weight: .medium), color: p.secondaryText, width: W)
            drawCentered("首次加载约需几秒", y: H / 2 + 4,
                         font: .systemFont(ofSize: 11, weight: .regular), color: p.tertiaryText, width: W)
        } else {
            let maxW = max(60, W - pad * 2)
            let errFont = NSFont.systemFont(ofSize: 11, weight: .regular)
            let titleFont = NSFont.systemFont(ofSize: layoutSize == .small ? 12 : 13, weight: .medium)
            let hintFont = NSFont.systemFont(ofSize: 11, weight: .regular)
            let titleText = state.errorText == nil ? "暂时拿不到数据" : "更新失败"
            if let err = state.errorText, !err.isEmpty {
                let errAttrs = centeredWrappedAttributes(font: errFont, color: p.secondaryText)
                let errH = min(H - 86, ceil((err as NSString).boundingRect(
                    with: NSSize(width: maxW, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: errAttrs
                ).height))
                let totalH = 18 + 6 + errH + 8 + 15
                let topY = max(36, (H - totalH) / 2 + 4)
                drawCentered(titleText, y: topY, font: titleFont, color: p.primaryText, width: W)
                (err as NSString).draw(
                    in: NSRect(x: pad, y: topY + 24, width: maxW, height: max(16, errH)),
                    withAttributes: errAttrs
                )
                drawCentered("双击重试", y: min(H - 26, topY + 24 + errH + 8), font: hintFont, color: p.tertiaryText, width: W)
            } else {
                drawCentered(titleText, y: H / 2 - 18, font: titleFont, color: p.primaryText, width: W)
                drawCentered("双击重试", y: H / 2 + 6, font: hintFont, color: p.tertiaryText, width: W)
            }
        }
    }

    func textAttributes(font: NSFont, color: NSColor) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let shadow = activePalette.textShadow {
            attrs[.shadow] = shadow
        }
        return attrs
    }

    func centeredWrappedAttributes(font: NSFont, color: NSColor) -> [NSAttributedString.Key: Any] {
        var attrs = textAttributes(font: font, color: color)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        attrs[.paragraphStyle] = style
        return attrs
    }

    func drawSingleLineTruncated(_ string: String, in rect: NSRect, font: NSFont, color: NSColor) {
        var attrs = textAttributes(font: font, color: color)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        attrs[.paragraphStyle] = style
        (string as NSString).draw(in: rect, withAttributes: attrs)
    }

    func drawText(_ string: String, at point: NSPoint, font: NSFont, color: NSColor) {
        (string as NSString).draw(at: point, withAttributes: textAttributes(font: font, color: color))
    }

    func textWidth(_ string: String, font: NSFont) -> CGFloat {
        (string as NSString).size(withAttributes: [.font: font]).width
    }

    func drawRightText(_ string: String, rightX: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
        let w = textWidth(string, font: font)
        drawText(string, at: NSPoint(x: rightX - w, y: y), font: font, color: color)
    }

    func drawCentered(_ string: String, y: CGFloat, font: NSFont, color: NSColor, width W: CGFloat) {
        let w = textWidth(string, font: font)
        drawText(string, at: NSPoint(x: (W - w) / 2, y: y), font: font, color: color)
    }
}
