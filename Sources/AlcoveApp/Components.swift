import AlcoveKit
import AppKit

extension NSColor {
    convenience init(_ rgb: Int) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    static let night = NSColor(0x0a0a0b), panel = NSColor(0x111113), surface = NSColor(0x18181b)
    static let raised = NSColor(0x212125), edge = NSColor(0x303036), warm = NSColor(0xf3efe7)
    static let stone = NSColor(0xaba69c), mint = NSColor(0x6ee7c8), amber = NSColor(0xf2c14e)
    static let coral = NSColor(0xff7a66), human = NSColor(0x72a6ff)
}

extension Phase {
    var color: NSColor {
        switch self {
        case .working, .completed: return .mint
        case .review, .waiting: return .amber
        case .unavailable, .failed: return .coral
        default: return .stone
        }
    }
    var badge: String {
        let mark: String
        switch self {
        case .working: mark = "●"
        case .starting: mark = "◔"
        case .paused: mark = "Ⅱ"
        case .waiting: mark = "?"
        case .review: mark = "▲"
        case .completed: mark = "✓"
        default: mark = "○"
        }
        return mark + "  " + rawValue
    }
}

@MainActor private var fontCache: [String: NSFont] = [:]
@MainActor private var symbolCache: [String: NSImage] = [:]

@MainActor func symbolImage(_ name: String, size: CGFloat? = nil, weight: NSFont.Weight = .medium) -> NSImage? {
    let key = "\(name):\(size.map { String(format: "%.1f", $0) } ?? "default"):\(weight.rawValue)"
    if let cached = symbolCache[key] { return cached }
    guard var image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    if let size, let configured = image.withSymbolConfiguration(.init(pointSize: size, weight: weight)) {
        image = configured
    }
    symbolCache[key] = image
    return image
}

@MainActor func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
    let face = mono ? "GeistMono-Regular" : (weight >= .semibold ? "Geist-SemiBold" : "Geist-Regular")
    let key = "\(face):\(size):\(weight.rawValue):\(mono)"
    if let cached = fontCache[key] { return cached }
    let resolved =
        NSFont(name: face, size: size)
        ?? (mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight))
    fontCache[key] = resolved
    return resolved
}

@MainActor enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Request ProMotion 120Hz when available while remaining fluid on 60Hz displays.
    static let highFrameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)

    static func configure(_ animation: CAAnimation, duration: CFTimeInterval? = nil) {
        animation.preferredFrameRateRange = highFrameRate
        if let duration {
            animation.duration = duration
            animation.timingFunction = easeOut
        }
    }
}

@MainActor final class ActionButton: NSButton {
    var onPress: () -> Void = {}
    var base: NSColor = .raised
    var ink: NSColor = .warm
    /// The one the mouse is down on. Redrawing the page would take it away, and the click with it.
    private(set) static weak var pressed: ActionButton?
    /// What had to wait for that.
    var released: (() -> Void)?
    /// Returns once the mouse is up again and the click has been dealt with.
    override func mouseDown(with event: NSEvent) {
        Self.pressed = self
        super.mouseDown(with: event)
        Self.pressed = nil
        released?()
        released = nil
    }
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let target = (isHighlighted ? base.blended(withFraction: 0.23, of: ink) ?? base : base).cgColor
            guard let layer else { return }
            if window != nil && !Motion.reduced {
                let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor
                let anim = CABasicAnimation(keyPath: "backgroundColor")
                anim.fromValue = from
                anim.toValue = target
                Motion.configure(anim, duration: isHighlighted ? 0.06 : 0.14)
                layer.add(anim, forKey: "highlight")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.backgroundColor = target
            CATransaction.commit()
        }
    }
    /// Dimmed and deaf until it is.
    var ready = true {
        didSet {
            guard ready != oldValue else { return }
            let target: CGFloat = ready ? 1 : 0.45
            if window != nil && !Motion.reduced {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    context.timingFunction = Motion.easeOut
                    animator().alphaValue = target
                }
            } else {
                alphaValue = target
            }
        }
    }
    @objc func trigger() {
        // The click has arrived, so whatever it changes can be drawn at once.
        if Self.pressed === self { Self.pressed = nil }
        if ready { onPress() }
    }
    func show(_ symbol: String, _ color: NSColor, _ size: CGFloat = 12) {
        image = symbolImage(symbol, size: size, weight: .medium)
        imagePosition = .imageOnly
        contentTintColor = color
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// Text that scrolls when it is too long for its space, and says when the last line has been on screen.
@MainActor final class Passage: NSScrollView {
    var finished: () -> Void = {}
    private(set) var fits = true
    private let copy = NSTextField(wrappingLabelWithString: "")
    private let line: CGFloat
    private var targetY: CGFloat?

    init(_ words: String, _ size: CGFloat, _ color: NSColor, width: CGFloat, height: CGFloat) {
        let face = font(size)
        line = ceil(face.ascender - face.descender + face.leading)
        super.init(frame: .zero)
        copy.stringValue = words
        copy.font = face
        copy.textColor = color
        copy.isSelectable = false
        let needed = ceil(
            copy.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
        fits = needed <= height
        // Cut the last visible line in half, so it is plain that there is more.
        let shown = fits ? needed : (floor(height / line - 0.5) + 0.5) * line
        frame.size = NSSize(width: width, height: shown)
        let page = Pane(.clear)
        page.frame = NSRect(x: 0, y: 0, width: width, height: needed)
        page.put(copy, 0, 0, width, needed)
        drawsBackground = false
        documentView = page
        hasVerticalScroller = !fits
        scrollerStyle = .overlay
        verticalScrollElasticity = fits ? .none : .allowed
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && !fits { flashScrollers() }
    }
    func step(_ by: Int) {
        guard let page = documentView else { return }
        let end = max(0, page.frame.height - contentView.bounds.height)
        let origin = targetY ?? contentView.bounds.minY
        let y = min(end, max(0, origin + CGFloat(by) * line * 3))
        if window != nil && !Motion.reduced {
            targetY = y
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = Motion.easeOut
                contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if abs((self.targetY ?? -1) - y) < 0.5 { self.targetY = nil }
                    self.reflectScrolledClipView(self.contentView)
                }
            }
        } else {
            targetY = nil
            contentView.scroll(to: NSPoint(x: 0, y: y))
            reflectScrolledClipView(contentView)
        }
    }
    @objc private func moved() {
        if let page = documentView, contentView.bounds.maxY >= page.frame.height - 3 { finished() }
    }
}

