import AppKit

/// A borderless panel never needs to activate Alcove or take keyboard focus from the user's work.
@MainActor final class IslandPanel: NSPanel {
    private var bridge: NSPanel?
    private var geometry: IslandLayout?
    private var isOpen = false
    private var compactKey: String?
    private var outsideClick: Any?
    var dismiss: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        level = .statusBar
        setAccessibilityLabel("Alcove")
    }

    private func setBridge(_ rect: CGRect?) {
        // Fill only the gap between the auxiliary areas, including any strip of menu bar below
        // the camera. This window has no views, receives no input and never covers a menu item.
        guard let rect else {
            bridge?.orderOut(nil)
            bridge = nil
            return
        }
        if bridge == nil {
            let fill = NSPanel(
                contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            fill.ignoresMouseEvents = true
            fill.backgroundColor = .black
            fill.hasShadow = false
            fill.hidesOnDeactivate = false
            fill.isReleasedWhenClosed = false
            fill.collectionBehavior = collectionBehavior
            fill.level = level
            fill.setAccessibilityElement(false)
            bridge = fill
        }
        bridge?.setFrame(rect, display: false)
        bridge?.orderFrontRegardless()
    }

    private func watchOutsideClicks(_ enabled: Bool) {
        if !enabled, let outsideClick {
            NSEvent.removeMonitor(outsideClick)
            self.outsideClick = nil
        } else if enabled && outsideClick == nil {
            // Only installed while the inspector is open. No polling or mouse-move tracking.
            let opened = ProcessInfo.processInfo.systemUptime
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self, event.timestamp > opened, !frame.contains(NSEvent.mouseLocation) else {
                    return
                }
                dismiss?()
            }
        }
    }

    func hide() {
        watchOutsideClicks(false)
        setBridge(nil)
        orderOut(nil)
        contentView = nil
        geometry = nil
        compactKey = nil
        isOpen = false
    }

    func present(_ layout: IslandLayout, expanded: Bool, key: String, build: (Pane) -> Void) {
        // Agent progress can change several times a second. Leave an unchanged tab entirely alone.
        if !expanded, !isOpen, geometry == layout, compactKey == key { return }
        let animate =
            isVisible && geometry == layout && expanded != isOpen
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if geometry != layout { setBridge(layout.bridge) }
        geometry = layout
        isOpen = expanded
        compactKey = key
        watchOutsideClicks(expanded)

        let target = expanded ? layout.inspector : layout.compact
        let canvas = animate ? layout.inspector : target
        let root = Pane(.black)
        setFrame(canvas, display: false)
        contentView = root
        let content: Pane = expanded ? Pane(.clear) : SpaceTab(.clear)
        root.put(content, target.minX - canvas.minX, 0, target.width, target.height)
        build(content)
        let mask = CAShapeLayer()
        mask.frame = root.bounds
        mask.path = layout.outline(expanded: expanded, in: canvas)
        root.layer?.mask = mask
        orderFrontRegardless()
        guard animate else { return }
        let duration: TimeInterval = expanded ? 0.18 : 0.13
        let reveal = CABasicAnimation(keyPath: "path")
        reveal.fromValue = layout.outline(expanded: !expanded, in: canvas)
        reveal.toValue = mask.path
        reveal.duration = duration
        reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        if !expanded {
            // Immediately detach the live preview. Discard the larger backing surface at rest.
            CATransaction.setCompletionBlock { [weak self, weak root] in
                guard let self, let root, self.contentView === root else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.setFrame(target, display: false)
                content.setFrameOrigin(.zero)
                mask.frame = root.bounds
                mask.path = layout.outline(expanded: false, in: target)
                CATransaction.commit()
            }
        }
        mask.add(reveal, forKey: "reveal")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        content.layer?.add(fade, forKey: "show")
        CATransaction.commit()
    }
}

// Give a small hover cue without starting a stream. A click is what opens the live monitor.
@MainActor final class SpaceTab: Pane {
    private let hint = Pane(.stone, radius: 1)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, hint.superview == nil else { return }
        hint.alphaValue = 0
        put(hint, (w - 19) / 2, h - 4, 19, 2)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    private func hover(_ entered: Bool) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduce ? 0 : 0.11
            hint.animator().alphaValue = entered ? 0.85 : 0
            for child in subviews where child is NSTextField {
                child.animator().setFrameOrigin(
                    NSPoint(x: child.frame.minX, y: (h - 16) / 2 - (entered && !reduce ? 1 : 0)))
            }
        }
    }
}
