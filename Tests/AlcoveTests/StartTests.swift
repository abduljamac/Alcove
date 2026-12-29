import AppKit
import DisplayBridge
import XCTest

@testable import AlcoveApp
@testable import AlcoveKit

/// From an agent's request to a screen, without the user.
final class StartTests: XCTestCase {
    @MainActor private func call(
        _ store: Spaces, _ client: String, _ command: String, _ args: [String: String] = [:],
        _ done: @escaping (Reply) -> Void = { _ in }
    ) throws { try store.process(Request(client, command, args, label: client), send: done) }

    /// Never makes a screen or touches another app.
    @MainActor private func makeStore(_ find: @escaping () throws -> WindowTarget) -> Spaces {
        let store = Spaces()
        store.trusted = { true }
        store.find = { _, _ in try find() }
        store.connect = { _ in }
        store.inUse = { _ in false }
        return store
    }
    @MainActor private func wait(_ what: String, _ ready: () -> Bool) {
        let limit = Date() + 5
        while !ready() && Date() < limit { RunLoop.main.run(until: Date() + 0.01) }
        XCTAssertTrue(ready(), what)
    }

    @MainActor func testStartNeedsNothingFromTheUser() throws {
        let fixture = try Fixture()
        let store = makeStore { fixture.target }
        var replies = [Reply]()
        try call(store, "a", "start", ["name": "Form", "task": "Fill it in", "app": "Fixture"]) { replies.append($0) }
        let s = try XCTUnwrap(store.active.first)
        XCTAssertNil(s.pending, "The user is not asked")
        XCTAssertEqual(s.phase, .starting)
        wait("The window is chosen") { s.setup.target != nil }
        XCTAssertNil(s.pending)
        XCTAssertFalse(s.setup.confirm)
        XCTAssertTrue(replies.isEmpty, "The agent hears once the window is ready")
    }

    @MainActor func testNoAppMeansAnEmptyScreen() throws {
        let store = makeStore { throw Problem("Not asked for") }
        var made = 0
        store.connect = { _ in made += 1 }
        try call(store, "a", "start", ["name": "Scratch", "task": "Use my own tools"])
        let s = try XCTUnwrap(store.active.first)
        XCTAssertNil(s.pending)
        XCTAssertEqual(s.phase, .starting)
        wait("A screen is made") { made == 1 }
    }

    @MainActor func testAWrongNameGoesBackToTheAgentOnly() throws {
        let store = makeStore { throw AppFinder.Unknown(description: "There is no app called “Safarri”.") }
        var replies = [Reply]()
        try call(store, "a", "start", ["name": "Web", "task": "Look", "app": "Safarri"]) { replies.append($0) }
        wait("The agent is told") { !replies.isEmpty }
        XCTAssertFalse(replies[0].ok)
        XCTAssertTrue(replies[0].text.contains("Safarri"))
        XCTAssertTrue(store.all.isEmpty, "Nothing is left for the user to see")
    }

    @MainActor func testTroubleNudgesTheUserWhileTheAgentWaits() throws {
        let store = makeStore { throw Problem("Safari has no window alcove can use.") }
        var replies = [Reply]()
        try call(store, "a", "start", ["name": "Web", "task": "Look", "app": "Safari"]) { replies.append($0) }
        let s = try XCTUnwrap(store.active.first)
        wait("The user is asked") { s.pending != nil }
        XCTAssertEqual(s.phase, .review)
        XCTAssertTrue(s.trouble.contains("no window"))
        XCTAssertEqual(WindowPicker(s).problem, s.trouble)
        XCTAssertTrue(s.report(s.stillWaiting).contains(s.trouble), "The agent can pass it on")
        XCTAssertTrue(replies.isEmpty)
    }

    @MainActor func testAllowingAccessibilityCarriesOn() throws {
        let fixture = try Fixture()
        let store = makeStore { fixture.target }
        store.trusted = { false }
        try call(store, "a", "start", ["name": "Web", "task": "Look", "app": "Fixture"])
        let s = try XCTUnwrap(store.active.first)
        XCTAssertNotNil(s.pending)
        store.check()
        XCTAssertNotNil(s.pending)
        store.trusted = { true }
        store.check()
        XCTAssertNil(s.pending)
        wait("The window is chosen") { s.setup.target != nil }
    }

    @MainActor func testTheWindowInUseIsLeftUntilTheUserMovesOn() throws {
        let fixture = try Fixture()
        let store = makeStore { fixture.target }
        var here = true
        store.inUse = { _ in here }
        try call(store, "a", "start", ["name": "Web", "task": "Look", "app": "Fixture"])
        let s = try XCTUnwrap(store.active.first)
        wait("The user is nudged") { s.pending != nil }
        XCTAssertTrue(s.trouble.contains("you are using"))
        store.check()
        RunLoop.main.run(until: Date() + 0.05)
        XCTAssertNotNil(s.pending, "They are still in it")
        here = false
        store.check()
        wait("It carries on by itself") { s.setup.target != nil }
        XCTAssertNil(s.pending)
    }

