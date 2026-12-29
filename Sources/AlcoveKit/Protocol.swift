import Foundation

public struct Problem: Error, CustomStringConvertible {
    public let description: String
    public init(_ message: String) { description = message }
}

public enum Phase: String, Codable {
    case review = "Needs you"
    case starting = "Starting"
    case working = "Working"
    case waiting = "Waiting for you"
    case paused = "Paused"
    case completed = "Completed"
    case failed = "Failed"
    case stopped = "Stopped"
    case unavailable = "Unavailable"
    public var permitsAgent: Bool { self == .working }
    public var terminal: Bool { [.completed, .failed, .stopped].contains(self) }
    /// What an agent should do about it.
    public var next: String {
        switch self {
        case .review, .waiting: return "Call status. It returns when the user has decided."
        case .starting: return "Call status. It returns when the window is ready."
        case .working: return "Call inspect to read the window."
        case .paused: return "The user has paused you. Call status to wait until they resume."
        case .unavailable: return "The user has to fix this in alcove. Stop here and tell them."
        case .completed, .failed: return "This Space has ended. Call start if you need another."
        case .stopped: return "This Space was stopped. Do not start another unless the user wants you to carry on. They may have to allow it."
        }
    }
}

public struct Mode: Equatable {
    public let width, height: Int
    public var title: String { "\(width)×\(height)" }
    public static let all = [(1280, 720), (1600, 900), (1920, 1080), (2560, 1440)].map {
        Mode(width: $0.0, height: $0.1)
    }
    /// Space left around the window, so it clears the menu bar.
    public static let inset = (x: 24, y: 42)
    /// The smallest screen that holds a window at the size it already has. Many apps cannot shrink.
    public static func fitting(width: Double, height: Double) -> Mode {
        all.first { Double($0.width - inset.x * 2) >= width && Double($0.height - inset.y * 2) >= height } ?? all[all.count - 1]
    }
}

public struct PreviewSpec: Equatable {
    public let width, fps: Int
    public init(width: Int, active: Bool) {
        self.width = active ? min(1920, max(640, ((width + 159) / 160) * 160)) : 480
        fps = active ? 60 : 2
    }
    public static func combined(_ requests: [PreviewSpec]) -> PreviewSpec? {
        requests.max { ($0.fps, $0.width) < ($1.fps, $1.width) }
    }
}

