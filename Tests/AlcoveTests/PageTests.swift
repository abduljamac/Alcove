import AppKit
import DisplayBridge
import XCTest

@testable import AlcoveApp
@testable import AlcoveKit

/// The list of Spaces in the main window.
final class PageTests: XCTestCase {
    @MainActor private func makeApp() -> App {
        _ = NSApplication.shared
        let app = App()
        app.permissions = { [true, true] }
        return app
    }
    /// A screen that is not connected, enough for a Space to count as running.
    @MainActor private func add(
        _ app: App, _ name: String, _ phase: Phase, _ words: String = "x", owner: String? = "a", running: Bool = false
    ) throws -> Space {
        let s = Space(Setup(name: name), owner: owner, label: owner)
        s.pending = nil
        if running { s.display = try XCTUnwrap(class_createInstance(AlcoveDisplay.self, 0) as? AlcoveDisplay) }
        s.transition(phase, words)
        app.spaces.insert(s)
        return s
    }
    @MainActor private func draw(_ app: App, _ inside: Space? = nil, at y: CGFloat = 0) -> Pane {
        let p = Pane()
        p.frame.size = CGSize(width: 1190, height: 775)
        if let inside { app.detail(p, inside, y) } else { app.gallery(p, y) }
        return p
    }
    @MainActor private func views(_ v: NSView) -> [NSView] { v.subviews.flatMap { [$0] + views($0) } }
    @MainActor private func words(_ v: NSView) -> [String] { views(v).compactMap { ($0 as? NSTextField)?.stringValue } }
    @MainActor private func button(_ v: NSView, _ name: String) -> ActionButton? {
        views(v).compactMap { $0 as? ActionButton }.first { $0.accessibilityLabel() == name }
    }
    @MainActor private func press(_ app: App, _ name: String) throws {
        try XCTUnwrap(button(draw(app), name), "There is no “\(name)”").onPress()
    }

    @MainActor func testOneClickRemovesWhatHasEnded() throws {
        let app = makeApp()
        let old = try add(app, "Old", .stopped)
        let other = try add(app, "Other", .failed, "It did not fit")
        let busy = try add(app, "Busy", .working, running: true)
        XCTAssertNil(button(draw(app), "Remove Busy from the list"))
        app.selected = old
        app.inspected = old
        app.spaces.changed = { [weak app] in app?.letGo() }
        try press(app, "Remove Old from the list")
        XCTAssertTrue(app.spaces.listed.elementsEqual([busy, other], by: ===))
        XCTAssertNil(app.selected, "A key press must not open it again")
        XCTAssertNil(app.inspected)
        XCTAssertFalse(words(draw(app)).contains("Old"))
        XCTAssertNil(button(draw(app), "Clear all"), "One line has its own button")
        _ = try add(app, "Third", .completed)
        try press(app, "Clear all")
        XCTAssertTrue(app.spaces.listed.elementsEqual([busy], by: ===), "What is running stays")
    }

