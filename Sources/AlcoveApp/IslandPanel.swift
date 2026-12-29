import AppKit

/// Decides when the pointer opens and closes the tab. Kept apart from AppKit so it can be tested.
struct HoverIntent {
    static let openDelay: TimeInterval = 0.3
    static let closeDelay: TimeInterval = 0.12
    static let swipe: CGFloat = 60
    private(set) var inside = false
    private var travel: CGFloat = 0

    /// Returns the delay before acting, or nil if nothing should happen.
    mutating func enter(open: Bool) -> TimeInterval? {
        inside = true
        travel = 0
        return open ? nil : Self.openDelay
    }
    /// A panel opened on purpose, or with a reply being typed, stays until the user closes it.
    mutating func leave(open: Bool, pinned: Bool) -> TimeInterval? {
        inside = false
        travel = 0
        return open && !pinned ? Self.closeDelay : nil
    }
    /// Positive is fingers moving down. True once the swipe is far enough to open or close.
    mutating func swipe(_ delta: CGFloat, open: Bool, began: Bool) -> Bool {
        if began { travel = 0 }
        let step = open ? -delta : delta
        travel = step > 0 ? travel + step : 0
        guard travel >= Self.swipe else { return false }
        travel = 0
        return true
    }
}

/// Never activates alcove. It takes the keyboard only for a shortcut or a reply, then gives it back.
@MainActor final class IslandPanel: NSPanel {
    private let root = IslandView(.clear)
    /// The shadow has its own window. Its soft pixels would otherwise swallow clicks meant for other apps.
    private let shade = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var geometry: IslandLayout?
    private(set) var mode = IslandLayout.Mode.idle
    /// What the shape returns to when the pointer leaves.
    private var rest = IslandLayout.Mode.idle
    private var key: String?
    private var outsideClick: Any?
    private var intent = HoverIntent()
    private var pendingHover: DispatchWorkItem?
    private var retiring: UUID?
    /// Opened with a shortcut or a click, so moving the pointer away must not close it.
    var pinned = false
    /// Asks for something the user has not seen yet, so a click elsewhere must not close it either.
    var stays = false
    var hovering: Bool { intent.inside }
    var open: (() -> Void)?
    var dismiss: (() -> Void)?

    override var canBecomeKey: Bool { mode == .open }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        for panel in [self, shade] {
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isFloatingPanel = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            // Above the menu bar, so the wings read as part of the camera housing.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        }
        shade.ignoresMouseEvents = true
        shade.setAccessibilityElement(false)
        let backdrop = Pane(.clear)
        shade.contentView = backdrop
        becomesKeyOnlyIfNeeded = true
        setAccessibilityLabel("alcove")
        contentView = root
        root.panel = self
        root.prepare(shadowIn: backdrop)
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func watchOutsideClicks(_ enabled: Bool) {
        if !enabled, let outsideClick {
            NSEvent.removeMonitor(outsideClick)
            self.outsideClick = nil
        } else if enabled && outsideClick == nil {
            // Installed only while open. No polling or mouse-move tracking.
            let opened = ProcessInfo.processInfo.systemUptime
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self, !stays, event.timestamp > opened, !covers(NSEvent.mouseLocation) else { return }
                dismiss?()
            }
        }
    }
    /// The canvas is larger than what the user sees. Use the visible shape for hit tests.
    func covers(_ point: NSPoint) -> Bool { geometry?.global(mode).contains(point) == true }

    override func cancelOperation(_ sender: Any?) { dismiss?() }

    func hide() {
        pendingHover?.cancel()
        retiring = nil
        watchOutsideClicks(false)
        orderOut(nil)
        shade.orderOut(nil)
        root.clear()
        geometry = nil
        key = nil
        mode = .idle
        rest = .idle
        pinned = false
        intent = HoverIntent()
    }

