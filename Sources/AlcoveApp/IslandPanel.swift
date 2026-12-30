import AppKit

/// Analytical damped harmonic oscillator. Stepping by any dt gives the exact solution and keeps velocity
/// continuous across mid-flight target changes.
struct Spring {
    struct Profile: Equatable {
        let response: Double
        let damping: Double
        static let open = Profile(response: 0.38, damping: 0.86)
        static let close = Profile(response: 0.30, damping: 0.96)
        static let hover = Profile(response: 0.24, damping: 0.86)
        static let peek = Profile(response: 0.34, damping: 0.86)
        static let unpeek = Profile(response: 0.28, damping: 0.94)
        static let shadow = Profile(response: 0.26, damping: 1.0)
    }

    var value: Double
    var target: Double
    var velocity: Double = 0
    var epsilon: Double
    var velocityEpsilon: Double

    init(_ value: Double, epsilon: Double = 0.12, velocityEpsilon: Double = 0.8) {
        self.value = value
        self.target = value
        self.epsilon = epsilon
        self.velocityEpsilon = velocityEpsilon
    }

    var settled: Bool {
        abs(value - target) <= epsilon && abs(velocity) <= velocityEpsilon
    }

    mutating func snap(to value: Double) {
        self.value = value
        self.target = value
        self.velocity = 0
    }

