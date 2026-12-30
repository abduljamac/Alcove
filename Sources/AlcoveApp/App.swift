import AlcoveKit
import AppKit
import Carbon.HIToolbox

@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let spaces: Spaces
    let updater = Updater()
    private var started = Date()
    var selected: Space?
    /// Looking at what has ended, and the one the user picked there.
    var browsing = false
    var reading: Space?
    /// The notch opened by itself.
    var unasked = false
    /// The live picture is offered once, after the permission that agents cannot do without.
    var offering = false
    /// That list, so that redrawing it keeps its place.
    weak var past: NSScrollView?
    /// The Space whose window will not come back, while the user is asked whether to leave it.
    var parting: Space?
    /// Waits for the user to come back from System Settings.
    var settling: Timer?
    /// Tests replace this, because it opens System Settings.
    var openSettings: @MainActor (Bool) -> Void = privacy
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
    var statusItem: NSStatusItem?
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
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        spaces.changed = { [weak self] in self?.render() }
        updater.changed = { [weak self] in self?.refreshMenu() }
        updater.idle = { [weak self] in
            // Without Accessibility the notch opens at launch, so that is not a moment to restart unasked.
            guard let self, spaces.active.isEmpty, !expanded, permitted[0] else { return false }
            // What an agent left behind is only in memory, so give the user time to read it.
            return spaces.listed.allSatisfy { Date().timeIntervalSince($0.at) > 60 * 60 }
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
            guard let self, expanded, let source = event.window, source === island,
                !(source.firstResponder is NSTextView)
            else { return event }
            if event.keyCode == 53 {
                dismissIsland()
                return nil
            }
            if event.modifierFlags.contains(.control),
                let char = event.charactersIgnoringModifiers,
                let i = Int(char), (1...9).contains(i), i <= spaces.active.count
            {
                selected = spaces.active[i - 1]
                composing = false
                browsing = false
                renderIsland()
                return nil
            }
            if event.keyCode == 36, event.modifierFlags.contains(.command) {
                islandApprove?()
                return nil
            }
            if let by = [125: 1, 126: -1][Int(event.keyCode)] {
                if browsing {
                    stepHome(by)
                } else if let picker, picker.window != nil {
                    picker.step(by)
                } else {
                    passage?.step(by)
                }
                return nil
            }
            return event
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshIslandPosition),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)
        // The notch opens by itself only when there is something to set up, and once to say hello.
        // An agent can open alcove, so a missing picture is no reason to interrupt.
        let known = UserDefaults.standard.bool(forKey: "Launched")
        UserDefaults.standard.set(true, forKey: "Launched")
        Self.primePermissions()
        refreshMenu()
        offering = !known
        if known && need == nil { renderIsland() } else { browse(quietly: true) }
        updater.begin()
        started = Date()
    }
    /// Accessibility, then Screen Recording.
    var permitted: [Bool] { permissions() }
    /// Tests replace this, because the answer depends on the Mac.
    var permissions: () -> [Bool] = { [App.accessibilityAllowed(), App.screenCaptureAllowed()] }

    private static var cachedAccessibility: (value: Bool, at: TimeInterval)?
    private static var refreshingAccessibility = false
    /// `AXIsProcessTrusted()` performs synchronous TCC IPC (~5–15 ms when cold). Serve a cached
    /// result during animation frames and refresh off the main thread once stale.
    static func accessibilityAllowed() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cachedAccessibility {
            if now - cached.at >= 1.5 && !refreshingAccessibility {
                refreshingAccessibility = true
                DispatchQueue.global(qos: .utility).async {
                    let trusted = AXIsProcessTrusted()
                    let updated = ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async {
                        cachedAccessibility = (trusted, updated)
                        refreshingAccessibility = false
                    }
                }
            }
            return cached.value
        }
        let trusted = AXIsProcessTrusted()
        cachedAccessibility = (trusted, now)
        return trusted
    }

    private static var cachedCapture: (value: Bool, at: TimeInterval)?
    /// `CGPreflightScreenCaptureAccess()` blocks for ~10–15 ms per call and is not cached by macOS.
    /// Cache positive results for the process lifetime (revoking restarts the app) and negative results
    /// briefly so back-to-back reads during `⌥Space` never stall an animation frame.
    static func screenCaptureAllowed() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cachedCapture {
            if cached.value || now - cached.at < 0.9 { return cached.value }
        }
        let allowed = CGPreflightScreenCaptureAccess()
        cachedCapture = (allowed, now)
        return allowed
    }
    private static func primePermissions() {
        let needAccessibility = cachedAccessibility == nil
        let needCapture = cachedCapture == nil
        guard needAccessibility || needCapture else { return }
        DispatchQueue.global(qos: .utility).async {
            let trusted = needAccessibility ? AXIsProcessTrusted() : nil
            let capture = needCapture ? CGPreflightScreenCaptureAccess() : nil
            let now = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                if let trusted, cachedAccessibility == nil { cachedAccessibility = (trusted, now) }
                if let capture, cachedCapture == nil || capture { cachedCapture = (capture, now) }
            }
        }
    }
    @objc private func refreshIslandPosition() { renderIsland() }
    func applicationWillTerminate(_ notification: Notification) {
        island?.hide()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        settling?.invalidate()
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
        if Date().timeIntervalSince(started) > 2, !expanded || summoned == nil { toggleIsland() }
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === pip {
            hidePiP(animated: true)
            return false
        }
        return true
    }
    func windowDidResize(_ notification: Notification) {
        guard let sender = notification.object as? NSWindow, sender === pip else { return }
        resize?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.renderPiP() }
        resize = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: item)
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) { renderIsland() }
    func render() {
        refreshMenu()
        renderIsland()
        renderPiP()
    }
    /// Never seen, because alcove is not in the Dock. It gives the notch its keyboard shortcuts.
    private func menus() {
        let bar = NSMenu()
        let file = NSMenu(title: "alcove")
        file.addItem(MenuAction("New Space", "n") { [weak self] in self?.compose() })
        file.addItem(MenuAction("Close", "w") { [weak self] in self?.dismissIsland() })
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
        // Tests have no menu bar.
        guard let statusItem else { return }
        let asks = spaces.active.contains { $0.pending != nil || $0.phase == .unavailable }
        statusItem.button?.image = Brand.menuIcon(attention: asks || need != nil)
        statusItem.button?.toolTip = "alcove"
        statusItem.menu = makeMenu()
    }
    /// What is going on, what you can do about it, what you rarely change, and the rest.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        if let need {
            let title = need == .accessibility ? "Allow Accessibility…" : "Agents Cannot Reach alcove…"
            menu.addItem(MenuAction(title) { [weak self] in self?.browse() })
            menu.addItem(.separator())
        }
        let active = spaces.active
        for s in active {
            let item = MenuAction(s.title) { [weak self] in self?.show(s) }
            item.badge = NSMenuItemBadge(string: s.phase.rawValue)
            menu.addItem(item)
        }
        if !active.isEmpty { menu.addItem(.separator()) }

        // These two work everywhere, so the menu only says what they are.
        menu.addItem(MenuAction("Open alcove", " ", .option) { [weak self] in self?.toggleIsland() })
        if let s = current, s.display != nil {
            let title = "Picture in Picture" + (active.count > 1 ? ": " + s.title : "")
            menu.addItem(MenuAction(title, "p", .option) { [weak self] in self?.showPiP(s) })
        }
        menu.addItem(MenuAction("New Space", "n") { [weak self] in self?.compose() })
        if active.contains(where: { $0.access.owner != nil && ($0.canPause || $0.phase == .starting) }) {
            menu.addItem(MenuAction("Pause All Agents") { [weak self] in self?.spaces.pauseAll() })
        }
        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settings.submenu = settingsMenu()
        menu.addItem(settings)
        menu.addItem(
            MenuAction(updater.ready.map { "Update to \($0.version)…" } ?? "Check for Updates…") { [weak self] in
                self?.update()
            })
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit alcove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }
    private func settingsMenu() -> NSMenu {
        let menu = NSMenu()
        func toggle(_ title: String, _ on: Bool, _ flip: @escaping (App) -> Void) {
            let item = MenuAction(title) { [weak self] in
                guard let self else { return }
                flip(self)
                refreshMenu()
            }
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        toggle("Ask Me Before Agents Change Anything", spaces.askFirst) {
            $0.spaces.askFirst.toggle()
            UserDefaults.standard.set($0.spaces.askFirst, forKey: "AskFirst")
        }
        toggle("Let Agents Take Pictures", !spaces.noPictures) {
            $0.spaces.noPictures.toggle()
            UserDefaults.standard.set($0.spaces.noPictures, forKey: "NoPictures")
        }
        toggle("Show the Tab at the Notch", showTab) {
            $0.showTab.toggle()
            UserDefaults.standard.set(!$0.showTab, forKey: "HideSpaceTab")
            $0.renderIsland()
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction("Resource Use…") { [weak self] in self?.resourceUse() })
        return menu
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
        NSApp.activate()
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