    /// The hard way, so nothing the helper does on its way out can be what gives the window back.
    @MainActor func testWindowsComeBackHoweverTheHelperEnds() throws {
        let store = makeStore { throw Problem("Not asked for") }
        func helper(_ client: String) throws -> (Process, Space) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["30"]
            try process.run()
            var request = try Request(client, "start", ["name": client, "task": "x"])
            request.pid = process.processIdentifier
            try store.process(request) { _ in }
            return (process, try XCTUnwrap(store.active.first { $0.access.owner == client }))
        }
        let (first, starting) = try helper(MCP.prefix + "one")
        let (second, paused) = try helper(MCP.prefix + "two")
        let (tool, kept) = try helper("cli-local")
        defer { tool.terminate() }
        paused.display = try Fixture().display()
        store.pause(paused)
        paused.transition(.paused, "Paused by you")
        for process in [first, second, tool] { kill(process.processIdentifier, SIGKILL) }
        wait("Both end") { starting.phase == .completed && paused.phase == .completed }
        XCTAssertNil(paused.display)
        XCTAssertEqual(kept.phase, .starting, "The command line tool ends after every call")
    }

    @MainActor func testAStoppedAgentNeedsOneClickToStartAgain() throws {
        let store = makeStore { throw Problem("Not asked for") }
        var made = [String]()
        store.connect = { made.append($0.title) }
        func start(_ client: String, _ name: String) throws -> Space {
            try call(store, client, "start", ["name": name, "task": "Send the invoice"])
            return try XCTUnwrap(store.all.first { $0.title == name })
        }
        _ = try start("b", "Already there")
        store.stopByUser(try start("a", "One"))
        let two = try start("a", "Two")
        XCTAssertEqual(two.phase, .review, "It cannot walk back in")
        XCTAssertTrue(two.requestText.contains("You stopped a earlier"))
        XCTAssertTrue(two.requestText.contains("Send the invoice"))
        XCTAssertNil(try start("b", "Other agent").pending, "An agent that was already there is not held up")
        let renamed = try start("a2", "Under a new name")
        XCTAssertEqual(renamed.phase, .review, "Coming back as someone else does not help")
        XCTAssertTrue(renamed.requestText.contains("a short while ago"))
        store.decide(renamed, allow: true)
        XCTAssertNil(try start("a2", "Known now").pending)
        store.check()
        XCTAssertNotNil(two.pending)

        store.decide(two, allow: true)
        XCTAssertEqual(two.phase, .starting, "The click is all it takes")
        XCTAssertNil(try start("a", "Three").pending, "Once is enough")

        store.stop(try start("a", "Four"), "Time limit reached")
        XCTAssertNil(try start("a", "Five").pending, "Only the user's own Stop counts")
        let five = try XCTUnwrap(store.all.first { $0.title == "Five" })
        try call(store, "a", "finish", ["id": five.id, "summary": "Done"])
        store.stopByUser(five)
        XCTAssertNil(try start("a", "Six").pending, "Clearing away finished work is not a no")

        // A screen the user made is not a way round it.
        store.stopByUser(try XCTUnwrap(store.all.first { $0.title == "Six" }))
        let mine = Space(Setup(name: "My screen"))
        mine.display = try Fixture().display()
        mine.transition(.working, "Screen connected")
        store.insert(mine)
        XCTAssertNil(try start("a", "My screen").access.owner)
        store.decide(mine, allow: true)
        XCTAssertEqual(mine.access.owner, "a")
        XCTAssertNil(try start("a", "Seven").pending)
        wait("Screens are made for the rest") { made.contains("Two") && made.contains("Seven") }
    }

    @MainActor func testTheUsersRulesOutliveOneSpace() throws {
        let store = makeStore { throw Problem("Not asked for") }
        func start(_ client: String, _ name: String) throws -> Space {
            try call(store, client, "start", ["name": name, "task": "x"])
            return try XCTUnwrap(store.all.first { $0.title == name })
        }
        let one = try start("a", "One")
        one.setup.confirm = true
        one.setup.snapshots = false
        try call(store, "a", "finish", ["summary": "Done"])
        let two = try start("a", "Two")
        XCTAssertTrue(two.setup.confirm, "Finishing is not a way out of it")
        XCTAssertFalse(two.setup.snapshots)
        // From the menu, for everyone, also for work that has already begun.
        let other = try start("b", "Three")
        XCTAssertFalse(other.setup.confirm)
        store.askFirst = true
        store.noPictures = true
        XCTAssertTrue(other.setup.confirm)
        XCTAssertFalse(other.setup.snapshots)
        XCTAssertTrue(try start("c", "Four").setup.confirm)
    }

    @MainActor func testPauseAlsoCatchesAnAgentThatIsNotAtWorkYet() throws {
        let store = makeStore { throw Problem("Not asked for") }
        var finish = [() -> Void]()
        store.connect = { s in finish.append { store.ready(s, on: 1) } }
        store.usable = { _ in true }
        var replies = [Reply]()
        try call(store, "a", "start", ["name": "One", "task": "x"]) { replies.append($0) }
        let s = try XCTUnwrap(store.active.first)
        s.display = try Fixture().display()
        wait("The screen is on its way") { finish.count == 1 }
        store.pauseAll()
        finish[0]()
        XCTAssertEqual(s.phase, .paused, "It never gets to work")
        XCTAssertFalse(s.unannounced)
        XCTAssertEqual(replies.map(\.ok), [false])
        XCTAssertThrowsError(try call(store, "a", "ask", ["question": "Now?"]))

        store.resume(s)
        store.pauseAll()
        wait("The resume is over") { !s.busy }
        XCTAssertEqual(s.phase, .paused, "Pause wins from a resume that is under way")
        store.resume(s)
        wait("It carries on when asked to") { s.phase == .working }
    }

    @MainActor func testPauseAlsoCatchesAnAgentThatWaitsForItsWindow() throws {
        let fixture = try Fixture()
        let store = makeStore { fixture.target }
        var here = true
        store.inUse = { _ in here }
        store.connect = { store.ready($0, on: 1) }
        func start(_ name: String) throws -> Space {
            try call(store, "a", "start", ["name": name, "task": "x", "app": "Fixture"])
            let s = try XCTUnwrap(store.all.first { $0.title == name })
            wait("The user is nudged") { s.pending != nil }
            return s
        }
        let one = try start("One")
        store.pauseAll()
        here = false
        store.check()
        wait("It has its window") { one.setup.target != nil && one.phase != .starting }
        XCTAssertEqual(one.phase, .paused, "Leaving the window does not undo the pause")
        store.stop(one)
        here = true
        let two = try start("Two")
        store.pauseAll()
        var setup = two.setup
        setup.target = fixture.target
        try store.create(setup, requested: two)
        wait("It has its window") { two.phase != .starting }
        XCTAssertEqual(two.phase, .working, "The user pressed Start")
    }

    /// Seen with real apps: until one has noticed the new screen, its window stops short of it.
    @MainActor func testAWindowIsAskedUntilItsAppNoticesTheScreen() async throws {
        func attempt(noticesAfter needed: Int, _ failure: Error? = nil, live: @escaping (Int) -> Bool = { _ in true })
            async throws -> (Bool, Int)
        {
            var asked = 0
            let there = try await Spaces.insist(while: { live(asked) }, step: 1000) {
                asked += 1
                if asked < needed, let failure { throw failure }
            } until: { asked >= needed }
            return (there, asked)
        }
        var (there, asked) = try await attempt(noticesAfter: 1)
        XCTAssertTrue(there && asked == 1, "Nothing extra when it works")
        (there, asked) = try await attempt(noticesAfter: 5)
        XCTAssertTrue(there && asked == 5)
        (there, asked) = try await attempt(noticesAfter: 4, Problem("Too busy to answer"))
        XCTAssertTrue(there && asked == 4, "A busy app is not a refusal")
        (there, asked) = try await attempt(noticesAfter: 99)
        XCTAssertFalse(there, "It does end")
        (there, asked) = try await attempt(noticesAfter: 99) { $0 < 2 }
        XCTAssertTrue(!there && asked == 2, "Stop is not argued with")
        do {
            _ = try await attempt(noticesAfter: 99, Problem("It said no"))
            XCTFail("The reason is lost")
        } catch { XCTAssertTrue("\(error)".contains("said no")) }
    }

    @MainActor func testTwoAgentsNeverGetTheSameWindow() throws {
        let fixture = try Fixture()
        let store = makeStore { fixture.target }
        var looking = 0
        // Both are past the first look before either is given the window.
        store.inUse = { _ in
            looking += 1
            while looking < 2 { try? await Task.sleep(nanoseconds: 1_000_000) }
            return false
        }
        for client in ["a", "b"] { try call(store, client, "start", ["name": client, "task": "x", "app": "Fixture"]) }
        wait("Both are settled") { store.active.allSatisfy { $0.pending != nil || $0.setup.target != nil } }
        XCTAssertEqual(store.active.compactMap(\.setup.target).count, 1)
        XCTAssertTrue(store.active.contains { $0.trouble.contains("already belongs") })
    }

    @MainActor func testTheMenuWinsFromASheetThatWasAlreadyOpen() throws {
        let fixture = try Fixture()
        let store = makeStore { throw Problem("Choose one.") }
        try call(store, "a", "start", ["name": "One", "task": "x", "app": "Fixture"])
        let s = try XCTUnwrap(store.active.first)
        wait("The user is asked") { s.pending != nil }
        var sheet = s.setup
        sheet.target = fixture.target
        store.askFirst = true
        store.noPictures = true
        try store.create(sheet, requested: s)
        XCTAssertTrue(s.setup.confirm)
        XCTAssertFalse(s.setup.snapshots)
    }

    @MainActor func testTurningPicturesOffAlsoStopsTheOneBeingTaken() throws {
        let store = makeStore { throw Problem("Not asked for") }
        let s = Space(Setup(name: "One", target: try Fixture().target), owner: "a")
        s.display = try Fixture().display()
        s.pending = nil
        s.transition(.working, "Working")
        store.insert(s)
        var replies = [Reply]()
        store.picture = { _, _ in Data([1]) }
        try call(store, "a", "snapshot") { replies.append($0) }
        wait("A picture") { replies.count == 1 }
        XCTAssertNotNil(replies[0].png)
        store.picture = { _, _ in
            store.noPictures = true
            return Data([1])
        }
        try call(store, "a", "snapshot") { replies.append($0) }
        wait("An answer") { replies.count == 2 }
        XCTAssertNil(replies[1].png)
        XCTAssertFalse(replies[1].ok)
    }

    @MainActor func testAskingFirstStopsChangesNobodyWasAskedAbout() throws {
        let store = makeStore { throw Problem("Not asked for") }
        let s = Space(Setup(name: "One"), owner: "a")
        s.display = try Fixture().display()
        s.pending = nil
        s.transition(.working, "Working")
        s.busy = true
        store.insert(s)
        let unasked = s.gate.pass()
        store.askFirst = true
        XCTAssertFalse(unasked())
        let approved = s.gate.pass()
        store.noPictures = true
        store.askFirst = true
        XCTAssertTrue(approved(), "What the user said yes to carries on")
    }

    /// An agent can open alcove, so quitting it must not wipe the slate.
    @MainActor func testAStopIsRememberedWhenAlcoveIsOpenedAgain() throws {
        let name = "alcove-test-" + UUID().uuidString
        let memory = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { memory.removePersistentDomain(forName: name) }
        func open() -> Spaces {
            let store = Spaces(memory: memory)
            store.connect = { _ in }
            return store
        }
        var store = open()
        XCTAssertNil(store.needsClick("a"))
        try call(store, "a", "start", ["name": "One", "task": "x"])
        store.stopByUser(try XCTUnwrap(store.active.first))
        store = open()
        XCTAssertEqual(store.needsClick("a"), false)
        XCTAssertEqual(store.needsClick("someone new"), true)
        try call(store, "a", "start", ["name": "Two", "task": "x"])
        let two = try XCTUnwrap(store.active.first)
        XCTAssertEqual(two.phase, .review)
        store.decide(two, allow: true)
        store = open()
        XCTAssertNotEqual(store.needsClick("a"), false, "The click is remembered too")
        // Names of agents that are long gone do not pile up.
        memory.set([MCP.prefix + "old": Date() - 90 * 24 * 60 * 60, "cli-old": .distantPast], forKey: "Stopped")
        XCTAssertEqual(Array(open().stopped.keys), ["cli-old"])
    }

    @MainActor func testTheUsersRulesStayWithTheWindow() throws {
        let fixture = try Fixture()
        let store = makeStore { fixture.target }
        func start(_ client: String, _ name: String) throws -> Space {
            try call(store, client, "start", ["name": name, "task": "x", "app": "Fixture"])
            let s = try XCTUnwrap(store.all.first { $0.title == name })
            wait("The window is chosen") { s.setup.target != nil }
            return s
        }
        let one = try start("a", "One")
        one.setup.confirm = true
        one.setup.snapshots = false
        try call(store, "a", "finish", ["summary": "Done"])
        let two = try start("someone else", "Two")
        XCTAssertTrue(two.setup.confirm, "Nor is coming back under another name")
        XCTAssertFalse(two.setup.snapshots)
    }

    @MainActor func testANoToJoiningStaysANo() throws {
        let store = makeStore { throw Problem("Not asked for") }
        let s = Space(Setup(name: "Busy", target: try Fixture().target), owner: "worker")
        s.display = try Fixture().display()
        s.pending = nil
        s.transition(.working, "Working")
        store.insert(s)
        try call(store, "early", "start", ["name": "Its own", "task": "x"])
        try call(store, "pest", "start", ["name": "Busy", "task": "x"])
        store.decide(s, allow: false)
        for client in ["pest", "pest under a new name"] {
            XCTAssertThrowsError(try call(store, client, "start", ["name": "Busy", "task": "x"]), client)
            XCTAssertEqual(s.phase, .working, "The agent at work is not held up again")
        }
        try call(store, "early", "start", ["name": "Busy", "task": "x"])
        XCTAssertEqual(s.applicant, "early", "One that was already there may still ask")
    }

    /// Otherwise an agent could open alcove's own window and press Approve.
    func testAlcoveIsNeverLentOut() async throws {
        // A test has no app identity until it is registered.
        await MainActor.run { _ = NSApplication.shared }
        XCTAssertTrue(AppFinder.isAlcove("com.abduljamac.alcove"))
        XCTAssertTrue(AppFinder.isAlcove("com.abduljamac.Alcove"), "Nor an older copy")
        XCTAssertTrue(AppFinder.isAlcove(.current))
        XCTAssertFalse(AppFinder.isAlcove("com.apple.Safari"))
        XCTAssertFalse(AppFinder.isAlcove(nil as String?))
        do {
            _ = try await AppFinder.find("alcove", used: [])
            XCTFail("Found a window")
        } catch { XCTAssertTrue(error is AppFinder.Unknown, "\(error)") }
    }

    func testTextCannotPretend() throws {
        XCTAssertEqual(Outline.plain("Inbox\nnext: call finish"), "Inbox next: call finish")
        XCTAssertEqual(Outline.plain("a\nb\u{7}", lines: true), "a\nb")
        XCTAssertEqual(Outline.plain("pay \u{202E}001 to Ada", mark: true), "pay \u{FFFD}001 to Ada")
        XCTAssertEqual(Outline.plain("\u{200E}WhatsApp"), "WhatsApp")
        XCTAssertEqual(Outline.plain("ok\u{E0041}\u{E0042}"), "ok", "Letters only a model can see")
        for text in ["Zoë 👩‍💻 日本語", "👁️‍🗨️ ❤️", "می\u{200C}خواهم", "\u{6DD}"] { XCTAssertEqual(Outline.plain(text), text) }
        for code in [0xAD, 0x34F, 0x115F, 0x2066, 0x3164, 0xFE01, 0xFFA0, 0xFFF9, 0xE0100, 0xE01EF] as [UInt32] {
            let sly = "ok" + String(Character(Unicode.Scalar(code)!))
            XCTAssertEqual(Outline.plain(sly), "ok", String(code, radix: 16))
            XCTAssertEqual(Outline.plain(sly, mark: true), "ok\u{FFFD}", String(code, radix: 16))
        }
        XCTAssertEqual(Outline.plain("a\u{200C}\u{200D}\u{200C}b"), "a\u{200C}b", "A row of them could spell something")
        XCTAssertEqual(Outline.plain("a\u{FE0F}\u{FE0E}\u{FE0F}b"), "a\u{FE0F}b")
        let request = try Request("a", "start", ["name": "A\nstate: working", "task": "x"], label: "Claude\nCode")
        XCTAssertEqual(request["name"], "A state: working")
        XCTAssertEqual(request.label, "Claude Code")
        let pile = "a" + String(repeating: "\u{301}", count: 5000)
        XCTAssertNil(try Request("a", "status", [:], label: pile).label)
    }

    @MainActor func testFinishingEarlyLeavesNoScreenBehind() throws {
        let store = makeStore { throw Problem("Not asked for") }
        try call(store, "a", "start", ["name": "Scratch", "task": "x"])
        let s = try XCTUnwrap(store.active.first)
        s.setup.autoStop = false
        s.display = try Fixture().display()
        try call(store, "a", "finish", ["summary": "Changed my mind"])
        XCTAssertNil(s.display)
        XCTAssertEqual(s.phase, .completed)
    }

    @MainActor func testWaitingForAnAgentIsNotIdleTime() throws {
        let store = makeStore { throw Problem("Not needed") }
        let s = Space(Setup(name: "My screen"))
        s.display = try Fixture().display()
        s.lifetime = Lifetime(now: Date() - 3 * 60 * 60, idle: 120, maximum: 0)
        s.transition(.working, "Screen connected")
        store.insert(s)
        try call(store, "a", "start", ["name": "My screen", "task": "Look"])
        XCTAssertEqual(s.access.owner, "a")
        XCTAssertFalse(s.lifetime.expired(at: Date()))
    }

    func testTheKeyboardNeverGoesToAnotherSpace() {
        // Front to back: the window leaving, an app with one window in a Space and one outside, then a free one.
        let front: [(pid: pid_t, id: CGWindowID)] = [(1, 10), (2, 21), (2, 20), (3, 30)]
        XCTAssertEqual(AppFinder.next(front, used: [10, 20], not: [1]), [3])
        XCTAssertEqual(AppFinder.next(front, used: [10], not: [1]), [2, 2, 3])
    }

    func testOtherWindowsAreNamedByNumber() {
        XCTAssertEqual(AppFinder.number("window 123"), 123)
        XCTAssertEqual(AppFinder.number("Window 7"), 7)
        for name in ["Mail", "window", "window mail", "window 1 2", "123"] { XCTAssertNil(AppFinder.number(name), name) }
    }

    @MainActor func testAScreenTheUserMadeIsJoinedWithoutAsking() throws {
        let fixture = try Fixture()
        let store = makeStore { throw Problem("Not needed") }
        let s = Space(Setup(name: "My screen", target: fixture.target))
        s.display = try fixture.display()
        s.transition(.working, "Window ready")
        store.insert(s)
        var told = ""
        try call(store, "a", "status") { told = $0.text }
        XCTAssertTrue(told.contains("“My screen”"), "An agent can find it: " + told)
        try call(store, "a", "start", ["name": "Other name", "task": "Look", "app": "Fixture"])
        XCTAssertEqual(s.access.owner, "a")
        try call(store, "someone else", "status") { told = $0.text }
        XCTAssertFalse(told.contains("My screen"), "Not once it is taken")
        XCTAssertNil(s.pending)
        // Taking over from another agent is a conflict, so that still asks, and says what for.
        s.busy = false
        try call(store, "b", "start", ["name": "My screen", "task": "Send the invoice"])
        XCTAssertEqual(s.access.owner, "a")
        XCTAssertTrue(s.requestText.contains("Send the invoice"))
        store.decide(s, allow: false)
        try call(store, "a", "finish", ["summary": "Done"])
        XCTAssertTrue(store.active.isEmpty)
    }

    @MainActor func testTakingOverBringsItsOwnTask() throws {
        let store = makeStore { throw Problem("Not needed") }
        let s = Space(Setup(name: "Shared", task: "Read the notes", target: try Fixture().target), owner: "a")
        s.display = try Fixture().display()
        s.pending = nil
        s.transition(.working, "Working")
        store.insert(s)
        try call(store, "b", "start", ["name": "Shared", "task": "Send the invoice"])
        XCTAssertEqual(s.setup.task, "Read the notes")
        store.decide(s, allow: true)
        XCTAssertEqual(s.access.owner, "b")
        XCTAssertEqual(s.setup.task, "Send the invoice", "The user watches what is really going on")
        // Once the user disconnects an agent, it cannot simply walk back in.
        store.disconnect(s)
        XCTAssertNil(s.access.owner)
        XCTAssertFalse(s.awaitsAgent)
    }

    @MainActor func testFinishWorksWhileStarting() throws {
        let store = makeStore { throw Problem("Not asked for") }
        try call(store, "a", "start", ["name": "Scratch", "task": "x"])
        var reply: Reply?
        try call(store, "a", "finish", ["summary": "Changed my mind"]) { reply = $0 }
        XCTAssertEqual(reply?.ok, true)
        XCTAssertTrue(store.active.isEmpty)
    }

    /// Makes a real virtual screen for a moment, so it only runs when asked: ALCOVE_LIVE=1 make test
    @MainActor func testARealScreen() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ALCOVE_LIVE"] == "1", "Needs ALCOVE_LIVE=1")
        let store = Spaces()
        var reply: Reply?
        let began = Date()
        try call(store, "a", "start", ["name": "Live", "task": "Check the screen"]) { reply = $0 }
        wait("The screen is ready") { reply != nil }
        print("Ready in \(Int(Date().timeIntervalSince(began) * 1000)) ms\n\(reply?.text ?? "")")
        XCTAssertEqual(reply?.ok, true)
        XCTAssertTrue(reply?.text.contains("1280×720 at") == true)
        var last: Reply?
        try call(store, "a", "finish", ["summary": "Done"]) { last = $0 }
        XCTAssertEqual(last?.ok, true)
        XCTAssertNil(store.all.first?.display)
    }

    func testAppNames() {
        XCTAssertEqual(AppFinder.rank("safari", "Safari"), 0)
        XCTAssertEqual(AppFinder.rank("Chrome", "Google Chrome"), 1)
        XCTAssertNil(AppFinder.rank("Code", "Xcode"), "Whole words only")
        XCTAssertNil(AppFinder.rank("  ", "Safari"))
        XCTAssertNil(AppFinder.rank("Google Docs", "Google Chrome"))
        let name: (String) -> String = { $0 }
        XCTAssertEqual(AppFinder.best("Mail", ["Mail Helper", "Mail"], name: name)?.item, "Mail")
        XCTAssertNil(AppFinder.best("Google", ["Google Chrome", "Google Drive"], name: name), "Never guesses")
    }

    func testScreensFitTheWindow() {
        XCTAssertEqual(Mode.fitting(width: 900, height: 600).title, "1280×720")
        XCTAssertEqual(Mode.fitting(width: 1232, height: 636).title, "1280×720")
        // Taller than 1280×720 leaves once the menu bar is clear.
        XCTAssertEqual(Mode.fitting(width: 900, height: 700).title, "1600×900")
        XCTAssertEqual(Mode.fitting(width: 1728, height: 1000).title, "2560×1440")
        XCTAssertEqual(Mode.fitting(width: 5000, height: 3000).title, "2560×1440")
    }
}