    @discardableResult
    mutating func step(dt: Double, profile: Profile) -> Bool {
        if settled {
            value = target
            velocity = 0
            return true
        }
        guard dt > 0 else { return false }
        let omega = 2 * Double.pi / max(0.05, profile.response)
        let zeta = max(0.01, profile.damping)
        let d = value - target
        let v = velocity
        let nextD: Double
        let nextV: Double
        if abs(zeta - 1) < 1e-4 {
            let e = exp(-omega * dt)
            let c1 = d
            let c2 = v + omega * d
            nextD = e * (c1 + c2 * dt)
            nextV = e * (c2 - omega * (c1 + c2 * dt))
        } else if zeta < 1 {
            let wd = omega * sqrt(1 - zeta * zeta)
            let e = exp(-zeta * omega * dt)
            let c1 = d
            let c2 = (v + zeta * omega * d) / wd
            let cosT = cos(wd * dt)
            let sinT = sin(wd * dt)
            nextD = e * (c1 * cosT + c2 * sinT)
            nextV = e * ((c2 * wd - c1 * zeta * omega) * cosT - (c1 * wd + c2 * zeta * omega) * sinT)
        } else {
            let gamma = omega * sqrt(zeta * zeta - 1)
            let r1 = -zeta * omega + gamma
            let r2 = -zeta * omega - gamma
            let c1 = (v - r2 * d) / (r1 - r2)
            let c2 = d - c1
            let e1 = exp(r1 * dt)
            let e2 = exp(r2 * dt)
            nextD = c1 * e1 + c2 * e2
            nextV = c1 * r1 * e1 + c2 * r2 * e2
        }
        value = target + nextD
        velocity = nextV
        if settled {
            value = target
            velocity = 0
            return true
        }
        return false
    }
}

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
    private var pendingOutsideClick: DispatchWorkItem?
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
        backdrop.layer?.masksToBounds = true
        shade.contentView = backdrop
        becomesKeyOnlyIfNeeded = true
        setAccessibilityLabel("alcove")
        contentView = root
        root.panel = self
        root.prepare(shadowIn: backdrop)
    }

    private func yieldKey() {
        makeFirstResponder(nil)
        NSApp.deactivate()
        if isKeyWindow { resignKey() }
    }

    private func watchOutsideClicks(_ enabled: Bool) {
        pendingOutsideClick?.cancel()
        pendingOutsideClick = nil
        if !enabled {
            if let outsideClick {
                NSEvent.removeMonitor(outsideClick)
                self.outsideClick = nil
            }
            return
        }
        guard outsideClick == nil else { return }
        // Installed only while open, deferred off frame 0 so opening and rapid mashing never block on monitor setup.
        let opened = ProcessInfo.processInfo.systemUptime
        let work = DispatchWorkItem { [weak self] in
            guard let self, mode == .open, outsideClick == nil else { return }
            self.pendingOutsideClick = nil
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self, !stays, event.timestamp > opened, !covers(NSEvent.mouseLocation) else { return }
                dismiss?()
            }
        }
        pendingOutsideClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }
    /// The canvas is larger than what the user sees. Use the visible shape for hit tests.
    func covers(_ point: NSPoint) -> Bool { geometry?.global(mode).contains(point) == true }

    override func cancelOperation(_ sender: Any?) { dismiss?() }

    func hide() {
        pendingHover?.cancel()
        retiring = nil
        root.onSettled = nil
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
        root.onSettled = nil
        let resting = next == .idle || next == .closed
        rest = resting ? next : .closed
        // When folding from a larger state, verify the pointer is actually over the resting notch so we
        // do not detour through .hover and snap when the tracking area shrinks.
        if resting && intent.inside && !layout.global(.hover).contains(NSEvent.mouseLocation) {
            _ = intent.leave(open: mode == .open, pinned: true)
            root.resetHover()
        }
        move(to: layout, resting && intent.inside ? .hover : next, key: newKey, build)
    }

    private func move(
        to layout: IslandLayout, _ next: IslandLayout.Mode, key newKey: String, _ build: (Pane) -> Void
    ) {
        let arriving = geometry != layout || !isVisible
        guard arriving || next != mode || newKey != key else { return }
        let previousMode = mode
        let wasOpen = previousMode == .open
        // A timer started for the old state must not act on the new one.
        if (next == .open) != wasOpen { pendingHover?.cancel() }
        let resized = content(next) != content(previousMode)
        let modeChanged = arriving || next != previousMode
        let animate = !Motion.reduced && modeChanged
        if arriving {
            root.stop()
            setFrame(layout.canvas, display: false)
            shade.setFrame(layout.canvas, display: false)
            root.prepareArrival(layout, start: animate ? .idle : next)
        }
        geometry = layout
        mode = next
        if arriving || resized || newKey != key {
            let transition =
                animate && (arriving || resized)
                ? IslandView.Transition(from: arriving ? .idle : previousMode, to: next) : nil
            root.show(layout.body(content(next)), transition: transition, build)
        }
        key = newKey
        watchOutsideClicks(next == .open)
        if wasOpen && next != .open && isKeyWindow {
            // Hand the keyboard back to the app the user was typing in without unmapping this window.
            yieldKey()
        }
        if arriving || !isVisible {
            orderFrontRegardless()
            shade.order(.below, relativeTo: windowNumber)
        } else if !shade.isVisible {
            shade.order(.below, relativeTo: windowNumber)
        }
        // Only reshape when the layout or mode changes so in-place content updates never kill an active spring.
        if modeChanged {
            root.reshape(layout, next, from: arriving ? .idle : previousMode, animated: animate)
        }
    }
    /// Resting states share one set of views, revealed as the outline moves.
    private func content(_ mode: IslandLayout.Mode) -> IslandLayout.Mode {
        mode == .hover || mode == .idle ? .closed : mode
    }

    /// Fold back into the camera, then leave the screen. Any new content cancels it.
    func retire() {
        guard retiring == nil else { return }
        guard isVisible, let geometry, !Motion.reduced else { return hide() }
        rest = .idle
        move(to: geometry, .idle, key: "retired") { _ in }
        let token = UUID()
        retiring = token
        if !root.isAnimating {
            hide()
            return
        }
        root.onSettled = { [weak self] in
            if let self, self.retiring == token { self.hide() }
        }
        // Safety fallback in case the display link never ticks (e.g. disconnected screen or headless run).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            if let self, self.retiring == token { self.hide() }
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
            let previous = mode
            mode = inside ? .hover : rest
            if mode != previous {
                root.reshape(geometry, mode, from: previous, animated: !Motion.reduced)
            }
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

/// GPU-clipped content container. Keeps its frame fixed at the canvas bounds while a plain CALayer mask
/// tracks the animated silhouette, avoiding per-frame AppKit layout/visibleRect invalidation and jitter.
@MainActor private final class ClipPane: Pane {
    var allowTargetHit = false
    var clipRect = CGRect.zero
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard allowTargetHit || clipRect.contains(local) else { return nil }
        for subview in subviews.reversed() where !subview.isHidden {
            if let hit = subview.hitTest(local) { return hit }
        }
        return nil
    }
}

/// Non-interactive host for the dissolving outgoing pane so exits run purely on the GPU without cacheDisplay.
@MainActor private final class ExitStage: Pane {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// Breaks the CADisplayLink retain cycle with IslandView.
@MainActor private final class DisplayLinkProxy: NSObject {
    weak var owner: IslandView?
    init(_ owner: IslandView) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.step(link)
    }
}

