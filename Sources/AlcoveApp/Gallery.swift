import AlcoveKit
import AppKit

extension App {
    var visibleSpaces: [Space] {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return spaces.all.filter { s in
            (filter == nil || s.phase == filter)
                && (query.isEmpty
                    || [s.title, s.agent, s.setup.target?.name ?? "", s.setup.task].contains {
                        $0.localizedCaseInsensitiveContains(query)
                    })
        }
    }
    func gallery(_ p: Pane, _ scrollY: CGFloat) {
        let width = p.w
        p.mark(102, 21, 23)
        p.text("alcove", 127, 23, 72, 17, .warm, .semibold)
        let searchWidth = min(340, max(158, width - 870))
        p.put(search, 208, 16, searchWidth, 34)
        let filters: [Phase?] =
            width >= 1050 ? [nil, .working, .review, .waiting, .paused] : [nil, .working, .review]
        var x = 222 + searchWidth
        for phase in filters {
            let count = phase == nil ? spaces.all.count : spaces.all.filter { $0.phase == phase }.count
            let label = (phase == .waiting ? "Waiting" : phase?.rawValue ?? "All") + "  \(count)"
            let size = ceil((label as NSString).size(withAttributes: [.font: font(12.5, .medium)]).width) + 21
            p.button(label, x, 18, size, 30, phase == filter ? .raised : .panel, phase == filter ? .warm : .stone)
            { [weak self] in
                self?.filter = phase
                self?.grid = nil
                self?.renderWindow()
            }
            x += size + 3
        }
        p.button("＋  New Space", width - 148, 15, 124, 36, .warm, .night) { [weak self] in self?.newSpace() }
        p.box(0, 65, width, 1, .edge, 0, nil)
        var y: CGFloat = 76
        if let s = spaces.active.first(where: { $0.pending != nil }) {
            let strip = p.box(
                24, y, width - 48, 46, .amber.withAlphaComponent(0.08), 10, .amber.withAlphaComponent(0.22))
            strip.text("▲  \(s.title)   ·   \(s.requestText)", 13, 14, strip.w - 202, 13, .warm, .medium)
            strip.button("Deny", strip.w - 173, 7, 70, 32, .clear, .stone) { [weak self] in
                self?.spaces.decide(s, allow: false)
            }
            strip.button("Review", strip.w - 99, 7, 92, 32, .mint, .night) { [weak self] in self?.review(s) }
            y += 56
        } else if let issue = spaces.connectionIssue {
            p.text("Agent tools unavailable   ·   " + issue, 24, y + 6, width - 48, 13, .coral)
            y += 32
        }
        p.text("This Mac", 24, y + 7, 80, 14, .warm, .semibold)
        p.text("\(spaces.active.count) active   /   Your apps & logins", 105, y + 9, 258, 12, .stone, mono: true)
        p.chip("Experimental on macOS", 354, y + 4, 152, .amber)
        p.chip("Window controls only", width - 170, y + 4, 146, .mint)
        y += 50
        let list = visibleSpaces
        let area = p.h - y - 45
        if list.isEmpty {
            let empty = spaces.all.isEmpty
            let top = y + max(0, (area - (empty ? 340 : 262)) / 2)
            p.mark((width - 43) / 2, top, 58)
            p.text(
                empty ? "Room for your first task." : "No matching Spaces", 24, top + 82, width - 48, 28, .warm,
                .semibold, center: true)
            p.text(
                empty
                    ? "Give your agent a window on a virtual screen while you keep working."
                    : "Try a different search or clear the filters.",
                24, top + 130, width - 48, 15, .stone, center: true)
            p.button(
                empty ? "＋  New Space" : "Clear filters", (width - 148) / 2, top + 180, 148, 40, .warm, .night
            ) { [weak self] in
                if empty {
                    self?.newSpace()
                } else {
                    self?.search.stringValue = ""
                    self?.filter = nil
                    self?.renderWindow()
                }
            }
            if empty {
                p.text(
                    "Or ask your agent to use alcove. You can close this window: alcove stays in the "
                        + (NSScreen.screens.contains { $0.safeAreaInsets.top > 0 } ? "notch." : "menu bar."),
                    24, top + 236, width - 48, 12, .stone, center: true)
                let needs = [("Accessibility", "to use your windows"), ("Screen Recording", "to show live previews")]
                for (i, (name, why)) in needs.enumerated() {
                    let y = top + 270 + CGFloat(i) * 34
                    let allowed = permitted[i]
                    p.text(allowed ? "✓" : "○", width / 2 - 200, y + 5, 20, 13, allowed ? .mint : .amber, .semibold)
                    p.text(name + " " + why, width / 2 - 178, y + 5, 270, 13, allowed ? .stone : .warm)
                    if !allowed {
                        p.button("Allow", width / 2 + 120, y, 80, 28, .raised, .amber) { privacy(i == 1) }
                    }
                }
            }
        } else {
            let n = width >= 1090 ? 3 : 2
            let card = floor((width - 48 - 24 * CGFloat(n - 1)) / CGFloat(n))
            let height = floor(card * 9 / 16)
            let stride = height + 96
            let scroll = p.put(NSScrollView(), 0, y, width, area)
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            let body = Pane()
            body.frame = NSRect(
                x: 0, y: 0, width: width, height: max(area, ceil(CGFloat(list.count + 1) / CGFloat(n)) * stride))
            scroll.documentView = body
            grid = scroll
            for i in 0...list.count {
                let x = 24 + CGFloat(i % n) * (card + 24)
                let top = CGFloat(i / n) * stride + 2
                guard i < list.count else {
                    let box = body.box(x, top, card, height, .night)
                    box.text("＋", 0, height / 2 - 35, card, 24, .warm, .medium, center: true)
                    box.text("New Space", 0, height / 2 + 4, card, 14, .warm, .medium, center: true)
                    box.text("Add a virtual monitor", 0, height / 2 + 30, card, 12, .stone, center: true)
                    box.button("", 0, 0, card, height, .clear, .warm) { [weak self] in self?.newSpace() }
                        .setAccessibilityLabel("New Space")
                    continue
                }
                let s = list[i]
                let frame = body.box(x, top, card, height, .surface, 12, selected === s ? .mint : .edge)
                if s.preview.display != nil {
                    frame.put(monitor(s, "gallery", active: false), 2, 2, card - 4, height - 4)
                }
                if s.pending != nil || s.preview.display == nil || s.phase == .paused {
                    let overlay = frame.box(2, 2, card - 4, height - 4, .night.withAlphaComponent(0.76), 10, nil)
                    overlay.text(
                        s.phase.badge, 6, height / 2 - 31, card - 16, 16, s.phase.color, .semibold, center: true)
                    overlay.text(s.requestText, 15, height / 2 - 2, card - 34, 12, .stone, center: true, lines: 2)
                }
                body.text(s.title, x, top + height + 11, card - 131, 16, .warm, .semibold)
                body.chip(s.phase.badge, x + card - 126, top + height + 10, 126, s.phase.color)
                body.text(s.agent, x, top + height + 43, card - 178, 12, .stone)
                body.text(s.displayTitle, x + card - 175, top + height + 43, 175, 11, .stone, mono: true)
                let pick = body.button("", x, top, card, height + 62, .clear, .warm) { [weak self] in self?.open(s)
                }
                pick.setAccessibilityLabel("Open \(s.title), \(s.phase.rawValue)")
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(scrollY, max(0, body.h - area))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        p.box(0, p.h - 40, width, 1, .edge, 0, nil)
        p.text(
            "Local previews  ·  2 fps gallery  /  hidden previews off", 24, p.h - 27, 460, 11, .stone, mono: true)
        p.text("⌘K  Search     ⌥Space  Inspect     ⌥P  PiP", width - 348, p.h - 27, 330, 11, .stone, mono: true)
    }

    func detail(_ p: Pane, _ s: Space) {
        let width = p.w
        p.button("‹   All Spaces", 90, 16, 107, 34, .panel, .stone) { [weak self] in self?.open() }
        p.text(s.title, 212, 21, width - 745, 18, .warm, .semibold)
        p.chip(s.phase.badge, width - 525, 21, 125, s.phase.color)
        if s.display != nil {
            p.button("View in PiP", width - 389, 16, 100) { [weak self] in self?.showPiP(s) }
            if s.canPause || s.phase == .paused {
                p.button(s.phase == .paused ? "Resume" : "Pause", width - 281, 16, 82) { [weak self] in
                    self?.togglePause(s)
                }
            }
        }
        if s.display != nil || s.phase == .starting {
            p.button(
                s.phase == .unavailable ? "Cleanup" : "Stop Space", width - 189, 16, 109, 34,
                .coral.withAlphaComponent(0.12), .coral
            ) { [weak self] in self?.stop(s) }
        }
        p.button("◉", width - 68, 16, 44) { [weak self] in
            self?.selected = s
            self?.toggleIsland()
        }.toolTip = "Inspect Space"
        p.box(0, 65, width, 1, .edge, 0, nil)
        let side: CGFloat = min(350, width * 0.30)
        let left = width - side - 66
        let height = min(floor(left * 9 / 16), p.h - 270)
        let monitor = p.box(24, 86, left, height, .surface)
        if s.preview.display != nil {
            monitor.put(self.monitor(s, "detail"), 1, 1, left - 2, height - 2)
        }
        if s.preview.display == nil || s.preview.problem != nil || s.helping {
            let mask = monitor.box(1, 1, left - 2, height - 2, .panel, 12, nil)
            mask.text(
                s.helping ? "You control this Space" : s.phase.badge, 15, height / 2 - 57, left - 30, 20,
                s.phase.color, .semibold, center: true)
            let words = s.pending == nil && !s.helping ? s.preview.problem ?? s.requestText : s.requestText
            mask.text(words, 18, height / 2 - 17, left - 36, 13, .stone, center: true, lines: 3)
            if s.preview.problem != nil {
                mask.button("Screen Recording", (left - 160) / 2, height / 2 + 53, 160) { privacy(true) }
            } else if s.phase == .failed {
                mask.button("New Space", (left - 130) / 2, height / 2 + 52, 130) { [weak self] in self?.newSpace()
                }
            }
        }
        let y = height + 101
        p.text(s.setup.target?.name ?? "This Mac", 24, y, left - 196, 12, .stone)
        p.text(s.displayTitle, left - 160, y, 186, 11, .stone, mono: true)
        let action = p.box(24, y + 36, left, p.h - y - 60)
        action.text(
            s.pending != nil
                ? s.phase.rawValue : s.helping ? "You control this Space" : "Your desktop stays yours", 16, 14,
            left - 32, 16, .warm, .semibold)
        action.text(s.requestText, 16, 42, left - 32, 13, .stone, lines: 2)
        if s.pending != nil {
            action.button("Review", 16, action.h - 48, 100, 33, .mint, .night) { [weak self] in self?.review(s) }
            action.button("Deny", 124, action.h - 48, 78) { [weak self] in self?.spaces.decide(s, allow: false) }
        } else if s.setup.target != nil && s.phase == .working {
            action.button("Take control", 16, action.h - 48, 125, 33, .warm, .night) { [weak self] in
                self?.spaces.takeControl(s)
            }
            if s.access.owner != nil {
                action.button("Disconnect agent", 151, action.h - 48, 142) { [weak self] in
                    s.rebind(nil, nil)
                    s.transition(.working, "Agent disconnected")
                    self?.spaces.update()
                }
            }
        } else if s.phase.terminal && s.display == nil {
            action.button("Remove from list", 16, action.h - 48, 142) { [weak self] in
                self?.inspected = nil
                self?.spaces.remove(s)
            }
        } else if s.phase == .paused {
            action.button("Resume", 16, action.h - 48, 110, 33, .mint, .night) { [weak self] in
                self?.spaces.resume(s)
            }
            if !AXIsProcessTrusted() { action.button("Accessibility", 137, action.h - 48, 125) { privacy(false) } }
        }
        let x = width - side - 24
        let task = p.box(x, 86, side, 148)
        task.text("TASK", 15, 14, side - 30, 11, .stone, mono: true)
        task.text(
            s.setup.task.isEmpty ? "No task assigned." : s.setup.task, 15, 38, side - 30, 13, .warm, lines: 3)
        task.chip(s.agent, 15, 108, side - 30, .mint)
        let log = p.box(x, 248, side, p.h - 440)
        log.text("ACTIVITY", 15, 14, side - 30, 11, .stone, mono: true)
        let scroll = log.put(NSScrollView(), 1, 38, side - 2, log.h - 44)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        let lines = Pane(.clear)
        lines.frame = NSRect(x: 0, y: 0, width: side - 2, height: max(scroll.frame.height, CGFloat(s.log.count) * 42))
        scroll.documentView = lines
        for (i, event) in s.log.enumerated() {
            let t = CGFloat(i) * 42 + 2
            lines.text(event.0.formatted(date: .omitted, time: .shortened), 13, t, 65, 11, .stone, mono: true)
            lines.text(event.1, 81, t, side - 97, 12, .warm, lines: 2)
        }
        let settings = p.box(x, p.h - 178, side, 154)
        settings.text("DISPLAY & LIFETIME", 15, 15, side - 30, 11, .stone, mono: true)
        let rows = [
            ("Scale", "\(s.setup.scale)×"), ("Idle timeout", minutes(s.setup.idle)),
            ("Maximum", minutes(s.setup.maximum)),
            ("On finish", s.setup.autoStop ? "Restore & stop" : "Keep connected"),
        ]
        for (i, row) in rows.enumerated() {
            settings.text(row.0, 15, 42 + CGFloat(i) * 25, 106, 12, .stone)
            settings.text(row.1, 126, 42 + CGFloat(i) * 25, side - 135, 12)
        }
    }
    private func minutes(_ n: Int) -> String { n == 0 ? "Never" : "\(n) min" }
    func togglePause(_ s: Space) { if s.phase == .paused { spaces.resume(s) } else { spaces.pause(s) } }
}
