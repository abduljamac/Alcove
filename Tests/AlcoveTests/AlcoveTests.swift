import AlcoveKit
import XCTest

final class AlcoveTests: XCTestCase {
    func testInactiveSpacesDenyAgentOperations() throws {
        for phase in [Phase.starting, .review, .waiting, .paused, .unavailable, .completed, .failed, .stopped] {
            let a = Access("one", phase: phase)
            try a.require("one", command: "status")
            for op in ["set", "press", "read", "inspect", "snapshot", "ask"] {
                XCTAssertThrowsError(try a.require("one", command: op))
            }
        }
    }
    func testAgentCanWithdrawButNotEndWhatTheUserPaused() throws {
        for phase in [Phase.review, .waiting, .starting, .working, .completed] {
            try Access("one", phase: phase).require("one", command: "finish")
        }
        for phase in [Phase.paused, .unavailable, .stopped] {
            XCTAssertThrowsError(try Access("one", phase: phase).require("one", command: "finish"))
        }
    }
    func testWrongOwnerDeniedAndPausedResultsDiscarded() throws {
        var a = Access("one", phase: .working)
        let version = a.revision
        XCTAssertTrue(a.allows("one", revision: version))
        XCTAssertThrowsError(try a.require("two", command: "status"))
        XCTAssertThrowsError(try a.require("two", command: "inspect"))
        a.change(.paused)
        a.change(.working)
        XCTAssertFalse(a.allows("one", revision: version))
        a.bind("two")
        XCTAssertFalse(a.allows("one"))
    }
    func testNoCaptureWhileHidden() {
        XCTAssertNil(PreviewSpec.combined([]))
        let gallery = PreviewSpec(width: 900, active: false)
        XCTAssertEqual(gallery.fps, 2)
        XCTAssertEqual(gallery.width, 480)
    }
    func testHighestVisibleDemandWins() {
        let small = PreviewSpec(width: 380, active: true)
        let large = PreviewSpec(width: 3000, active: true)
        XCTAssertEqual(PreviewSpec.combined([small, large, small]), large)
        XCTAssertEqual(large.fps, 60)
        XCTAssertEqual(large.width, 1920)
        XCTAssertEqual(small.width, 640)
    }
    func testDurationAndIdleLimits() {
        let start = Date(timeIntervalSince1970: 100)
        var life = Lifetime(now: start, idle: 1, maximum: 2)
        XCTAssertFalse(life.expired(at: start + 59))
        XCTAssertTrue(life.expired(at: start + 60))
        life.lastUse = start + 110
        XCTAssertFalse(life.expired(at: start + 119))
        XCTAssertTrue(life.expired(at: start + 120))
        XCTAssertFalse(Lifetime(now: start, idle: 1, maximum: 0).expired(at: start + 9999, idling: false))
        XCTAssertFalse(Lifetime(now: start, idle: 0, maximum: 0).expired(at: start + 100000))
    }
    func testRequestValidation() throws {
        XCTAssertThrowsError(try Request("one", "start", ["name": "", "task": "x"]))
        XCTAssertThrowsError(try Request("one", "inspect", ["id": "a", "pid": "1"]))
        XCTAssertThrowsError(try Request("one", "read", ["ref": "t", "id": String(repeating: "a", count: 41)]))
        XCTAssertThrowsError(try Request("one", "resume", ["id": "a"]))
        _ = try Request("one", "inspect", [:])
        _ = try Request("one", "start", ["name": "a", "task": "b", "app": "Safari"])
        XCTAssertEqual(try Request("one", "inspect", [:], label: "Claude\nCode").label, "Claude Code")
    }
    func testErrorsSayWhatToFix() {
        func message(_ command: String, _ args: [String: String]) -> String {
            do { _ = try Request("one", command, args) } catch { return String(describing: error) }
            return ""
        }
        XCTAssertTrue(message("act", [:]).contains("start, inspect, read, set, press"))
        XCTAssertEqual(message("start", ["name": "a"]), "start needs task.")
        XCTAssertTrue(message("read", ["ref": "1", "value": "x"]).contains("does not take value"))
    }
    func testFields() throws {
        let good = #"[{"ref":"1.4","text":""},{"ref":"1.9","text":"Ada"}]"#
        XCTAssertEqual(try Field.parse(good), [Field(ref: "1.4", text: ""), Field(ref: "1.9", text: "Ada")])
        for bad in [
            "[]", "1.4", #"[{"text":"a"}]"#, #"[{"ref":"1"}]"#, #"[{"ref":"1","text":"a","press":true}]"#,
            #"[{"ref":"1","text":"a"},{"ref":"1","text":"b"}]"#,
        ] { XCTAssertThrowsError(try Field.parse(bad), bad) }
        let many = (0...12).map { #"{"ref":"\#($0)","text":"a"}"# }.joined(separator: ",")
        XCTAssertThrowsError(try Field.parse("[" + many + "]"))
    }
    func testOutline() {
        func line(_ role: String, _ label: String, _ value: String, _ tags: [String] = []) -> String? {
            Outline.line(
                role: role, kind: "button", label: label, value: Outline.quote(value, limit: 5), tags: tags)
        }
        XCTAssertNil(line("AXGroup", "", ""))
        XCTAssertEqual(line("AXStaticText", "", "Total"), "\"Total\"")
        XCTAssertEqual(line("AXButton", "Pay", "", ["[1.2]"]), "button \"Pay\" [1.2]")
        XCTAssertEqual(line("AXTextArea", "Notes", "a\nb\"c def", ["[1.3 set]"]), "button \"Notes\" = \"a\\nb\\\"c…\" [1.3 set]")
    }
    typealias JSON = [String: Any]
    private func rpc(_ mcp: MCP, _ method: String, _ params: JSON = [:]) throws -> JSON {
        let payload: JSON = ["jsonrpc": "2.0", "id": 17, "method": method, "params": params]
        let raw = try JSONSerialization.data(withJSONObject: payload)
        let reply = try XCTUnwrap(mcp.respond(raw))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? JSON)
        XCTAssertEqual(value["id"] as? Int, 17)
        return value
    }
    func testHandshakeAndDiscovery() throws {
        let mcp = MCP()
        XCTAssertNotNil(try rpc(mcp, "tools/list")["error"])
        let hello = try rpc(mcp, "initialize", ["protocolVersion": "2025-06-18"])["result"] as? JSON
        XCTAssertEqual(hello?["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNil(mcp.respond(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))
        let output = try rpc(mcp, "tools/list")["result"] as? JSON
        let tools = try XCTUnwrap(output?["tools"] as? [JSON])
        XCTAssertEqual(tools.count, 9)
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }).count, 9)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: tools))
        XCTAssertNotNil(try rpc(mcp, "tools/call", ["name": "bad"])["error"])
        // Mistakes a model can fix come back as tool results, which it reads.
        let mistake = try rpc(mcp, "tools/call", ["name": "alcove_start"])["result"] as? JSON
        XCTAssertEqual(mistake?["isError"] as? Bool, true)
    }
    func testMCPClientScopesAndPNG() throws {
        var owners = Set<String>()
        for _ in 0..<2 {
            let mcp = MCP { request in
                owners.insert(request.client)
                return Reply("png", png: Data([1, 2, 3]))
            }
            _ = try rpc(mcp, "initialize")
            for _ in 0..<2 {
                let result =
                    try rpc(mcp, "tools/call", ["name": "alcove_snapshot", "arguments": ["id": "x"]])["result"]
                    as? JSON
                let blocks = try XCTUnwrap(result?["content"] as? [JSON])
                XCTAssertEqual(blocks.last?["data"] as? String, "AQID")
            }
        }
        XCTAssertEqual(owners.count, 2)
    }
    func testFieldsAndNameReachTheApp() throws {
        var seen: Request?
        let mcp = MCP { request in
            seen = request
            return Reply("ok")
        }
        _ = try rpc(mcp, "initialize", ["clientInfo": ["name": "claude-code", "title": "Claude Code"]])
        let fields: [JSON] = [["ref": "1.2", "text": "Ada"]]
        _ = try rpc(mcp, "tools/call", ["name": "alcove_set", "arguments": ["fields": fields]])
        XCTAssertEqual(seen?.label, "Claude Code")
        XCTAssertEqual(try Field.parse(XCTUnwrap(seen)["fields"]), [Field(ref: "1.2", text: "Ada")])
    }
    func testMalformedMCP() throws {
        let reply = try XCTUnwrap(MCP().respond(Data("bad".utf8)))
        XCTAssertTrue(String(decoding: reply, as: UTF8.self).contains("-32700"))
    }
}
