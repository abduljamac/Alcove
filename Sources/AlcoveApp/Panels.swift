import AlcoveKit
import AppKit

extension App {
    private func panel(_ rect: NSRect, resizable: Bool) -> NSPanel {
        var style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        if resizable { style.insert(.resizable) }
        let p = NSPanel(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.isMovableByWindowBackground = resizable
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.level = resizable ? .floating : .statusBar
        return p
    }
    func toggleIsland() {
        guard current != nil else {
            open()
            return
        }
        expanded.toggle()
        renderIsland()
    }
    func renderIsland() {
        guard let s = current, let screen = NSScreen.screens.first, expanded || showPill else {
            island?.orderOut(nil)
            island = nil
            expanded = false
            return
        }
        var gap: CGFloat = 0
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
            screen.safeAreaInsets.top > 0
        {
            gap = max(0, right.minX - left.maxX)
        }
        let width: CGFloat = expanded ? min(738, screen.visibleFrame.width - 18) : 312 + gap
        let height: CGFloat = expanded ? 426 : 34
        let y = !expanded && gap > 0 ? screen.frame.maxY : screen.visibleFrame.maxY - 5
        let rect = NSRect(x: floor(screen.frame.midX - width / 2), y: y - height, width: width, height: height)
        if island == nil { island = panel(rect, resizable: false) }
        guard let island else { return }
        island.setFrame(rect, display: false)
        let p = Pane(.black, radius: expanded ? 24 : 16, border: .edge)
        island.contentView = p
        p.mark(16, expanded ? 16 : 8, 18)
        if !expanded {
            p.text(s.title, 38, 9, 106, 13, .warm, .semibold)
            p.chip(s.phase.badge, width - 151, 5, 118, s.phase.color)
            let count = spaces.active.count - 1
            if count > 0 { p.text("+\(count)", width - 28, 10, 27, 11, .stone) }
            p.button("", 0, 0, width, height, .clear, .warm) { [weak self] in self?.toggleIsland() }
                .setAccessibilityLabel("Inspect " + s.title)
        } else {
            p.text("Alcove", 40, 16, 125, 14, .warm, .semibold)
            p.text("This Mac   /   \(spaces.active.count) active", width - 225, 16, 175, 12, .stone, mono: true)
            p.button("×", width - 43, 10, 30, 28) { [weak self] in self?.toggleIsland() }
            let n = spaces.active.count
            let cell = floor((width - 40) / CGFloat(max(n, 1)))
            for (i, entry) in spaces.active.enumerated() {
                let title = String(entry.title.prefix(max(4, Int(cell / 8) - 2)))
                p.button(
                    title, 20 + CGFloat(i) * cell, 50, cell - 4, 29, entry === s ? .raised : .panel,
                    entry === s ? .mint : .stone
                ) { [weak self] in
                    self?.selected = entry
                    self?.renderIsland()
                }
            }
            let size = floor((width - 60) * 0.59)
            if s.preview.display != nil {
                p.put(MonitorView(s.preview, active: true), 20, 95, size, 225)
            } else {
                let blank = p.box(20, 95, size, 225)
                blank.text(s.phase.badge, 5, 99, size - 10, 16, s.phase.color, .medium, center: true)
            }
            let x = size + 40
            let span = width - x - 19
            p.text(s.title, x, 96, span, 20, .warm, .semibold)
            p.text(s.agent, x, 132, span, 12, .mint, .medium)
            p.text(s.setup.task.isEmpty ? s.displayTitle : s.setup.task, x, 163, span, 14, .warm, lines: 3)
            p.text(s.requestText, x, 238, span, 12, .stone, mono: true, lines: 4)
            p.chip(s.phase.badge, 20, 341, 134, s.phase.color)
            if s.pending != nil {
                p.button("Review request", width - 169, 335, 149, 37, .mint, .night) { [weak self] in
                    self?.review(s)
                }
            } else if s.display != nil {
                controls(p, s, y: 335)
                p.button("Open PiP", width - 137, 335, 117, 36, .warm, .night) { [weak self] in self?.showPiP(s) }
            }
            p.text("Closing a preview keeps this Space running.", 20, 391, width - 205, 12, .stone)
            p.button("Open in Alcove  ↗", width - 164, 382, 144, 30, .panel, .warm) { [weak self] in self?.open(s)
            }
        }
        island.orderFrontRegardless()
    }
    private func controls(_ p: Pane, _ s: Space, y: CGFloat) {
        if s.phase == .working, s.setup.target != nil {
            p.button("Take control", p.w - 366, y, 119, 36) { [weak self] in self?.spaces.takeControl(s) }
        }
        if s.phase == .working || s.phase == .paused {
            p.button(s.phase == .paused ? "Resume" : "Pause", p.w - 238, y, 92, 36) { [weak self] in
                self?.togglePause(s)
            }
        }
    }
    func showPiP(_ s: Space) {
        guard s.display != nil, let screen = NSScreen.screens.first else {
            open(s)
            return
        }
        selected = s
        pipSpace = s
        if pip == nil {
            let frame = screen.visibleFrame
            let made = panel(
                NSRect(x: frame.maxX - 414, y: frame.minY + 29, width: 384, height: 280), resizable: true)
            made.minSize = NSSize(width: 320, height: 244)
            made.maxSize = NSSize(width: 1100, height: 820)
            made.delegate = self
            made.setFrameAutosaveName("AlcovePiP")
            pip = made
        }
        expanded = false
        renderIsland()
        renderPiP()
        pip?.orderFrontRegardless()
    }
    func hidePiP() {
        pip?.orderOut(nil)
        pip?.contentView = nil
        pip?.delegate = nil
        pip = nil
        pipSpace = nil
    }
    func renderPiP() {
        guard let pip, let s = pipSpace else { return }
        guard s.display != nil else {
            hidePiP()
            return
        }
        let p = Pane(.black, radius: 15, border: .edge)
        p.layer?.masksToBounds = true
        pip.contentView = p
        let height = p.h - 63
        p.put(MonitorView(s.preview, active: true), 1, 1, p.w - 2, height)
        p.chip(s.phase.badge, 12, 12, 122, s.phase.color)
        p.button("↗", p.w - 109, 10, 29, 29, .panel, .warm) { [weak self] in self?.open(s) }.toolTip =
            "Open in Alcove"
        if s.phase == .working || s.phase == .paused {
            p.button(s.phase == .paused ? "▶" : "Ⅱ", p.w - 74, 10, 29, 29, .panel, .warm) { [weak self] in
                self?.togglePause(s)
            }
        }
        p.button("×", p.w - 39, 10, 29, 29, .panel, .warm) { [weak self] in self?.hidePiP() }.toolTip =
            "Close preview"
        if s.pending != nil || s.preview.problem != nil {
            let mask = p.box(10, 48, p.w - 20, height - 58, .night.withAlphaComponent(0.90), 12, nil)
            mask.text(s.requestText, 14, 13, mask.w - 28, 13, .warm, .medium, center: true, lines: 3)
            if s.pending != nil {
                mask.button("Review", mask.w / 2 - 55, mask.h - 45, 110, 33, .mint, .night) { [weak self] in
                    self?.review(s)
                }
            } else {
                mask.button("Preview settings", mask.w / 2 - 75, mask.h - 45, 150, 33, .mint, .night) {
                    [weak self] in self?.open(s)
                }
            }
        } else if s.phase == .working && s.setup.target != nil {
            p.button("Take control", p.w - 123, height + 13, 110, 34) { [weak self] in self?.spaces.takeControl(s)
            }
        }
        p.text(s.title, 14, height + 11, p.w - 151, 15, .warm, .semibold)
        p.text(s.outcome, 14, height + 35, p.w - 151, 11, .stone)
    }
}
