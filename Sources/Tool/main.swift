import AlcoveKit
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let usage = """
    Usage: alcove mcp   (stdio)
    """ + "\n"
    + ToolDefinition.all.map { tool in
        "  alcove " + ([tool.name] + tool.keys.map { "<\($0)>" }).joined(separator: " ") + "\n    " + tool.help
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
} else if args.isEmpty || args == ["--help"] || args == ["help"] {
    print(usage)
} else {
    do {
        guard let tool = ToolDefinition.all.first(where: { $0.name == args[0] }), args.count == tool.keys.count + 1
        else { throw Problem(usage) }
        let client = "cli-" + (ProcessInfo.processInfo.environment["ALCOVE_CLIENT"] ?? "local")
        let request = try Request(
            client, tool.name, Dictionary(uniqueKeysWithValues: zip(tool.keys, args.dropFirst())))
        let result = try LocalChannel.shared.call(request)
        if !result.ok { throw Problem(result.text) }
        if let bytes = result.png {
            guard isatty(STDOUT_FILENO) == 0 else { throw Problem("Use alcove snapshot <id> > window.png") }
            FileHandle.standardOutput.write(bytes)
        } else {
            print(result.text)
        }
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}
