import AppKit

/// AppKit global points. The tab sits flush with the top edge and wraps the camera housing.
/// One canvas holds every state, so opening never resizes a window. Clear pixels pass clicks through.
struct IslandLayout: Equatable {
    /// Idle hides behind the camera housing. Hover is what the pointer gets before anything opens.
    enum Mode { case idle, closed, hover, peek, tall, open }

    let canvas: CGRect
    /// Physical camera housing, or nil on a display without one.
    let camera: CGRect?
    let bar: CGFloat
    let closed: CGSize
    let openSize: CGSize
    /// The live picture, or the list of windows, on the left of the open panel.
    let picture: CGRect
    /// Words and buttons, on the right.
    let words: CGRect
    static let wing: CGFloat = 40
    static let margin: CGFloat = 28
    static let edge: CGFloat = 20

    init?(screen: NSScreen) {
        self.init(
            frame: screen.frame, visible: screen.visibleFrame, inset: screen.safeAreaInsets.top,
            left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    }

    init?(frame: CGRect, visible: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?) {
        guard frame.width >= 512, frame.height >= 320 else { return nil }
        var gap: CGRect?
        // The auxiliary areas include menu items. Only their inner edges describe the camera.
        if inset > 0, let left, let right, !left.isEmpty, !right.isEmpty,
            left.minX >= frame.minX - 1, right.maxX <= frame.maxX + 1,
            (100...340).contains(right.minX - left.maxX)
        {
            gap = CGRect(x: left.maxX, y: frame.maxY - inset, width: right.minX - left.maxX, height: inset)
        }
        camera = gap
        // An auto-hidden menu bar reports no height, so keep a usable target.
        bar = gap?.height ?? min(38, max(24, frame.maxY - visible.maxY))
        closed = CGSize(width: (gap?.width ?? 150) + Self.wing * 2, height: bar)
        let open = min(720, frame.width - 64)
        let half = floor((open - Self.edge * 2 - 18) * 0.52)
        // On a narrow screen the picture gets borders, so the words beside it keep enough height.
        picture = CGRect(x: Self.edge, y: bar + 8, width: half, height: max(150, floor(half * 9 / 16)))
        words = CGRect(
            x: picture.maxX + 18, y: picture.minY, width: open - Self.edge - 18 - picture.maxX,
            height: picture.height)
        openSize = CGSize(width: open, height: picture.maxY + Self.edge)
        let width = openSize.width + Self.margin * 2
        let height = openSize.height + Self.margin
        let anchor = gap?.midX ?? frame.midX
        canvas = CGRect(x: anchor - width / 2, y: frame.maxY - height, width: width, height: height)
    }

    /// Visible body in canvas coordinates, measured down from the top edge.
    func body(_ mode: Mode) -> CGRect {
        let size: CGSize
        switch mode {
        // Without a camera to hide behind, idle folds away to nothing.
        case .idle: size = CGSize(width: closed.width - Self.wing * 2, height: camera == nil ? 0 : bar)
        case .closed: size = closed
        case .hover: size = CGSize(width: closed.width + 8, height: closed.height + 4)
        case .peek, .tall:
            size = CGSize(
                width: min(openSize.width, max(closed.width + 60, 440)), height: bar + (mode == .tall ? 54 : 36))
        case .open: size = openSize
        }
        return CGRect(x: (canvas.width - size.width) / 2, y: 0, width: size.width, height: size.height)
    }

    func global(_ mode: Mode) -> CGRect {
        let r = body(mode)
        return CGRect(x: canvas.minX + r.minX, y: canvas.maxY - r.height, width: r.width, height: r.height)
    }

    /// Every state has the same path elements, so Core Animation can spring between any two.
    struct Shape: Equatable {
        var width: CGFloat
        var height: CGFloat
        var flare: CGFloat
        var corner: CGFloat
        var shadow: CGFloat
    }

    func shape(_ mode: Mode) -> Shape {
        let r = body(mode)
        let flare: CGFloat = mode == .open ? 16 : mode == .idle ? 0 : 6
        let corner = min(r.height, mode == .open ? 26 : mode == .peek || mode == .tall ? 18 : 12)
        let shadow: CGFloat = (mode == .closed || mode == .idle) ? 0 : mode == .open ? 0.6 : 0.4
        return Shape(width: r.width, height: r.height, flare: flare, corner: corner, shadow: shadow)
    }

    func bodyRect(width: CGFloat, height: CGFloat) -> CGRect {
        let w = min(canvas.width, max(0, width))
        let h = min(canvas.height, max(0, height))
        return CGRect(x: (canvas.width - w) / 2, y: 0, width: w, height: h)
    }

    func outline(_ mode: Mode) -> CGPath { outline(shape(mode)) }

    func outline(_ s: Shape) -> CGPath {
        let r = bodyRect(width: s.width, height: s.height)
        let corner = max(0, min(s.corner, r.height, r.width / 2))
        let flare = max(0, min(s.flare, max(0, r.height - corner), max(0, (canvas.width - r.width) / 2)))
        // Circular corners. The flares curve outward to meet the top edge like the housing itself.
        let k: CGFloat = 0.5523
        let path = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        path.move(to: point(r.minX - flare, 0))
        path.addLine(to: point(r.maxX + flare, 0))
        path.addCurve(
            to: point(r.maxX, flare), control1: point(r.maxX + flare * (1 - k), 0),
            control2: point(r.maxX, flare * (1 - k)))
        path.addLine(to: point(r.maxX, r.maxY - corner))
        path.addCurve(
            to: point(r.maxX - corner, r.maxY), control1: point(r.maxX, r.maxY - corner * (1 - k)),
            control2: point(r.maxX - corner * (1 - k), r.maxY))
        path.addLine(to: point(r.minX + corner, r.maxY))
        path.addCurve(
            to: point(r.minX, r.maxY - corner), control1: point(r.minX + corner * (1 - k), r.maxY),
            control2: point(r.minX, r.maxY - corner * (1 - k)))
        path.addLine(to: point(r.minX, flare))
        path.addCurve(
            to: point(r.minX - flare, 0), control1: point(r.minX, flare * (1 - k)),
            control2: point(r.minX - flare * (1 - k), 0))
        path.closeSubpath()
        return path
    }
}
