import Foundation

/// One line per element. Short, because an agent pays for every character it reads.
public enum Outline {
    /// Text from a window, an app or an agent, safe to put in a prompt or a reply. A new line could pass for
    /// a line of alcove's own, and some characters are invisible or turn text around, so that a person
    /// or an agent reads something other than what is there. `mark` shows where they were.
    public static func plain(_ text: String, lines: Bool = false, mark: Bool = false) -> String {
        var out = String.UnicodeScalarView()
        var last: UInt32 = 0
        for c in text.unicodeScalars {
            switch c.value {
            case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: out.append(lines ? "\n" : " ")
            // A tab, and a braille pattern without dots.
            case 0x09, 0x2800: out.append(" ")
            // Emoji and some languages need these two kinds, but never a row of them, which could spell something.
            case joiners where !joiners.contains(last): out.append(c)
            case styles where !joiners.contains(last) && !styles.contains(last): out.append(c)
            case _ where hidden(c): if mark { out.append("\u{FFFD}") }
            default: out.append(c)
            }
            last = c.value
        }
        return String(out)
    }
    private static let joiners: ClosedRange<UInt32> = 0x200C...0x200D
    private static let styles: ClosedRange<UInt32> = 0xFE0E...0xFE0F
    /// Unicode's own list of what is not meant to be seen, and two kinds it leaves out: controls and notes.
    private static func hidden(_ c: Unicode.Scalar) -> Bool {
        c.properties.isDefaultIgnorableCodePoint || c.properties.generalCategory == .control
            || (0xFFF9...0xFFFB).contains(c.value)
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
