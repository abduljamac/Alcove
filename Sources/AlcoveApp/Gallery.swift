import AlcoveKit
import AppKit

extension App {
    /// The Space that keys act on. One that has ended has no picture or panel to open.
    var keyed: Space? {
        guard let inspected else { return current }
        return spaces.active.contains { $0 === inspected } ? inspected : nil
    }
    /// What is running, then what has ended.
    func gallery(_ p: Pane, _ scrollY: CGFloat) {
        p.mark(102, 21, 23)
        p.text("alcove", 127, 23, 72, 17, .warm, .semibold)
        p.button("＋  New Space", p.w - 148, 15, 124, 36, .warm, .night) { [weak self] in self?.newSpace() }
        p.box(0, 65, p.w, 1, .edge, 0, nil)
        var y: CGFloat = 66
        if let issue = spaces.connectionIssue {
            p.text("Agent tools unavailable   ·   " + issue, 24, y + 14, p.w - 48, 13, .coral)
            y += 36
        }
        let scroll = p.put(NSScrollView(), 0, y, p.w, p.h - y)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        let body = Pane()
        body.frame = NSRect(x: 0, y: 0, width: p.w, height: scroll.frame.height)
        let active = spaces.active
        let live = active.filter(needsUser) + active.filter { !needsUser($0) }
        let ended = spaces.listed.filter { s in !active.contains { $0 === s } }
        let below = ended.isEmpty ? 0 : 60 + CGFloat(ended.count) * 40
        var end = live.isEmpty ? empty(body, below) : tiles(body, live)
        if !ended.isEmpty { end = history(body, ended, end) }
        body.frame.size.height = max(scroll.frame.height, end)
        scroll.documentView = body
        grid = scroll
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(scrollY, max(0, body.h - scroll.frame.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    private func needsUser(_ s: Space) -> Bool { s.pending != nil || s.phase == .unavailable }

    private func empty(_ p: Pane, _ below: CGFloat) -> CGFloat {
        let missing = CGFloat(permitted.filter { !$0 }.count)
        let height = 74 + (missing > 0 ? 24 + missing * 52 : 0)
        let y = max(56, (p.h - below - height) / 2)
        p.text("Ready when your agent is", 24, y, p.w - 48, 26, .warm, .semibold, center: true)
        let home = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 } ? "notch." : "menu bar."
        p.text(
            "Ask your agent to use alcove. You can close this window: alcove stays in the " + home, 24, y + 48,
            p.w - 48, 14, .stone, center: true)
        permissions(p, (p.w - 560) / 2, y + 98, 560)
        return max(y + height + 40, p.h - below)
    }
    /// Only what is missing. Returns how much room it took.
    @discardableResult private func permissions(_ p: Pane, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> CGFloat {
        let words = [
            "Accessibility is off, so alcove cannot use your windows.",
            "Screen Recording is off, so there are no live pictures.",
        ]
        var top = y
        for (i, allowed) in permitted.enumerated() where !allowed {
            let strip = p.box(
                x, top, width, 44, .amber.withAlphaComponent(0.08), 10, .amber.withAlphaComponent(0.22))
            strip.text(words[i], 14, 13, width - 120, 13, .warm)
            strip.button("Allow", width - 88, 7, 80, 30, .raised, .amber) { privacy(i == 1) }
            top += 52
        }
        return top - y
    }

    private func tiles(_ p: Pane, _ live: [Space]) -> CGFloat {
        let strips = permissions(p, 24, 20, p.w - 48)
        let y = strips > 0 ? strips + 32 : 20
        // Never wider than half the window, so that what has ended stays in sight.
        let n = live.count > 2 && p.w >= 1090 ? 3 : 2
        let width = floor((p.w - 48 - 24 * CGFloat(n - 1)) / CGFloat(n))
        let height = floor(width * 9 / 16)
        for (i, s) in live.enumerated() {
            let place = CGPoint(x: 24 + CGFloat(i % n) * (width + 24), y: y + CGFloat(i / n) * (height + 78))
            tile(p, s, CGRect(origin: place, size: CGSize(width: width, height: height)))
        }
        return y + CGFloat((live.count + n - 1) / n) * (height + 78)
    }
    private func tile(_ p: Pane, _ s: Space, _ at: CGRect) {
        let (x, y, width, height) = (at.minX, at.minY, at.width, at.height)
        let frame = p.box(x, y, width, height, .surface, 12, needsUser(s) ? s.phase.color : .edge)
        if s.preview.display != nil {
            frame.put(monitor(s, "gallery", active: false), 2, 2, width - 4, height - 4)
        }
        // While the agent works, the picture says enough. Anything else goes over it, and is said only there.
        let quiet = s.pending == nil && s.preview.display != nil && [.working, .completed].contains(s.phase)
        var action: CGFloat = 0
        if !quiet {
            frame.box(2, 2, width - 4, height - 4, .night.withAlphaComponent(0.92), 10, nil)
            let asks = s.pending != nil
            let words = [s.trouble, s.requestText].first { !$0.isEmpty } ?? s.headline
            let label = p.text(words, x + 20, y, width - 40, 14, asks ? .warm : .stone, lines: 3)
            let room = NSRect(x: 0, y: 0, width: width - 40, height: .greatestFiniteMagnitude)
            let tall = min(label.frame.height, ceil(label.cell?.cellSize(forBounds: room).height ?? 0))
            var top = y + floor((height - tall - (asks ? 46 : 30)) / 2)
            if !asks {
                p.text(s.phase.badge, x + 20, top, width - 80, 16, s.phase.color, .semibold)
                top += 30
            }
            p.put(label, x + 20, top, width - 40, tall)
            action = top + tall + 14
        }
        p.text(s.title, x, y + height + 11, width, 16, .warm, .semibold)
        let doing = quiet ? "  ·  " + flat(s.outcome) : ""
        p.text((s.phase == .completed ? "✓  " : "") + s.agent + doing, x, y + height + 36, width, 12, .stone)
        p.button("", x, y, width, height + 56, .clear, .warm) { [weak self] in self?.open(s) }
            .setAccessibilityLabel("Open \(s.title), \(s.phase.rawValue)")
        if s.pending != nil {
            // Saying no is in there too, next to the whole request.
            let title = s.phase == .waiting ? "Reply" : "Review"
            p.button(title, x + 20, action, 84, 32, .mint, .night) { [weak self] in self?.review(s) }
                .setAccessibilityLabel("\(title), \(s.title)")
        }
        let sure = arming?.space === s
        let stop = p.button(
            sure ? "Stop?" : "", x + width - (sure ? 72 : 38), y + 10, sure ? 62 : 28, 28,
            sure ? .coral : .night.withAlphaComponent(0.82), sure ? .night : .warm
        ) { [weak self] in self?.stopFromList(s) }
        if !sure { stop.show("stop.fill", .warm) }
        stop.setAccessibilityLabel(sure ? "Stop \(s.title) now" : "Stop \(s.title)")
        stop.toolTip = "Stop and give the window back"
    }
    /// Stopping also holds the agent back, and the button sits on something else to click. So it takes two.
    func stopFromList(_ s: Space) {
        // That one asks for itself.
        guard s.phase != .unavailable else { return stop(s) }
        if let first = arming, first.space === s {
            // The other half of a double click is not an answer.
            guard Date().timeIntervalSince(first.at) > NSEvent.doubleClickInterval else { return }
            arming = nil
            return stop(s)
        }
        let now = Date()
        arming = (s, now)
        renderWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, arming?.at == now else { return }
            arming = nil
            renderWindow()
        }
    }

    private func history(_ p: Pane, _ ended: [Space], _ y: CGFloat) -> CGFloat {
        p.text("Ended", 24, y + 6, 200, 12, .stone)
        if ended.count > 1 {
            p.button("Clear all", p.w - 98, y, 80, 28, .clear, .stone) { [weak self] in self?.spaces.clear(ended) }
        }
        for (i, s) in ended.enumerated() {
            let top = y + 34 + CGFloat(i) * 40
            p.box(24, top, p.w - 48, 1, .raised, 0, nil)
            p.text(String(s.phase.badge.prefix(1)), 24, top + 11, 18, 13, s.phase.color, .semibold)
            p.text(s.title, 48, top + 11, 190, 13, .warm, .semibold)
            p.text(flat(s.outcome), 254, top + 11, p.w - 400, 13, .stone)
            if let when = s.log.first?.0 {
                let today = Calendar.current.isDateInToday(when)
                p.text(
                    today
                        ? when.formatted(date: .omitted, time: .shortened)
                        : when.formatted(.dateTime.day().month()), p.w - 134, top + 12, 74, 12, .stone
                ).alignment = .right
            }
            p.button("", 24, top + 1, p.w - 84, 39, .clear, .warm) { [weak self] in self?.open(s) }
                .setAccessibilityLabel("Open \(s.title), \(s.phase.rawValue)")
            let remove = p.button("", p.w - 52, top + 6, 28, 28, .clear, .stone) { [weak self] in
                self?.spaces.clear([s])
            }
            remove.show("xmark", .stone, 11)
            remove.setAccessibilityLabel("Remove \(s.title) from the list")
            remove.toolTip = "Remove from the list"
        }
        return y + 60 + CGFloat(ended.count) * 40
    }
    private func flat(_ words: String) -> String { words.split(whereSeparator: \.isNewline).joined(separator: "  ") }

    func detail(_ p: Pane, _ s: Space, _ scrollY: CGFloat = 0) {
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
        // The notch only shows what is running.
        if spaces.active.contains(where: { $0 === s }) {
            p.button("◉", width - 68, 16, 44) { [weak self] in
                self?.selected = s
                self?.toggleIsland()
            }.toolTip = "Inspect Space"
        }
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
            s.helping
                ? "You control this Space"
                : s.pending == nil && s.phase == .working ? "Your desktop stays yours" : s.phase.rawValue, 16, 14,
            left - 32, 16, .warm, .semibold)
        action.text(s.requestText, 16, 42, left - 32, 13, .stone, lines: action.h < 130 ? 1 : 2)
        if s.pending != nil {
            let question = s.phase == .waiting
            action.button(question ? "Reply" : "Review", 16, action.h - 48, 100, 33, .mint, .night) { [weak self] in
                self?.review(s)
            }
            action.button(question ? "Skip" : "Deny", 124, action.h - 48, 78) { [weak self] in
                self?.spaces.decide(s, allow: false)
            }
        } else if s.setup.target != nil && s.phase == .working {
            action.button("Take control", 16, action.h - 48, 125, 33, .warm, .night) { [weak self] in
                self?.spaces.takeControl(s)
            }
            if s.access.owner != nil {
                action.button("Disconnect agent", 151, action.h - 48, 142) { [weak self] in
                    self?.spaces.disconnect(s)
                }
            }
        } else if s.phase.terminal && s.display == nil {
            action.button("Remove from list", 16, action.h - 48, 142) { [weak self] in
                self?.spaces.clear([s])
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
        // New lines come in at the top, so what the user is reading moves down by as many.
        let added = scrollY > 0 ? s.log.firstIndex { $0.0 == newest } ?? 0 : 0
        newest = s.log.first?.0
        grid = scroll
        let at = min(scrollY + CGFloat(added) * 42, max(0, lines.h - scroll.frame.height))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: at))
        scroll.reflectScrolledClipView(scroll.contentView)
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