public struct ToolDefinition {
    public let name, help: String
    /// In the order the CLI takes them. A trailing "?" marks an optional argument.
    public let required, optional: [String]
    public var keys: [String] { required + optional }
    init(_ name: String, _ help: String, _ keys: String...) {
        self.name = name
        self.help = help
        required = keys.filter { !$0.hasSuffix("?") }
        optional = keys.filter { $0.hasSuffix("?") }.map { String($0.dropLast()) }
    }
    public static let all = [
        ToolDefinition(
            "start",
            "Set up a separate screen and open an app on it. Returns the window's contents, and where the screen and window are in case you have your own tools for clicking and typing. Opens alcove and the app if needed, so the user has nothing to do. Use the name of a running Space to join it.",
            "name", "task", "app?"),
        ToolDefinition(
            "inspect", "Read the window as an outline. Items you can act on end with a [ref].", "id?"),
        ToolDefinition("read", "Read the full text of one item that inspect shortened.", "ref", "id?"),
        ToolDefinition(
            "set",
            "Replace the text in one or more fields. Refs stay valid. Call inspect if you need a button that only appears afterwards.",
            "fields", "id?"),
        ToolDefinition(
            "press",
            "Press one control and return the updated window. Older refs stop working.",
            "ref", "id?"),
        ToolDefinition("snapshot", "Get a PNG of the window.", "id?"),
        ToolDefinition("ask", "Nudge the user when something is wrong or you need guidance. It appears at the top of their screen. Waits for the answer.", "question", "id?"),
        ToolDefinition(
            "status", "Check on a Space. Waits while the user is deciding. Without an id, lists all of yours.",
            "id?"),
        ToolDefinition("finish", "End the Space and give the user their window back.", "summary", "id?"),
    ]
    private static let hints = [
        "id": "Space id. Leave out if you have only one.",
        "name": "Short name for the job, such as Checkout.",
        "task": "What you will do, in one sentence the user can judge.",
        "app": "App to work in, such as Safari, or part of a window's title. Leave out for an empty screen.",
        "ref": "A ref from the latest inspect, such as 2.7.",
    ]
    public var schema: [String: Any] {
        var props = [String: Any]()
        for key in keys {
            var entry: [String: Any] = ["type": "string"]
            if let hint = Self.hints[key] { entry["description"] = hint }
            props[key] = entry
        }
        if keys.contains("fields") {
            props["fields"] =
                [
                    "type": "array", "minItems": 1, "maxItems": Field.limit,
                    "items": [
                        "type": "object", "required": ["ref", "text"], "additionalProperties": false,
                        "properties": [
                            "ref": ["type": "string"],
                            "text": ["type": "string", "description": "Replaces everything in the field."],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any]
        }
        return [
            "name": "alcove_" + name, "description": help,
            "inputSchema": [
                "type": "object", "properties": props, "required": required, "additionalProperties": false,
            ] as [String: Any],
        ]
    }
}

/// One edit. Presses are separate, because a press can change everything else.
public struct Field: Equatable {
    public static let limit = 12
    public let ref, text: String
    public init(ref: String, text: String) {
        self.ref = ref
        self.text = text
    }
    /// Accepts the JSON an agent sends, and explains exactly what is wrong with it.
    public static func parse(_ json: String) throws -> [Field] {
        guard let list = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]],
            !list.isEmpty
        else { throw Problem(#"fields must be a list such as [{"ref":"1.4","text":"Ada"}]."#) }
        guard list.count <= limit else { throw Problem("Set at most \(limit) fields at a time.") }
        let fields = try list.enumerated().map { i, item in
            guard let ref = item["ref"] as? String, !ref.isEmpty, let text = item["text"] as? String,
                item.count == 2
            else { throw Problem("Field \(i + 1) needs exactly a ref and text. Use press for buttons.") }
            return Field(ref: ref, text: text)
        }
        guard Set(fields.map(\.ref)).count == fields.count else { throw Problem("Use each ref once.") }
        return fields
    }
}

public struct Request: Codable {
    /// `client` proves ownership and is never shown. `label` is the name the agent gives itself.
    public let client, command: String
    public let label: String?
    public let arguments: [String: String]
    /// The program that sent it. macOS says so, not the sender, so it is never part of the message.
    public var pid: pid_t = 0
    private enum CodingKeys: CodingKey { case client, command, label, arguments }
    public init(_ client: String, _ command: String, _ args: [String: String], label: String? = nil) throws {
        self.client = client
        self.command = command
        // By size too, because marks can pile up on one letter without end.
        self.label = label.map { String(Outline.plain($0).prefix(32)) }.flatMap { $0.utf8.count > 128 ? nil : $0 }
        var args = args
        for key in ["name", "app"] { args[key] = args[key].map { Outline.plain($0) } }
        for key in ["task", "question", "summary"] { args[key] = args[key].map { Outline.plain($0, lines: true) } }
        arguments = args
        try validate()
    }
    public func validate() throws {
        guard let tool = ToolDefinition.all.first(where: { $0.name == command }) else {
            throw Problem(
                "Unknown command “\(command.prefix(40))”. Use "
                    + ToolDefinition.all.map(\.name).joined(separator: ", ") + ".")
        }
        guard !client.isEmpty, client.utf8.count <= 80, (label ?? "").count <= 32 else {
            throw Problem("Invalid client.")
        }
        if let missing = tool.required.first(where: { arguments[$0] == nil }) {
            throw Problem("\(command) needs \(missing).")
        }
        if let extra = arguments.keys.sorted().first(where: { !tool.keys.contains($0) }) {
            throw Problem(
                "\(command) does not take \(extra.prefix(40)). It takes \(tool.keys.joined(separator: ", ")).")
        }
        for (key, value) in arguments {
            let limit =
                ["name": 48, "task": 500, "app": 80, "id": 40, "ref": 80, "question": 500, "summary": 500][key]
                ?? 24000
            guard value.utf8.count <= limit, !value.contains("\0") else {
                throw Problem("\(key) is too long. The limit is \(limit) bytes.")
            }
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Problem("\(key) is empty.")
            }
        }
        if command == "set" { _ = try Field.parse(self["fields"]) }
    }
    public subscript(_ key: String) -> String { arguments[key] ?? "" }
}

public struct Reply: Codable {
    public let ok: Bool
    public let text: String
    public let png: Data?
    public init(_ text: String, png: Data? = nil, ok: Bool = true) {
        self.text = text
        self.png = png
        self.ok = ok
    }
    public static func error(_ text: String) -> Reply { Reply(text, ok: false) }
}

public struct Lifetime {
    public var started, lastUse: Date
    public var idle: Int, maximum: Int
    public init(now: Date = Date(), idle: Int = 30, maximum: Int = 120) {
        started = now
        lastUse = now
        self.idle = idle
        self.maximum = maximum
    }
    /// Idle time only counts while an agent could be working, never while it waits for the user.
    public func expired(at now: Date, idling: Bool = true) -> Bool {
        (idling && idle > 0 && now.timeIntervalSince(lastUse) >= Double(idle * 60))
            || (maximum > 0 && now.timeIntervalSince(started) >= Double(maximum * 60))
    }
}
