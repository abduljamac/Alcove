import AlcoveKit
import AppKit
import DisplayBridge
import ScreenCaptureKit
import UniformTypeIdentifiers
import os

private func attr(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
    return value
}
private func string(_ node: AXUIElement, _ key: String) -> String {
    (attr(node, key) as? String).map { String($0.prefix(300)) } ?? ""
}
/// The window itself is gone or has moved. Unlike a changed control, the agent cannot recover from this.
struct WindowLost: Error, CustomStringConvertible { let description: String }

private func rect(_ element: AXUIElement) -> CGRect? {
    var position = CGPoint.zero
    var size = CGSize.zero
    guard let p = attr(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
        let s = attr(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
        AXValueGetValue(p as! AXValue, .cgPoint, &position),
        AXValueGetValue(s as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: position, size: size)
}

/// Closes whenever the user steps in. Changes happen on another thread, which looks here just before each
/// one, so whatever was allowed before that moment no longer goes through.
final class Gate: Sendable {
    private let closed = OSAllocatedUnfairLock(initialState: 0)
    func close() { closed.withLock { $0 += 1 } }
    /// True until the next time the gate closes.
    func pass() -> @Sendable () -> Bool {
        let now = closed.withLock { $0 }
        return { [closed] in closed.withLock { $0 } == now }
    }
}

struct Control {
    static let preview = 300
    let node: AXUIElement
    let role, label: String
    var enabled = true
    var canPress = false
    var canSet = false
    /// What it held when the agent last looked, and whether the agent has been given all of it.
    var text = ""
    var seen = true
    var length: Int { text.count }
    var name: String { label.isEmpty ? kind : Outline.plain(label) }
    var kind: String { Self.spoken(role) }

    /// AXTextField becomes "text field".
    static func spoken(_ role: String) -> String {
        (role.hasPrefix("AX") ? role.dropFirst(2) : role[...]).reduce(into: "") { out, c in
            if c.isUppercase && !out.isEmpty { out += " " }
            out += c.lowercased()
        }
    }
    static let editable: Set = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    static let valued = editable.union([
        "AXStaticText", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXIncrementor",
        "AXDisclosureTriangle", "AXProgressIndicator", "AXLevelIndicator", "AXDateField", "AXHeading",
    ])
    /// These never contain anything else worth reading once they have a label.
    static let leaves: Set = [
        "AXStaticText", "AXImage", "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXLink", "AXSlider", "AXIncrementor", "AXDisclosureTriangle",
    ]
    static let inert: Set = [
        "AXStaticText", "AXScrollArea", "AXWebArea", "AXSplitGroup", "AXSplitter", "AXScrollBar", "AXWindow",
    ]
    mutating func findActions() {
        guard enabled, !Self.inert.contains(role) else { return }
        var actions: CFArray?
        AXUIElementCopyActionNames(node, &actions)
        canPress = (actions as? [String])?.contains(kAXPressAction) == true
        if Self.editable.contains(role) {
            var ok = DarwinBoolean(false)
            canSet =
                AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &ok) == .success && ok.boolValue
        }
    }
    func value() -> String {
        guard Self.valued.contains(role), let raw = attr(node, kAXValueAttribute) else { return "" }
        if let text = raw as? String { return text }
        guard let number = raw as? NSNumber else { return "" }
        if ["AXCheckBox", "AXRadioButton", "AXDisclosureTriangle"].contains(role) {
            return number.intValue == 1 ? "on" : number.intValue == 0 ? "off" : "mixed"
        }
        return number.stringValue
    }
}

extension Control {
    private static let keys =
        [
            kAXSubroleAttribute, "AXProtectedContent", kAXRoleAttribute, kAXTitleAttribute,
            kAXDescriptionAttribute, kAXEnabledAttribute,
        ] as CFArray
    init?(_ element: AXUIElement) {
        // Batch remote AX reads. Never query a value until the protection flags have been checked.
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.keys, [], &result) == .success,
            let data = result as? [Any], data.count == 6,
            data[0] as? String != "AXSecureTextField", data[1] as? Bool != true,
            let kind = data[2] as? String
        else { return nil }
        node = element
        role = kind
        let title = data[3] as? String ?? ""
        label = String((title.isEmpty ? data[4] as? String ?? "" : title).prefix(Self.preview))
        enabled = data[5] as? Bool != false
    }
}

