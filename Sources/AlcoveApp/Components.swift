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

func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
    let face = mono ? "GeistMono-Regular" : (weight >= .semibold ? "Geist-SemiBold" : "Geist-Regular")
    return NSFont(name: face, size: size)
        ?? (mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight))
}

@MainActor final class ActionButton: NSButton {
    var onPress: () -> Void = {}
    var base: NSColor = .raised
    var ink: NSColor = .warm
    override var isHighlighted: Bool {
        didSet {
            layer?.backgroundColor =
                (isHighlighted ? base.blended(withFraction: 0.23, of: ink) ?? base : base).cgColor
        }
    }
    @objc func trigger() { onPress() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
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
        return NSImage(systemSymbolName: "door.left.hand.closed", accessibilityDescription: "Alcove")!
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
    convenience init(_ title: String, _ shortcut: String = "", _ work: @escaping () -> Void) {
        self.init(title: title, action: #selector(runItem), keyEquivalent: shortcut)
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
