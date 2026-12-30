import AlcoveKit
import AppKit

/// The windows a Space can hold, as a short list. Lives in the notch, so choosing one never opens alcove.
@MainActor final class WindowPicker: Pane {
    enum Choice { case screen, window(WindowTarget) }

    /// The agent asking, or nil when the user is adding a Space.
    let request: Space?
    var problem = ""
    var trusted: Bool
    var changed: () -> Void = {}
    var allow: () -> Void = {}
    private(set) var picked: Choice?
    private var rows: [(choice: Choice, view: Pane)] = []
    private var targets: [WindowTarget]?
    private struct DrawnState: Equatable {
        let trusted: Bool
        let size: CGSize
        let ids: [CGWindowID]?
        let names: [String]?
    }
    private var drawn: DrawnState?
    private let list = NSScrollView()
    private let label = NSTextField(labelWithString: "")
    private static let row: CGFloat = 30

    init(_ request: Space?, trusted: Bool? = nil) {
        self.request = request
        self.trusted = trusted ?? App.accessibilityAllowed()
        problem = request?.trouble ?? ""
        if !self.trusted { targets = [] }
        super.init(.panel, radius: 12, border: .edge)
        layer?.masksToBounds = true
        list.drawsBackground = false
        list.hasVerticalScroller = true
        list.scrollerStyle = .overlay
        label.font = font(12)
        label.textColor = .stone
        label.alignment = .center
    }
    required init?(coder: NSCoder) { fatalError() }

    var target: WindowTarget? {
        if case .window(let target) = picked { return target }
        return nil
    }

    /// Windows open and close, so ask again each time the list appears.
    func load(_ spaces: Spaces, trusted: Bool? = nil) {
        self.trusted = trusted ?? App.accessibilityAllowed()
        guard self.trusted else { return show([]) }
        spaces.windows { [weak self] in self?.show($0) }
    }
    func show(_ found: [WindowTarget]) {
        let hadPick = picked != nil
        let oldProblem = problem
        targets = found
        if let old = target { picked = found.first { $0.id == old.id }.map { .window($0) } }
        if picked == nil, let hint = request?.hint, let match = found.first(where: { $0.matches(hint) }) {
            picked = .window(match)
        }
        draw()
        if (picked != nil) != hadPick || problem != oldProblem { changed() }
    }

    func draw() {
        let state = DrawnState(
            trusted: trusted, size: bounds.size,
            ids: targets?.map(\.id), names: targets?.map(\.name))
        if state == drawn && !subviews.isEmpty {
            highlight(animated: false)
            return
        }
        let wasLoading = drawn?.ids == nil && targets != nil
        drawn = state
        subviews.forEach { $0.removeFromSuperview() }
        rows = []
        let choices = (targets ?? []).map { Choice.window($0) } + (request == nil ? [.screen] : [])
        var room = h
        if !trusted {
            // An empty screen needs no permission, so it stays on offer above this.
            room = CGFloat(choices.count) * (Self.row + 6)
            let middle = room + (h - room) / 2
            text(
                "Needs Accessibility to use your windows.", 14, middle - 44, w - 28, 12.5, .stone,
                center: true, lines: 2)
            button("Allow Accessibility", (w - 160) / 2, middle, 160, 30, .raised, .amber) { [weak self] in
                self?.allow()
            }
        }
        guard targets != nil, !choices.isEmpty else {
            guard trusted else { return }
            label.stringValue = targets == nil ? "Finding your windows…" : "No open windows"
            put(label, 12, h / 2 - 9, w - 24, 18)
            return
        }
        put(list, 1, 1, w - 2, room - 2)
        list.wantsLayer = true
        let body = Pane(.clear)
        body.frame = NSRect(x: 0, y: 0, width: w - 2, height: max(room - 2, CGFloat(choices.count) * Self.row + 6))
        for (i, choice) in choices.enumerated() {
            let row = body.box(4, 3 + CGFloat(i) * Self.row, w - 10, Self.row - 2, .clear, 7, nil)
            var name = "Empty screen"
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            if case .window(let target) = choice {
                name = target.name
                icon.image = WindowTarget.cachedIcon(for: target.app) ?? target.app.icon
            } else {
                icon.image = symbolImage("display")
                icon.contentTintColor = .stone
            }
            row.put(icon, 7, 5, 18, 18)
            row.text(name, 32, 5, row.w - 40, 12.5)
            let pick = row.button("", 0, 0, row.w, row.h, .clear, .clear) { [weak self] in self?.pick(choice) }
            pick.setAccessibilityLabel(name)
            pick.toolTip = name
            pick.setAccessibilityRole(.radioButton)
            rows.append((choice, row))
        }
        list.documentView = body
        highlight(animated: false)
        if wasLoading, window?.isVisible == true, !Motion.reduced, let layer = list.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            Motion.configure(fade, duration: 0.16)
            layer.add(fade, forKey: "reveal")
        }
    }
    func pick(_ choice: Choice) {
        picked = choice
        problem = ""
        highlight(animated: window != nil && !Motion.reduced)
        changed()
    }
    /// Arrow keys.
    func step(_ by: Int) {
        guard !rows.isEmpty else { return }
        let now = rows.firstIndex { same($0.choice, picked) }
        pick(rows[min(rows.count - 1, max(0, now.map { $0 + by } ?? 0))].choice)
    }
    private func highlight(animated: Bool) {
        for (choice, view) in rows {
            let on = same(choice, picked)
            let target = (on ? NSColor.mint.withAlphaComponent(0.18) : .clear).cgColor
            if let layer = view.layer, layer.backgroundColor != target {
                if animated {
                    let anim = CABasicAnimation(keyPath: "backgroundColor")
                    anim.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
                    anim.toValue = target
                    Motion.configure(anim, duration: 0.12)
                    layer.add(anim, forKey: "select")
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.backgroundColor = target
                CATransaction.commit()
            }
            view.subviews.last?.setAccessibilityValue(on ? 1 : 0)
            if on { view.scrollToVisible(view.bounds) }
        }
    }
    private func same(_ a: Choice, _ b: Choice?) -> Bool {
        switch (a, b) {
        case (.screen, .screen): return true
        case (.window(let x), .window(let y)): return x.id == y.id
        default: return false
        }
    }
}
