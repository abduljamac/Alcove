import ApplicationServices
import XCTest

@testable import AlcoveApp
@testable import AlcoveKit

final class IntegrationTests: XCTestCase {
    @MainActor private func call(
        _ store: Spaces, _ client: String, _ command: String, _ args: [String: String] = [:],
        _ done: @escaping (Reply) -> Void = { _ in }
    ) throws { try store.process(Request(client, command, args, label: client), send: done) }

    @MainActor private func working(_ store: Spaces, owner: String?, _ name: String = "Notes") -> Space {
        let s = Space(Setup(name: name, task: "Tidy up"), owner: owner, label: owner)
        s.pending = nil
        s.transition(.working, "Window ready")
        store.insert(s)
        return s
    }

    @MainActor func testAgentWaitsForReview() throws {
        let store = Spaces()
        var replies = [Reply]()
        try call(store, "a", "start", ["name": "Drafts", "task": "Review"]) { replies.append($0) }
        let s = try XCTUnwrap(store.active.first)
        XCTAssertNil(s.displayID)
        XCTAssertEqual(s.phase, .review)
        for op in ["inspect", "snapshot"] { XCTAssertThrowsError(try call(store, "a", op)) }
        XCTAssertThrowsError(try call(store, "b", "status", ["id": s.id]))
        try call(store, "b", "status") { XCTAssertEqual($0.text, "You have no Spaces. Call start.") }
        try call(store, "a", "status") { replies.append($0) }
        XCTAssertTrue(replies.isEmpty, "Nothing is sent until the user decides")
        store.decide(s, allow: false)
        XCTAssertEqual(replies.count, 2)
        XCTAssertTrue(replies.allSatisfy { $0.text.contains("said no") && $0.text.contains("next: ") })
        XCTAssertEqual(s.phase, .stopped)
        XCTAssertTrue(store.active.isEmpty)
    }

    @MainActor func testAnswerReachesTheAgentOnce() throws {
        let store = Spaces()
        let s = working(store, owner: "a")
        s.pending = .question("Which one?")
        s.transition(.waiting, "Waiting for your answer")
        var replies = [Reply]()
        try call(store, "a", "status") { replies.append($0) }
        store.decide(s, allow: true, answer: "The | second\none")
        store.update()
        XCTAssertEqual(replies.count, 1)
        XCTAssertTrue(replies[0].text.contains("Answer: The | second\none"))
    }

    @MainActor func testWaitingForTheUserNeverTimesOut() {
        let store = Spaces()
        let s = working(store, owner: "a")
        s.pending = .question("Which one?")
        s.transition(.waiting, "Waiting for your answer")
        s.lifetime = Lifetime(now: Date() - 45 * 60, idle: 30, maximum: 120)
        store.check()
        XCTAssertEqual(s.phase, .waiting)
        s.lifetime = Lifetime(now: Date() - 121 * 60, idle: 30, maximum: 120)
        store.check()
        XCTAssertEqual(s.phase, .stopped)
    }

    @MainActor func testDeniedNewcomerLeavesTheFirstAgentInPlace() {
        let s = working(Spaces(), owner: "a")
        let store = Spaces()
        store.insert(s)
        s.pending = .attach(previous: "a", label: "First")
        s.rebind("b", "Second")
        s.transition(.review, "Second asked to join")
        store.decide(s, allow: false)
        XCTAssertEqual(s.access.owner, "a")
        XCTAssertEqual(s.agent, "First")
    }

    @MainActor func testLogTellsTheTruthAboutDecisions() {
        let store = Spaces()
        let s = working(store, owner: "a")
        let button = Control(node: AXUIElementCreateSystemWide(), role: "AXButton", label: "Send", canPress: true)
        s.pending = .act([Action(ref: "1.1", control: button, text: nil)])
        store.decide(s, allow: true)
        XCTAssertEqual(s.log.first?.1, "Approved: press “Send”")
        XCTAssertFalse(s.log.contains { $0.1.contains("said no") })
        s.helping = true
        store.stop(s)
        XCTAssertFalse(s.helping)
    }

    @MainActor func testRequestsReadAsOneList() {
        let node = AXUIElementCreateSystemWide()
        let email = Control(node: node, role: "AXTextField", label: "Email", canSet: true)
        let notes = Control(node: node, role: "AXTextArea", label: "", canSet: true, length: 9)
        let send = Control(node: node, role: "AXButton", label: "Send", canPress: true)
        let s = working(Spaces(), owner: "a")
        s.pending = .act([
            Action(ref: "1.1", control: email, text: "a@b.c"), Action(ref: "1.2", control: notes, text: "Hi"),
        ])
        XCTAssertEqual(
            s.requestText,
            "1. Set “Email” to “a@b.c”\n2. Replace “text area” with “Hi”")
        XCTAssertEqual(s.headline, "wants to set 2 fields")
        s.pending = .act([Action(ref: "1.3", control: send, text: nil)])
        XCTAssertEqual(s.headline, "wants to press “Send”")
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
                XCTAssertEqual(req.command, "status")
                try channel.write(JSONEncoder().encode(reply), to: server)
            } catch { XCTFail(String(describing: error)) }
        }
        let request = try Request("test", "status", [:])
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
                let reply = try channel.call(Request("test", "status", [:]))
                XCTAssertEqual(reply.text, "status")
                XCTAssertEqual(reply.png, Data(repeating: 0xab, count: 200000))
            } catch { XCTFail(String(describing: error)) }
        }
        wait(for: [done], timeout: 12)
    }
}