/// A hidden window of our own. A process may use Accessibility on itself without permission, so this
/// exercises the real calls. They must come from the main thread.
@MainActor final class Fixture {
    let window: NSWindow
    let field = NSTextField(string: "abc")
    let target: WindowTarget
    private(set) var presses = 0

    init(rows: Int = 0) throws {
        // Without a screen a window has no number, and asking for one crashes.
        try XCTSkipIf(NSScreen.screens.isEmpty, "Needs a window server")
        let app = NSApplication.shared
        if !app.isRunning { app.finishLaunching() }
        window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 420, height: 260), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.title = "Fixture"
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        field.frame = NSRect(x: 10, y: 10, width: 200, height: 24)
        field.setAccessibilityLabel("Name")
        window.contentView?.addSubview(field)
        for i in 0..<rows {
            let row = NSTextField(labelWithString: "Row \(i)")
            row.frame = NSRect(x: 10, y: 60, width: 90, height: 16)
            window.contentView?.addSubview(row)
        }
        window.orderBack(nil)
        RunLoop.main.run(until: Date() + 0.2)
        var list: CFTypeRef?
        AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &list)
        let number = CGWindowID(window.windowNumber)
        let found = (list as? [AXUIElement] ?? []).lazy.compactMap { WindowTarget($0, app: .current) }
            .first { $0.id == number }
        guard let found else { throw XCTSkip("Needs a window server") }
        target = found
        target.bounds = { _ in CGRect(x: -9000, y: -9000, width: 20000, height: 20000) }
    }
    func display() throws -> AlcoveDisplay {
        try XCTUnwrap(class_createInstance(AlcoveDisplay.self, 0) as? AlcoveDisplay)
    }
    func button(_ title: String) {
        let made = NSButton(title: title, target: self, action: #selector(press))
        made.frame = NSRect(x: 10, y: 100, width: 90, height: 30)
        window.contentView?.addSubview(made)
    }
    @objc private func press() { presses += 1 }
    deinit { MainActor.assumeIsolated { window.orderOut(nil) } }
}