/// How a list of steps went. Steps before the problem were done, and their fields hold new text.
struct Outcome {
    var notes = [String]()
    var values = [String: String]()
    var problem: String?
}

/// One step. No text means a press.
struct Action {
    let ref: String
    let control: Control
    let text: String?
    var summary: String {
        guard let text else { return "Press “\(control.name)”" }
        guard !text.isEmpty else { return "Clear “\(control.name)”" }
        return (control.length > 0 ? "Replace “\(control.name)” with “" : "Set “\(control.name)” to “")
            + Outline.plain(text, lines: true, mark: true) + "”"
    }
}

// Reading, acting and moving all stay on the target's serial queue, because another app can answer slowly.
// No global input, pasteboard, activation or event-posting fallback.
final class WindowTarget: @unchecked Sendable {
    let window: AXUIElement
    let id: CGWindowID
    let pid: pid_t
    let name: String
    let app: NSRunningApplication
    private(set) var original: CGRect?
    /// Titles of the app's other windows, so an agent that got the wrong one can ask for the right one.
    var others = [(id: CGWindowID, title: String)]()
    private let halted = OSAllocatedUnfairLock(initialState: false)
    private let moves = NSLock()
    /// The Space has ended. A move that was already waiting its turn must not take the window again.
    var ended = false
    /// Where a Space's screen is, or nil if alcove cannot safely work on it. Tests replace it.
    var bounds: (CGDirectDisplayID) -> CGRect? = { display in
        guard AXIsProcessTrusted(), CGDisplayIsActive(display) != 0, CGDisplayIsInMirrorSet(display) == 0,
            display != CGMainDisplayID()
        else { return nil }
        return CGDisplayBounds(display)
    }
    let queue = DispatchQueue(label: "local.alcove.window", qos: .userInitiated)
    init?(_ window: AXUIElement, app: NSRunningApplication) {
        self.window = window
        self.app = app
        self.id = AlcoveWindowID(window)
        self.pid = app.processIdentifier
        guard id != 0, let frame = rect(window), frame.width > 100, frame.height > 60,
            attr(window, "AXFullScreen") as? Bool != true,
            attr(window, kAXMinimizedAttribute) as? Bool != true
        else { return nil }
        let title = Outline.plain(string(window, kAXTitleAttribute))
        name = Outline.plain(app.localizedName ?? "App") + (title.isEmpty ? "" : "  ·  " + title)
        AXUIElementSetMessagingTimeout(window, 0.35)
    }
    /// Timeouts belong to one element, so set the process default too. Otherwise each control waits 6 s.
    static func limitWaiting() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1) }
    /// Runs on the serial queue and returns here when done.
    func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try work() }) }
        }
    }
    /// Runs now, even if the app is slow to answer the queue, which then stops at its next step.
    /// Only a move already under way is waited for, so two never overlap.
    func interrupt<T>(_ work: () -> T) -> T {
        halted.withLock { $0 = true }
        queue.async { [halted] in halted.withLock { $0 = false } }
        moves.lock()
        defer { moves.unlock() }
        return work()
    }
    private func carryOn(_ open: () -> Bool = { true }) throws {
        if halted.withLock({ $0 }) || !open() { throw Problem("Stopped before it was done.") }
    }
    private static let iconCache = OSAllocatedUnfairLock(initialState: [URL: CGImage]())

    /// Pre-decodes small app icons off the main thread so rendering WindowPicker never stalls animations.
    static func preloadIcons(for targets: [WindowTarget]) {
        let urls = Set(targets.compactMap { $0.app.bundleURL })
        guard !urls.isEmpty else { return }
        let missing = iconCache.withLock { cache in urls.filter { cache[$0] == nil } }
        guard !missing.isEmpty else { return }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var decoded: [URL: CGImage] = [:]
        for url in missing {
            let src = NSWorkspace.shared.icon(forFile: url.path)
            var rect = CGRect(x: 0, y: 0, width: 36, height: 36)
            guard let cg = src.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                let ctx = CGContext(
                    data: nil, width: 36, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                    space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { continue }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 36, height: 36))
            if let small = ctx.makeImage() { decoded[url] = small }
        }
        guard !decoded.isEmpty else { return }
        let ready = decoded
        iconCache.withLock { cache in
            for (url, image) in ready { cache[url] = image }
        }
    }

    static func cachedIcon(for app: NSRunningApplication) -> NSImage? {
        guard let url = app.bundleURL,
            let cg = iconCache.withLock({ $0[url] })
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: 18, height: 18))
    }

    static func available() -> [WindowTarget] {
        guard AXIsProcessTrusted() else { return [] }
        return AppFinder.running.filter { !$0.isHidden }.flatMap(windows)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private static func elements(_ app: NSRunningApplication) -> [AXUIElement] {
        let process = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(process, 0.2)
        return attr(process, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }
    /// The windows of one app that can be moved, front to back.
    static func windows(of app: NSRunningApplication) -> [WindowTarget] {
        elements(app).compactMap { WindowTarget($0, app: app) }
    }
    /// Brings one window back from the Dock. False if none is there.
    static func unminimise(_ app: NSRunningApplication) -> Bool {
        guard let window = elements(app).first(where: { attr($0, kAXMinimizedAttribute) as? Bool == true }) else {
            return false
        }
        return AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
    }
    /// Not a dialog, a palette or a splash screen.
    var isStandard: Bool { string(window, kAXSubroleAttribute) == kAXStandardWindowSubrole }
    var size: CGSize { rect(window)?.size ?? .zero }
    /// True while what the user types goes to this window. Unknown counts as true.
    var hasKeyboard: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        var focus: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &focus)
        if result == .noValue || result == .attributeUnsupported { return false }
        guard result == .success, let focus else { return true }
        return CFEqual(focus, window)
    }
    var title: String { Outline.plain(string(window, kAXTitleAttribute)) }
    /// Makes this the window its app gives the keyboard to.
    func focus() {
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }
    func matches(_ hint: String) -> Bool { !hint.isEmpty && name.localizedCaseInsensitiveContains(hint) }
    /// Reports only whether the app accepted the calls. Many say yes and do something else, so look afterwards.
    private func move(_ frame: CGRect) -> Bool {
        var p = frame.origin
        var s = frame.size
        guard let point = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return false }
        func place() -> Bool { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point) == .success }
        guard place() else { return false }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size)
        return place()
    }
    func place(on display: CGDirectDisplayID, while open: () -> Bool = { true }) throws {
        moves.lock()
        defer { moves.unlock() }
        try carryOn(open)
        guard !ended, let frame = rect(window), id == AlcoveWindowID(window), let screen = bounds(display) else {
            throw Problem("Choose an open, movable window.")
        }
        // Asking twice must not mistake the Space for the place the window came from.
        if original == nil { original = frame }
        guard move(screen.insetBy(dx: CGFloat(Mode.inset.x), dy: CGFloat(Mode.inset.y))) else {
            throw Problem("\(app.localizedName ?? "The app") refused to move this window.")
        }
    }
    /// Why the window never settled on its screen, in words that help choose what to do.
    func misfit(on display: CGDirectDisplayID) -> Problem {
        let name = app.localizedName ?? "The app"
        guard let frame = rect(window), let screen = bounds(display) else {
            return Problem("\(name) closed its window, or its screen has gone.")
        }
        guard frame.width > screen.width || frame.height > screen.height else {
            return Problem("\(name) would not move its window to the new screen.")
        }
        return Problem(
            "\(name) needs \(Int(frame.width))×\(Int(frame.height)), which does not fit this screen. Choose a larger resolution in Options."
        )
    }
    /// Puts the window back. If the user has already moved it off the Space, it stays where they put it.
    /// `returned` is false only if it is still on the Space.
    func restore(from display: CGDirectDisplayID? = nil) -> (returned: Bool, note: String) {
        guard let original else { return (true, "") }
        var status: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &status) == .invalidUIElement {
            return (true, "The window has been closed.")
        }
        guard id == AlcoveWindowID(window) else { return (false, "") }
        if let display, let screen = bounds(display), let current = rect(window), !screen.intersects(current) {
            return (true, "The window stays where the user moved it.")
        }
        guard move(original) else { return (false, "") }
        // Apps move their windows in their own time. Look before saying it is done.
        var there = false
        for i in 0..<15 {
            let now = rect(window)
            // By its middle, because a window can hang over the edge of the screen beside it.
            there = now.flatMap { now in
                display.flatMap(bounds)?.contains(CGPoint(x: now.midX, y: now.midY))
            } ?? false
            if let now, abs(now.minX - original.minX) <= 2, abs(now.minY - original.minY) <= 2,
                abs(now.width - original.width) <= 2, abs(now.height - original.height) <= 2
            {
                return (true, "The window is back where it was.")
            }
            if !there && i > 5 { break }
            usleep(40_000)
        }
        // A dialog can hold its window in place. Ending the screen now would lose them both.
        if there { return (false, "") }
        return (true, "The window is back, but not at its old size or place.")
    }
    func verify(_ display: CGDirectDisplayID, mutation: Bool = false) throws {
        guard id == AlcoveWindowID(window), let screen = bounds(display),
            attr(window, kAXMinimizedAttribute) as? Bool != true,
            let frame = rect(window), screen.insetBy(dx: -2, dy: -2).contains(frame)
        else {
            throw WindowLost(
                description:
                    "The window is closed, minimised or outside its Space. Check it, then resume.")
        }
        if mutation && hasKeyboard {
            throw Problem("The user is typing in this window. Ask them to click another window, then try again.")
        }
    }
    /// More than this in one list would crowd out the rest of the window.
    static let longList = 200
    /// The children of one element. A long list gives the rows on screen, because its top may be far away.
    private func children(of node: AXUIElement, room: Int) -> (shown: [AXUIElement], partial: Bool) {
        var found: CFArray?
        AXUIElementCopyAttributeValues(
            node, kAXChildrenAttribute as CFString, 0, min(room, Self.longList + 1), &found)
        let list = found as? [AXUIElement] ?? []
        guard list.count > Self.longList else { return (list, list.count == room) }
        for key in [kAXVisibleRowsAttribute, kAXVisibleChildrenAttribute] {
            if let visible = attr(node, key) as? [AXUIElement], !visible.isEmpty {
                return (Array(visible.prefix(Self.longList)), true)
            }
        }
        return (Array(list.prefix(Self.longList)), true)
    }
    /// An indented outline. `round` makes refs from an earlier inspection easy to recognise.
    func inspect(_ display: CGDirectDisplayID, round: Int) throws -> (String, [String: Control]) {
        try verify(display)
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        struct Entry {
            var text: String?
            var children = [Int]()
        }
        var entries = [Entry()]
        var controls = [String: Control]()
        var queue = [(node: window, entry: 0, depth: 0)]
        var index = 0
        var partial = false
        // Breadth first, so a time limit costs detail rather than whole regions of the window.
        while index < queue.count && ProcessInfo.processInfo.systemUptime < deadline {
            try carryOn()
            let (node, place, depth) = queue[index]
            index += 1
            guard var item = Control(node) else { continue }
            let value = item.value()
            item.findActions()
            let shown = Outline.quote(value, limit: Control.preview)
            item.text = value
            item.seen = value.count <= Control.preview
            var tags = [String]()
            if item.canPress || item.canSet {
                let ref = "\(round).\(controls.count + 1)"
                controls[ref] = item
                tags.append("[\(ref)\(item.canSet ? " set" : "")]")
            }
            if !item.enabled { tags.append("(disabled)") }
            if !item.seen { tags.append("(first \(Control.preview) of \(value.count) characters, use read)") }
            let line = Outline.line(role: item.role, kind: item.kind, label: item.label, value: shown, tags: tags)
            entries[place].text = line
            if Control.leaves.contains(item.role) && !(item.label.isEmpty && value.isEmpty) { continue }
            if depth < 40 && queue.count < 600 {
                let list = children(of: node, room: 600 - queue.count)
                partial = partial || list.partial
                for child in list.shown {
                    entries.append(Entry())
                    entries[place].children.append(entries.count - 1)
                    queue.append((child, entries.count - 1, depth + 1))
                }
            }
        }
        var lines = [String]()
        func write(_ i: Int, _ level: Int) {
            var level = level
            if let text = entries[i].text {
                lines.append(String(repeating: "  ", count: min(level, 8)) + text)
                level += 1
            }
            for child in entries[i].children { write(child, level) }
        }
        write(0, 0)
        try verify(display)
        guard lines.count > 1 || !controls.isEmpty else {
            throw Problem("This app does not describe its contents. Try snapshot, or ask the user for another window.")
        }
        if partial || queue.count >= 600 || index < queue.count {
            lines.append(
                "(Only part of the window. Long lists show what is on screen. Search or filter in the app if something is missing.)")
        }
        return (lines.joined(separator: "\n"), controls)
    }
    func read(_ control: Control, _ display: CGDirectDisplayID) throws -> String {
        try verify(display)
        guard isInside(control), let current = Control(control.node), current.role == control.role else {
            throw Problem("That item has gone. Call inspect again.")
        }
        return current.value()
    }
    /// An app can move a control to another window, such as a tab that is dragged out.
    private func isInside(_ control: Control) -> Bool {
        attr(control.node, kAXWindowAttribute).map { CFEqual($0, window) } ?? false
    }
    /// Checks every step again just before doing it, and stops at the first that no longer matches.
    func perform(_ steps: [Action], display: CGDirectDisplayID, while open: () -> Bool) throws -> Outcome {
        var done = Outcome()
        for (i, step) in steps.enumerated() {
            let control = step.control
            do {
                try carryOn(open)
                if let note = try perform(control, step.text, display, open) { done.notes.append(note) }
                if step.text != nil { done.values[step.ref] = control.value() }
            } catch let lost as WindowLost {
                throw lost
            } catch {
                let before = i == 0 ? "Nothing was changed." : "Steps before it were done."
                done.problem = "Step \(i + 1), “\(control.name)”: \(error) \(before)"
                break
            }
        }
        return done
    }
    /// The app can be slow to answer these checks, and the user may step in meanwhile. So the gate comes last.
    private func perform(
        _ control: Control, _ value: String?, _ display: CGDirectDisplayID, _ open: () -> Bool
    ) throws -> String? {
        try verify(display, mutation: true)
        guard isInside(control), var current = Control(control.node), current.label == control.label,
            current.role == control.role, current.enabled
        else { throw Problem("It changed since the last inspect.") }
        current.findActions()
        guard let value else {
            guard current.canPress else { throw Problem("It can no longer be pressed.") }
            AXUIElementSetMessagingTimeout(current.node, 3)
            try carryOn(open)
            let result = AXUIElementPerformAction(current.node, kAXPressAction as CFString)
            // An app that opens a dialog often answers late, although the press worked.
            if result == .cannotComplete { return "The app has not confirmed the press. Check the window below." }
            guard result == .success else { throw Problem("The app refused the press.") }
            return nil
        }
        guard current.canSet else { throw Problem("It can no longer be edited.") }
        // Anything typed here since the agent looked would be lost.
        guard current.value() == control.text else { throw Problem("Its text changed since the last inspect.") }
        try carryOn(open)
        guard
            AXUIElementSetAttributeValue(current.node, kAXValueAttribute as CFString, value as CFString) == .success
        else { throw Problem("The app refused the text.") }
        let now = current.value()
        return now == value ? nil : "“\(control.name)” now reads \(Outline.quote(now, limit: 80))."
    }
    func snapshot(_ display: CGDirectDisplayID) async throws -> Data {
        try verify(display)
        guard CGPreflightScreenCaptureAccess() else { throw Problem("The user has not allowed Screen Recording. Use inspect instead.") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard
            let target = content.windows.first(where: {
                $0.windowID == id && $0.owningApplication?.processID == pid
            }),
            target.frame.width > 0, target.frame.height > 0
        else { throw WindowLost(description: "The window is not on screen.") }
        let config = SCStreamConfiguration()
        let ratio = min(1, 1280 / target.frame.width, 960 / target.frame.height)
        config.width = Int(target.frame.width * ratio)
        config.height = Int(target.frame.height * ratio)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config)
        try verify(display)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw Problem("PNG unavailable.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Problem("PNG encoding failed.") }
        return data as Data
    }
}