    /// The page is redrawn all the time while agents work, also between pressing a button and letting go.
    @MainActor func testARedrawDoesNotSwallowAClick() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "Needs a window server")
        let app = makeApp()
        if !NSApp.isRunning { NSApp.finishLaunching() }
        let old = try add(app, "Old", .stopped)
        app.spaces.changed = { [weak app] in app?.renderWindow() }
        app.window.isReleasedWhenClosed = false
        app.window.alphaValue = 0
        app.window.orderBack(nil)
        defer { app.window.orderOut(nil) }
        app.renderWindow()
        RunLoop.main.run(until: Date() + 0.1)
        let page = try XCTUnwrap(app.window.contentView)
        let remove = try XCTUnwrap(button(page, "Remove Old from the list"))
        let at = remove.convert(NSPoint(x: remove.bounds.midX, y: remove.bounds.midY), to: nil)
        func post(_ type: NSEvent.EventType) {
            let event = NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: app.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            NSApp.postEvent(event!, atStart: false)
        }
        var redrawn = false
        let during = Timer(timeInterval: 0.02, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard ActionButton.pressed != nil else { return }
                timer.invalidate()
                old.note("News")
                app.renderWindow()
                redrawn = true
                post(.leftMouseUp)
            }
        }
        RunLoop.main.add(during, forMode: .common)
        defer { during.invalidate() }
        post(.leftMouseDown)
        let limit = Date() + 5
        while !old.cleared && Date() < limit {
            if let event = NSApp.nextEvent(matching: .any, until: Date() + 0.02, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        XCTAssertTrue(redrawn)
        XCTAssertTrue(old.cleared, "The click was lost")
        XCTAssertFalse(words(page).contains("Old"), "The page catches up afterwards")
    }

    @MainActor func testClearingTheListForgetsNothingAboutTheAgent() throws {
        let app = makeApp()
        let store = app.spaces
        store.connect = { _ in }
        func call(_ command: String, _ args: [String: String] = [:], _ done: @escaping (Reply) -> Void = { _ in }) throws {
            try store.process(Request("a", command, args, label: "a"), send: done)
        }
        try call("start", ["name": "One", "task": "x"])
        let one = try XCTUnwrap(store.all.first)
        one.setup.confirm = true
        one.setup.snapshots = false
        try call("finish", ["summary": "Added 4 receipts"])
        store.clear([one])
        XCTAssertTrue(store.listed.isEmpty)
        var said = ""
        try call("status", ["id": one.id]) { said = $0.text }
        XCTAssertTrue(said.contains("Added 4 receipts"), "The agent can still read how it ended")
        try call("start", ["name": "Two", "task": "x"])
        let two = try XCTUnwrap(store.all.first)
        XCTAssertEqual(two.title, "Two")
        XCTAssertTrue(two.setup.confirm, "Clearing the list is not a way out of it")
        XCTAssertFalse(two.setup.snapshots)
        XCTAssertFalse(two.cleared)
    }

    @MainActor func testStoppingFromTheListTakesTwoClicks() throws {
        let app = makeApp()
        let one = try add(app, "One", .working, running: true)
        let two = try add(app, "Two", .working, running: true)
        XCTAssertNil(button(draw(app), "Stop One now"))
        try press(app, "Stop One")
        XCTAssertEqual(one.phase, .working)
        try press(app, "Stop One now")
        XCTAssertEqual(one.phase, .working, "A double click is one click")
        app.arming?.at -= 1
        // Asking about another one is not a yes to the first.
        try press(app, "Stop Two")
        app.arming?.at -= 1
        XCTAssertNil(button(draw(app), "Stop One now"))
        try press(app, "Stop Two now")
        XCTAssertEqual(two.phase, .stopped)
        XCTAssertEqual(one.phase, .working)
        XCTAssertNotNil(app.spaces.needsClick("a"), "Its agent has to ask")
        XCTAssertTrue(app.spaces.listed.contains { $0 === two }, "What the agent did can still be read")
    }

    @MainActor func testTheQuestionToStopGoesAway() throws {
        let app = makeApp()
        _ = try add(app, "One", .working, running: true)
        try press(app, "Stop One")
        let limit = Date() + 6
        while app.arming != nil && Date() < limit { RunLoop.main.run(until: Date() + 0.05) }
        XCTAssertNil(app.arming)
        XCTAssertNotNil(button(draw(app), "Stop One"))
    }

    @MainActor func testOnlyWhatCanBeReadIsListed() throws {
        let app = makeApp()
        let mine = try add(app, "Mine", .working, owner: nil, running: true)
        app.spaces.stopByUser(mine)
        XCTAssertTrue(app.spaces.listed.isEmpty, "No agent worked there")
        let failed = try add(app, "Failed", .working, owner: nil, running: true)
        app.spaces.stop(failed, "It did not fit", end: .failed)
        let late = try add(app, "Late", .working, owner: nil, running: true)
        app.spaces.stop(late, "Time limit reached")
        let left = try add(app, "Left", .working, running: true)
        app.spaces.disconnect(left)
        app.spaces.stopByUser(left)
        XCTAssertEqual(app.spaces.listed.map(\.title), ["Left", "Late", "Failed"])
        let shown = words(draw(app))
        for line in ["It did not fit", "Time limit reached", "Ready when your agent is"] { XCTAssertTrue(shown.contains(line), line) }
    }

    @MainActor func testClosingAFinishedScreenKeepsItsResult() throws {
        let app = makeApp()
        let s = try add(app, "Receipts", .completed, "Added 4 receipts", running: true)
        let revision = s.access.revision
        app.spaces.stopByUser(s)
        XCTAssertNil(s.display)
        XCTAssertEqual(s.phase, .completed)
        XCTAssertEqual(s.outcome, "Added 4 receipts")
        XCTAssertEqual(s.access.revision, revision, "The notch must not announce it twice")
        XCTAssertNil(app.spaces.needsClick("a"), "It had finished, so this is not a no")
    }

    @MainActor func testWhatNeedsTheUserComesFirstAndIsSaidOnce() throws {
        let app = makeApp()
        let asking = try add(app, "Asking", .waiting, running: true)
        asking.pending = .question("Which day was the taxi?")
        let changing = try add(app, "Changing", .review, running: true)
        changing.pending = .attach(client: "b", label: "Codex")
        let busy = try add(app, "Busy", .working, "Filling in the address", running: true)
        busy.preview.display = 1
        let p = draw(app)
        let titles = words(p).filter { ["Asking", "Changing", "Busy"].contains($0) }
        XCTAssertEqual(titles, ["Changing", "Asking", "Busy"])
        XCTAssertEqual(words(p).filter { $0.contains("taxi") }.count, 1)
        XCTAssertFalse(words(p).contains { $0.contains("Working") || $0.contains("Waiting for you") })
        XCTAssertNotNil(button(p, "Reply, Asking"))
        XCTAssertNotNil(button(p, "Review, Changing"))
        XCTAssertNil(button(p, "Deny"), "A no needs the whole request")
    }

    @MainActor func testMissingPermissionsAreAlwaysShown() throws {
        let app = makeApp()
        func rows() -> Int { words(draw(app)).filter { $0.contains(" is off, so ") }.count }
        for step in 0..<3 {
            if step == 1 { _ = try add(app, "Old", .failed) }
            if step == 2 { _ = try add(app, "Busy", .working, running: true) }
            for allowed in [[true, true], [false, true], [true, false], [false, false]] {
                app.permissions = { allowed }
                XCTAssertEqual(rows(), allowed.filter { !$0 }.count, "Step \(step), \(allowed)")
            }
        }
    }

    @MainActor func testKeysOnlyActOnWhatIsRunning() throws {
        let app = makeApp()
        let old = try add(app, "Old", .stopped)
        app.selected = old
        XCTAssertNil(app.keyed)
        let busy = try add(app, "Busy", .working, running: true)
        XCTAssertTrue(app.keyed === busy)
        app.inspected = old
        XCTAssertNil(app.keyed, "Not another Space than the one on screen")
        XCTAssertNil(button(draw(app, old), "◉"))
        XCTAssertFalse(words(draw(app, old)).contains("Your desktop stays yours"))
        XCTAssertNotNil(button(draw(app, busy), "◉"))
        XCTAssertTrue(words(draw(app, busy)).contains("Your desktop stays yours"))
    }

    @MainActor func testReadingTheActivityIsNotInterrupted() throws {
        let app = makeApp()
        let s = try add(app, "Busy", .working, running: true)
        for i in 0..<20 { s.note("Line \(i)") }
        func offset(_ y: CGFloat) -> CGFloat {
            _ = draw(app, s, at: y)
            return app.grid?.contentView.bounds.minY ?? -1
        }
        XCTAssertEqual(offset(0), 0)
        XCTAssertEqual(offset(84), 84)
        s.note("New")
        s.note("Newer")
        XCTAssertEqual(offset(84), 168, "The same lines stay in view")
        s.note("Newest")
        XCTAssertEqual(offset(0), 0, "At the top, new lines show")
    }
}
