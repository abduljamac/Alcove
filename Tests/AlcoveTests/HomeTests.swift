import AppKit
import DisplayBridge
import XCTest

@testable import AlcoveApp
@testable import AlcoveKit

/// The notch when it is not showing a running Space, and the ways to get there.
final class HomeTests: XCTestCase {
    @MainActor private func makeApp() throws -> App {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first, IslandLayout(screen: screen) != nil else {
            throw XCTSkip("Needs a screen")
        }
        let app = App()
        app.permissions = { [true, true] }
        app.showTab = true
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
    @MainActor private func views(_ v: NSView?) -> [NSView] { v?.subviews.flatMap { [$0] + views($0) } ?? [] }
    @MainActor private func words(_ app: App) -> [String] {
        views(app.island?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
    }
    @MainActor private func button(_ app: App, _ name: String) -> ActionButton? {
        views(app.island?.contentView).compactMap { $0 as? ActionButton }.first { $0.accessibilityLabel() == name }
    }
    @MainActor private func press(_ app: App, _ name: String) throws {
        try XCTUnwrap(button(app, name), "There is no “\(name)”").trigger()
    }

    @MainActor func testOneClickRemovesWhatHasEnded() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let old = try add(app, "Old", .stopped)
        let other = try add(app, "Other", .failed, "It did not fit")
        let busy = try add(app, "Busy", .working, running: true)
        app.browse(old)
        XCTAssertNil(button(app, "Remove Busy from the list"))
        XCTAssertTrue(app.reading === old)
        try press(app, "Remove Old from the list")
        XCTAssertTrue(app.spaces.listed.elementsEqual([busy, other], by: ===))
        XCTAssertNil(app.reading)
        XCTAssertFalse(words(app).contains("Old"))
        XCTAssertTrue(words(app).contains("It did not fit"), "The next one is on show")
        XCTAssertNil(button(app, "Clear all"), "One line has its own button")
        _ = try add(app, "Third", .completed)
        app.renderIsland()
        try press(app, "Clear all")
        XCTAssertTrue(app.spaces.listed.elementsEqual([busy], by: ===), "What is running stays")
        XCTAssertTrue(app.expanded, "Clearing the list does not close it")
        XCTAssertTrue(words(app).contains("Ready when your agent is"))
    }

    /// Presses a button the way a mouse does, and does something else before letting go.
    @MainActor private func click(
        _ panel: NSPanel?, _ name: String, until done: () -> Bool, during: @escaping @MainActor () -> Void = {}
    ) throws {
        if !NSApp.isRunning { NSApp.finishLaunching() }
        let panel = try XCTUnwrap(panel)
        // Out of sight, and away from the pointer of the person at this Mac.
        panel.alphaValue = 0
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        (panel as? IslandPanel)?.dismiss = {}
        RunLoop.main.run(until: Date() + 0.1)
        let button = try XCTUnwrap(
            views(panel.contentView).compactMap { $0 as? ActionButton }.first { $0.accessibilityLabel() == name },
            "There is no “\(name)”")
        let at = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func post(_ type: NSEvent.EventType) {
            let event = NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            NSApp.postEvent(event!, atStart: false)
        }
        let held = Timer(timeInterval: 0.02, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard ActionButton.pressed != nil else { return }
                timer.invalidate()
                during()
                post(.leftMouseUp)
            }
        }
        RunLoop.main.add(held, forMode: .common)
        defer { held.invalidate() }
        post(.leftMouseDown)
        let limit = Date() + 5
        while !done() && Date() < limit {
            if let event = NSApp.nextEvent(matching: .any, until: Date() + 0.02, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
    }

    /// The notch is redrawn all the time while agents work, also between pressing a button and letting go.
    @MainActor func testARedrawDoesNotSwallowAClick() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let old = try add(app, "Old", .stopped)
        app.browse(quietly: true)
        var redrawn = false
        try click(app.island, "Remove Old from the list", until: { old.cleared }) {
            app.spaces.insert(Space(Setup(name: "New")))
            _ = try? self.add(app, "Newer", .stopped)
            app.renderIsland()
            // The list on screen has one line, and by now there are two.
            app.stepHome(1)
            redrawn = true
        }
        XCTAssertTrue(redrawn)
        XCTAssertTrue(old.cleared, "The click was lost")
        XCTAssertNil(ActionButton.pressed)
        XCTAssertFalse(words(app).contains("Old"), "The list catches up afterwards")
        XCTAssertTrue(words(app).contains("New"))
        XCTAssertTrue(words(app).contains("Newer"))
    }

    @MainActor func testPictureInPictureAlsoWaitsForAClick() throws {
        let app = try makeApp()
        defer {
            app.hidePiP()
            app.island?.hide()
        }
        let s = try add(app, "Receipts", .working, running: true)
        app.showPiP(s)
        app.pip?.setFrameAutosaveName("")
        let before = app.pip?.contentView
        var kept = false
        try click(app.pip, "Ⅱ", until: { s.phase == .paused }) {
            app.renderPiP()
            kept = app.pip?.contentView === before
        }
        XCTAssertTrue(kept, "The button is still there to let go of")
        XCTAssertEqual(s.phase, .paused, "The click was lost")
        XCTAssertFalse(app.pip?.contentView === before, "It catches up afterwards")
    }

    /// Holding back a redraw must end with the click, or there is no field yet to put the keyboard in.
    @MainActor func testOneClickIsEnoughToStartTyping() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let s = try add(app, "Receipts", .waiting, running: true)
        s.pending = .question("Which day was the taxi?")
        app.renderIsland()
        try click(app.island, "Inspect Receipts, Waiting for you, 1 active Space", until: { app.expanded })
        XCTAssertNotNil(app.reply?.currentEditor(), "The keyboard is in the answer")
    }

