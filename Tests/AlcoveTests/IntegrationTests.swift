import ApplicationServices
import XCTest
import os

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
        store.trusted = { false }
        var replies = [Reply]()
        try call(store, "a", "start", ["name": "Drafts", "task": "Review", "app": "Notes"]) { replies.append($0) }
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

    /// Agent b asks to join a Space that agent a is working in.
    @MainActor private func joining(_ store: Spaces, _ done: @escaping (Reply) -> Void) throws -> Space {
        let s = working(store, owner: "a")
        // The app accepts a newcomer only where there is a window. Skip straight to the request.
        s.pending = .attach(client: "b", label: "Second")
        s.transition(.review, "Second asked to join")
        try call(store, "b", "status", [:], done)
        return s
    }

    @MainActor func testDeniedNewcomerLearnsNothing() throws {
        let store = Spaces()
        var replies = [Reply]()
        let s = try joining(store) { replies.append($0) }
        s.waiters.append(Waiter(client: "b", command: "start") { replies.append($0) })
        XCTAssertEqual(s.access.owner, "a")
        store.decide(s, allow: false)
        XCTAssertEqual(s.access.owner, "a")
        XCTAssertEqual(s.agent, "a")
        XCTAssertEqual(replies.count, 2)
        for reply in replies {
            XCTAssertFalse(reply.ok)
            XCTAssertTrue(reply.text.contains("did not let you join"))
            XCTAssertFalse(reply.text.contains(s.id))
        }
        XCTAssertThrowsError(try call(store, "b", "inspect", ["id": s.id]))
        try call(store, "b", "status") { XCTAssertEqual($0.text, "You have no Spaces. Call start.") }
    }

    @MainActor func testNewcomerCannotActOrEndTheSpaceWhileWaiting() throws {
        let store = Spaces()
        var held = [Reply]()
        let s = try joining(store) { held.append($0) }
        for (tool, args) in [("inspect", [:]), ("press", ["ref": "1.1"]), ("ask", ["question": "Hi?"])] {
            XCTAssertThrowsError(try call(store, "b", tool, args), tool)
        }
        try call(store, "b", "finish", ["summary": "Done"])
        XCTAssertEqual(s.phase, .working, "Finishing only takes back the request")
        XCTAssertEqual(s.access.owner, "a")
        XCTAssertNil(s.pending)
        XCTAssertEqual(held.count, 1, "The call that was waiting gets an answer too")
        XCTAssertTrue(s.waiters.isEmpty)
        XCTAssertTrue(s.refused.isEmpty)
    }

    @MainActor func testRefusalIsHeardEvenIfNobodyWasWaiting() throws {
        let store = Spaces()
        let s = try joining(store) { _ in }
        s.waiters.removeAll()
        store.stop(s)
        XCTAssertThrowsError(try call(store, "b", "status")) {
            XCTAssertTrue(String(describing: $0).contains("did not let you join"))
        }
        try call(store, "b", "status") { XCTAssertEqual($0.text, "You have no Spaces. Call start.") }
    }

    @MainActor func testLateRefusalIsHeardByIdOrBesideAnotherSpace() throws {
        for byID in [true, false] {
            let store = Spaces()
            let s = try joining(store) { _ in }
            let other = working(store, owner: "b", "Other")
            s.waiters.removeAll()
            store.decide(s, allow: false)
            XCTAssertThrowsError(try call(store, "b", "status", byID ? ["id": s.id] : [:])) {
                XCTAssertTrue(String(describing: $0).contains("did not let you join"))
            }
            try call(store, "b", "status") { XCTAssertTrue($0.text.contains(other.id)) }
        }
    }

    @MainActor func testTheUserCanStepInWhileARequestWaits() throws {
        let fixture = try Fixture()
        let store = Spaces()
        let s = working(store, owner: "a")
        s.setup.target = fixture.target
        s.display = try fixture.display()
        var replies = [Reply]()
        s.pending = .question("Which one?")
        s.transition(.waiting, "Waiting for your answer")
        s.waiters.append(Waiter(client: "a", command: "ask") { replies.append($0) })
        store.takeControl(s)
        XCTAssertEqual(s.phase, .paused)
        XCTAssertTrue(s.helping)
        XCTAssertNil(s.pending)
        XCTAssertEqual(replies.map(\.ok), [false])
    }

    @MainActor func testFailedStepsAreErrorsOnce() throws {
        let store = Spaces()
        let s = working(store, owner: "a")
        s.failed = true
        s.note("Step 1, “Send”: The app refused the press.")
        var replies = [Reply]()
        for _ in 0..<2 { try call(store, "a", "status") { replies.append($0) } }
        XCTAssertEqual(replies.map(\.ok), [false, true])
    }

    @MainActor func testTakeoverTellsTheFirstAgent() throws {
        let store = Spaces()
        var first = [Reply](), second = [Reply]()
        let s = try joining(store) { second.append($0) }
        try call(store, "a", "status") { first.append($0) }
        store.decide(s, allow: true)
        XCTAssertEqual(s.access.owner, "b")
        XCTAssertEqual(s.agent, "Second")
        XCTAssertEqual(second.map(\.ok), [true])
        XCTAssertEqual(first.map(\.ok), [false])
        XCTAssertTrue(first[0].text.contains("no longer yours"))
    }

    @MainActor func testRepliesSayWhenRefsStillWork() {
        let s = working(Spaces(), owner: "a")
        XCTAssertTrue(s.report().contains("next: Call inspect"))
        s.controls["1.1"] = Control(node: AXUIElementCreateSystemWide(), role: "AXButton", label: "Send")
        XCTAssertTrue(s.report().contains("still work"))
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
        let notes = Control(node: node, role: "AXTextArea", label: "", canSet: true, text: "Some text")
        let send = Control(node: node, role: "AXButton", label: "Send", canPress: true)
        let s = working(Spaces(), owner: "a")
        s.pending = .act([
            Action(ref: "1.1", control: email, text: "a@b.c"), Action(ref: "1.2", control: notes, text: "Hi"),
        ])
        XCTAssertEqual(
            s.requestText,
            "2 changes:\n1. Set “Email” to “a@b.c”\n2. Replace “text area” with “Hi”")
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
                let req = try JSONDecoder().decode(Request.self, from: channel.read(server, limit: 32768, within: 5))
                try req.validate()
                XCTAssertEqual(req.command, "status")
                try channel.write(JSONEncoder().encode(reply), to: server)
            } catch { XCTFail(String(describing: error)) }
        }
        let request = try Request("test", "status", [:])
        try channel.write(JSONEncoder().encode(request), to: client)
        let decoded = try JSONDecoder().decode(Reply.self, from: channel.read(client, limit: 12_000_000, within: 5))
        XCTAssertEqual(decoded.png, reply.png)
        wait(for: [done], timeout: 8)
        try channel.write(Data([1, 2, 3]), to: server)
        XCTAssertThrowsError(try channel.read(client, limit: 2, within: 5))
    }

    func testEachConnectionProblemHasItsOwnMessage() throws {
        XCTAssertTrue(LocalChannel.unreachable(ENOENT) is NotRunning)
        XCTAssertTrue(LocalChannel.unreachable(ECONNREFUSED) is NotRunning)
        let denied = String(describing: LocalChannel.unreachable(EPERM))
        XCTAssertTrue(denied.contains("not allowed"))
        XCTAssertFalse(denied.contains("not running"))
        let uuid = UUID()
        let folder = "/tmp/alcove-\(getuid())-\(uuid.uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        XCTAssertThrowsError(try LocalChannel(testID: uuid).call(Request("t", "status", [:]))) {
            XCTAssertTrue($0 is NotRunning)
        }
        XCTAssertEqual(mkdir(folder, 0o755), 0)
        chmod(folder, 0o755)
        XCTAssertThrowsError(try LocalChannel(testID: uuid).call(Request("t", "status", [:]))) {
            XCTAssertTrue(String(describing: $0).contains("not private"))
        }
    }

    func testStartOpensAlcoveAndAsksOnce() throws {
        let uuid = UUID()
        let channel = LocalChannel(testID: uuid)
        defer { try? FileManager.default.removeItem(atPath: "/tmp/alcove-\(getuid())-\(uuid.uuidString)") }
        var listener: DispatchSourceRead?
        defer { listener?.cancel() }
        let seen = OSAllocatedUnfairLock(initialState: 0)
        func open() -> Bool {
            listener = try? channel.listen { _, send in
                seen.withLock { $0 += 1 }
                send(Reply("ready"))
            }
            return listener != nil
        }
        // Only a request for a window is a reason to open an app.
        XCTAssertThrowsError(try channel.call(Request("t", "status", [:]), opening: open))
        XCTAssertNil(listener)
        XCTAssertThrowsError(
            try channel.call(Request("t", "start", ["name": "a", "task": "b"]), opening: { true }, patience: 0.3))
        let done = expectation(description: "Answered")
        let made = open()
        listener?.cancel()
        try XCTSkipUnless(made, "This sandbox forbids binding Unix sockets")
        RunLoop.main.run(until: Date() + 0.1)
        let request = try Request("t", "start", ["name": "a", "task": "b"])
        DispatchQueue.global().async {
            defer { done.fulfill() }
            let reply = try? channel.call(request, opening: { DispatchQueue.main.sync { open() } })
            XCTAssertEqual(reply?.text, "ready")
        }
        wait(for: [done], timeout: 12)
        XCTAssertEqual(seen.withLock { $0 }, 1)
    }

    func testASlowSenderIsCutOff() throws {
        let channel = LocalChannel(testID: UUID())
        var ends = [Int32](repeating: 0, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        let (reader, writer) = (ends[0], ends[1])
        defer { close(reader) }
        DispatchQueue.global().async {
            // Says a long message is coming, then drips. Each byte alone arrives in good time.
            var bytes: [UInt8] = [0, 0, 0xff, 0]
            signal(SIGPIPE, SIG_IGN)
            Darwin.write(writer, &bytes, 4)
            for _ in 0..<40 where Darwin.write(writer, &bytes, 1) == 1 { usleep(50_000) }
            close(writer)
        }
        let began = Date()
        XCTAssertThrowsError(try channel.read(reader, limit: 65536, within: 0.4)) {
            XCTAssertTrue("\($0)".contains("too long"), "\($0)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.5)
    }

    func testSocketRoundTrip() throws {
        let uuid = UUID()
        let channel = LocalChannel(testID: uuid)
        let folder = "/tmp/alcove-\(getuid())-\(uuid.uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let listener: DispatchSourceRead
        do {
            listener = try channel.listen { req, send in
                XCTAssertEqual(req.pid, getpid(), "macOS says who is calling")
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