class Pane: NSView {
    override var isFlipped: Bool { true }
    init(_ color: NSColor = .night, radius: CGFloat = 0, border: NSColor? = nil) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        if let border {
            layer?.borderWidth = 1
            layer?.borderColor = border.cgColor
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    var w: CGFloat { bounds.width }
    var h: CGFloat { bounds.height }
    @discardableResult func put<T: NSView>(_ v: T, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat)
        -> T
    {
        v.frame = NSRect(x: x, y: y, width: max(0, width), height: max(0, height)).integral
        if v.superview !== self { addSubview(v) }
        return v
    }
    @discardableResult func box(
        _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
        _ bg: NSColor = .panel, _ r: CGFloat = 12, _ border: NSColor? = .edge
    ) -> Pane {
        put(Pane(bg, radius: r, border: border), x, y, width, height)
    }
    @discardableResult func text(
        _ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat = 13,
        _ color: NSColor = .warm, _ weight: NSFont.Weight = .regular,
        mono: Bool = false, center: Bool = false, lines: Int = 1
    ) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = font(size, weight, mono: mono)
        label.textColor = color
        label.alignment = center ? .center : .left
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.cell?.wraps = lines > 1
        label.cell?.truncatesLastVisibleLine = true
        if lines > 1 || label.intrinsicContentSize.width > width { label.toolTip = title }
        return put(label, x, y, width, ceil(size * 1.42) * CGFloat(lines))
    }
    @discardableResult func button(
        _ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 34,
        _ bg: NSColor = .raised, _ color: NSColor = .warm, _ action: @escaping () -> Void
    ) -> ActionButton {
        let b = ActionButton()
        b.isBordered = false
        b.setButtonType(.momentaryChange)
        b.wantsLayer = true
        b.base = bg
        b.ink = color
        b.layer?.cornerRadius = min(9, height / 3)
        b.layer?.backgroundColor = bg.cgColor
        b.attributedTitle = NSAttributedString(
            string: title, attributes: [.font: font(12.5, .medium), .foregroundColor: color])
        b.setAccessibilityLabel(title)
        b.target = b
        b.action = #selector(ActionButton.trigger)
        b.onPress = action
        return put(b, x, y, width, height)
    }
    func chip(_ name: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ color: NSColor) {
        let p = box(x, y, width, 24, color.withAlphaComponent(0.12), 9, nil)
        p.text(name, 2, 5, width - 4, 11.5, color, .medium, center: true)
    }
    func mark(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat) {
        let image = NSImageView()
        image.image = Brand.mark
        image.imageScaling = .scaleProportionallyUpOrDown
        put(image, x, y, height * 0.738, height)
    }
}

enum Brand {
    static let mark: NSImage = {
        if let url = Bundle.main.url(forResource: "Mark", withExtension: "svg"),
            let mark = NSImage(contentsOf: url)
        {
            return mark
        }
        return NSImage(systemSymbolName: "door.left.hand.closed", accessibilityDescription: "alcove")!
    }()
    static func menuIcon(attention: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            mark.draw(in: NSRect(x: 2, y: 1, width: 12, height: 16))
            if attention {
                let tri = NSBezierPath()
                tri.move(to: .init(x: 12, y: 11))
                tri.line(to: .init(x: 16, y: 18))
                tri.line(to: .init(x: 20, y: 11))
                tri.close()
                NSColor.black.setFill()
                tri.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

@MainActor final class MenuAction: NSMenuItem {
    var work: () -> Void = {}
    convenience init(
        _ title: String, _ shortcut: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
        _ work: @escaping () -> Void
    ) {
        self.init(title: title, action: #selector(runItem), keyEquivalent: shortcut)
        keyEquivalentModifierMask = modifiers
        self.work = work
        target = self
    }
    @objc private func runItem() { work() }
}

@MainActor func privacy(_ capture: Bool) {
    if capture {
        _ = CGRequestScreenCaptureAccess()
    } else {
        let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([option: true] as CFDictionary)
    }
    let section = capture ? "ScreenCapture" : "Accessibility"
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + section) {
        NSWorkspace.shared.open(url)
    }
}
