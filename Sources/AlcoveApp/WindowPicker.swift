import AlcoveKit
import AppKit

/// The windows a Space can hold, as a short list. Lives in the notch, so choosing one never opens alcove.
@MainActor final class WindowPicker: Pane {
    enum Choice { case screen, window(WindowTarget) }

    /// The agent asking, or nil when the user is adding a Space.
    let request: Space?
    var problem = ""
    var trusted = AXIsProcessTrusted()
    var changed: () -> Void = {}
    var allow: () -> Void = {}
    private(set) var picked: Choice?
    private var rows: [(choice: Choice, view: Pane)] = []
    private var targets: [WindowTarget]?
    private let list = NSScrollView()
    private let label = NSTextField(labelWithString: "")
    private static let row: CGFloat = 30

    init(_ request: Space?) {
        self.request = request
        problem = request?.trouble ?? ""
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
    func load(_ spaces: Spaces) {
        trusted = AXIsProcessTrusted()
        guard trusted else { return show([]) }
        spaces.windows { [weak self] in self?.show($0) }
    }
    func show(_ found: [WindowTarget]) {
        targets = found
        if let old = target { picked = found.first { $0.id == old.id }.map { .window($0) } }
        if picked == nil, let hint = request?.hint, let match = found.first(where: { $0.matches(hint) }) {
            picked = .window(match)
        }
        draw()
        changed()
    }

    func draw() {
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
        let body = Pane(.clear)
        body.frame = NSRect(x: 0, y: 0, width: w - 2, height: max(room - 2, CGFloat(choices.count) * Self.row + 6))
        for (i, choice) in choices.enumerated() {
            let row = body.box(4, 3 + CGFloat(i) * Self.row, w - 10, Self.row - 2, .clear, 7, nil)
            var name = "Empty screen"
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            if case .window(let target) = choice {
                name = target.name
                icon.image = target.app.icon
            } else {
                icon.image = NSImage(systemSymbolName: "display", accessibilityDescription: nil)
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
        highlight()
    }
    func pick(_ choice: Choice) {
        picked = choice
        problem = ""
        highlight()
        changed()
    }
    /// Arrow keys.
    func step(_ by: Int) {
        guard !rows.isEmpty else { return }
        let now = rows.firstIndex { same($0.choice, picked) }
        pick(rows[min(rows.count - 1, max(0, now.map { $0 + by } ?? 0))].choice)
    }
    private func highlight() {
        for (choice, view) in rows {
            let on = same(choice, picked)
            view.layer?.backgroundColor = (on ? NSColor.mint.withAlphaComponent(0.18) : .clear).cgColor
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
