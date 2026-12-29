import AlcoveKit
import AppKit
import Carbon.HIToolbox

@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let spaces: Spaces
    let updater = Updater()
    private var started = Date()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1190, height: 775),
        styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    var selected: Space?
    var inspected: Space?
    /// The Space whose stop button has been clicked once, and when.
    var arming: (space: Space, at: Date)?
    /// The newest line of the activity list when it was last drawn.
    var newest: Date?
    var island: IslandPanel?
    var pip: NSPanel?
    var pipSpace: Space?
    var expanded = false
    /// Adding a Space in the notch.
    var composing = false
    var picker: WindowPicker?
    var pickerLoaded = false
    /// Set when a shortcut or click opened the panel: the screen to use, and a sign to keep it open.
    var summoned: NSScreen?
    var islandOthers = ""
    var passage: Passage?
    /// The long request the user has read to the end.
    var finishedReading = ""
    var drafts: [String: String] = [:]
    var peek: Space?
    var announced: [String: Int] = [:]
    var monitors: [String: MonitorView] = [:]
    weak var islandNow: NSTextField?
    var reply: ReplyField?
    var islandApprove: (() -> Void)?
    var showTab = !UserDefaults.standard.bool(forKey: "HideSpaceTab")
    var statusItem: NSStatusItem!
    /// The part of the window that scrolls, and the Space it belongs to. Nil for the list.
    var grid: NSScrollView?
    private var drawn: Space?
    private var hotKeys: [EventHotKeyRef] = []
    private var hotHandler: EventHandlerRef?
    private var resize: DispatchWorkItem?
    private var keyMonitor: Any?
    /// Nil in tests, which must not leave anything behind.
    init(memory: UserDefaults? = nil) {
        spaces = Spaces(memory: memory)
        super.init()
    }
    var current: Space? {
        if let selected, spaces.active.contains(where: { $0 === selected }) { return selected }
        return spaces.active.first(where: { $0.pending != nil }) ?? spaces.active.first
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        WindowTarget.limitWaiting()
        window.title = "alcove"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 620)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .night
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("Gallery")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        spaces.changed = { [weak self] in self?.render() }
        updater.changed = { [weak self] in self?.refreshMenu() }
        updater.idle = { [weak self] in
            // Without Accessibility the window opens at launch, so that is not a moment to restart unasked.
            guard let self, spaces.active.isEmpty, !window.isVisible, !window.isMiniaturized, !expanded, permitted[0]
            else { return false }
            // What an agent left behind is only in memory, so give the user time to read it.
            return spaces.listed.allSatisfy { Date().timeIntervalSince($0.log.first?.0 ?? .distantPast) > 60 * 60 }
        }
        spaces.listen()
        menus()
        registerHotkeys()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            if event.type != .keyDown {
                if let self, self.expanded, let clicked = event.window, clicked !== self.island,
                    let island = self.island,
                    !island.covers(clicked.convertPoint(toScreen: event.locationInWindow))
                {
                    self.dismissIsland()
                }
                return event
            }
            guard let self, let source = event.window, !(source.firstResponder is NSTextView),
                source === island || (source === window && window.attachedSheet == nil)
            else { return event }
            if event.keyCode == 53 {
                if expanded {
                    dismissIsland()
                } else if inspected != nil {
                    open()
                } else {
                    return event
                }
                return nil
            }
            if expanded && event.modifierFlags.contains(.control),
                let char = event.charactersIgnoringModifiers,
                let i = Int(char), (1...9).contains(i), i <= spaces.active.count
            {
                selected = spaces.active[i - 1]
                composing = false
                renderIsland()
                return nil
            }
            if expanded, source === island {
                if event.keyCode == 36, event.modifierFlags.contains(.command) {
                    islandApprove?()
                    return nil
                }
                if let by = [125: 1, 126: -1][Int(event.keyCode)] {
                    if let picker, picker.window != nil { picker.step(by) } else { passage?.step(by) }
                    return nil
                }
            }
            guard source === window,
                event.modifierFlags.intersection([.control, .command, .option]).isEmpty,
                let s = keyed
            else { return event }
            switch event.keyCode {
            case 36: open(s)
            case 49:
                selected = s
                toggleIsland()
            case 35: showPiP(s)
            default: return event
            }
            return nil
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshIslandPosition),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)
        // alcove lives in the notch and menu bar. The window appears when there is something to set up.
        // An agent can open alcove, so a missing picture is no reason to interrupt.
        let known = UserDefaults.standard.bool(forKey: "Launched")
        UserDefaults.standard.set(true, forKey: "Launched")
        if known && permitted[0] { render() } else { showWindow() }
        updater.begin()
        started = Date()
    }
    /// Accessibility, then Screen Recording.
    var permitted: [Bool] { permissions() }
    /// Tests replace this, because the answer depends on the Mac.
    var permissions: () -> [Bool] = { [AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()] }
    func windowDidBecomeKey(_ notification: Notification) {
        // The user may be back from System Settings.
        if notification.object as? NSWindow === window { renderWindow() }
    }
    @objc private func refreshIslandPosition() { renderIsland() }
    func applicationWillTerminate(_ notification: Notification) {
        island?.hide()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        spaces.shutdown()
        updater.changed = {}
        updater.drop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        for ref in hotKeys { UnregisterEventHotKey(ref) }
        if let hotHandler { RemoveEventHandler(hotHandler) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // An agent that called while alcove was starting also asked macOS to open it. That is not the user.
        if Date().timeIntervalSince(started) > 2 { showWindow() }
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window {
            window.orderOut(nil)
            window.contentView = nil
            grid = nil
            NSApp.setActivationPolicy(.accessory)
            return false
        }
        if sender === pip {
            hidePiP()
            return false
        }
        return true
    }
    func windowDidResize(_ notification: Notification) {
        guard let sender = notification.object as? NSWindow, sender === window || sender === pip else {
            return
        }
        resize?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if sender === self?.window { self?.renderWindow() } else { self?.renderPiP() }
        }
        resize = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: item)
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) { renderIsland() }
    func showWindow() {
        // In the Dock and app switcher only while its window is open.
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        render()
    }
    func open(_ s: Space? = nil) {
        inspected = s
        if let s { selected = s }
        fold()
        showWindow()
    }
    /// Every option, in the main window. The notch has the short version.
    func newSpace(_ request: Space? = nil, chosen: WindowTarget? = nil) {
        guard window.attachedSheet == nil else { return showWindow() }
        if request == nil { open() } else { showWindow() }
        SetupPanel(spaces, request: request, chosen: chosen).show(on: window)
    }
    /// A Space that has left the list must not come back on a key press.
    func letGo() {
        if let s = inspected, !spaces.listed.contains(where: { $0 === s }) { inspected = nil }
        if let s = selected, !spaces.listed.contains(where: { $0 === s }) { selected = nil }
    }
    func render() {
        letGo()
        refreshMenu()
        if window.isVisible && !window.isMiniaturized { renderWindow() }
        renderIsland()
        renderPiP()
    }
    func windowDidDeminiaturize(_ notification: Notification) { render() }
    func renderWindow() {
        guard window.isVisible, !window.isMiniaturized else { return }
        if let button = ActionButton.pressed, button.window === window {
            button.released = { [weak self] in self?.renderWindow() }
            return
        }
        let size = window.contentLayoutRect.size
        let h = window.contentView?.bounds.height ?? (size.height + 28)
        guard size.width > 0, h > 0 else { return }
        let root: Pane
        if let existing = window.contentView as? Pane {
            root = existing
        } else {
            root = Pane()
            window.contentView = root
        }
        let offset = drawn === inspected ? grid?.contentView.bounds.origin.y ?? 0 : 0
        grid = nil
        drawn = inspected
        for view in root.subviews { view.removeFromSuperview() }
        if let inspected { detail(root, inspected, offset) } else { gallery(root, offset) }
    }
    func review(_ s: Space) {
        guard let pending = s.pending else {
            open(s)
            return
        }
        if case .start = pending {
            newSpace(s)
            return
        }
        showWindow()
        guard window.attachedSheet == nil else { return }
        let revision = s.access.revision
        let alert = NSAlert()
        alert.messageText = s.title + "  ·  " + s.agent
        let answer = NSTextField()
        let question = s.phase == .waiting
        if question {
            answer.frame = NSRect(x: 0, y: 0, width: 420, height: 32)
            answer.placeholderString = "Reply to this agent"
            alert.accessoryView = answer
        }
        let details = s.requestText
        if details.count > 350 && !question {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 190))
            let text = NSTextView(frame: scroll.bounds)
            text.string = details
            text.isEditable = false
            text.isVerticallyResizable = true
            text.textContainer?.widthTracksTextView = true
            scroll.documentView = text
            scroll.hasVerticalScroller = true
            alert.accessoryView = scroll
            alert.informativeText = "Scroll to the end to approve."
        } else {
            alert.informativeText = details
        }
        // Return must never approve. It only sends a reply.
        alert.addButton(withTitle: question ? "Reply" : "Approve").keyEquivalent = question ? "\r" : ""
        alert.addButton(withTitle: question ? "Do not answer" : "Deny").keyEquivalent = ""
        alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = question ? answer : alert.buttons[1]
        let watching = (alert.accessoryView as? NSScrollView).map { Self.enable(alert.buttons[0], afterReading: $0) }
        alert.beginSheetModal(for: window) { [weak self] response in
            if let watching { NotificationCenter.default.removeObserver(watching) }
            guard s.access.revision == revision, response != .alertThirdButtonReturn else { return }
            let text = answer.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let allow = response == .alertFirstButtonReturn
            // An empty reply tells the agent nothing. Ask again.
            if question && allow && text.isEmpty {
                DispatchQueue.main.async { self?.review(s) }
                return
            }
            self?.spaces.decide(s, allow: allow, answer: text)
        }
    }
    /// Never approve what has not been shown in full.
    static func enable(_ approve: NSButton, afterReading scroll: NSScrollView) -> NSObjectProtocol {
        let text = scroll.documentView as? NSTextView
        // Its real height, which is otherwise only worked out while drawing.
        if let box = text?.textContainer { text?.layoutManager?.ensureLayout(for: box) }
        text?.sizeToFit()
        let check = {
            let end = scroll.documentVisibleRect.maxY >= (scroll.documentView?.frame.height ?? 0) - 4
            approve.isEnabled = approve.isEnabled || end
        }
        approve.isEnabled = false
        check()
        scroll.contentView.postsBoundsChangedNotifications = true
        return NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil
        ) { _ in MainActor.assumeIsolated(check) }
    }
    func stop(_ s: Space) {
        if s.phase == .unavailable {
            open(s)
            guard window.attachedSheet == nil else { return }
            let warning = NSAlert()
            warning.messageText = "Disconnect without restoring the window?"
            warning.informativeText = "macOS will reposition remaining windows. No apps will be closed."
            warning.addButton(withTitle: "Retry cleanup")
            warning.addButton(withTitle: "Disconnect")
            warning.addButton(withTitle: "Cancel")
            warning.beginSheetModal(for: window) { [weak self] value in
                if value != .alertThirdButtonReturn {
                    self?.spaces.stopByUser(s, force: value == .alertSecondButtonReturn)
                }
            }
        } else {
            spaces.stopByUser(s)
        }
    }
    private func menus() {
        let bar = NSMenu()
        let file = NSMenu(title: "alcove")
        file.addItem(MenuAction("New Space…", "n") { [weak self] in self?.newSpace() })
        file.addItem(MenuAction("All Spaces", "o") { [weak self] in self?.open() })
        file.addItem(.separator())
        file.addItem(
            withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(
            withTitle: "Quit alcove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let first = NSMenuItem()
        bar.addItem(first)
        first.submenu = file
        let edit = NSMenu(title: "Edit")
        for (key, title, action) in [
            ("z", "Undo", "undo:"), ("x", "Cut", "cut:"), ("c", "Copy", "copy:"), ("v", "Paste", "paste:"),
            ("a", "Select All", "selectAll:"),
        ] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let second = NSMenuItem()
        bar.addItem(second)
        second.submenu = edit
        NSApp.mainMenu = bar
    }
    func refreshMenu() {
        let menu = NSMenu()
        let attention = spaces.active.contains { $0.pending != nil || $0.phase == .unavailable }
        statusItem.button?.image = Brand.menuIcon(attention: attention)
        statusItem.button?.toolTip = "alcove  ·  \(spaces.active.count) Spaces"
        menu.addItem(withTitle: "alcove   /   This Mac", action: nil, keyEquivalent: "")
        for s in spaces.active {
            menu.addItem(MenuAction("\(s.title)    \(s.phase.badge)") { [weak self] in self?.open(s) })
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction("Open in the Notch     ⌥Space") { [weak self] in self?.toggleIsland() })
        if let s = current {
            menu.addItem(MenuAction("Open PiP for \(s.title)     ⌥P") { [weak self] in self?.showPiP(s) })
        }
        menu.addItem(
            MenuAction(showTab ? "Hide the Notch Tab" : "Show the Notch Tab") { [weak self] in
                guard let self else { return }
                showTab.toggle()
                UserDefaults.standard.set(!showTab, forKey: "HideSpaceTab")
                renderIsland()
                refreshMenu()
            })
        menu.addItem(MenuAction("New Space…", "n") { [weak self] in self?.compose() })
        menu.addItem(
            MenuAction("Pause all agents") { [weak self] in
                self?.spaces.pauseAll()
            })
        let ask = MenuAction("Ask Me Before Agents Change Anything") { [weak self] in
            guard let self else { return }
            spaces.askFirst.toggle()
            UserDefaults.standard.set(spaces.askFirst, forKey: "AskFirst")
            refreshMenu()
        }
        ask.state = spaces.askFirst ? .on : .off
        menu.addItem(ask)
        let pictures = MenuAction("Let Agents Take Pictures") { [weak self] in
            guard let self else { return }
            spaces.noPictures.toggle()
            UserDefaults.standard.set(spaces.noPictures, forKey: "NoPictures")
            refreshMenu()
        }
        pictures.state = spaces.noPictures ? .off : .on
        menu.addItem(pictures)
        menu.addItem(MenuAction("Resource use…") { [weak self] in self?.resourceUse() })
        menu.addItem(
            MenuAction(updater.ready.map { "Update to \($0.version)…" } ?? "Check for Updates…") { [weak self] in
                self?.update()
            })
        menu.addItem(MenuAction("Open alcove", "o") { [weak self] in self?.open() })
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit alcove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }
    private func update() {
        Task {
            let said =
                if let ready = updater.ready { "alcove \(ready.version) is ready." } else { await updater.check() }
            let alert = NSAlert()
            alert.messageText = said
            if updater.ready != nil {
                alert.informativeText =
                    "alcove closes and opens again."
                    + (spaces.active.isEmpty ? "" : " Running Spaces end, and their windows come back.")
                    + " If you wait, it does this by itself when no Space is in use."
                alert.addButton(withTitle: "Update Now")
                alert.addButton(withTitle: "Later")
            }
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            do { try updater.install() } catch {
                let failed = NSAlert()
                failed.messageText = "alcove could not be updated."
                failed.informativeText = (error as? Problem)?.description ?? error.localizedDescription
                failed.runModal()
            }
        }
    }
    // Snapshot on demand. There is no diagnostics timer or per-frame counter.
    private func resourceUse() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let memory =
            status == KERN_SUCCESS
            ? String(format: "%.1f MiB", Double(info.phys_footprint) / 1_048_576) : "Unavailable"
        let streams = spaces.active.compactMap { space in
            space.preview.streamLabel.map { space.title + "   " + $0 }
        }
        let alert = NSAlert()
        alert.messageText = "alcove   ·   " + memory
        alert.informativeText =
            ([
                "App memory footprint excludes other apps, agents and WindowServer.",
                "\(spaces.active.filter { $0.display != nil }.count) displays   ·   \(streams.count) capture streams",
            ] + streams).joined(separator: "\n\n")
        alert.runModal()
    }
    private func registerHotkeys() {
        var type = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var key = EventHotKeyID()
                guard let event,
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                    key.signature == 0x414c_4356
                else { return OSStatus(eventNotHandledErr) }
                let id = key.id
                DispatchQueue.main.async {
                    guard let app = NSApp.delegate as? App else { return }
                    if id == 1 { app.toggleIsland() } else if let s = app.current { app.showPiP(s) }
                }
                return noErr
            }, 1, &type, nil, &hotHandler)
        for (i, key) in [kVK_Space, kVK_ANSI_P].enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x414c_4356, id: UInt32(i + 1))
            if RegisterEventHotKey(UInt32(key), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &ref)
                == noErr,
                let ref
            {
                hotKeys.append(ref)
            }
        }
    }
}
