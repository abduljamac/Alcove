import AlcoveKit
import AppKit

extension App {
    private func pipPanel(_ rect: NSRect) -> NSPanel {
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .resizable]
        let p = NSPanel(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.level = .floating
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
    func dismissIsland() {
        guard expanded else { return }
        expanded = false
        renderIsland()
    }

    func renderIsland() {
        let screens = NSScreen.screens
        let host =
            screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil } ?? screens.first
        let active = spaces.active
        guard let s = current, let host, expanded || showTab,
            let layout = IslandLayout(screen: host, multiple: active.count > 1)
        else {
            island?.hide()
            island = nil
            expanded = false
            return
        }
        if island == nil {
            island = IslandPanel()
            island?.dismiss = { [weak self] in self?.dismissIsland() }
        }
        let key = "\(s.id):\(s.phase.rawValue):\(active.count):\(s.title)"
        island?.present(layout, expanded: expanded, key: key) { p in
            if expanded { inspector(p, s, active) } else { spaceTab(p, s, active.count) }
        }
    }

    private func spaceTab(_ p: Pane, _ s: Space, _ count: Int) {
        let y = (p.h - 16) / 2
        let state: String
        switch s.phase {
        case .review: state = "Review"
        case .waiting: state = "Reply"
        case .unavailable: state = "Offline"
        default: state = s.phase.rawValue
        }
        let mark = String(s.phase.badge.prefix(1))
        let caption = p.w >= 165 ? mark + " " + state : mark
        let amount: CGFloat = count > 1 ? 23 : 0
        let status = p.text(caption, 0, y, 80, 11, s.phase.color, .medium)
        let span = ceil(status.intrinsicContentSize.width) + 5
        status.frame = NSRect(x: p.w - 11 - span, y: y, width: span, height: 16)
        if count > 1 { p.text("+\(count - 1)", status.frame.minX - amount, y, amount, 11, .stone) }
        p.text(s.title, 11, y, status.frame.minX - 16 - amount, 11.5, .warm, .semibold)
        let tab = p.button("", 0, 0, p.w, p.h, .clear, .warm) { [weak self] in
            guard let self, !expanded else { return }
            expanded = true
            renderIsland()
        }
        let description =
            "\(s.title), \(s.phase.rawValue), \(count) active \(count == 1 ? "Space" : "Spaces")"
        tab.setAccessibilityLabel("Inspect " + description)
        tab.toolTip = description + "  ·  ⌥Space"
    }

    private func inspector(_ p: Pane, _ s: Space, _ active: [Space]) {
        let w = p.w
        p.mark(20, 23, 18)
        p.text(s.title, 41, 22, w - 238, 15, .warm, .semibold)
        p.chip(s.phase.badge, w - 186, 20, 126, s.phase.color)
        let collapse = p.button("", w - 47, 17, 30, 30, .panel) { [weak self] in self?.dismissIsland() }
        collapse.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: nil)
        collapse.imagePosition = .imageOnly
        collapse.contentTintColor = .warm
        collapse.setAccessibilityLabel("Collapse preview")
        collapse.toolTip = "Collapse preview"
        var y: CGFloat = 58
        if active.count > 1 {
            let step = floor((w - 32) / CGFloat(active.count))
            for (i, entry) in active.enumerated() {
                let tab = p.button(
                    entry.title, 18 + CGFloat(i) * step, y, step - 4, 28,
                    entry === s ? .raised : .panel, entry === s ? .mint : .stone
                ) { [weak self] in
                    self?.selected = entry
                    self?.renderIsland()
                }
                tab.cell?.lineBreakMode = .byTruncatingTail
                tab.toolTip = entry.title
                tab.setAccessibilityLabel(entry.title + ", " + entry.phase.rawValue)
            }
            y += 38
        }
        let width = floor(w * 0.56)
        let height = floor(width * 9 / 16)
        if s.preview.display != nil && s.preview.problem == nil {
            p.put(MonitorView(s.preview, active: true), 18, y, width, height)
        } else {
            let empty = p.box(18, y, width, height)
            empty.mark((width - 25) / 2, height / 2 - 17, 34)
        }
        let x = width + 36
        let span = w - x - 18
        p.text(s.agent, x, y + 3, span, 13, .warm, .semibold)
        let source = s.setup.target?.name ?? s.setup.mode.title + "  ·  \(s.setup.scale)×"
        p.text(source, x, y + 25, span, 11, .stone, .regular, mono: true)
        let main =
            s.pending != nil || s.setup.task.isEmpty || s.preview.problem != nil
            ? s.requestText : s.setup.task
        p.text(main, x, y + 55, span, 13, s.pending == nil ? .warm : .amber, lines: 4)
        if s.preview.problem != nil && s.pending == nil {
            p.button("Preview settings", x, y + height - 33, span, 33, .warm, .night) { [weak self] in
                self?.open(s)
            }
        } else if s.pending != nil {
            p.button("Review request", x, y + height - 33, span, 33, .mint, .night) { [weak self] in
                self?.dismissIsland()
                self?.review(s)
            }
        } else if s.display != nil {
            let take = s.phase == .working && s.setup.target != nil
            if take {
                p.button("Take control", x, y + height - 33, span - 82, 33, .panel, .warm) { [weak self] in
                    self?.spaces.takeControl(s)
                }
            }
            if s.phase == .paused || s.phase == .working {
                let width = take ? 76 : span
                p.button(
                    s.phase == .paused ? "Resume" : "Pause", x + span - width, y + height - 33, width, 33
                ) {
                    [weak self] in self?.togglePause(s)
                }
            }
        }
        p.button("Open in Alcove  ↗", 18, p.h - 38, 129, 28, .clear, .stone) { [weak self] in self?.open(s) }
        if s.display != nil && s.preview.problem == nil {
            p.button("Open PiP", w - 114, p.h - 39, 96, 29, .warm, .night) { [weak self] in self?.showPiP(s) }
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
            let made = pipPanel(
                NSRect(x: frame.maxX - 414, y: frame.minY + 29, width: 384, height: 280))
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
            p.button("Take control", p.w - 123, height + 13, 110, 34) { [weak self] in
                self?.spaces.takeControl(s)
            }
        }
        p.text(s.title, 14, height + 11, p.w - 151, 15, .warm, .semibold)
        p.text(s.outcome, 14, height + 35, p.w - 151, 11, .stone)
    }
}
