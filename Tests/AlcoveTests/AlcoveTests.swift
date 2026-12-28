import AlcoveKit
import XCTest

final class AlcoveTests: XCTestCase {
    func testInactiveSpacesDenyAgentOperations() throws {
        for phase in [Phase.starting, .review, .waiting, .paused, .unavailable, .completed, .failed, .stopped] {
            let a = Access("one", phase: phase)
            try a.require("one", command: "status")
            for op in ["press", "set", "inspect", "snapshot", "ask", "finish"] {
                XCTAssertThrowsError(try a.require("one", command: op))
            }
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
        XCTAssertFalse(Lifetime(now: start, idle: 0, maximum: 0).expired(at: start + 100000))
    }
    func testRequestValidation() throws {
        XCTAssertThrowsError(try Request("one", "start", ["name": "", "task": "x"]))
        XCTAssertThrowsError(try Request("one", "set", ["id": "x", "ref": "x"]))
        XCTAssertThrowsError(try Request("one", "inspect", ["id": "a", "pid": "1"]))
        XCTAssertThrowsError(try Request("one", "press", ["ref": "t", "id": String(repeating: "a", count: 41)]))
        XCTAssertThrowsError(try Request("one", "resume", ["id": "a"]))
        _ = try Request("one", "set", ["id": "x", "ref": "y", "value": ""])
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
        XCTAssertEqual(tools.count, 12)
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }).count, 12)
        XCTAssertNotNil(try rpc(mcp, "tools/call", ["name": "alcove_bad"])["error"])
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
    func testMalformedMCP() throws {
        let reply = try XCTUnwrap(MCP().respond(Data("bad".utf8)))
        XCTAssertTrue(String(decoding: reply, as: UTF8.self).contains("-32700"))
    }
}
