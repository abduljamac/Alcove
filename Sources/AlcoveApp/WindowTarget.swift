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
    let node: AXUIElement
    let role, label: String
    var canPress: Bool {
        var actions: CFArray?
        AXUIElementCopyActionNames(node, &actions)
        return (actions as? [String])?.contains(kAXPressAction) == true
    }
    var canSet: Bool {
        guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) else { return false }
        var ok = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &ok) == .success && ok.boolValue
    }
    private static let keys =
        [kAXSubroleAttribute, "AXProtectedContent", kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
        as CFArray
    init?(_ element: AXUIElement) {
        // Batch remote AX reads. Never query a value until the protection flags have been checked.
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.keys, [], &result) == .success,
            let data = result as? [Any], data.count == 5,
            data[0] as? String != "AXSecureTextField", data[1] as? Bool != true,
            let kind = data[2] as? String
        else { return nil }
        node = element
        role = kind
        let title = data[3] as? String ?? ""
        label = String((title.isEmpty ? data[4] as? String ?? "" : title).prefix(300))
    }
}

// AX work stays on the target's serial queue except for brief move/restore operations.
// No global input, pasteboard, activation or event-posting fallback.
final class WindowTarget: @unchecked Sendable {
    let window: AXUIElement
    let id: CGWindowID
    let pid: pid_t
    let name: String
    private var original: CGRect?
    let queue = DispatchQueue(label: "local.alcove.window", qos: .userInitiated)
    init?(_ window: AXUIElement, app: NSRunningApplication) {
        self.window = window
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
    func restore() -> Bool {
        guard let original else { return true }
        var status: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &status) == .invalidUIElement {
            return true
        }
        guard id == AlcoveWindowID(window) else { return false }
        if let current = rect(window),
            abs(current.minX - original.minX) < 4 && abs(current.minY - original.minY) < 4
                && abs(current.width - original.width) < 4 && abs(current.height - original.height) < 4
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
            throw Problem(
                "The assigned window is unavailable or outside its Space. Check Accessibility and the window position."
            )
        }
        if mutation && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            let app = AXUIElementCreateApplication(pid)
            guard let focus = attr(app, kAXFocusedWindowAttribute), CFGetTypeID(focus) == AXUIElementGetTypeID(),
                !CFEqual(focus, window)
            else { throw Problem("The assigned window has keyboard focus. Switch away before retrying.") }
        }
    }
    func inspect(_ display: CGDirectDisplayID) throws -> (String, [String: Control]) {
        try verify(display)
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        var controls = [String: Control]()
        var lines = [String]()
        let encoder = JSONEncoder()
        let prefix = UUID().uuidString.prefix(8)
        var nodes = [(window, 0)]
        var index = 0
        while index < nodes.count && ProcessInfo.processInfo.systemUptime < deadline {
            let (node, depth) = nodes[index]
            index += 1
            guard let item = Control(node) else { continue }
            var value = string(node, kAXValueAttribute)
            if value == item.label { value = "" }
            let actions = [item.canPress ? "press" : nil, item.canSet ? "set" : nil].compactMap { $0 }
            if !actions.isEmpty || !item.label.isEmpty || !value.isEmpty {
                let ref = "\(prefix)-\(index)"
                if !actions.isEmpty { controls[ref] = item }
                let row = [
                    "ref": actions.isEmpty ? "" : ref, "role": item.role, "label": item.label,
                    "value": value, "actions": actions.joined(separator: ","),
                ]
                lines.append(String(decoding: try encoder.encode(row), as: UTF8.self))
            }
            if depth < 32 && nodes.count < 600 {
                var children: CFArray?
                AXUIElementCopyAttributeValues(
                    node, kAXChildrenAttribute as CFString, 0, 600 - nodes.count, &children)
                for child in children as? [AXUIElement] ?? [] { nodes.append((child, depth + 1)) }
            }
        }
        if nodes.count == 600 || index < nodes.count {
            lines.append("Partial inspection. Narrow the window content to see more.")
        }
        try verify(display)
        guard !lines.isEmpty else { throw Problem("This window exposes no accessible elements.") }
        return (lines.joined(separator: "\n"), controls)
    }
    func perform(_ control: Control, value: String?, display: CGDirectDisplayID) throws {
        try verify(display, mutation: true)
        guard let parent = attr(control.node, kAXWindowAttribute), CFEqual(parent, window),
            let current = Control(control.node), current.label == control.label, current.role == control.role,
            attr(control.node, kAXEnabledAttribute) as? Bool != false
        else {
            throw Problem("The control changed. Inspect again.")
        }
        let result: AXError
        if let value {
            guard current.canSet else { throw Problem("This field cannot be edited in the background.") }
            result = AXUIElementSetAttributeValue(current.node, kAXValueAttribute as CFString, value as CFString)
        } else {
            guard current.canPress else { throw Problem("This control does not support a background press.") }
            result = AXUIElementPerformAction(current.node, kAXPressAction as CFString)
        }
        guard result == .success else {
            throw Problem("Action unconfirmed (\(result.rawValue)). Inspect before retrying.")
        }
    }
    func snapshot(_ display: CGDirectDisplayID) async throws -> Data {
        try verify(display)
        guard CGPreflightScreenCaptureAccess() else { throw Problem("Screen Recording permission needed.") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard
            let target = content.windows.first(where: {
                $0.windowID == id && $0.owningApplication?.processID == pid
            }),
            target.frame.width > 0, target.frame.height > 0
        else { throw Problem("The assigned window is not available.") }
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