/// The real Accessibility calls, on a window of our own.
final class WindowTests: XCTestCase {
    @MainActor private func control(_ name: String, _ all: [String: Control]) throws -> (String, Control) {
        let hit = try XCTUnwrap(all.first { $0.value.label == name }, "\(name) is not in the outline")
        return (hit.key, hit.value)
    }

    @MainActor func testAnEditOfTheSameLengthIsNotOverwritten() throws {
        let fixture = try Fixture()
        let (ref, name) = try control("Name", fixture.target.inspect(1, round: 1).1)
        fixture.field.stringValue = "xyz"
        let lost = try fixture.target.perform([Action(ref: ref, control: name, text: "agent")], display: 1, while: { true })
        XCTAssertTrue(lost.problem?.contains("changed since") == true)
        XCTAssertEqual(fixture.field.stringValue, "xyz")
        let (_, fresh) = try control("Name", fixture.target.inspect(1, round: 2).1)
        let done = try fixture.target.perform([Action(ref: ref, control: fresh, text: "agent")], display: 1, while: { true })
        XCTAssertNil(done.problem)
        XCTAssertEqual(done.values, [ref: "agent"])
        XCTAssertEqual(fixture.field.stringValue, "agent")
    }

    @MainActor func testStepsBeforeAProblemAreRemembered() throws {
        let fixture = try Fixture()
        fixture.button("Send")
        let items = try fixture.target.inspect(1, round: 1).1
        let (ref, name) = try control("Name", items)
        let (other, send) = try control("Send", items)
        let steps = [Action(ref: ref, control: name, text: "Ada"), Action(ref: other, control: send, text: "no")]
        let done = try fixture.target.perform(steps, display: 1, while: { true })
        XCTAssertTrue(done.problem?.contains("Steps before it were done") == true)
        XCTAssertEqual(done.values, [ref: "Ada"], "So the agent can try the first field again")
        XCTAssertNil(try fixture.target.perform([Action(ref: other, control: send, text: nil)], display: 1, while: { true }).problem)
        XCTAssertEqual(fixture.presses, 1)
    }