    @MainActor func testClearingTheListForgetsNothingAboutTheAgent() throws {
        let store = Spaces()
        store.connect = { _ in }
        func call(_ command: String, _ args: [String: String] = [:], _ done: @escaping (Reply) -> Void = { _ in }) throws {
            try store.process(Request("a", command, args, label: "a"), send: done)
        }
        try call("start", ["name": "One", "task": "x"])
        let one = try XCTUnwrap(store.all.first)
        try call("finish", ["summary": "Added 4 receipts"])
        store.clear([one])
        XCTAssertTrue(store.listed.isEmpty)
        var said = ""
        try call("status", ["id": one.id]) { said = $0.text }
        XCTAssertTrue(said.contains("Added 4 receipts"), "The agent can still read how it ended")
        try call("start", ["name": "Two", "task": "x"])
        let two = try XCTUnwrap(store.all.first)
        XCTAssertEqual(two.title, "Two")
        XCTAssertFalse(two.cleared)
    }

    @MainActor func testOnlyWhatCanBeReadIsListed() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let mine = try add(app, "Mine", .working, owner: nil, running: true)
        app.spaces.stopByUser(mine)
        XCTAssertTrue(app.spaces.listed.isEmpty, "No agent worked there")
        let failed = try add(app, "Failed", .working, owner: nil, running: true)
        app.spaces.stop(failed, "It did not fit", end: .failed)
        let late = try add(app, "Late", .working, running: true)
        app.spaces.stop(late, "Time limit reached")
        let left = try add(app, "Left", .working, running: true)
        app.spaces.stopByUser(left)
        XCTAssertEqual(app.ended.map(\.title), ["Left", "Late", "Failed"])
    }

    /// Whatever the user was told in the notch, opening it shows the rest of that.
    @MainActor func testAResultOpensFromTheNotch() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        _ = try add(app, "Older", .completed, "Something else")
        app.renderIsland()
        app.peek = nil
        let s = try add(app, "Receipts", .completed, "Added 4 receipts")
        s.setup.task = "Add my December receipts"
        _ = try add(app, "Busy", .working, running: true)
        app.renderIsland()
        XCTAssertTrue(app.peek === s)
        app.openIsland()
        XCTAssertTrue(app.browsing)
        XCTAssertEqual(app.island?.pinned, false, "Pointing at it does not keep it open")
        XCTAssertTrue(words(app).contains("Added 4 receipts\n\nTask: Add my December receipts"))
        try press(app, "Busy, Working")
        XCTAssertFalse(app.browsing)
        XCTAssertEqual(app.current?.title, "Busy")
        try press(app, "What has ended")
        XCTAssertTrue(app.browsing)
        XCTAssertEqual(app.island?.pinned, true)
        app.dismissIsland()
        XCTAssertFalse(app.browsing)
        app.show(s)
        XCTAssertTrue(app.reading === s, "The menu and picture in picture lead there too")
    }

    @MainActor func testTheShortcutOpensWhatMatters() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        app.toggleIsland()
        XCTAssertTrue(app.composing, "Nothing has happened yet, so start something")
        app.toggleIsland()
        XCTAssertFalse(app.expanded)
        app.permissions = { [false, true] }
        app.toggleIsland()
        XCTAssertTrue(app.browsing, "There is something to set up first")
        app.toggleIsland()
        app.permissions = { [true, true] }
        _ = try add(app, "Old", .stopped)
        app.toggleIsland()
        XCTAssertTrue(app.browsing)
        try press(app, "New Space")
        XCTAssertTrue(app.composing)
        XCTAssertFalse(app.browsing)
        app.toggleIsland()
        XCTAssertFalse(app.expanded)
        let busy = try add(app, "Busy", .working, running: true)
        app.toggleIsland()
        XCTAssertFalse(app.browsing || app.composing)
        XCTAssertTrue(app.current === busy)
    }

    @MainActor func testWatchingItEndShowsWhatCameOfIt() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let one = try add(app, "One", .working, running: true)
        app.browse()
        XCTAssertTrue(words(app).contains("Ready when your agent is"))
        app.spaces.finish(one, "All done")
        app.renderIsland()
        XCTAssertTrue(app.browsing)
        XCTAssertTrue(words(app).contains("All done"))
        app.dismissIsland()
        XCTAssertNil(app.peek, "The user has seen it")
        let other = try add(app, "Other", .working, running: true)
        let two = try add(app, "Two", .working, running: true)
        app.show(two)
        app.spaces.finish(two, "Done as well")
        app.renderIsland()
        XCTAssertTrue(app.reading === two)
        XCTAssertTrue(words(app).contains("Done as well"), "Not the next Space, and not a closed notch")
        app.dismissIsland()
        XCTAssertNil(app.peek)
        app.show(other)
        app.spaces.stopByUser(other)
        app.renderIsland()
        XCTAssertFalse(app.expanded, "The user has just stopped it, so there is no news")
    }

    /// Once the user has settled on a Space, what happens to the others does not take it away.
    @MainActor func testTheOpenPanelStaysWithItsSpace() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let one = try add(app, "One", .working, running: true)
        let two = try add(app, "Two", .working, running: true)
        app.show(two)
        app.spaces.stopByUser(two)
        app.renderIsland()
        XCTAssertTrue(app.expanded)
        XCTAssertTrue(app.current === one, "The next one takes its place")
        one.pending = .question("Which day was the taxi?")
        one.transition(.waiting, "Waiting")
        app.renderIsland()
        XCTAssertNotNil(app.reply)
        _ = try add(app, "Three", .working, running: true)
        app.renderIsland()
        XCTAssertTrue(app.current === one, "The user may be typing here")
        one.pending = nil
        app.spaces.finish(one, "All done")
        app.renderIsland()
        XCTAssertTrue(app.reading === one)
        XCTAssertTrue(words(app).contains("All done"), "Watched to the end, so it says how it went")
    }

    @MainActor func testOneThingToSetUpAtATime() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let old = try add(app, "Old", .failed, "It did not fit")
        let cases: [([Bool], String?, String)] = [
            ([false, false], "Another alcove is running", "Agents cannot reach alcove"),
            ([false, false], nil, "Allow Accessibility"), ([false, true], nil, "Allow Accessibility"),
            ([true, false], nil, "It did not fit"), ([true, true], nil, "It did not fit"),
        ]
        app.browse()
        for (allowed, issue, title) in cases {
            app.permissions = { allowed }
            app.spaces.connectionIssue = issue
            app.renderIsland()
            for other in Set(cases.map(\.2)) {
                XCTAssertEqual(words(app).contains(other), other == title, "\(allowed), \(other)")
            }
            XCTAssertTrue(words(app).contains("Old"), "What has ended stays in reach")
        }
        app.permissions = { [false, false] }
        app.renderIsland()
        try press(app, "Old, Failed")
        XCTAssertTrue(app.reading === old)
        XCTAssertTrue(words(app).contains("It did not fit"), "It can be read in the meantime")
    }

    /// alcove works without the live picture, so it asks once and then never gets in the way.
    @MainActor func testTheLivePictureIsOfferedOnce() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        app.permissions = { [true, false] }
        app.renderIsland()
        XCTAssertNil(app.need)
        // Without a camera to hide behind there is no tab until something runs.
        if app.island != nil { XCTAssertNotNil(button(app, "New Space"), "The tab is as it always is") }
        app.toggleIsland()
        XCTAssertTrue(app.composing, "The shortcut starts something, as always")
        app.dismissIsland()
        // Accessibility has just been allowed.
        app.settled()
        XCTAssertTrue(words(app).contains("Allow Screen Recording"))
        XCTAssertEqual(app.island?.stays, false, "One click elsewhere is a no")
        try press(app, "Not now")
        XCTAssertFalse(words(app).contains("Allow Screen Recording"))
        XCTAssertTrue(words(app).contains("Ready when your agent is"))
        app.dismissIsland()
        app.settled()
        app.dismissIsland()
        app.browse()
        XCTAssertFalse(words(app).contains("Allow Screen Recording"), "Closing it is a no as well")
        _ = try add(app, "Old", .stopped, "All done")
        _ = try add(app, "Older", .stopped, "x")
        app.renderIsland()
        XCTAssertNotNil(button(app, "Clear all"))
    }

    @MainActor func testComingBackFromSystemSettings() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        var opened = [Bool]()
        app.openSettings = { opened.append($0) }
        app.permissions = { [false, false] }
        app.browse(quietly: true)
        XCTAssertTrue(words(app).contains("Allow Accessibility"))
        XCTAssertEqual(app.island?.stays, true, "One stray click must not hide what alcove needs")
        XCTAssertFalse(app.island?.isKeyWindow == true, "The user is typing somewhere else")
        try press(app, "Open System Settings")
        XCTAssertFalse(app.expanded, "It is out of the way")
        RunLoop.main.run(until: Date() + 1.2)
        XCTAssertFalse(app.expanded, "Nothing has changed yet")
        app.permissions = { [true, false] }
        let limit = Date() + 5
        while !app.expanded && Date() < limit { RunLoop.main.run(until: Date() + 0.05) }
        XCTAssertTrue(words(app).contains("Allow Screen Recording"), "Shows what is next by itself")
        XCTAssertFalse(app.island?.isKeyWindow == true)
        XCTAssertEqual(app.settling?.isValid, false)
        try press(app, "Allow")
        app.settling?.invalidate()
        // Every other button for this gets out of the way too, and waits.
        let paused = try add(app, "Paused", .paused, running: true)
        paused.setup.target = try Fixture().target
        app.permissions = { [false, false] }
        app.show(paused)
        try press(app, "Allow Accessibility")
        XCTAssertFalse(app.expanded)
        XCTAssertEqual(app.settling?.isValid, true)
        app.settling?.invalidate()
        paused.preview.fail("No picture")
        app.show(paused)
        try press(app, "Allow preview")
        XCTAssertFalse(app.expanded)
        app.settling?.invalidate()
        app.compose()
        app.picker?.trusted = false
        app.picker?.draw()
        try press(app, "Allow Accessibility")
        XCTAssertFalse(app.expanded)
        app.settling?.invalidate()
        XCTAssertEqual(opened, [false, true, false, true, false])
        paused.display = nil
        paused.transition(.stopped, "x")
        app.browse()
        XCTAssertEqual(app.island?.stays, false, "Whoever opened it can click it away")
        app.dismissIsland()
        // An agent that was waiting for the permission gets going, and the panel stays out of the way.
        let store = app.spaces
        store.trusted = { false }
        store.find = { _, _ in throw Problem("Not in this test") }
        try store.process(Request("a", "start", ["name": "One", "task": "x", "app": "Safari"], label: "a")) { _ in }
        let s = try XCTUnwrap(store.active.first)
        XCTAssertEqual(s.phase, .review)
        store.trusted = { true }
        app.settled()
        XCTAssertEqual(s.phase, .starting)
        XCTAssertFalse(app.expanded)
    }

    /// The panel can open by itself, for example at launch. Then the keyboard is still somewhere else.
    @MainActor func testAClickInAPanelThatOpenedByItselfMakesItTheUsers() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let old = try add(app, "Old", .stopped)
        let s = try add(app, "Receipts", .review, running: true)
        s.pending = .again(new: false)
        let ways: [(String, () throws -> Void)] = [
            ("a Space", { try self.press(app, "Receipts, Needs you") }),
            ("a line", { try self.press(app, "Old, Stopped") }), ("arrow keys", { app.stepHome(1) }),
            ("the menu", { app.show(s) }), ("New Space", { app.compose() }),
        ]
        for (name, act) in ways {
            app.browse(quietly: true)
            XCTAssertTrue(app.unasked)
            try act()
            XCTAssertFalse(app.unasked, name)
            XCTAssertEqual(app.island?.isKeyWindow, true, "\(name): ⌘↩ has to work where it is promised")
            app.dismissIsland()
        }
        XCTAssertFalse(old.cleared)
    }

    @MainActor func testArrowKeysWalkTheListAndItKeepsItsPlace() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        for i in 0..<20 { _ = try add(app, "Old \(i)", .stopped, "Line \(i)") }
        app.browse()
        XCTAssertTrue(words(app).contains("Line 19"), "The newest comes first")
        app.stepHome(-1)
        XCTAssertTrue(app.reading === app.ended[0])
        for _ in 0..<30 { app.stepHome(1) }
        XCTAssertTrue(app.reading === app.ended[19])
        XCTAssertTrue(words(app).contains("Line 0"))
        let place = try XCTUnwrap(app.past?.contentView.bounds.minY)
        XCTAssertGreaterThan(place, 0)
        app.ended[3].setup.name = "Renamed"
        _ = try add(app, "Busy", .working, running: true)
        app.renderIsland()
        XCTAssertEqual(app.past?.contentView.bounds.minY, place, "News does not move the list")
    }

    @MainActor func testAWindowThatWillNotComeBack() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let s = try add(app, "Stuck", .unavailable, "Could not move the window back.", running: true)
        app.show(s)
        XCTAssertNil(button(app, "Stop and give the window back"), "Said once, below")
        XCTAssertNotNil(button(app, "Try again"))
        let first = try XCTUnwrap(button(app, "Disconnect…"))
        let place = first.frame
        first.trigger()
        XCTAssertEqual(s.phase, .unavailable, "It asks first")
        XCTAssertEqual(button(app, "Cancel")?.frame, place, "A double click changes nothing")
        try press(app, "Cancel")
        XCTAssertNotNil(button(app, "Try again"))
        try press(app, "Disconnect…")
        app.dismissIsland()
        app.show(s)
        XCTAssertNotNil(button(app, "Try again"), "Closing the notch is not a yes")
        try press(app, "Disconnect…")
        try press(app, "Disconnect")
        XCTAssertNil(s.display)
        XCTAssertEqual(s.phase, .stopped)
    }

    /// The menu holds what can be done now, and nothing that would do nothing.
    @MainActor func testTheMenuOnlyShowsWhatApplies() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        func titles(_ menu: NSMenu?) -> [String] { menu?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? [] }
        let quiet = ["Open alcove", "New Space", "-", "Settings", "Check for Updates…", "-", "Quit alcove"]
        XCTAssertEqual(titles(app.makeMenu()), quiet)
        app.permissions = { [true, false] }
        XCTAssertEqual(titles(app.makeMenu()), quiet, "Doing without the picture is no fault")
        app.permissions = { [false, true] }
        XCTAssertEqual(titles(app.makeMenu()), ["Allow Accessibility…", "-"] + quiet)
        app.permissions = { [true, true] }
        let one = try add(app, "One", .working, running: true)
        XCTAssertEqual(
            titles(app.makeMenu()),
            ["One", "-", "Open alcove", "Picture in Picture", "New Space", "Pause All Agents"] + quiet[2...])
        let two = try add(app, "Two", .paused, running: true)
        one.transition(.paused, "Paused by you")
        app.selected = two
        let menu = app.makeMenu()
        XCTAssertEqual(
            titles(menu), ["Two", "One", "-", "Open alcove", "Picture in Picture: Two", "New Space"] + quiet[2...])
        XCTAssertEqual(menu.items[0].badge?.stringValue, "Paused")
        let settings = menu.items.first { $0.title == "Settings" }?.submenu
        XCTAssertEqual(
            titles(settings),
            [
                "Ask Me Before Agents Change Anything", "Let Agents Take Pictures", "Show the Tab at the Notch", "-",
                "Resource Use…",
            ])
        app.spaces.askFirst = true
        app.spaces.noPictures = true
        app.showTab = false
        let states = app.makeMenu().items.first { $0.title == "Settings" }?.submenu?.items.prefix(3).map(\.state)
        XCTAssertEqual(states, [.on, .off, .off])
    }

    @MainActor func testAQuestionCanBeSkipped() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let s = try add(app, "Receipts", .waiting, running: true)
        s.pending = .question("Which day was the taxi?")
        app.show(s)
        try press(app, "Skip")
        XCTAssertNil(s.pending)
        XCTAssertEqual(s.outcome, "The user chose not to answer")
        XCTAssertNil(app.spaces.needsClick("a"), "That is no reason to keep the agent out")
    }
}