/// Black shape, its shadow in the window behind, and GPU-clipped content driven in 120Hz lockstep.
@MainActor private final class IslandView: Pane {
    struct Transition {
        let from: IslandLayout.Mode
        let to: IslandLayout.Mode
    }
    private struct Fade {
        var elapsed: Double = 0
        let delay: Double
        let duration: Double
        let from: Float
        let to: Float
    }
    private struct ExitView {
        let view: Pane
        let size: CGSize
        let fromMode: IslandLayout.Mode
        var elapsed: Double = 0
        let duration: Double
        let fromOpacity: Float
        let fromScale: CGFloat
        let toScale: CGFloat
        let fromOffsetY: CGFloat
        let toOffsetY: CGFloat

        var eased: Double {
            let p = min(1, max(0, elapsed / max(0.001, duration)))
            return 1 - pow(1 - p, 3)
        }
        var currentOpacity: Float { fromOpacity * Float(1 - eased) }
        var currentScale: CGFloat { fromScale + (toScale - fromScale) * CGFloat(eased) }
        var currentOffsetY: CGFloat { fromOffsetY + (toOffsetY - fromOffsetY) * CGFloat(eased) }
    }

    weak var panel: IslandPanel?
    var onSettled: (() -> Void)?
    var isAnimating: Bool { displayLink != nil }

    private let shape = CAShapeLayer()
    private let glow = CALayer()
    private let clipMask = CALayer()
    private let clip = ClipPane(.clear)
    private let stage = Pane(.clear)
    private let exitStage = ExitStage(.clear)
    private var content: Pane?
    private var stageSize = CGSize.zero
    private let target = HoverTarget(.clear)

    private var layout: IslandLayout?
    private var shapeProfile = Spring.Profile.open
    private var widthSpring = Spring(0)
    private var heightSpring = Spring(0)
    private var flareSpring = Spring(0)
    private var cornerSpring = Spring(0)
    private var shadowSpring = Spring(0, epsilon: 0.002, velocityEpsilon: 0.01)

    private var contentProfile = Spring.Profile.open
    private var contentScale = Spring(1, epsilon: 0.001, velocityEpsilon: 0.008)
    private var contentOffsetY = Spring(0, epsilon: 0.08, velocityEpsilon: 0.5)
    private var contentFade: Fade?
    private var currentContentOpacity: Float = 1
    private var exit: ExitView?

    private var displayLink: CADisplayLink?
    private weak var displayLinkScreen: NSScreen?
    private var lastTimestamp: CFTimeInterval?
    private var justReshaped = false

    func prepare(shadowIn backdrop: Pane) {
        shape.fillColor = .black
        layer?.addSublayer(shape)
        glow.shadowColor = .black
        glow.shadowRadius = 11
        glow.shadowOffset = CGSize(width: 0, height: 4)
        glow.shadowOpacity = 0
        glow.isHidden = true
        backdrop.layer?.addSublayer(glow)
        clipMask.backgroundColor = NSColor.black.cgColor
        clipMask.cornerCurve = .circular
        clip.layer?.masksToBounds = true
        clip.layer?.mask = clipMask
        clip.addSubview(stage)
        clip.addSubview(exitStage)
        addSubview(target)
        addSubview(clip)
        target.owner = self
    }

    private func syncScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        shape.contentsScale = scale
        clipMask.contentsScale = scale
        glow.contentsScale = scale
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { syncScale() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncScale()
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkScreen = nil
        lastTimestamp = nil
        justReshaped = false
        clip.allowTargetHit = false
    }

    func clear() {
        stop()
        clearExit()
        contentFade = nil
        currentContentOpacity = 1
        contentScale.snap(to: 1)
        contentOffsetY.snap(to: 0)
        content?.removeFromSuperview()
        content = nil
        stageSize = .zero
        layout = nil
        clip.clipRect = .zero
        glow.shadowOpacity = 0
        glow.isHidden = true
        target.inside = false
    }

    func resetHover() { target.inside = false }
    func hovering(_ inside: Bool) { panel?.pointer(inside: inside) }
    override func scrollWheel(with event: NSEvent) { panel?.swipe(event) }

    /// Snaps the silhouette to its initial state before a newly mapped window appears on screen.
    func prepareArrival(_ layout: IslandLayout, start: IslandLayout.Mode) {
        self.layout = layout
        snapShape(layout.shape(start))
        apply()
    }

    private static func contentMode(_ mode: IslandLayout.Mode) -> IslandLayout.Mode {
        mode == .hover || mode == .idle ? .closed : mode
    }

