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
    /// The Space that needs the user most. A request elsewhere must never hide behind the selected one.
    var attention: Space? { spaces.active.first { $0.pending != nil } }
    /// What the closed tab is showing, and so what opening it must show.
    private var front: Space? { peek ?? attention ?? current }
    private func draftKey(_ s: Space) -> String { s.id + "\(s.access.revision)" }

    /// From a shortcut or menu. The panel takes the keyboard and stays until the user closes it.
    func toggleIsland() {
        if expanded && summoned != nil { return dismissIsland() }
        guard current != nil else { return compose() }
        summon()
    }
    /// Opened on purpose, by a shortcut or a click.
    private func summon() {
        summoned = pointerScreen
        if expanded { renderIsland() } else { openIsland() }
        guard expanded else { return }
        island?.makeKey()
        if let reply { island?.makeFirstResponder(reply) }
    }
    /// Shows whatever the tab was showing.
    func openIsland() {
        guard !expanded, let s = front, spaces.active.contains(where: { $0 === s }) else {
            if !expanded { summoned = nil }
            return
        }
        selected = s
        expanded = true
        renderIsland()
    }
    func dismissIsland() {
        guard expanded else { return }
        fold()
        renderIsland()
    }
    /// Forgets how the panel was opened. Anything half typed is kept for next time.
    func fold() {
        keepDraft()
        expanded = false
        composing = false
        summoned = nil
        islandApprove = nil
        reply = nil
        passage = nil
        islandNow = nil
        // A choice made for an agent is kept until its request ends.
        if !isStart(picker?.request) { picker = nil }
    }
    /// Adds a Space without leaving the notch.
    func compose() {
        guard let screen = pointerScreen, IslandLayout(screen: screen) != nil else { return newSpace() }
        summoned = screen
        picker = nil
        composing = true
        expanded = true
        renderIsland()
        island?.makeKey()
    }
    /// The screen the user is working on. Never one that belongs to a Space.
    private var pointerScreen: NSScreen? {
        let real = NSScreen.screens.filter { screen in
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            return !spaces.all.contains { $0.displayID != nil && $0.displayID == id }
        }
        return real.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? real.first
    }

    /// Drop down once when something needs the user or finishes. Progress never interrupts.
    private func updatePeek() {
        if let peek, peek.access.revision != announced[peek.id] { self.peek = nil }
        for s in spaces.all where announced[s.id] != s.access.revision {
            let news =
                [.review, .waiting].contains(s.phase)
                ? s.pending != nil
                : [.completed, .failed, .unavailable].contains(s.phase) || (s.phase == .working && s.unannounced)
            guard news else { continue }
            if expanded {
                // Seen if it is the one on screen. Anything else drops down once the panel closes.
                if !composing && current === s {
                    announced[s.id] = s.access.revision
                    s.unannounced = false
                }
                continue
            }
            announced[s.id] = s.access.revision
            s.unannounced = false
            peek = s
            let revision = s.access.revision
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [.announcement: s.title + " " + s.headline])
            endPeek(s, revision, after: 6)
        }
        if expanded { peek = nil }
    }
    private func endPeek(_ s: Space, _ revision: Int, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, peek === s, announced[s.id] == revision else { return }
            // Never pull it out from under the pointer.
            if island?.hovering == true { return endPeek(s, revision, after: 1.5) }
            peek = nil
            renderIsland()
        }
    }

    func renderIsland() {
        updatePeek()
        let active = spaces.active
        let live = Set(active.map(\.id))
        monitors = monitors.filter { key, _ in live.contains(String(key.suffix(8))) }
        keepDraft()
        drafts = drafts.filter { key, _ in active.contains { draftKey($0) == key } }
        if let request = picker?.request, !isStart(request) { picker = nil }
        if expanded && !composing && current == nil { fold() }

        let screens = NSScreen.screens
        let home = screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil } ?? screens.first
        let host = summoned.flatMap { screens.contains($0) ? $0 : nil } ?? home
        let shown = expanded ? current : front
        guard let host, let layout = IslandLayout(screen: host), expanded || showTab,
            // With nothing to show, only a camera housing gives the tab somewhere to hide.
            expanded || shown != nil || layout.camera != nil
        else {
            fold()
            island?.retire()
            return
        }
        if island == nil {
            let made = IslandPanel()
            made.open = { [weak self] in self?.openIsland() }
            made.dismiss = { [weak self] in self?.dismissIsland() }
            island = made
        }
        island?.pinned = summoned != nil
        guard expanded else {
            let peeking = peek != nil
            // A question may need two lines. Anything longer waits for the open panel.
            let long = peeking && shown.map { notice($0).size().width > layout.body(.peek).width - 40 } == true
            let key = shown.map { "\(peeking):\(active.count):\($0.id):\($0.access.revision):\($0.title)" }
            island?.present(
                layout, mode: shown == nil ? .idle : long ? .tall : peeking ? .peek : .closed,
                key: key ?? "idle"
            ) { p in
                if let shown { spaceTab(p, shown, active.count, layout, peeking) } else { emptyTab(p, layout) }
            }
            return
        }
        let request = composing ? nil : shown
        if composing || isStart(request) {
            choose(request, active, layout)
        } else if let s = shown {
            if composing || picker?.request == nil { picker = nil }
            inspect(s, active, layout)
        }
    }
    private func isStart(_ s: Space?) -> Bool {
        if case .start = s?.pending { return true }
        return false
    }

    private func inspect(_ s: Space, _ active: [Space], _ layout: IslandLayout) {
        // Permission may have arrived since the picture failed.
        if s.phase == .working, s.preview.problem != nil, CGPreflightScreenCaptureAccess() { s.preview.retry() }
        let editor = reply?.revision == draftKey(s) ? reply?.currentEditor() : nil
        // News from another Space waits while the user is typing here.
        if editor == nil { islandOthers = active.map { $0.id + $0.phase.rawValue }.joined() }
        let caret = editor?.selectedRange
        let before = reply
        let state = "\(s.preview.display ?? 0):\(s.preview.problem ?? ""):\(s.helping):\(summoned != nil):"
            + (working(s) ? "" : s.outcome)
        island?.present(
            layout, mode: .open, key: "open:\(s.id):\(s.access.revision):\(s.title):" + islandOthers + state
        ) { p in inspector(p, s, active, layout) }
        if let caret, let reply, reply !== before {
            island?.makeFirstResponder(reply)
            reply.currentEditor()?.selectedRange = caret
        }
        // Progress updates one label. It never rebuilds the panel or touches the video.
        islandNow?.stringValue = s.outcome
        islandNow?.toolTip = s.outcome
    }
    private func working(_ s: Space) -> Bool {
        s.phase == .working && s.pending == nil
    }
    private func keepDraft() {
        if let reply { drafts[reply.revision] = reply.currentEditor()?.string ?? reply.stringValue }
    }

    /// With no Spaces, the tab hides behind the camera and offers a new one when the pointer is over it.
    func emptyTab(_ p: Pane, _ layout: IslandLayout) {
        p.mark(14, (layout.bar - 17) / 2, 17)
        p.text("+", p.w - 34, (layout.bar - 22) / 2, 24, 15, .stone, .medium, center: true)
        p.button("", 0, 0, p.w, p.h, .clear, .warm) { [weak self] in self?.compose() }
            .setAccessibilityLabel("New Space")
    }

    /// Pick a window and start, for the user or for an agent that asked.
    private func choose(_ request: Space?, _ active: [Space], _ layout: IslandLayout) {
        if picker == nil || picker?.request !== request {
            let made = WindowPicker(request)
            made.changed = { [weak self, weak made] in
                if let self, expanded, picker === made { renderIsland() }
            }
            picker = made
            pickerLoaded = false
        }
        guard let picker else { return }
        if island?.mode != .open { pickerLoaded = false }
        let others = composing ? "" : active.map { $0.id + $0.phase.rawValue }.joined()
        let key = "start:\(request?.id ?? ""):\(picker.picked != nil):\(picker.problem):\(summoned != nil)" + others
        island?.present(layout, mode: .open, key: key) { p in form(p, picker, active, layout) }
        // Windows open and close, so look again each time the panel opens.
        if !pickerLoaded {
            pickerLoaded = true
            picker.load(spaces)
        }
    }
    func form(_ p: Pane, _ picker: WindowPicker, _ active: [Space], _ layout: IslandLayout) {
        let request = picker.request
        let line = max(0, (layout.bar - 24) / 2)
        reply = nil
        passage = nil
        islandNow = nil
        islandApprove = nil
        if let request {
            switcher(p, request, active, layout)
        } else {
            p.mark(IslandLayout.edge, (layout.bar - 16) / 2, 16)
            p.text("New Space", 40, (layout.bar - 18) / 2, 120, 12.5, .warm, .semibold)
        }
        icon(p, "xmark", "Close", p.w - 42, line) { [weak self] in self?.dismissIsland() }

        let list = layout.picture
        p.put(picker, list.minX, list.minY, list.width, list.height)
        picker.draw()
        let (left, top, span) = (layout.words.minX, layout.words.minY, layout.words.width)
        let foot = layout.words.maxY - 32
        p.text(
            request.map { $0.agent + " " + $0.headline } ?? "Choose a window for your agent", left, top, span, 13,
            .warm, .semibold)
        let about =
            !picker.problem.isEmpty
            ? picker.problem
            : request.map(\.setup.task).flatMap { $0.isEmpty ? nil : $0 }
                ?? "It moves to a virtual screen, and comes back when the Space stops."
        passage(p, about, left, top + 25, span, foot - 38 - top - 25, picker.problem.isEmpty ? .stone : .coral)
        let options = p.button(
            "Options…", left, foot - 32, span, 24, .clear, .stone) {
            [weak self, weak picker] in
            let chosen = picker?.target
            self?.dismissIsland()
            self?.newSpace(request, chosen: chosen)
        }
        options.alignment = .left

        let half = (span - 8) / 2
        if picker.picked == nil {
            p.button("Start", left, foot, half, 32, .raised, .stone) {}.setAccessibilityEnabled(false)
        } else {
            armed(p, "Start", left, foot, half) { [weak self, weak picker] in
                if let picker { self?.start(picker) }
            }
        }
        if let request {
            deny(p, request, left + half + 8, foot, half)
        } else {
            p.button("Cancel", left + half + 8, foot, half, 32) { [weak self] in self?.dismissIsland() }
        }
    }
    private func start(_ picker: WindowPicker) {
        guard picker.picked != nil else { return }
        var setup = picker.request?.setup ?? Setup()
        setup.target = picker.target
        if let size = picker.target?.size { setup.mode = .fitting(width: size.width, height: size.height) }
        if picker.request == nil { setup.name = spaces.freeName(for: setup.target) }
        do {
            try spaces.create(setup, requested: picker.request)
            next()
        } catch {
            picker.problem = String(describing: error)
            renderIsland()
        }
    }
    /// Move to the next request if there is one, otherwise get out of the way.
    private func next() {
        composing = false
        guard let waiting = attention else { return dismissIsland() }
        selected = waiting
        renderIsland()
    }

    /// Never cuts text off. Whatever does not fit scrolls.
    @discardableResult private func passage(
        _ p: Pane, _ words: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
        _ color: NSColor
    ) -> Passage {
        let made = Passage(words, 13, color, width: width, height: height)
        p.put(made, x, y, made.frame.width, made.frame.height)
        passage = made
        return made
    }
    private func notice(_ s: Space) -> NSMutableAttributedString {
        let words = NSMutableAttributedString(
            string: s.title + "  ", attributes: [.foregroundColor: s.phase.color, .font: font(12.5, .semibold)])
        words.append(
            NSAttributedString(
                string: s.headline.replacingOccurrences(of: "\n", with: " "),
                attributes: [.foregroundColor: NSColor.warm, .font: font(12.5)]))
        return words
    }

    func spaceTab(_ p: Pane, _ s: Space, _ count: Int, _ layout: IslandLayout, _ peeking: Bool) {
        let bar = layout.bar
        p.mark(14, (bar - 17) / 2, 17)
        let glyph = String(s.phase.badge.prefix(1))
        let several = count > 1 && !peeking
        p.text(
            glyph, p.w - (several ? 36 : 31), (bar - 17) / 2, 18, 12, s.phase.color, .semibold, center: true)
        if several { p.text("\(count)", p.w - 19, (bar - 15) / 2, 13, 10.5, .stone, .medium, center: true) }
        // Without a camera to wrap, the middle is free for the name.
        if layout.camera == nil {
            p.text(s.title, 40, (bar - 17) / 2, p.w - 80, 12, .warm, .semibold, center: true)
        }
        if peeking {
            let words = notice(s)
            let line = p.text("", 20, bar + 4, p.w - 40, 12.5, .warm, .medium, center: true, lines: 2)
            line.frame.size.height = p.h - bar - 12
            line.cell?.truncatesLastVisibleLine = true
            line.maximumNumberOfLines = p.h - bar > 40 ? 2 : 1
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            words.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: words.length))
            line.attributedStringValue = words
        }
        let tab = p.button("", 0, 0, p.w, p.h, .clear, .warm) { [weak self] in
            guard let self else { return }
            if s.display == nil && s.pending == nil { open(s) } else { summon() }
        }
        let total = "\(count) active \(count == 1 ? "Space" : "Spaces")"
        tab.setAccessibilityLabel("Inspect \(s.title), \(s.phase.rawValue), \(total)")
    }

    private func icon(
        _ p: Pane, _ symbol: String, _ label: String, _ x: CGFloat, _ y: CGFloat, _ action: @escaping () -> Void
    ) {
        let b = p.button("", x, y, 26, 24, .clear, .stone, action)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        b.imagePosition = .imageOnly
        b.contentTintColor = .stone
        b.setAccessibilityLabel(label)
        b.toolTip = label
    }

    /// The name of this Space, and a dot for each of the others. Returns where the next control can go.
    @discardableResult private func switcher(
        _ p: Pane, _ s: Space, _ active: [Space], _ layout: IslandLayout
    ) -> CGFloat {
        let line = max(0, (layout.bar - 24) / 2)
        // Controls live either side of the camera, in the strip the housing already takes.
        let side = layout.camera.map { (p.w - $0.width) / 2 } ?? p.w - 174
        p.mark(IslandLayout.edge, (layout.bar - 16) / 2, 16)
        let others = active.count - 1
        let dot = others > 0 ? max(19, min(26, (side - 158) / CGFloat(others))) : 0
        var x: CGFloat = 38
        for (i, entry) in active.enumerated() {
            let chosen = entry === s
            let words = (entry.title as NSString).size(withAttributes: [.font: font(12.5, .medium)]).width
            let width = chosen ? min(side - 70 - dot * CGFloat(others), 150, ceil(words) + 24) : dot
            let tab = p.button(
                chosen ? entry.title : String(entry.phase.badge.prefix(1)), x, line, width, 24,
                chosen && others > 0 ? .raised : .clear, chosen ? .warm : entry.phase.color
            ) { [weak self] in
                self?.selected = entry
                self?.renderIsland()
            }
            tab.cell?.lineBreakMode = .byTruncatingTail
            if others == 0 { tab.alignment = .left }
            tab.toolTip = entry.title + "  ·  " + entry.phase.rawValue + (i < 9 ? "  ·  ⌃\(i + 1)" : "")
            tab.setAccessibilityLabel(entry.title + ", " + entry.phase.rawValue)
            x += width
        }
        return x
    }

    func inspector(_ p: Pane, _ s: Space, _ active: [Space], _ layout: IslandLayout) {
        let w = p.w
        let bar = layout.bar
        let line = max(0, (bar - 24) / 2)
        let x = switcher(p, s, active, layout)
        icon(p, "plus", "New Space", x, line) { [weak self] in self?.compose() }
        var right = w - 42
        icon(p, "macwindow", "Open in alcove", right, line) { [weak self] in self?.open(s) }
        if s.display != nil {
            right -= 30
            icon(p, "pip.enter", "Keep watching in picture in picture  ·  ⌥P", right, line) { [weak self] in
                self?.showPiP(s)
            }
        }
        if s.display != nil, s.canPause || s.phase == .paused {
            right -= 30
            let paused = s.phase == .paused
            icon(p, paused ? "play.fill" : "pause.fill", paused ? "Resume agent" : "Pause agent", right, line) {
                [weak self] in self?.togglePause(s)
            }
        }
        if s.display != nil {
            right -= 30
            icon(p, "stop.fill", "Stop and give the window back", right, line) { [weak self] in self?.stop(s) }
        }

        let screen = layout.picture
        let (left, top, span) = (layout.words.minX, layout.words.minY, layout.words.width)
        let foot = layout.words.maxY - 32
        if s.preview.display != nil && s.preview.problem == nil {
            p.put(monitor(s, "island"), screen.minX, screen.minY, screen.width, screen.height)
        } else {
            let blank = p.box(screen.minX, screen.minY, screen.width, screen.height, .panel)
            if s.preview.problem != nil && !CGPreflightScreenCaptureAccess() {
                // The agent carries on. Only the picture is missing.
                blank.text(
                    "Allow Screen Recording to watch. alcove may need to reopen.", 16,
                    screen.height / 2 - 62, screen.width - 32, 12.5, .stone, center: true, lines: 3)
                blank.button("Allow preview", (screen.width - 130) / 2, screen.height / 2 + 6, 130, 30, .raised, .amber)
                { privacy(true) }
            } else {
                blank.mark((screen.width - 25) / 2, screen.height / 2 - 17, 34)
            }
        }
        p.text(s.phase.badge, left, top, 122, 12, s.phase.color, .semibold)
        p.text(s.agent, left + 126, top, span - 126, 11.5, .stone).alignment = .right

        var asking = false
        if case .question = s.pending { asking = true }
        // While the agent works, show the task and what it just did. Otherwise say why it stopped.
        let busy = working(s)
        let end = foot - (busy ? 48 : asking ? 30 : 10)
        let task = s.setup.task.isEmpty ? s.setup.target?.name ?? "An empty screen, ready for a window." : s.setup.task
        let copy = passage(p, busy ? task : s.requestText, left, top + 25, span, end - top - 25, .warm)
        islandApprove = nil
        islandNow = busy ? p.text(s.outcome, left, foot - 42, span, 11.5, .stone, lines: 2) : nil
        islandNow?.cell?.truncatesLastVisibleLine = true
        reply = nil

        let half = (span - 8) / 2
        switch s.pending {
        case .question:
            // Two lines, because answers are sentences. Return sends and ⌥Return starts a new line.
            let holder = p.box(left, foot - 20, span - 78, 52, .raised, 9, nil)
            let field = ReplyField(labelWithString: "")
            field.isEditable = true
            field.isSelectable = true
            field.font = font(13)
            field.textColor = .warm
            field.focusRingType = .none
            field.placeholderString = "Type your answer"
            field.lineBreakMode = .byWordWrapping
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.maximumNumberOfLines = 0
            field.setAccessibilityLabel("Reply to " + s.title)
            holder.layer?.masksToBounds = true
            holder.put(field, 8, 8, holder.w - 16, 36)
            let revision = s.access.revision
            field.revision = draftKey(s)
            let send: () -> Void = { [weak self, weak field] in
                guard let text = field?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                    !text.isEmpty
                else { return }
                self?.resolve(s, revision, allow: true, answer: text)
            }
            field.onSend = send
            field.stringValue = drafts[field.revision] ?? ""
            p.button("Reply", left + span - 70, foot - 20, 70, 52, .mint, .night, send)
            reply = field
        case .start: break
        case .again, .attach, .act:
            let revision = s.access.revision
            let offer: (Pane) -> Void = { [weak self] p in
                self?.armed(p, "Approve", left, foot, half) { self?.resolve(s, revision, allow: true) }
            }
            if copy.fits || finishedReading == draftKey(s) {
                offer(p)
            } else {
                // Never approve what has not been shown in full.
                let more = p.button(
                    half < 120 ? "Scroll down" : "Scroll to approve", left, foot, half, 32, .raised, .mint
                ) { [weak copy] in copy?.step(2) }
                copy.finished = { [weak self, weak p, weak more] in
                    guard let self, let p, let more, more.superview != nil else { return }
                    finishedReading = draftKey(s)
                    more.removeFromSuperview()
                    offer(p)
                }
            }
            deny(p, s, left + half + 8, foot, half)
        case nil:
            if s.phase == .unavailable {
                p.button("Move the window back", left, foot, span, 32, .mint, .night) { [weak self] in
                    self?.spaces.stop(s)
                }
            } else if s.phase == .paused && s.setup.target != nil && !AXIsProcessTrusted() {
                p.button("Allow Accessibility", left, foot, span, 32, .warm, .night) { privacy(false) }
            } else if s.phase == .paused {
                let alone = s.helping || s.setup.target == nil
                let title = s.helping ? "Hand back to the agent" : alone ? "Resume agent" : "Resume"
                p.button(title, left, foot, alone ? span : half, 32, .mint, .night) { [weak self] in
                    self?.togglePause(s)
                }
                if !alone {
                    p.button("Take control", left + half + 8, foot, half, 32) { [weak self] in
                        self?.spaces.takeControl(s)
                    }
                }
            } else if s.phase == .working && s.setup.target != nil {
                p.button("Take control", left, foot, span, 32) { [weak self] in self?.spaces.takeControl(s) }
            }
        }
    }

    /// The panel can open under a moving pointer, so a button that says yes ignores the first 0.6 seconds.
    @discardableResult private func armed(
        _ p: Pane, _ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ action: @escaping () -> Void
    ) -> ActionButton {
        let ready = ProcessInfo.processInfo.systemUptime + 0.6
        let act = { if ProcessInfo.processInfo.systemUptime >= ready { action() } }
        let b = p.button(yes(title), x, y, width, 32, .mint, .night, act)
        b.setAccessibilityLabel(title)
        b.alphaValue = 0.45
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak b] in
            b?.alphaValue = 1
        }
        islandApprove = act
        return b
    }
    /// The shortcut works only while the panel has the keyboard, so do not promise it otherwise.
    private func yes(_ title: String) -> String { title + (summoned == nil ? "" : "  ⌘↩") }
    private func deny(_ p: Pane, _ s: Space, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
        let revision = s.access.revision
        p.button("Deny", x, y, width, 32) { [weak self] in self?.resolve(s, revision, allow: false) }
    }
    /// Acts only on the exact request that was on screen.
    private func resolve(_ s: Space, _ revision: Int, allow: Bool, answer: String = "") {
        guard s.pending != nil, s.access.revision == revision else { return }
        islandApprove = nil
        reply = nil
        spaces.decide(s, allow: allow, answer: answer)
        next()
    }
    /// One view per place and Space. Redrawing around it keeps the video on screen.
    func monitor(_ s: Space, _ place: String, active: Bool = true) -> MonitorView {
        let key = place + s.id
        if let view = monitors[key] { return view }
        let view = MonitorView(s.preview, active: active)
        monitors[key] = view
        return view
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
        fold()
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
        p.put(monitor(s, "pip"), 1, 1, p.w - 2, height)
        p.chip(s.phase.badge, 12, 12, 122, s.phase.color)
        p.button("↗", p.w - 109, 10, 29, 29, .panel, .warm) { [weak self] in self?.open(s) }.toolTip =
            "Open in alcove"
        if s.canPause || s.phase == .paused {
            p.button(s.phase == .paused ? "▶" : "Ⅱ", p.w - 74, 10, 29, 29, .panel, .warm) { [weak self] in
                self?.togglePause(s)
            }
        }
        p.button("×", p.w - 39, 10, 29, 29, .panel, .warm) { [weak self] in self?.hidePiP() }.toolTip =
            "Close preview"
        if s.pending != nil || s.preview.problem != nil {
            let mask = p.box(10, 48, p.w - 20, height - 58, .night.withAlphaComponent(0.90), 12, nil)
            let words = s.pending == nil ? s.preview.problem ?? s.requestText : s.requestText
            mask.text(words, 14, 13, mask.w - 28, 13, .warm, .medium, center: true, lines: 3)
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

@MainActor final class ReplyField: NSTextField {
    var onSend: () -> Void = {}
    var revision = ""
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        if notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue { onSend() }
    }
}
