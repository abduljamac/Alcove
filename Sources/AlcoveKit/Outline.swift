import Foundation

/// One line per element. Short, because an agent pays for every character it reads.
public enum Outline {
    /// Text from a window, an app or an agent, safe to put in a prompt or a reply. A new line could pass for
    /// a line of alcove's own, and some characters are invisible or turn text around, so that a person
    /// or an agent reads something other than what is there. `mark` shows where they were.
    public static func plain(_ text: String, lines: Bool = false, mark: Bool = false) -> String {
        var out = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            switch c.value {
            case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: out.append(lines ? "\n" : " ")
            case 0x09: out.append(" ")
            case 0..<0x20, 0x7F..<0xA0, 0x061C, 0x200B, 0x200E, 0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF,
                0xE0000...0xE007F:
                if mark { out.append("\u{FFFD}") }
            default: out.append(c)
            }
        }
        return String(out)
    }
    public static func quote(_ text: String, limit: Int) -> String {
        guard !text.isEmpty else { return "" }
        let short = plain(String(text.prefix(limit)), lines: true)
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