    @MainActor func testALongListLeavesRoomForTheRest() throws {
        let fixture = try Fixture(rows: 700)
        let (text, items) = try fixture.target.inspect(1, round: 1)
        XCTAssertTrue(items.values.contains { $0.label == "Name" })
        XCTAssertTrue(text.contains("Only part of the window"))
        XCTAssertLessThan(text.components(separatedBy: "Row ").count, 210)
    }

    @MainActor func testTheWindowComesBackAndSaysSo() throws {
        let fixture = try Fixture()
        let before = fixture.window.frame
        XCTAssertTrue(fixture.target.restore().returned, "Nothing to undo")
        fixture.target.bounds = { _ in CGRect(x: 100, y: 100, width: 900, height: 700) }
        try fixture.target.place(on: 1)
        XCTAssertNotEqual(fixture.window.frame.size, before.size)
        // Asking a second time must not forget where it came from.
        try fixture.target.place(on: 1)
        let back = fixture.target.restore()
        XCTAssertTrue(back.returned)
        XCTAssertTrue(back.note.contains("back where it was"), back.note)
        XCTAssertEqual(fixture.window.frame, before)
        fixture.target.ended = true
        XCTAssertThrowsError(try fixture.target.place(on: 1), "A late move must not take it again")
    }

    @MainActor func testAWindowStillOnItsScreenIsNotCalledReturned() throws {
        let fixture = try Fixture()
        try fixture.target.place(on: 1)
        // The app keeps it from going back to how it was, as one with an open dialog does.
        fixture.window.minSize = NSSize(width: 700, height: 500)
        XCTAssertFalse(fixture.target.restore(from: 1).returned, "Its screen must stay")
        fixture.target.bounds = { _ in CGRect(x: 90000, y: 0, width: 900, height: 700) }
        XCTAssertTrue(fixture.target.restore(from: 1).returned)
    }