    func show(_ rect: CGRect, transition: Transition?, _ build: (Pane) -> Void) {
        let old = content
        let oldSize = stageSize
        let canvasWidth = layout?.canvas.width ?? bounds.width

        // When reversing mid-flight back to the same content kind that is still dissolving out,
        // continue from its exact live opacity/scale/offset so rapid ⌥Space mashing never flashes or jumps.
        let reversing: (opacity: Float, scale: CGFloat, offsetY: CGFloat)? =
            if let transition, transition.to != .idle, let outgoing = exit,
                Self.contentMode(outgoing.fromMode) == Self.contentMode(transition.to)
            {
                (outgoing.currentOpacity, outgoing.currentScale, outgoing.currentOffsetY)
            } else {
                nil
            }

        // Always clear any prior outgoing view before mounting the new pane so shared subviews
        // (WindowPicker, MonitorView) are cleanly detached and no exit layer can linger across reversals.
        clearExit()

        var keptOldAsExit = false
        if let transition, transition.from != .idle, let old,
            currentContentOpacity > 0.01, oldSize.width > 1, oldSize.height > 1,
            let window, window.isVisible, window.alphaValue > 0.01
        {
            let closing = transition.from == .open && transition.to != .open
            let opening = transition.to == .open
            let duration: Double = closing ? 0.12 : opening ? 0.08 : 0.09
            let toScale: CGFloat = closing ? 0.94 : opening ? 1.0 : 0.98
            let toOffsetY: CGFloat = closing ? -6 : 0
            exitStage.frame = CGRect(
                x: (canvasWidth - oldSize.width) / 2, y: 0, width: oldSize.width, height: oldSize.height)
            old.frame = CGRect(origin: .zero, size: oldSize)
            exitStage.addSubview(old)
            clip.addSubview(exitStage, positioned: closing ? .above : .below, relativeTo: stage)
            exit = ExitView(
                view: old, size: oldSize, fromMode: transition.from, duration: duration,
                fromOpacity: currentContentOpacity, fromScale: CGFloat(contentScale.value), toScale: toScale,
                fromOffsetY: CGFloat(contentOffsetY.value), toOffsetY: toOffsetY)
            keptOldAsExit = true
        }

        let pane = Pane(.clear)
        stageSize = rect.size
        stage.frame = CGRect(
            x: (canvasWidth - rect.width) / 2, y: 0, width: rect.width, height: rect.height)
        pane.frame = CGRect(origin: .zero, size: rect.size)
        stage.addSubview(pane)
        build(pane)
        content = pane
        if !keptOldAsExit { old?.removeFromSuperview() }

        if let transition {
            if let reversing {
                contentProfile = transition.to == .open ? .open : transition.to == .peek || transition.to == .tall ? .peek : .close
                contentScale.value = Double(reversing.scale)
                contentScale.target = 1.0
                contentOffsetY.value = Double(reversing.offsetY)
                contentOffsetY.target = 0
                let remaining = max(0.04, 0.14 * Double(1 - reversing.opacity))
                contentFade = Fade(delay: 0, duration: remaining, from: reversing.opacity, to: 1)
                currentContentOpacity = reversing.opacity
            } else {
                switch transition.to {
                case .open:
                    contentProfile = .open
                    contentScale.snap(to: 0.94)
                    contentScale.target = 1.0
                    contentOffsetY.snap(to: -6)
                    contentOffsetY.target = 0
                    contentFade = Fade(delay: 0.015, duration: 0.16, from: 0, to: 1)
                    currentContentOpacity = 0
                case .peek, .tall:
                    contentProfile = .peek
                    contentScale.snap(to: 0.97)
                    contentScale.target = 1.0
                    contentOffsetY.snap(to: -4)
                    contentOffsetY.target = 0
                    contentFade = Fade(delay: 0.01, duration: 0.14, from: 0, to: 1)
                    currentContentOpacity = 0
                case .idle:
                    contentScale.snap(to: 1)
                    contentOffsetY.snap(to: 0)
                    contentFade = nil
                    currentContentOpacity = 0
                case .closed, .hover:
                    contentProfile = .close
                    contentScale.snap(to: 0.96)
                    contentScale.target = 1.0
                    contentOffsetY.snap(to: 0)
                    contentOffsetY.target = 0
                    contentFade = Fade(delay: 0.04, duration: 0.14, from: 0, to: 1)
                    currentContentOpacity = 0
                }
            }
        } else if !isAnimating {
            contentScale.snap(to: 1)
            contentOffsetY.snap(to: 0)
            contentFade = nil
            currentContentOpacity = 1
        }
        applyContent()
    }

