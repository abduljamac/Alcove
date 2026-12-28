import Foundation

/// One line per element. Short, because an agent pays for every character it reads.
public enum Outline {
    public static func quote(_ text: String, limit: Int) -> String {
        guard !text.isEmpty else { return "" }
        let short = text.prefix(limit)
        let clean = short.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        return "\"" + clean + (text.count > limit ? "…" : "") + "\""
    }
    /// Nil when the element says nothing, so plain containers cost nothing.
    public static func line(role: String, kind: String, label: String, value: String, tags: [String]) -> String? {
        let name = quote(label, limit: 300)
        if name.isEmpty && value.isEmpty && tags.allSatisfy({ $0 == "(disabled)" }) { return nil }
        if role == "AXStaticText" {
            return ([value.isEmpty ? name : value] + tags).joined(separator: " ")
        }
        var parts = [kind]
        if !name.isEmpty { parts.append(name) }
        if !value.isEmpty && value != name { parts.append("= " + value) }
        return (parts + tags).joined(separator: " ")
    }
}