    /// `key` describes everything the content shows. An unchanged key leaves the views, video and any
    /// half-typed reply alone, however often the agent reports progress.
    func present(
        _ layout: IslandLayout, mode next: IslandLayout.Mode, key newKey: String, build: (Pane) -> Void
    ) {
        retiring = nil
        let resting = next == .idle || next == .closed
        rest = resting ? next : .closed
        move(to: layout, resting && intent.inside ? .hover : next, key: newKey, build)
    }

    private func move(
        to layout: IslandLayout, _ next: IslandLayout.Mode, key newKey: String, _ build: (Pane) -> Void
    ) {
        let arriving = geometry != layout || !isVisible
        guard arriving || next != mode || newKey != key else { return }
        let wasOpen = mode == .open
        // A timer started for the old state must not act on the new one.
        if (next == .open) != wasOpen { pendingHover?.cancel() }
        let resized = content(next) != content(mode)
        let animate = !reduceMotion && (arriving || next != mode)
        if arriving {
            setFrame(layout.canvas, display: false)
            shade.setFrame(layout.canvas, display: false)
        }
        geometry = layout
        mode = next
        if arriving || resized || newKey != key {
            root.show(layout.body(content(next)), spring: animate && (arriving || resized), build)
        }
        key = newKey
        watchOutsideClicks(next == .open)
        if wasOpen && next != .open && isKeyWindow {
            // Hand the keyboard back to the app the user was typing in.
            orderOut(nil)
        }
        orderFrontRegardless()
        shade.order(.below, relativeTo: windowNumber)
        // On a new screen, grow out of that screen's top edge.
        root.reshape(layout, next, from: arriving ? .idle : nil, animated: animate)
    }
    /// Resting states share one set of views, revealed as the outline moves.
    private func content(_ mode: IslandLayout.Mode) -> IslandLayout.Mode {
        mode == .hover || mode == .idle ? .closed : mode
    }

    /// Fold back into the camera, then leave the screen. Any new content cancels it.
    func retire() {
        guard retiring == nil else { return }
        guard isVisible, let geometry, !reduceMotion else { return hide() }
        rest = .idle
        move(to: geometry, .idle, key: "retired") { _ in }
        let token = UUID()
        retiring = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if let self, retiring == token { hide() }
        }
    }

    /// Someone typing a reply has not finished with the panel.
    private var held: Bool { pinned || firstResponder is NSTextView }

    fileprivate func pointer(inside: Bool) {
        pendingHover?.cancel()
        let isOpen = mode == .open
        let delay = inside ? intent.enter(open: isOpen) : intent.leave(open: isOpen, pinned: held)
        guard retiring == nil else { return }
        if let geometry, mode == rest || mode == .hover {
            mode = inside ? .hover : rest
            root.reshape(geometry, mode, animated: !reduceMotion)
            if inside { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        // An empty tab only offers a button. Passing over the camera must not open a form.
        guard let delay, !(inside && rest == .idle) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, intent.inside == inside, retiring == nil else { return }
            if inside, mode != .open { open?() }
            if !inside, mode == .open, !held { dismiss?() }
        }
        pendingHover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    fileprivate func swipe(_ event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) * 1.5, event.momentumPhase.isEmpty
        else { return }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        // Follow the fingers whichever way the user has set scrolling.
        let delta = (event.isDirectionInvertedFromDevice ? 1 : -1) * event.scrollingDeltaY * scale
        let isOpen = mode == .open
        // An empty tab has nothing to pull down.
        guard isOpen || rest != .idle, retiring == nil else { return }
        guard intent.swipe(delta, open: isOpen, began: event.phase == .began) else { return }
        pendingHover?.cancel()
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        if isOpen { dismiss?() } else { open?() }
    }
}

/// Black shape, its shadow in the window behind, and content clipped to the same moving outline.
@MainActor private final class IslandView: Pane {
    weak var panel: IslandPanel?
    private let shape = CAShapeLayer()
    private let glow = CALayer()
    private let clip = Pane(.clear)
    private let mask = CAShapeLayer()
    private var content: Pane?
    private let target = HoverTarget(.clear)

