import AlcoveKit
import AppKit

/// What the notch shows when it is not showing a running Space: what has ended, and what alcove still needs.
extension App {
    var ended: [Space] {
        let active = spaces.active
        return spaces.listed.filter { s in !active.contains { $0 === s } }
    }
    enum Need: Equatable { case agents(String), accessibility, recording }
    /// What agents cannot do without, one thing at a time. The live picture is not one of them.
    var need: Need? {
        if let issue = spaces.connectionIssue { return .agents(issue) }
        return permitted[0] ? nil : .accessibility
    }

    /// Stays until the user closes it. It leaves their keyboard alone unless they asked for it.
    func browse(_ s: Space? = nil, quietly: Bool = false) {
        guard let screen = pointerScreen, IslandLayout(screen: screen) != nil else { return }
        summoned = screen
        composing = false
        browsing = true
        reading = s
        unasked = quietly
        expanded = true
        renderIsland()
        if !quietly { island?.makeKey() }
    }
    /// The notch opened by itself, and now the user is at work in it. From here it is theirs, keyboard included.
    func take() {
        guard unasked else { return }
        unasked = false
        island?.makeKey()
    }
    func renderHome(_ active: [Space], _ layout: IslandLayout) {
        let list = ended
        if let reading, !list.contains(where: { $0 === reading }) { self.reading = nil }
        let missing = need
        let need = missing ?? (offering && !permitted[1] ? .recording : nil)
        let shown = reading ?? (need == nil ? list.first : nil)
        island?.stays = unasked && missing != nil
        // Seen, so it does not drop down afterwards.
        if let shown { announced[shown.id] = shown.access.revision }
        let key = "home:\(shown?.id ?? ""):\(need.map { "\($0)" } ?? ""):" + list.map(\.id).joined() + ":"
            + active.map { $0.id + $0.title + $0.phase.rawValue }.joined()
        island?.present(layout, mode: .open, key: key) { p in home(p, list, shown, need, active, layout) }
    }

    func home(
        _ p: Pane, _ list: [Space], _ shown: Space?, _ need: Need?, _ active: [Space], _ layout: IslandLayout
    ) {
        reply = nil
        passage = nil
        islandNow = nil
        islandApprove = nil
        switcher(p, nil, active, layout, title: list.isEmpty ? "alcove" : "Ended")
        icon(p, "xmark", "Close", p.w - 42, max(0, (layout.bar - 24) / 2)) { [weak self] in self?.dismissIsland() }

        let frame = layout.picture
        let box = p.box(frame.minX, frame.minY, frame.width, frame.height, .panel)
        if list.isEmpty {
            box.mark((box.w - 25) / 2, box.h / 2 - 17, 34)
        } else {
            rows(box, list, shown)
        }

        let (left, top, span) = (layout.words.minX, layout.words.minY, layout.words.width)
        let foot = layout.words.maxY - 32
        func say(_ title: String, _ color: NSColor, _ side: String, _ words: String) {
            let room = side.isEmpty ? span : span - 78
            p.text(title, left, top, room, 12, color, .semibold)
            if !side.isEmpty { p.text(side, left + room + 4, top, 74, 11.5, .stone).alignment = .right }
            passage(p, words, left, top + 25, span, foot - 10 - top - 25, .warm)
        }
        if let s = shown {
            p.text(s.phase.badge, left, top, 122, 12, s.phase.color, .semibold)
            p.text(s.agent, left + 126, top, span - 126, 11.5, .stone).alignment = .right
            let task = s.setup.task.isEmpty ? "" : "\n\nTask: " + s.setup.task
            passage(p, s.outcome + task, left, top + 25, span, foot - 10 - top - 25, .warm)
            let half = list.count > 1 ? (span - 8) / 2 : span
            p.button("New Space", left, foot, half, 32) { [weak self] in self?.compose() }
            if list.count > 1 {
                p.button("Clear all", left + half + 8, foot, half, 32) { [weak self] in self?.clear(list) }
            }
            return
        }
        switch need {
        case .agents(let issue):
            say("Agents cannot reach alcove", .coral, "", issue)
        case .accessibility:
            say(
                "Allow Accessibility", .amber, "Needed",
                "It lets alcove move windows, and lets agents work in them.")
            p.button("Open System Settings", left, foot, span, 32, .mint, .night) { [weak self] in self?.allow(false) }
        case .recording:
            say(
                "Allow Screen Recording", .amber, "Optional",
                "It gives you the live picture. Without it agents still work, but you cannot watch.")
            let half = (span - 8) / 2
            p.button("Allow", left, foot, half, 32, .mint, .night) { [weak self] in self?.allow(true) }
            p.button("Not now", left + half + 8, foot, half, 32) { [weak self] in
                self?.offering = false
                self?.renderIsland()
            }
        case nil:
            say(
                "Ready when your agent is", .mint, "",
                "Ask your agent to use alcove. It gets a screen of its own, and you watch it from here.")
            p.button("New Space", left, foot, span, 32) { [weak self] in self?.compose() }
        }
    }

