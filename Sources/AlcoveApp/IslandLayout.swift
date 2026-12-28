import AppKit

/// AppKit global points. The camera gap tells us where to anchor, never where to put controls.
struct IslandLayout: Equatable {
    let compact: CGRect
    let inspector: CGRect
    let bridge: CGRect?
    let attached: Bool

    init?(screen: NSScreen, multiple: Bool) {
        self.init(
            frame: screen.frame, visible: screen.visibleFrame, inset: screen.safeAreaInsets.top,
            left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea, multiple: multiple)
    }

    init?(frame: CGRect, visible: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?, multiple: Bool) {
        let bounds = frame.intersection(visible)
        let top = min(bounds.maxY, frame.maxY - max(0, inset))
        let height: CGFloat = multiple ? 332 : 294
        guard bounds.width >= 512, top - bounds.minY >= height + 12 else { return nil }

        // These rectangles include menu items. Only use their inner edges, even on a secondary display.
        var gap: CGRect?
        if inset > 0, let left, let right, !left.isEmpty, !right.isEmpty,
            left.maxX >= bounds.minX, right.minX <= bounds.maxX,
            (100...340).contains(right.minX - left.maxX)
        {
            gap = CGRect(x: left.maxX, y: top, width: right.minX - left.maxX, height: frame.maxY - top)
        }
        attached = gap != nil
        bridge = gap
        let anchor = gap?.midX ?? bounds.midX
        let edge = top - (gap == nil ? 6 : 0)
        let compactHeight: CGFloat = gap == nil ? 28 : 24
        let compactWidth = gap?.width ?? 216
        compact = CGRect(
            x: anchor - compactWidth / 2, y: edge - compactHeight,
            width: compactWidth, height: compactHeight)
        let width = min(bounds.width - 16, 600)
        let x = max(bounds.minX + 8, min(anchor - width / 2, bounds.maxX - width - 8))
        inspector = CGRect(x: x, y: edge - height, width: width, height: height)
    }

    // Both shapes share the same path elements so Core Animation can interpolate without a layout loop.
    func outline(expanded: Bool, in canvas: CGRect) -> CGPath {
        let target = expanded ? inspector : compact
        let x = target.minX - canvas.minX
        let w = target.width
        let h = target.height
        let r: CGFloat = expanded ? 22 : 12
        let top: CGFloat = attached ? (expanded ? 8 : 0) : 0
        let corner: CGFloat = attached && !expanded ? 0 : r
        let mid = compact.midX - canvas.minX
        let half = attached ? compact.width / 2 : 0
        let bend = top
        let path = CGMutablePath()
        func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ toX: CGFloat, _ toY: CGFloat) {
            path.addQuadCurve(to: CGPoint(x: toX, y: toY), control: CGPoint(x: x, y: y))
        }
        path.move(to: CGPoint(x: mid - half, y: 0))
        line(mid + half, 0)
        curve(mid + half, top, mid + half + bend, top)
        line(x + w - corner, top)
        curve(x + w, top, x + w, top + corner)
        line(x + w, h - r)
        curve(x + w, h, x + w - r, h)
        line(x + r, h)
        curve(x, h, x, h - r)
        line(x, top + corner)
        curve(x, top, x + corner, top)
        line(mid - half - bend, top)
        curve(mid - half, top, mid - half, 0)
        path.closeSubpath()
        return path
    }
}
