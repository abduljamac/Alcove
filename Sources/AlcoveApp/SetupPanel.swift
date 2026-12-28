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
    private let snapshots = NSButton(checkboxWithTitle: "Allow window snapshots", target: nil, action: nil)
    private let confirm = NSButton(
        checkboxWithTitle: "Ask me before each press or text change", target: nil, action: nil)
    private let finish = NSButton(
        checkboxWithTitle: "Restore window and stop when the task finishes", target: nil, action: nil)
    private let warning = NSTextField(wrappingLabelWithString: "")
    private var windows = [WindowTarget]()
    init(_ spaces: Spaces, request: Space?) {
        self.spaces = spaces
        self.request = request
        setup = request?.setup ?? Setup()
        sheet.title = "New Space"
        sheet.titlebarAppearsTransparent = true
        sheet.backgroundColor = .panel
        sheet.isReleasedWhenClosed = false
        name.stringValue = setup.name
        name.placeholderString = "e.g. Research"
        name.isEditable = request == nil
        task.stringValue = setup.task
        task.isEditable = request == nil
        task.placeholderString = "What will the agent work on?"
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
        mode.addItems(withTitles: Mode.all.map(\.title))
        scale.addItems(withTitles: ["1×  ·  Low memory", "2×  ·  Retina"])
        idle.addItems(withTitles: ["15 minutes", "30 minutes", "1 hour", "Never"])
        maximum.addItems(withTitles: ["1 hour", "2 hours", "4 hours", "Never"])
        idle.selectItem(at: 1)
        maximum.selectItem(at: 1)
        confirm.state = .on
        finish.state = .on
        warning.textColor = .coral
        warning.font = font(12)
    }
    func show(on parent: NSWindow) {
        draw(0)
        parent.beginSheet(sheet) { [self] _ in
            sheet.orderOut(nil)
            sheet.contentView = nil
        }
    }
    private func close() { sheet.sheetParent?.endSheet(sheet) }
    private func refreshTargets() {
        let old = targets.title
        windows.removeAll()
        targets.removeAllItems()
        targets.addItem(withTitle: request == nil ? "Virtual screen only" : "Select a window…")
        targets.isEnabled = AXIsProcessTrusted()
        guard targets.isEnabled else { return }
        let used = Set(spaces.active.compactMap { $0.setup.target?.id })
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = WindowTarget.available().filter { !used.contains($0.id) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                windows = list
                targets.removeAllItems()
                targets.addItem(withTitle: request == nil ? "Virtual screen only" : "Select a window…")
                for window in list { targets.addItem(withTitle: "\(window.name)  (#\(window.id))") }
                if targets.itemTitles.contains(old) { targets.selectItem(withTitle: old) }
            }
        }
    }
    private func draw(_ step: Int) {
        let p = Pane(.panel)
        sheet.contentView = p
        warning.stringValue = ""
        p.chip("0\(step+1)", 24, 16, 34, .mint)
        p.text(["Set the desktop", "Assign the work", "Review & start"][step], 69, 12, 360, 23, .warm, .semibold)
        p.put(warning, 24, 470, 432, 34)
        p.button(step == 0 ? "Cancel" : "Back", 24, 514, 90, 36, .raised, .warm) { [weak self] in
            if step == 0 { self?.close() } else { self?.draw(step - 1) }
        }
        let next = p.button(
            ["Continue  →", "Review Space  →", "＋  Start Space"][step], 294, 514, 162, 36,
            step == 2 ? .mint : .warm, .night
        ) { [weak self] in
            self?.advance(step)
        }
        next.keyEquivalent = "\r"
        switch step {
        case 0:
            p.text("This Mac    /    Your existing login", 24, 63, 432, 12, .stone, mono: true)
            p.text("Space name", 24, 107, 432, 13, .stone)
            p.put(name, 24, 131, 432, 36)
            p.text("Resolution", 24, 190, 220, 13, .stone)
            p.put(mode, 21, 212, 216, 36)
            p.text("Scaling", 246, 190, 205, 13, .stone)
            p.put(scale, 243, 212, 216, 36)
            let strip = p.box(24, 276, 432, 114, .surface, 12, nil)
            for i in 0...1 {
                let x = CGFloat(i * 210 + 12)
                let tile = strip.box(
                    x, 12, 198, 90, i == 1 ? .mint.withAlphaComponent(0.08) : .raised, 9, i == 1 ? .mint : .edge)
                let image = NSImageView()
                image.image = NSImage(
                    systemSymbolName: i == 0 ? "laptopcomputer" : "display", accessibilityDescription: nil)
                image.contentTintColor = i == 1 ? .mint : .stone
                image.imageScaling = .scaleProportionallyUpOrDown
                tile.put(image, 80, 16, 38, 30)
                tile.text(
                    i == 0 ? "Your screen" : "New Space", 6, 57, 186, 12, i == 1 ? .mint : .stone, center: true)
            }
            p.text(
                "Virtual monitors are experimental on macOS. At 2×, the display has four times as many pixels.",
                24, 409, 432, 13, .amber, lines: 3)
            if request == nil { sheet.makeFirstResponder(name) }
        case 1:
            p.text(
                request?.agent ?? "Attach an existing agent via MCP or the CLI", 24, 58, 432, 13, .mint, .medium)
            p.text("Task", 24, 94, 432, 12, .stone)
            p.put(task, 24, 114, 432, 58)
            p.text("Existing app window", 24, 186, 340, 12, .stone)
            p.put(targets, 21, 206, 353, 35)
            p.button("Refresh", 378, 207, 78, 32) { [weak self] in self?.draw(1) }
            refreshTargets()
            if !AXIsProcessTrusted() {
                p.button("Allow Accessibility, then refresh", 24, 246, 285, 28, .raised, .amber) { privacy(false) }
            } else {
                p.text("Use a spare window. Its content will be shared with the agent.", 24, 249, 435, 12, .stone)
            }
            p.text("Idle timeout", 24, 285, 190, 12, .stone)
            p.text("Maximum duration", 246, 285, 200, 12, .stone)
            p.put(idle, 21, 303, 216, 36)
            p.put(maximum, 243, 303, 216, 36)
            p.put(confirm, 24, 355, 430, 22)
            p.put(snapshots, 24, 388, 430, 22)
            p.put(finish, 24, 421, 432, 22)
        default:
            p.text(setup.name, 24, 63, 432, 21, .warm, .semibold)
            let fields = [
                ("Display", "\(setup.mode.title)  ·  \(setup.scale)×"),
                ("Agent", request?.agent ?? "Connect after start"),
                ("Window", targets.title),
                ("Lifetime", "Idle \(idle.title.lowercased())  ·  Max \(maximum.title.lowercased())"),
                (
                    "Agent access",
                    setup.target == nil
                        ? "None"
                        : (setup.confirm ? "Review each action" : "Automatic actions")
                            + (setup.snapshots ? " + images" : " · no images")
                ),
            ]
            for (i, pair) in fields.enumerated() {
                let y = 110 + CGFloat(i) * 32
                p.text(pair.0, 24, y, 113, 12, .stone)
                p.text(pair.1, 139, y, 317, 13, i == 4 ? .mint : .warm)
            }
            let notice = p.box(24, 281, 432, 110, .surface)
            let body =
                setup.target == nil
                ? "This Space is a monitor only. Select a window to enable agent access."
                : "The agent can read accessible content in this window. Apps, files and logins are shared. Some apps may take focus. Use only with a trusted agent."
            notice.text(body, 15, 15, 402, 13, .warm, lines: 4)
            notice.text("On stop, Alcove keeps apps open and restores the window.", 15, 83, 402, 12, .stone)
            if !CGPreflightScreenCaptureAccess() {
                p.button("Allow Screen Recording for previews", 24, 409, 278, 34, .raised, .amber) {
                    privacy(true)
                }
            } else {
                p.text("Screen Recording available", 24, 418, 425, 13, .mint)
            }
        }
    }
    private func advance(_ step: Int) {
        if step == 0 {
            setup.name = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !setup.name.isEmpty else {
                warning.stringValue = "Enter a Space name."
                return
            }
            setup.mode = Mode.all[mode.indexOfSelectedItem]
            setup.scale = scale.indexOfSelectedItem + 1
            draw(1)
        } else if step == 1 {
            let i = targets.indexOfSelectedItem - 1
            setup.target = windows.indices.contains(i) ? windows[i] : nil
            if request != nil && setup.target == nil {
                warning.stringValue = "Select a window for this agent."
                return
            }
            setup.task = task.stringValue
            setup.confirm = confirm.state == .on
            setup.snapshots = snapshots.state == .on
            setup.autoStop = finish.state == .on
            setup.idle = [15, 30, 60, 0][idle.indexOfSelectedItem]
            setup.maximum = [60, 120, 240, 0][maximum.indexOfSelectedItem]
            draw(2)
        } else {
            do {
                try spaces.create(setup, requested: request)
                close()
            } catch { warning.stringValue = String(describing: error) }
        }
    }
}
