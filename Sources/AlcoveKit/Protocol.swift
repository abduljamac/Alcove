import Foundation

public struct Problem: Error, CustomStringConvertible {
    public let description: String
    public init(_ message: String) { description = message }
}

public enum Phase: String, Codable {
    case review = "Needs approval"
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
}

public struct Mode: Equatable {
    public let width, height: Int
    public var title: String { "\(width)×\(height)" }
    public static let all = [(1280, 720), (1600, 900), (1920, 1080), (2560, 1440)].map {
        Mode(width: $0.0, height: $0.1)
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
    public let keys: [String]
    public init(_ name: String, _ help: String, _ keys: String...) {
        self.name = name
        self.help = help
        self.keys = keys
    }
    public static let all = [
        ToolDefinition(
            "start",
            "Request a new Space. The user selects an existing window in Alcove. Poll status with the returned id until Working.",
            "name", "task"),
        ToolDefinition(
            "attach", "Request access to an existing user-created Space by name. Requires approval in Alcove.",
            "name"),
        ToolDefinition("list", "List this client's Spaces, including requests."),
        ToolDefinition(
            "status", "Read status, approval outcome or the user's latest answer. Does not extend idle time.", "id"
        ),
        ToolDefinition(
            "inspect",
            "Read accessible elements in the assigned window. Use returned refs before the next inspection.", "id"),
        ToolDefinition(
            "snapshot", "Capture the assigned window only, when enabled by the user. Returns a PNG.", "id"),
        ToolDefinition(
            "press", "Request AXPress on a named control. Check status for the result, then inspect again.", "id",
            "ref"),
        ToolDefinition(
            "set",
            "Replace the value of one accessible text field. Never supply credentials. Check status before continuing.",
            "id", "ref", "value"),
        ToolDefinition(
            "ask", "Pause this Space to ask the user a question. Poll status for their answer.", "id", "question"),
        ToolDefinition("pause", "Pause this agent. The user resumes it from Alcove.", "id"),
        ToolDefinition("finish", "Report completion and apply the user's cleanup preference.", "id", "summary"),
        ToolDefinition("stop", "End this Space and restore its window, keeping the app open.", "id"),
    ]
    public var schema: [String: Any] {
        let props = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["type": "string"]) })
        return [
            "name": "alcove_" + name, "description": help,
            "inputSchema": [
                "type": "object", "properties": props, "required": keys, "additionalProperties": false,
            ] as [String: Any],
        ]
    }
}

public struct Request: Codable {
    public let client, command: String
    public let arguments: [String: String]
    public init(_ client: String, _ command: String, _ args: [String: String]) throws {
        self.client = client
        self.command = command
        arguments = args
        try validate()
    }
    public func validate() throws {
        guard let tool = ToolDefinition.all.first(where: { $0.name == command }),
            !client.isEmpty, client.utf8.count <= 80,
            Set(tool.keys) == Set(arguments.keys)
        else { throw Problem("Unknown command or incorrect arguments.") }
        for (key, value) in arguments {
            let limit =
                ["name": 48, "task": 500, "id": 40, "ref": 80, "question": 500, "summary": 500][key] ?? 4000
            guard value.utf8.count <= limit, !value.contains("\0"),
                key == "value" || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Problem("Invalid \(key). Maximum \(limit) UTF-8 bytes.") }
        }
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
    public func expired(at now: Date) -> Bool {
        (idle > 0 && now.timeIntervalSince(lastUse) >= Double(idle * 60))
            || (maximum > 0 && now.timeIntervalSince(started) >= Double(maximum * 60))
    }
}
