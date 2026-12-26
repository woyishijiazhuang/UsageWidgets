import Foundation
import CoreGraphics

/// 小组件位置计算（纯几何，不依赖 AppKit 窗口状态，便于单测）
enum WidgetLayout {
    /// 网格吸附步距
    static let gridPitch: CGFloat = 180
    /// 默认摆放时相邻槽位的水平步距（卡片宽 + 16 pt 间隙）
    static let defaultSlotPitch: CGFloat = WidgetSize.large.width + 16
    static let screenMargin: CGFloat = 16
    static let edgeSnapDistance: CGFloat = 24
    /// 期望位置至少要有这么大比例落在某个屏幕的可用区域内才算仍有效；
    /// 低于阈值（如唤醒时显示器短暂切到 1080p，原位置只剩一点边）时先停到备用槽位。
    static let minVisibleFraction: CGFloat = 0.5

    /// 卡片落在所有屏幕可用区域内的最大面积占比（0...1）
    static func visibility(of frame: CGRect, visibleFrames: [CGRect]) -> CGFloat {
        let area = frame.width * frame.height
        guard area > 0 else { return 0 }
        var best: CGFloat = 0
        for vf in visibleFrames {
            let inter = frame.intersection(vf)
            guard !inter.isNull, !inter.isEmpty else { continue }
            best = max(best, (inter.width * inter.height) / area)
        }
        return best
    }

    /// 把自由位置吸附到网格 / 屏幕边缘，并限制在可见区域内
    static func snappedOrigin(_ free: CGPoint, size: CGSize, visibleFrames: [CGRect], gridEnabled: Bool) -> CGPoint {
        var origin = free
        let frame = CGRect(origin: origin, size: size)
        var bestVF: CGRect?
        var bestArea: CGFloat = -1
        for vf in visibleFrames {
            let inter = vf.intersection(frame)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > bestArea {
                bestArea = area
                bestVF = vf
            }
        }
        guard let vf = bestVF else { return origin }

        let minX = vf.minX + screenMargin
        let maxX = vf.maxX - size.width - screenMargin
        let minY = vf.minY + screenMargin
        let maxY = vf.maxY - size.height - screenMargin

        if gridEnabled {
            origin.x = round((origin.x - minX) / gridPitch) * gridPitch + minX
            let row = round((maxY - origin.y) / gridPitch)
            origin.y = maxY - row * gridPitch
        }
        if abs(origin.x - minX) <= edgeSnapDistance { origin.x = minX }
        if abs(origin.x - maxX) <= edgeSnapDistance { origin.x = maxX }
        if abs(origin.y - minY) <= edgeSnapDistance { origin.y = minY }
        if abs(origin.y - maxY) <= edgeSnapDistance { origin.y = maxY }
        origin.x = min(max(origin.x, minX), maxX)
        origin.y = min(max(origin.y, minY), maxY)
        return origin
    }

    /// 默认槽位：主屏右上角依次向左排列（每个插件一个槽位）
    static func defaultSlotOrigin(size: CGSize, slotIndex: Int, visibleFrame: CGRect, gridEnabled: Bool) -> CGPoint {
        let candidate = CGPoint(
            x: max(visibleFrame.minX + screenMargin,
                   visibleFrame.maxX - size.width - screenMargin - CGFloat(slotIndex) * defaultSlotPitch),
            y: visibleFrame.maxY - size.height - screenMargin
        )
        return snappedOrigin(candidate, size: size, visibleFrames: [visibleFrame], gridEnabled: gridEnabled)
    }
}