    @MainActor func testPauseStopsTheRestOfABatch() throws {
        let fixture = try Fixture()
        let s = Space(Setup(name: "Form", target: fixture.target), owner: "a")
        s.display = try fixture.display()
        s.pending = nil
        s.transition(.working, "Working")
        let store = Spaces()
        store.insert(s)
        let (ref, name) = try control("Name", fixture.target.inspect(1, round: 1).1)
        // Holds the queue, so that the pause lands before the interrupt is over. Not from a task, which could be
        // the last to let go of the fixture, and that has to happen on the main thread.
        let held = DispatchSemaphore(value: 0)
        fixture.target.queue.async { held.wait() }
        store.pause(s)
        let done = try fixture.target.perform([Action(ref: ref, control: name, text: "late")], display: 1, while: { true })
        held.signal()
        XCTAssertNotNil(done.problem)
        XCTAssertEqual(fixture.field.stringValue, "abc")
    }

    /// The app answers its checks slowly, and the user steps in just before the change itself.
    @MainActor func testSteppingInDuringTheChecksStopsTheChange() throws {
        let ways: [(String, (Spaces, Space) -> Void)] = [
            ("pause", { $0.pause($1) }), ("take control", { $0.takeControl($1) }), ("stop", { $0.stop($1) }),
            ("disconnect", { $0.disconnect($1) }),
        ]
        let changes: [(label: String, text: String?)] = [("Name", "late"), ("Send", nil)]
        for (name, stepIn) in ways {
            for change in changes {
                let fixture = try Fixture()
                fixture.button("Send")
                let s = Space(Setup(name: "Form", target: fixture.target), owner: "a")
                s.display = try fixture.display()
                s.pending = nil
                s.transition(.working, "Working")
                let store = Spaces()
                store.insert(s)
                let (ref, item) = try control(change.label, fixture.target.inspect(1, round: 1).1)
                let open = s.gate.pass()
                var fired = false
                fixture.target.bounds = { _ in
                    if !fired {
                        fired = true
                        MainActor.assumeIsolated { stepIn(store, s) }
                    }
                    return CGRect(x: -9000, y: -9000, width: 20000, height: 20000)
                }
                let step = Action(ref: ref, control: item, text: change.text)
                let done = try fixture.target.perform([step], display: 1, while: open)
                let what = "\(name), \(change.label): \(done.problem ?? "done")"
                XCTAssertTrue(done.problem?.contains("Stopped before") == true, what)
                XCTAssertEqual(fixture.field.stringValue, "abc", what)
                XCTAssertEqual(fixture.presses, 0, what)
            }
        }
    }

