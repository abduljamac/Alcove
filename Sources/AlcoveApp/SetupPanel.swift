import AlcoveKit
import AppKit

@MainActor final class SetupPanel {
    private let sheet = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled, .closable],
        backing: .buffered, defer: false)
    private let spaces: Spaces
    private let request: Space?
    private var setup: Setup
    private let name = NSTextField()
    private let task = NSTextField()
    private let mode = NSPopUpButton()
    private let scale = NSPopUpButton()
    private let targets = NSPopUpButton()
    private let idle = NSPopUpButton()
    private let maximum = NSPopUpButton()
    private let snapshots = NSButton(checkboxWithTitle: "Let the agent take pictures of the window", target: nil, action: nil)
    private let confirm = NSButton(
        checkboxWithTitle: "Ask me before the agent changes anything", target: nil, action: nil)
    private let finish = NSButton(
        checkboxWithTitle: "Give the window back when the agent finishes", target: nil, action: nil)
    private let warning = NSTextField(wrappingLabelWithString: "")
    private var windows = [WindowTarget]()
    private var loading = false
    private var chosen: CGWindowID?
    init(_ spaces: Spaces, request: Space?, chosen: WindowTarget? = nil) {
        self.spaces = spaces
        self.chosen = chosen?.id
        self.request = request
        setup = request?.setup ?? Setup()
        sheet.title = "New Space"
        sheet.titlebarAppearsTransparent = true
        sheet.backgroundColor = .panel
        sheet.isReleasedWhenClosed = false
        name.stringValue = setup.name
        name.placeholderString = "Named after the window if left empty"
        name.isEditable = request == nil
        task.stringValue = setup.task
        task.isEditable = request == nil
        task.placeholderString = "Optional. What will the agent work on?"
        task.cell?.wraps = true
        task.toolTip = setup.task
        for field in [name, task] {
            field.font = font(15)
            field.backgroundColor = .surface
            field.textColor = .warm
            field.isBezeled = true
            field.bezelStyle = .roundedBezel
        }
        for popup in [mode, scale, targets, idle, maximum] {
            popup.controlSize = .large
            popup.font = font(14)
        }
        mode.addItems(withTitles: ["Fit the window"] + Mode.all.map(\.title))
        scale.addItems(withTitles: ["1×  ·  Low memory", "2×  ·  Retina"])
        idle.addItems(withTitles: ["30 minutes", "1 hour", "2 hours", "Never"])
        maximum.addItems(withTitles: ["1 hour", "2 hours", "4 hours", "Never"])
        idle.selectItem(at: 2)
        maximum.selectItem(at: 3)
        confirm.state = setup.confirm ? .on : .off
        snapshots.state = setup.snapshots ? .on : .off
        // The menu decides for every agent, so a Space cannot be looser.
        for (box, fixed, state) in [(confirm, spaces.askFirst, NSControl.StateValue.on), (snapshots, spaces.noPictures, .off)]
        where fixed {
            box.state = state
            box.isEnabled = false
            box.toolTip = "Set for every agent in alcove’s menu"
        }
        finish.state = setup.autoStop ? .on : .off
        warning.textColor = .coral
        warning.font = font(12)
    }
    func show(on parent: NSWindow) {
        draw()
        parent.beginSheet(sheet) { [self] _ in
            sheet.orderOut(nil)
            sheet.contentView = nil
        }
    }
    private func close() { sheet.sheetParent?.endSheet(sheet) }
    private func refreshTargets() {
        let old = targets.title
        let none = request == nil ? "No window, screen only" : "Choose a window…"
        windows.removeAll()
        targets.removeAllItems()
        targets.addItem(withTitle: none)
        targets.isEnabled = AXIsProcessTrusted()
        guard targets.isEnabled else { return }
        loading = true
        spaces.windows { [weak self] list in
            guard let self else { return }
            loading = false
            windows = list
            for window in list { targets.addItem(withTitle: "\(window.name)  (#\(window.id))") }
            if let i = list.firstIndex(where: { $0.id == self.chosen }) {
                targets.selectItem(at: i + 1)
                chosen = nil
            } else if targets.itemTitles.contains(old) {
                targets.selectItem(withTitle: old)
            } else if let i = list.firstIndex(where: { $0.matches(self.request?.hint ?? "") }) {
                targets.selectItem(at: i + 1)
            }
        }
    }
    private func draw() {
        let p = Pane(.panel)
        sheet.contentView = p
        let w: CGFloat = 432
        p.text(request == nil ? "New Space" : "\(setup.name) \(request!.headline)", 24, 14, w, 21, .warm, .semibold)
        p.text(request?.agent ?? "Give an agent one of your windows, or just add a screen.", 24, 46, w, 12.5, .stone)

        p.text("Window", 24, 78, 200, 12, .stone)
        p.put(targets, 21, 96, 353, 32)
        p.button("Refresh", 378, 97, 78, 30) { [weak self] in self?.refreshTargets() }
        if !AXIsProcessTrusted() {
            p.button("Allow Accessibility to choose a window", 24, 132, 290, 26, .raised, .amber) { privacy(false) }
        } else {
            p.text("The agent can read and use this window. Your apps and logins are shared.", 24, 134, w, 12, .stone)
        }
        p.text("Name", 24, 168, 200, 12, .stone)
        p.put(name, 24, 186, w, 32)
        p.text("Task", 24, 230, 200, 12, .stone)
        p.put(task, 24, 248, w, 48)

        for (i, (title, popup)) in [
            ("Resolution", mode), ("Scaling", scale), ("Stop when idle for", idle), ("Stop after", maximum),
        ].enumerated() {
            let x: CGFloat = i % 2 == 0 ? 24 : 246
            let y: CGFloat = i < 2 ? 310 : 370
            p.text(title, x, y, 200, 12, .stone)
            p.put(popup, x - 3, y + 17, 216, 32)
        }
        p.put(confirm, 24, 434, w, 20)
        p.put(snapshots, 24, 460, w, 20)
        p.put(finish, 24, 486, w, 20)
        p.put(warning, 24, 512, w, 32)
        p.button("Cancel", 24, 550, 90, 34) { [weak self] in self?.close() }.keyEquivalent = "\u{1b}"
        p.button("Start Space", 326, 550, 130, 34, .mint, .night) { [weak self] in self?.start() }
            .keyEquivalent = "\r"
        refreshTargets()
        if request == nil { sheet.makeFirstResponder(name) }
    }
    private func start() {
        // The list loads in the background. Never read "nothing chosen" from an unfinished list.
        guard !loading else {
            warning.stringValue = "Still finding your windows. Try again in a moment."
            return
        }
        let i = targets.indexOfSelectedItem - 1
        setup.target = windows.indices.contains(i) ? windows[i] : nil
        guard request == nil || setup.target != nil else {
            warning.stringValue = "Choose a window for this agent."
            return
        }
        let typed = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        setup.name = typed.isEmpty ? spaces.freeName(for: setup.target) : typed
        setup.task = task.stringValue
        if mode.indexOfSelectedItem > 0 {
            setup.mode = Mode.all[mode.indexOfSelectedItem - 1]
        } else if let size = setup.target?.size {
            setup.mode = .fitting(width: size.width, height: size.height)
        }
        setup.scale = scale.indexOfSelectedItem + 1
        setup.confirm = confirm.state == .on
        setup.snapshots = snapshots.state == .on
        setup.autoStop = finish.state == .on
        setup.idle = [30, 60, 120, 0][idle.indexOfSelectedItem]
        setup.maximum = [60, 120, 240, 0][maximum.indexOfSelectedItem]
        do {
            try spaces.create(setup, requested: request)
            close()
        } catch { warning.stringValue = String(describing: error) }
    }
}
