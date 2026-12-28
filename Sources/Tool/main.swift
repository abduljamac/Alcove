import AlcoveKit
import Foundation

enum CLI {
    static func usage(_ tool: ToolDefinition) -> [String] {
        if tool.name == "set" { return ["<ref>=<text>...", "[--id <id>]"] }
        return tool.required.map { "<\($0)>" } + tool.optional.map { "[--\($0) <\($0)>]" }
    }
    /// Required arguments by position, optional ones by flag. `set` takes ref=text pairs.
    static func parse(_ tool: ToolDefinition, _ input: [String]) throws -> [String: String] {
        var values = [String: String]()
        var plain = [String]()
        var i = 0
        while i < input.count {
            let flag = input[i].hasPrefix("--") ? String(input[i].dropFirst(2)) : ""
            if tool.optional.contains(flag), i + 1 < input.count {
                values[flag] = input[i + 1]
                i += 2
            } else {
                plain.append(input[i])
                i += 1
            }
        }
        if tool.name == "set" {
            values["fields"] = try fields(plain)
            return values
        }
        guard plain.count == tool.required.count else {
            throw Problem("Usage: alcove " + ([tool.name] + usage(tool)).joined(separator: " "))
        }
        for (key, value) in zip(tool.required, plain) { values[key] = value }
        return values
    }
    static func fields(_ words: [String]) throws -> String {
        let pairs = try words.map { word -> [String: String] in
            guard let cut = word.firstIndex(of: "=") else { throw Problem("Write each field as ref=text.") }
            return ["ref": String(word[..<cut]), "text": String(word[word.index(after: cut)...])]
        }
        return String(decoding: try JSONEncoder().encode(pairs), as: UTF8.self)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let usage = """
    Usage: alcove mcp      Serve MCP over stdio
           alcove config   Print the MCP client entry for this copy
    """ + "\n"
    + ToolDefinition.all.map { tool in
        "  alcove " + ([tool.name] + CLI.usage(tool)).joined(separator: " ") + "\n    " + tool.help
    }.joined(separator: "\n") + "\nSnapshot writes raw PNG to stdout. Redirect it to a file.\n"
if args == ["mcp"] {
    let mcp = MCP()
    while let line = readLine() {
        autoreleasepool {
            if var reply = mcp.respond(Data(line.utf8)) {
                reply.append(10)
                FileHandle.standardOutput.write(reply)
            }
        }
    }
} else if args == ["config"] {
    let path = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
    let entry = ["mcpServers": ["alcove": ["command": path, "args": ["mcp"]] as [String: Any]]]
    let json = try JSONSerialization.data(
        withJSONObject: entry, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: json, as: UTF8.self))
} else if args.isEmpty || args == ["--help"] || args == ["help"] {
    print(usage)
} else {
    do {
        guard let tool = ToolDefinition.all.first(where: { $0.name == args[0] }) else { throw Problem(usage) }
        let name = ProcessInfo.processInfo.environment["ALCOVE_CLIENT"] ?? "local"
        let request = try Request("cli-" + name, tool.name, CLI.parse(tool, Array(args.dropFirst())), label: name)
        let result = try LocalChannel.shared.call(request)
        if !result.ok { throw Problem(result.text) }
        if let bytes = result.png {
            guard isatty(STDOUT_FILENO) == 0 else { throw Problem("Use alcove snapshot > window.png") }
            FileHandle.standardOutput.write(bytes)
        } else {
            print(result.text)
        }
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}