    func reshape(
        _ layout: IslandLayout, _ mode: IslandLayout.Mode, from start: IslandLayout.Mode, animated: Bool
    ) {
        self.layout = layout
        let goal = layout.shape(mode)
        let body = layout.body(mode)
        if target.frame != body { target.frame = body }

        guard animated else {
            stop()
            clearExit()
            snapShape(goal)
            contentScale.snap(to: 1)
            contentOffsetY.snap(to: 0)
            contentFade = nil
            currentContentOpacity = mode == .idle ? 0 : 1
            apply()
            let done = onSettled
            onSettled = nil
            done?()
            return
        }

        if mode == .idle, start != .idle, currentContentOpacity > 0, contentFade == nil {
            contentFade = Fade(delay: 0, duration: 0.10, from: currentContentOpacity, to: 0)
        } else if mode != .idle, start == .idle, currentContentOpacity < 1, contentFade == nil {
            contentFade = Fade(delay: 0.015, duration: 0.14, from: currentContentOpacity, to: 1)
        }

        shapeProfile = Self.profile(from: start, to: mode)
        widthSpring.target = goal.width
        heightSpring.target = goal.height
        flareSpring.target = goal.flare
        cornerSpring.target = goal.corner
        shadowSpring.target = goal.shadow
        clip.allowTargetHit = mode != .idle
        apply()
        if allSettled {
            stop()
            let done = onSettled
            onSettled = nil
            done?()
        } else {
            justReshaped = true
            startDisplayLink()
        }
    }

    private static func profile(from: IslandLayout.Mode, to: IslandLayout.Mode) -> Spring.Profile {
        if to == .open { return .open }
        if from == .open { return .close }
        if to == .peek || to == .tall { return .peek }
        if from == .peek || from == .tall { return .unpeek }
        return .hover
    }

    private var allSettled: Bool {
        widthSpring.settled && heightSpring.settled && flareSpring.settled && cornerSpring.settled
            && shadowSpring.settled && contentScale.settled && contentOffsetY.settled
            && contentFade == nil && exit == nil
    }

    private func snapShape(_ s: IslandLayout.Shape) {
        widthSpring.snap(to: s.width)
        heightSpring.snap(to: s.height)
        flareSpring.snap(to: s.flare)
        cornerSpring.snap(to: s.corner)
        shadowSpring.snap(to: s.shadow)
    }

    private func startDisplayLink() {
        let screen =
            window?.screen
            ?? layout.flatMap { current in NSScreen.screens.first { $0.frame.intersects(current.canvas) } }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if displayLink != nil, displayLinkScreen === screen { return }
        displayLink?.invalidate()
        let proxy = DisplayLinkProxy(self)
        let link =
            screen?.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
            ?? displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = Motion.highFrameRate
        link.add(to: .main, forMode: .common)
        displayLink = link
        displayLinkScreen = screen
        lastTimestamp = nil
    }

    fileprivate func step(_ link: CADisplayLink) {
        let maxHz = Double(max(60, displayLinkScreen?.maximumFramesPerSecond ?? 120))
        let frameStep = 1.0 / maxHz
        let rawDt: Double
        let firstStep = lastTimestamp == nil || justReshaped
        if let last = lastTimestamp {
            rawDt = link.targetTimestamp - last
        } else {
            let nominal = link.targetTimestamp - link.timestamp
            rawDt = nominal > 0 ? nominal : frameStep
        }
        lastTimestamp = link.targetTimestamp
        justReshaped = false
        // Cap the first tick of a new or reversed transition to a single native frame step so waking
        // ProMotion or handling a rapid reversal never leaps several frames ahead at once.
        let maxDt = firstStep ? frameStep : (1.0 / 60.0)
        let dt = min(max(rawDt, 1.0 / 240.0), maxDt)

        widthSpring.step(dt: dt, profile: shapeProfile)
        heightSpring.step(dt: dt, profile: shapeProfile)
        flareSpring.step(dt: dt, profile: shapeProfile)
        cornerSpring.step(dt: dt, profile: shapeProfile)
        shadowSpring.step(dt: dt, profile: .shadow)
        contentScale.step(dt: dt, profile: contentProfile)
        contentOffsetY.step(dt: dt, profile: contentProfile)

        if var fade = contentFade {
            fade.elapsed += dt
            if fade.elapsed <= fade.delay {
                currentContentOpacity = fade.from
                contentFade = fade
            } else {
                let p = min(1, (fade.elapsed - fade.delay) / max(0.001, fade.duration))
                let eased = 1 - pow(1 - p, 3)
                currentContentOpacity = fade.from + (fade.to - fade.from) * Float(eased)
                contentFade = p >= 1 ? nil : fade
            }
        }

        if var outgoing = exit {
            outgoing.elapsed += dt
            if outgoing.elapsed >= outgoing.duration {
                outgoing.view.removeFromSuperview()
                exit = nil
            } else {
                exit = outgoing
            }
        }

        apply()

        if allSettled {
            stop()
            let done = onSettled
            onSettled = nil
            done?()
        }
    }