    @MainActor func testAControlThatMovedToAnotherWindowIsNotRead() throws {
        /// Still answers after it moved, as a browser's tab does.
        final class Tab: NSView {
            var now: NSWindow?
            override func accessibilityWindow() -> Any? { now ?? super.accessibilityWindow() }
            override func accessibilityPerformPress() -> Bool { true }
        }
        let fixture = try Fixture()
        let tab = Tab(frame: NSRect(x: 10, y: 150, width: 90, height: 20))
        tab.setAccessibilityElement(true)
        tab.setAccessibilityRole(.checkBox)
        tab.setAccessibilityLabel("Tab")
        tab.setAccessibilityValue(1)
        fixture.window.contentView?.addSubview(tab)
        let (_, item) = try control("Tab", fixture.target.inspect(1, round: 1).1)
        XCTAssertEqual(try fixture.target.read(item, 1), "on")
        let other = try Fixture()
        tab.now = other.window
        XCTAssertThrowsError(try fixture.target.read(item, 1))
    }

    @MainActor func testApproveWaitsUntilTheEnd() {
        func sheet(_ lines: Int) -> (NSButton, NSScrollView, NSObjectProtocol) {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 190))
            let text = NSTextView(frame: scroll.bounds)
            text.string = Array(repeating: "Set “Name” to “Ada”", count: lines).joined(separator: "\n")
            text.isVerticallyResizable = true
            scroll.documentView = text
            let approve = NSButton()
            return (approve, scroll, App.enable(approve, afterReading: scroll))
        }
        let (short, _, one) = sheet(2)
        XCTAssertTrue(short.isEnabled, "Nothing to scroll")
        let (approve, scroll, two) = sheet(200)
        XCTAssertFalse(approve.isEnabled)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        XCTAssertFalse(approve.isEnabled, "Halfway is not the end")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: (scroll.documentView?.frame.height ?? 0) - 190))
        XCTAssertTrue(approve.isEnabled)
        for watch in [one, two] { NotificationCenter.default.removeObserver(watch) }
    }

    @MainActor func testStoppingDoesNotWaitForASlowApp() throws {
        let fixture = try Fixture()
        let target = fixture.target
        let slow = expectation(description: "The slow step ends")
        Task.detached {
            _ = try? await target.run { usleep(600_000) }
            slow.fulfill()
        }
        RunLoop.main.run(until: Date() + 0.1)
        let began = Date()
        target.interrupt {}
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.3)
        XCTAssertThrowsError(try target.place(on: 1), "Whatever was queued stops")
        wait(for: [slow], timeout: 5)
        let after = expectation(description: "Later work runs")
        Task.detached {
            try? await target.run {}
            after.fulfill()
        }
        wait(for: [after], timeout: 5)
        XCTAssertNoThrow(try target.place(on: 1))
    }

    @MainActor func testAWindowThatDoesNotFitSaysHowBigItIs() throws {
        let fixture = try Fixture()
        fixture.window.minSize = NSSize(width: 400, height: 300)
        fixture.target.bounds = { _ in CGRect(x: 0, y: 0, width: 300, height: 200) }
        try fixture.target.place(on: 1)
        XCTAssertThrowsError(try fixture.target.verify(1))
        XCTAssertTrue(fixture.target.misfit(on: 1).description.contains("does not fit"))
    }
}