    /// One line for each. Pick one to read what came of it, or remove it.
    private func rows(_ box: Pane, _ list: [Space], _ shown: Space?) {
        let from = past?.contentView.bounds.minY ?? 0
        let scroll = box.put(NSScrollView(), 1, 1, box.w - 2, box.h - 2)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        let body = Pane(.clear)
        body.frame = NSRect(x: 0, y: 0, width: box.w - 2, height: max(box.h - 2, CGFloat(list.count) * 30 + 6))
        for (i, s) in list.enumerated() {
            let on = s === shown
            let row = body.box(
                4, 3 + CGFloat(i) * 30, body.w - 8, 28, on ? .mint.withAlphaComponent(0.18) : .clear, 7, nil)
            row.text(String(s.phase.badge.prefix(1)), 8, 5, 16, 12.5, s.phase.color, .semibold)
            row.text(s.title, 28, 5, row.w - 122, 12.5)
            let today = Calendar.current.isDateInToday(s.at)
            let when = today ? s.at.formatted(date: .omitted, time: .shortened) : s.at.formatted(.dateTime.day().month())
            row.text(when, row.w - 90, 6, 58, 11, .stone).alignment = .right
            let pick = row.button("", 0, 0, row.w - 30, 28, .clear, .clear) { [weak self] in self?.read(s) }
            pick.setAccessibilityLabel(s.title + ", " + s.phase.rawValue)
            pick.setAccessibilityRole(.radioButton)
            pick.setAccessibilityValue(on ? 1 : 0)
            let remove = row.button("", row.w - 28, 2, 24, 24, .clear, .stone) { [weak self] in self?.clear([s]) }
            remove.show("xmark", .stone, 10)
            remove.setAccessibilityLabel("Remove \(s.title) from the list")
            remove.toolTip = "Remove from the list"
        }
        scroll.documentView = body
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(from, max(0, body.h - scroll.frame.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
        past = scroll
    }
    private func read(_ s: Space) {
        reading = s
        take()
        renderIsland()
    }
    /// Arrow keys.
    func stepHome(_ by: Int) {
        let list = ended
        guard browsing, !list.isEmpty else { return }
        let now = list.firstIndex { $0 === reading } ?? (need == nil ? 0 : -1)
        let next = min(list.count - 1, max(0, now + by))
        read(list[next])
        // A redraw may be waiting for a click to end, and then the list on screen is an older one.
        if let rows = past?.documentView?.subviews, rows.indices.contains(next) {
            rows[next].scrollToVisible(rows[next].bounds)
        }
    }
    private func clear(_ list: [Space]) {
        spaces.clear(list)
        renderIsland()
    }

    /// Gets out of the way of System Settings, and comes back once the user has flipped the switch there.
    func allow(_ capture: Bool) {
        dismissIsland()
        openSettings(capture)
        let before = permitted
        let end = Date() + 5 * 60
        settling?.invalidate()
        settling = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, Date() < end else { return timer.invalidate() }
                guard self.permitted != before else { return }
                timer.invalidate()
                self.settled()
            }
        }
    }
    func settled() {
        // An agent may have been waiting for this.
        spaces.check()
        if current == nil && !expanded {
            offering = true
            browse(quietly: true)
        }
        render()
    }
}