    func prepare(shadowIn backdrop: Pane) {
        shape.fillColor = .black
        layer?.addSublayer(shape)
        glow.shadowColor = .black
        glow.shadowRadius = 9
        glow.shadowOffset = CGSize(width: 0, height: 3)
        glow.shadowOpacity = 0
        backdrop.layer?.addSublayer(glow)
        mask.fillColor = .black
        clip.layer?.mask = mask
        addSubview(target)
        addSubview(clip)
        target.owner = self
    }
    func clear() {
        content?.removeFromSuperview()
        content = nil
        target.inside = false
    }
    func hovering(_ inside: Bool) { panel?.pointer(inside: inside) }
    override func scrollWheel(with event: NSEvent) { panel?.swipe(event) }

    func show(_ rect: CGRect, spring: Bool, _ build: (Pane) -> Void) {
        clip.frame = bounds
        let old = content
        let pane = Pane(.clear)
        clip.put(pane, rect.minX, rect.minY, rect.width, rect.height)
        build(pane)
        content = pane
        old?.removeFromSuperview()
        guard spring else { return }
        // Grow out of the camera: scale from the top centre while fading in.
        let small: CGFloat = 0.86
        let grow = CASpringAnimation(keyPath: "transform")
        grow.fromValue = CATransform3DScale(
            CATransform3DMakeTranslation(rect.width * (1 - small) / 2, 0, 0), small, small, 1)
        grow.toValue = CATransform3DIdentity
        Self.tune(grow, response: 0.4, damping: 0.85)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.22
        pane.layer?.add(grow, forKey: "grow")
        pane.layer?.add(fade, forKey: "fade")
    }

    func reshape(
        _ layout: IslandLayout, _ mode: IslandLayout.Mode, from start: IslandLayout.Mode? = nil, animated: Bool
    ) {
        let path = layout.outline(mode)
        // Start from what is on screen, so reversing halfway never jumps.
        let from = start.map(layout.outline) ?? shape.presentation()?.path ?? shape.path
        let resting = mode == .closed || mode == .idle
        let depth: Float = resting ? 0 : mode == .open ? 0.6 : 0.4
        let fromDepth = start == nil ? glow.presentation()?.shadowOpacity ?? glow.shadowOpacity : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [shape, mask, glow] { layer.frame = CGRect(origin: .zero, size: layout.canvas.size) }
        shape.path = path
        mask.path = path
        glow.shadowPath = path
        glow.shadowOpacity = depth
        let moving: [(CALayer, String)] = [(shape, "path"), (mask, "path"), (glow, "shadowPath")]
        for (layer, name) in moving + [(glow, "shadowOpacity")] { layer.removeAnimation(forKey: name) }
        if animated, let from {
            for (layer, name) in moving {
                let spring = CASpringAnimation(keyPath: name)
                spring.fromValue = from
                spring.toValue = path
                // Bounce on the way out, settle on the way back.
                Self.tune(spring, response: resting ? 0.4 : 0.42, damping: resting ? 1 : 0.78)
                layer.add(spring, forKey: name)
            }
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = fromDepth
            fade.toValue = depth
            fade.duration = 0.2
            glow.add(fade, forKey: "shadowOpacity")
        }
        CATransaction.commit()
        let body = layout.body(mode)
        if target.frame != body { target.frame = body }
    }
    private static func tune(_ spring: CASpringAnimation, response: CGFloat, damping: CGFloat) {
        let rate = 2 * CGFloat.pi / response
        spring.stiffness = rate * rate
        spring.damping = 2 * damping * rate
        spring.duration = min(0.9, spring.settlingDuration)
    }
}

/// Tracks the visible body, not the larger clear canvas.
@MainActor private final class HoverTarget: Pane {
    weak var owner: IslandView?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
        // Resizing under a still pointer sends no event. Reconcile once with where it really is.
        guard let window, window.isVisible else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !bounds.contains(point) { update(false) }
    }
    var inside = false
    private func update(_ now: Bool) {
        guard inside != now else { return }
        inside = now
        owner?.hovering(now)
    }
    override func mouseEntered(with event: NSEvent) { update(true) }
    override func mouseExited(with event: NSEvent) { update(false) }
}
