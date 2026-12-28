import XCTest

@testable import AlcoveApp
@testable import AlcoveKit

final class IntegrationTests: XCTestCase {
    @MainActor
    func testAgentCannotStartWithoutReview() throws {
        let store = Spaces()
        let req = try Request("mcp-a", "start", ["name": "Drafts", "task": "Review"])
        try store.process(req) { XCTAssertTrue($0.ok) }
        let s = try XCTUnwrap(store.active.first)
        XCTAssertNil(s.displayID)
        XCTAssertEqual(s.phase, .review)
        for op in ["inspect", "snapshot", "pause", "stop"] {
            XCTAssertThrowsError(try store.process(Request("mcp-a", op, ["id": s.id])) { _ in XCTFail() })
        }
        XCTAssertThrowsError(try store.process(Request("mcp-b", "status", ["id": s.id])) { _ in XCTFail() })
        try store.process(Request("mcp-b", "list", [:])) { XCTAssertEqual($0.text, "") }
        store.decide(s, allow: false)
        XCTAssertEqual(s.phase, .stopped)
        XCTAssertTrue(store.active.isEmpty)
        try store.process(Request("mcp-a", "status", ["id": s.id])) { XCTAssertTrue($0.text.contains("denied")) }
    }

    func testFramingOnConnectedDescriptors() throws {
        let channel = LocalChannel.shared
        var sockets: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
        let client = sockets[0]
        let server = sockets[1]
        guard min(client, server) >= 0 else { return }
        defer {
            close(client)
            close(server)
        }
        let size = 200000
        let reply = Reply("image", png: Data(repeating: 0xab, count: size))
        let done = expectation(description: "Framed transfer")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            do {
                let req = try JSONDecoder().decode(Request.self, from: channel.read(server, limit: 32768))
                try req.validate()
                XCTAssertEqual(req.command, "list")
                try channel.write(JSONEncoder().encode(reply), to: server)
            } catch { XCTFail(String(describing: error)) }
        }
        let request = try Request("test", "list", [:])
        try channel.write(JSONEncoder().encode(request), to: client)
        let decoded = try JSONDecoder().decode(Reply.self, from: channel.read(client, limit: 12_000_000))
        XCTAssertEqual(decoded.png, reply.png)
        wait(for: [done], timeout: 8)
        try channel.write(Data([1, 2, 3]), to: server)
        XCTAssertThrowsError(try channel.read(client, limit: 2))
    }

    func testSocketRoundTrip() throws {
        let uuid = UUID()
        let channel = LocalChannel(testID: uuid)
        let folder = "/tmp/alcove-\(getuid())-\(uuid.uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let listener: DispatchSourceRead
        do {
            listener = try channel.listen { req, send in
                send(Reply(req.command, png: Data(repeating: 0xab, count: 200000)))
            }
        } catch let error as POSIXError where error.code == .EPERM {
            throw XCTSkip("This execution sandbox forbids binding Unix sockets. Run on an unrestricted Mac.")
        }
        defer { listener.cancel() }
        XCTAssertThrowsError(try channel.listen { _, _ in })
        let done = expectation(description: "Full reply delivered")
        DispatchQueue.global().async {
            defer { done.fulfill() }
            do {
                let reply = try channel.call(Request("test", "list", [:]))
                XCTAssertEqual(reply.text, "list")
                XCTAssertEqual(reply.png, Data(repeating: 0xab, count: 200000))
            } catch { XCTFail(String(describing: error)) }
        }
        wait(for: [done], timeout: 12)
    }
}
