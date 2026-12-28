import AlcoveKit
import AppKit
import DisplayBridge
import ScreenCaptureKit
import UniformTypeIdentifiers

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

struct Control {
    static let preview = 300
    let node: AXUIElement
    let role, label: String
    var enabled = true
    var canPress = false
    var canSet = false
    /// Full length of the text, and whether the agent has been given all of it.
    var length = 0
    var seen = true
    var name: String { label.isEmpty ? kind : label }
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

/// One approved step. No text means a press.
struct Action {
    let ref: String
    let control: Control
    let text: String?
    var summary: String {
        guard let text else { return "Press “\(control.name)”" }
        guard !text.isEmpty else { return "Clear “\(control.name)”" }
        return (control.length > 0 ? "Replace “\(control.name)” with “" : "Set “\(control.name)” to “") + text + "”"
    }
}

// Reading and acting stay on the target's serial queue, because another app can answer slowly.
// Only the brief restore when a Space stops runs on the main thread.
// No global input, pasteboard, activation or event-posting fallback.
final class WindowTarget: @unchecked Sendable {
    let window: AXUIElement
    let id: CGWindowID
    let pid: pid_t
    let name: String
    let app: NSRunningApplication
    private var original: CGRect?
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
        let title = string(window, kAXTitleAttribute)
        name = (app.localizedName ?? "App") + (title.isEmpty ? "" : "  ·  " + title)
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
    static func available() -> [WindowTarget] {
        guard AXIsProcessTrusted() else { return [] }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && $0.processIdentifier != getpid()
        }
        return apps.flatMap { app -> [WindowTarget] in
            let process = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(process, 0.2)
            return (attr(process, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap {
                WindowTarget($0, app: app)
            }
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    func matches(_ hint: String) -> Bool { !hint.isEmpty && name.localizedCaseInsensitiveContains(hint) }
    @discardableResult private func move(_ frame: CGRect) -> Bool {
        var p = frame.origin
        var s = frame.size
        guard let point = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return false }
        let result = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point)
        guard result == .success else { return false }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point)
        return true
    }
    func place(on display: CGDirectDisplayID, remember: Bool = true) throws {
        guard let frame = rect(window), id == AlcoveWindowID(window), CGDisplayIsActive(display) != 0 else {
            throw Problem("Choose an open, movable window.")
        }
        if remember { original = frame }
        let area = CGDisplayBounds(display).insetBy(dx: 24, dy: 42)
        guard move(area) else { throw Problem("The app refused to move this window.") }
    }
    /// Puts the window back. If the user has already moved it off the Space, it stays where they put it.
    func restore(from display: CGDirectDisplayID? = nil) -> Bool {
        guard let original else { return true }
        var status: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &status) == .invalidUIElement {
            return true
        }
        guard id == AlcoveWindowID(window) else { return false }
        if let display, CGDisplayIsActive(display) != 0, let current = rect(window),
            !CGDisplayBounds(display).intersects(current)
        {
            return true
        }
        return move(original)
    }
    func verify(_ display: CGDirectDisplayID, mutation: Bool = false) throws {
        guard AXIsProcessTrusted(), id == AlcoveWindowID(window), CGDisplayIsActive(display) != 0,
            CGDisplayIsInMirrorSet(display) == 0, display != CGMainDisplayID(),
            attr(window, kAXMinimizedAttribute) as? Bool != true,
            let frame = rect(window), CGDisplayBounds(display).insetBy(dx: -2, dy: -2).contains(frame)
        else {
            throw WindowLost(
                description:
                    "The window is closed, minimised or outside its Space. Check it, then resume.")
        }
        if mutation && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            let app = AXUIElementCreateApplication(pid)
            guard let focus = attr(app, kAXFocusedWindowAttribute), CFGetTypeID(focus) == AXUIElementGetTypeID(),
                !CFEqual(focus, window)
            else { throw Problem("The user is typing in this window. Wait, then try again.") }
        }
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
        // Breadth first, so a time limit costs detail rather than whole regions of the window.
        while index < queue.count && ProcessInfo.processInfo.systemUptime < deadline {
            let (node, place, depth) = queue[index]
            index += 1
            guard var item = Control(node) else { continue }
            let value = item.value()
            item.findActions()
            let shown = Outline.quote(value, limit: Control.preview)
            item.length = value.count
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
                var children: CFArray?
                AXUIElementCopyAttributeValues(
                    node, kAXChildrenAttribute as CFString, 0, 600 - queue.count, &children)
                for child in children as? [AXUIElement] ?? [] {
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
        if queue.count >= 600 || index < queue.count {
            lines.append("(Only part of the window. Ask the user to narrow what it shows if something is missing.)")
        }
        return (lines.joined(separator: "\n"), controls)
    }
    func read(_ control: Control, _ display: CGDirectDisplayID) throws -> String {
        try verify(display)
        guard let current = Control(control.node), current.role == control.role else {
            throw Problem("That item has gone. Call inspect again.")
        }
        return current.value()
    }
    /// Checks every step again just before doing it, and stops at the first that no longer matches.
    /// Returns anything worth telling the agent, and the new length of each field it set.
    func perform(_ steps: [Action], display: CGDirectDisplayID) throws -> (String, [String: Int]) {
        var notes = [String]()
        var lengths = [String: Int]()
        for (i, step) in steps.enumerated() {
            let control = step.control
            do {
                if let note = try perform(control, step.text, display) { notes.append(note) }
                if step.text != nil { lengths[step.ref] = control.value().count }
            } catch let lost as WindowLost {
                throw lost
            } catch {
                let before = i == 0 ? "Nothing was changed." : "Steps before it were done."
                throw Problem("Step \(i + 1), “\(control.name)”: \(error) \(before)")
            }
        }
        return (notes.joined(separator: " "), lengths)
    }
    private func perform(_ control: Control, _ value: String?, _ display: CGDirectDisplayID) throws -> String? {
        try verify(display, mutation: true)
        guard let parent = attr(control.node, kAXWindowAttribute), CFEqual(parent, window),
            var current = Control(control.node), current.label == control.label, current.role == control.role,
            current.enabled
        else { throw Problem("It changed since the last inspect.") }
        current.findActions()
        guard let value else {
            guard current.canPress else { throw Problem("It can no longer be pressed.") }
            AXUIElementSetMessagingTimeout(current.node, 3)
            let result = AXUIElementPerformAction(current.node, kAXPressAction as CFString)
            // An app that opens a dialog often answers late, although the press worked.
            if result == .cannotComplete { return "The app has not confirmed the press. Check the window below." }
            guard result == .success else { throw Problem("The app refused the press.") }
            return nil
        }
        guard current.canSet else { throw Problem("It can no longer be edited.") }
        // Text that grew since it was read would be lost.
        guard current.value().count == control.length else { throw Problem("Its text changed since the last inspect.") }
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