    private func apply() {
        guard let layout else { return }
        let current = IslandLayout.Shape(
            width: CGFloat(widthSpring.value), height: CGFloat(heightSpring.value),
            flare: CGFloat(flareSpring.value), corner: CGFloat(cornerSpring.value),
            shadow: CGFloat(shadowSpring.value))
        let body = layout.bodyRect(width: current.width, height: current.height)
        let corner = max(0, min(current.corner, body.height, body.width / 2))
        let canvasBounds = CGRect(origin: .zero, size: layout.canvas.size)
        let stageFrame = CGRect(
            x: (canvasBounds.width - stageSize.width) / 2, y: 0, width: stageSize.width, height: stageSize.height)
        let maskRect = CGRect(x: body.minX, y: -corner, width: body.width, height: body.height + corner)

        if clip.frame != canvasBounds { clip.frame = canvasBounds }
        if stage.frame != stageFrame { stage.frame = stageFrame }
        clip.clipRect = body

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shape.frame != canvasBounds { shape.frame = canvasBounds }
        shape.path = layout.outline(current)

        clipMask.frame = maskRect
        clipMask.cornerRadius = corner

        applyContentLayers(canvasWidth: canvasBounds.width)

        if glow.frame != canvasBounds { glow.frame = canvasBounds }
        let shadowAlpha = Float(min(1, max(0, current.shadow)))
        if shadowAlpha > 0.002 && body.width > 0.5 && body.height > 0.5 {
            glow.isHidden = false
            glow.shadowOpacity = shadowAlpha
            let radius = min(corner, maskRect.width / 2, maskRect.height / 2)
            glow.shadowPath = CGPath(roundedRect: maskRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        } else {
            glow.shadowOpacity = 0
            glow.isHidden = true
        }
        CATransaction.commit()
    }

    private func applyContent() {
        let canvasWidth = layout?.canvas.width ?? bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyContentLayers(canvasWidth: canvasWidth)
        CATransaction.commit()
    }

    private func applyContentLayers(canvasWidth: CGFloat) {
        if let layer = content?.layer {
            layer.opacity = currentContentOpacity
            layer.transform = Self.topCenterTransform(
                width: stageSize.width, scale: CGFloat(contentScale.value),
                offsetY: CGFloat(contentOffsetY.value))
        }
        if let outgoing = exit {
            let exitFrame = CGRect(
                x: (canvasWidth - outgoing.size.width) / 2, y: 0,
                width: outgoing.size.width, height: outgoing.size.height)
            if exitStage.frame != exitFrame { exitStage.frame = exitFrame }
            if let layer = outgoing.view.layer {
                layer.transform = Self.topCenterTransform(
                    width: outgoing.size.width, scale: outgoing.currentScale, offsetY: outgoing.currentOffsetY)
                layer.opacity = outgoing.currentOpacity
            }
        }
    }

    private static func topCenterTransform(width: CGFloat, scale: CGFloat, offsetY: CGFloat = 0) -> CATransform3D {
        guard abs(scale - 1) > 0.0005 || abs(offsetY) > 0.05 else { return CATransform3DIdentity }
        let translate = CATransform3DMakeTranslation(width * (1 - scale) / 2, offsetY, 0)
        return CATransform3DScale(translate, scale, scale, 1)
    }

    private func clearExit() {
        exit?.view.removeFromSuperview()
        exit = nil
    }
}

/// Tracks the visible body, not the larger clear canvas.
@MainActor private final class HoverTarget: Pane {
    weak var owner: IslandView?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        let pointerInside: Bool
        if let window, window.isVisible {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            pointerInside = bounds.contains(point)
            if pointerInside { options.insert(.assumeInside) }
        } else {
            pointerInside = false
        }
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
        // Resizing under a still pointer sends no event. Reconcile once with where it really is.
        if let window, window.isVisible, !pointerInside { update(false) }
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
