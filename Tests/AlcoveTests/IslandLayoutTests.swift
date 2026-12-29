import AlcoveKit
import AppKit
import DisplayBridge
import XCTest

@testable import AlcoveApp

final class IslandLayoutTests: XCTestCase {
    private let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private func macBook(_ frame: CGRect, _ left: CGFloat, _ right: CGFloat) -> IslandLayout? {
        IslandLayout(
            frame: frame, visible: frame.insetBy(dx: 0, dy: 38), inset: 32,
            left: CGRect(x: frame.minX, y: frame.maxY - 32, width: left - frame.minX, height: 32),
            right: CGRect(x: right, y: frame.maxY - 32, width: frame.maxX - right, height: 32))
    }

    func testWrapsTheCameraFlushWithTheTopEdge() throws {
        let layout = try XCTUnwrap(macBook(frame, 771.5, 956.5))
        for mode in [IslandLayout.Mode.idle, .closed, .hover, .peek, .tall, .open] {
            let rect = layout.global(mode)
            XCTAssertEqual(rect.maxY, frame.maxY)
            XCTAssertEqual(rect.midX, 864, accuracy: 0.01)
            XCTAssertTrue(layout.canvas.contains(rect))
            XCTAssertTrue(frame.contains(rect))
        }
        XCTAssertEqual(layout.closed.height, 32)
        XCTAssertEqual(layout.global(.closed).minX, 771.5 - IslandLayout.wing)
    }

    func testStatesShareElementsSoTheyCanAnimate() throws {
        let layout = try XCTUnwrap(macBook(frame, 771.5, 956.5))
        func elements(_ mode: IslandLayout.Mode) -> [CGPathElementType] {
            var types = [CGPathElementType]()
            layout.outline(mode).applyWithBlock { types.append($0.pointee.type) }
            return types
        }
        for mode in [IslandLayout.Mode.idle, .hover, .peek, .tall, .open] { XCTAssertEqual(elements(mode), elements(.closed)) }
        let body = layout.body(.open)
        XCTAssertTrue(layout.outline(.open).contains(CGPoint(x: body.midX, y: body.maxY - 1)))
        XCTAssertFalse(layout.outline(.open).contains(CGPoint(x: body.minX + 1, y: body.maxY - 1)))
        XCTAssertFalse(layout.outline(.closed).contains(CGPoint(x: body.midX, y: body.maxY - 1)))
    }

    func testIdleHidesBehindTheCamera() throws {
        let layout = try XCTUnwrap(macBook(frame, 771.5, 956.5))
        let camera = try XCTUnwrap(layout.camera)
        XCTAssertTrue(camera.insetBy(dx: -0.5, dy: -0.5).contains(layout.global(.idle)))
        XCTAssertTrue(camera.width - layout.outline(.idle).boundingBox.width < 1)
        let plain = try XCTUnwrap(IslandLayout(frame: frame, visible: frame, inset: 0, left: nil, right: nil))
        XCTAssertEqual(plain.global(.idle).height, 0)
    }

    func testOffsetMonitor() throws {
        let side = CGRect(x: -1512, y: 120, width: 1512, height: 982)
        let layout = try XCTUnwrap(macBook(side, -850, -680))
        XCTAssertEqual(layout.global(.open).midX, -765)
        XCTAssertEqual(layout.global(.open).maxY, side.maxY)
        XCTAssertTrue(side.contains(layout.global(.open)))
    }

    func testDisplayWithoutCamera() throws {
        let screen = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        let visible = CGRect(x: 1510, y: -200, width: 1850, height: 1056)
        for (area, bar) in [(visible, 24.0), (screen, 24.0)] {
            let layout = try XCTUnwrap(
                IslandLayout(frame: screen, visible: area, inset: 0, left: nil, right: nil))
            XCTAssertNil(layout.camera)
            XCTAssertEqual(layout.bar, bar)
            XCTAssertEqual(layout.global(.closed).midX, screen.midX)
            XCTAssertEqual(layout.global(.closed).maxY, screen.maxY)
        }
    }

    func testSmallScreens() throws {
        for width in [480, 512, 600, 800] {
            let rect = CGRect(x: 0, y: 0, width: width, height: 400)
            let layout = IslandLayout(frame: rect, visible: rect, inset: 0, left: nil, right: nil)
            XCTAssertEqual(layout == nil, width < 512)
            if let layout { XCTAssertTrue(rect.contains(layout.global(.open))) }
        }
    }

    func testHoverOpensAfterADwellAndClosesOnLeaving() {
        var intent = HoverIntent()
        XCTAssertEqual(intent.enter(open: false), HoverIntent.openDelay)
        XCTAssertNil(intent.leave(open: false, pinned: false))
        XCTAssertNil(intent.enter(open: true))
        XCTAssertEqual(intent.leave(open: true, pinned: false), HoverIntent.closeDelay)
    }

    func testLeavingNeverClosesAPanelWithTheKeyboard() {
        var intent = HoverIntent()
        _ = intent.enter(open: true)
        XCTAssertNil(intent.leave(open: true, pinned: true))
    }

    func testSwipes() {
        var intent = HoverIntent()
        XCTAssertFalse(intent.swipe(40, open: false, began: true))
        XCTAssertTrue(intent.swipe(30, open: false, began: false))
        // The wrong way, a reversal and a new gesture all start again.
        XCTAssertFalse(intent.swipe(90, open: true, began: true))
        XCTAssertFalse(intent.swipe(-50, open: true, began: false))
        XCTAssertFalse(intent.swipe(5, open: true, began: false))
        XCTAssertFalse(intent.swipe(-50, open: true, began: false))
        XCTAssertFalse(intent.swipe(-50, open: true, began: true))
        XCTAssertTrue(intent.swipe(-20, open: true, began: false))
    }
}

/// Everything in the notch and the window must fit: nothing overlapping, cut off, too near the edge or under the camera.
final class SpacingTests: XCTestCase {
    private let long = String(repeating: "Ship the order to the warehouse, then email everyone involved. ", count: 12)
    private var screens: [(String, IslandLayout)] {
        func notched(_ width: CGFloat, _ height: CGFloat, _ gap: CGFloat, _ inset: CGFloat) -> IslandLayout {
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            let side = (width - gap) / 2
            return IslandLayout(
                frame: frame, visible: frame, inset: inset,
                left: CGRect(x: 0, y: height - inset, width: side, height: inset),
                right: CGRect(x: width - side, y: height - inset, width: side, height: inset))!
        }
        func plain(_ width: CGFloat, _ height: CGFloat) -> IslandLayout {
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            return IslandLayout(frame: frame, visible: frame, inset: 0, left: nil, right: nil)!
        }
        return [
            ("MacBook Pro 16", notched(1728, 1117, 185, 32)), ("MacBook Air 13", notched(1470, 956, 179, 32)),
            ("Largest text", notched(1024, 665, 126, 23)), ("Monitor", plain(2560, 1440)), ("Tiny", plain(512, 384)),
        ]
    }

    @MainActor private func check(
        _ p: Pane, _ layout: IslandLayout, _ name: String, open: Bool = true, inner: Bool = false, stacked: Bool = false
    ) {
        let camera = inner ? nil : layout.camera.map {
            CGRect(x: (p.w - $0.width) / 2, y: 0, width: $0.width, height: layout.bar)
        }
        // What the eye sees, not the empty part of a label's frame.
        var seen: [(label: String, frame: CGRect, back: Bool)] = []
        for view in p.subviews {
            var frame = view.frame
            var label = "\(type(of: view))"
            if let text = view as? NSTextField {
                guard !text.stringValue.isEmpty else { continue }
                label = text.stringValue
                let width = min(frame.width, ceil(text.intrinsicContentSize.width))
                if text.alignment == .center { frame.origin.x += (frame.width - width) / 2 }
                if text.alignment == .right { frame.origin.x += frame.width - width }
                frame.size.width = width
            }
            // Anything with parts of its own has to have room for them too.
            if let list = view as? NSScrollView, let page = list.documentView as? Pane {
                XCTAssertTrue(
                    page.frame.height <= list.frame.height + 0.5 || list.hasVerticalScroller, "\(name): hidden text")
                check(page, layout, name + " list", open: false, inner: true, stacked: stacked)
            } else if let pane = view as? Pane {
                check(pane, layout, name + " box", open: false, inner: true, stacked: stacked)
            }
            if let text = view as? NSTextField, text.maximumNumberOfLines != 1, !text.isEditable, let cell = text.cell {
                // Measured without the line limit, or clipped text would look like it fits.
                let tall = (text.stringValue as NSString).boundingRect(
                    with: NSSize(width: view.frame.width - 4, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: text.font!]
                ).height
                XCTAssertTrue(
                    tall <= view.frame.height + 1 || cell.truncatesLastVisibleLine, "\(name): “\(label)” is clipped")
            }
            if let button = view as? ActionButton {
                label = button.accessibilityLabel() ?? ""
                if button.attributedTitle.length == 0 && button.image == nil { continue }
                let needed = button.attributedTitle.size().width
                XCTAssertTrue(needed + 8 <= frame.width || button.toolTip != nil, "\(name): “\(label)” is cut off")
                XCTAssertGreaterThanOrEqual(frame.height, 22, "\(name): “\(label)” is hard to hit")
                XCTAssertGreaterThanOrEqual(frame.width, 18, "\(name): “\(label)” is hard to hit")
                // A tooltip is no excuse for hiding which Space this is.
                if button.toolTip != nil, button.image == nil {
                    XCTAssertGreaterThanOrEqual(frame.width, min(needed, 56), "\(name): “\(label)” is unreadable")
                }
            }
            seen.append((label, frame, view is Pane || view is MonitorView))
            XCTAssertGreaterThan(frame.width, 10, "\(name): “\(label)” has no width")
            let room = open ? p.bounds.insetBy(dx: 15, dy: 0).divided(atDistance: 18, from: .maxYEdge).remainder : p.bounds
            XCTAssertTrue(room.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(name): “\(label)” \(frame) leaves \(room)")
            if let camera {
                XCTAssertFalse(camera.insetBy(dx: 1, dy: 1).intersects(frame), "\(name): “\(label)” is under the camera")
            }
        }
        for (i, a) in seen.enumerated() {
            for b in seen[(i + 1)...] {
                // In the window, words and buttons lie on top of a picture. All of them has to be on it.
                if stacked, a.back && a.frame.contains(b.frame) || b.back && b.frame.contains(a.frame) { continue }
                let shared = a.frame.intersection(b.frame)
                XCTAssertTrue(
                    shared.isNull || shared.width <= 1 || shared.height <= 1,
                    "\(name): “\(a.label)” \(a.frame) overlaps “\(b.label)” \(b.frame)")
            }
        }
    }

    @MainActor func testEveryStateHasRoom() throws {
        _ = NSApplication.shared
        let app = App()
        let field = Control(
            node: AXUIElementCreateSystemWide(), role: "AXTextField", label: "Delivery note", canSet: true)
        // An unconnected display, enough to show the controls that need one.
        let display = try XCTUnwrap(class_createInstance(AlcoveDisplay.self, 0) as? AlcoveDisplay)
        func states(_ title: String) -> [(String, Space)] {
            let list: [(String, Space.Pending?, Phase, String)] = [
                ("short approval", .act([Action(ref: "1", control: field, text: "Ada")]), .review, "x"),
                ("long approval", .act([Action(ref: "1", control: field, text: long)]), .review, "x"),
                ("join", .attach(client: "x", label: "Codex"), .review, "x"), ("again", .again(new: false), .review, "x"), ("new", .again(new: true), .review, "x"),
                ("question", .question("Which one?"), .waiting, "x"), ("long question", .question(long), .waiting, "x"),
                ("working", nil, .working, long), ("paused", nil, .paused, "Paused by you"),
                ("long pause", nil, .paused, long), ("unavailable", nil, .unavailable, long),
            ]
            return list.map { name, pending, phase, outcome in
                let s = Space(Setup(name: title, task: long), owner: "me", label: "Claude Code for a long team name")
                s.pending = pending
                s.display = display
                s.transition(phase, outcome)
                return (name, s)
            }
        }
        for (screen, layout) in screens {
            for summoned in [nil, NSScreen.screens.first] {
                app.summoned = summoned
                for title in ["QA", "Checkout and delivery regression pass"] {
                    for (state, s) in states(title) {
                        for others in [0, 1, 7] {
                            let active = [s] + (0..<others).map { Space(Setup(name: "Space \($0)"), owner: "me") }
                            let p = Pane(.clear)
                            p.frame.size = layout.body(.open).size
                            app.inspector(p, s, active, layout)
                            check(p, layout, "\(screen), \(state), \(others) others")
                        }
                        for mode in [IslandLayout.Mode.closed, .peek, .tall] {
                            let p = Pane(.clear)
                            p.frame.size = layout.body(mode).size
                            app.spaceTab(p, s, 3, layout, mode != .closed)
                            check(p, layout, "\(screen), \(state), \(mode)", open: false)
                        }
                    }
                    let asking = Space(Setup(name: title, task: long), owner: "me", label: "Claude Code")
                    asking.hint = "Safari"
                    for (request, trusted) in [(nil, true), (nil, false), (asking, true), (asking, false)] {
                        let picker = WindowPicker(request)
                        picker.show([])
                        picker.trusted = trusted
                        for (problem, others) in [("", 0), (long, 1), ("", 7)] {
                            picker.problem = problem
                            let active = [asking] + (0..<others).map { Space(Setup(name: "Space \($0)"), owner: "me") }
                            let p = Pane(.clear)
                            p.frame.size = layout.body(.open).size
                            app.form(p, picker, active, layout)
                            check(p, layout, "\(screen), \(request == nil ? "new" : "request") form, \(trusted)")
                        }
                    }
                }
            }
            let p = Pane(.clear)
            p.frame.size = layout.body(.closed).size
            app.emptyTab(p, layout)
            check(p, layout, "\(screen), empty", open: false)
        }
    }

    @MainActor func testTheWindowHasRoomForEveryState() throws {
        _ = NSApplication.shared
        let display = try XCTUnwrap(class_createInstance(AlcoveDisplay.self, 0) as? AlcoveDisplay)
        let layout = screens[0].1
        let states: [(Space.Pending?, Phase, Bool)] = [
            (nil, .working, true), (.question(long), .waiting, true), (nil, .starting, false),
            (.question("Which one?"), .waiting, true), (.start, .review, false), (nil, .paused, true),
            (nil, .unavailable, true), (nil, .completed, true),
        ]
        for (width, height) in [(900, 620), (1050, 620), (1090, 700), (1190, 775), (1440, 900)] as [(CGFloat, CGFloat)] {
            for (live, ended) in [(0, 0), (0, 1), (0, 12), (1, 0), (1, 4), (2, 2), (3, 1), (8, 17)] {
                for allowed in [[true, true], [false, false]] {
                    for words in ["", "Ready", long] {
                        let app = App()
                        app.permissions = { allowed }
                        app.spaces.connectionIssue = allowed[0] ? nil : long
                        for i in 0..<ended {
                            let s = Space(Setup(name: "Old \(i) " + words.prefix(80)))
                            s.transition([.stopped, .failed, .completed][i % 3], words)
                            app.spaces.insert(s)
                        }
                        for (i, state) in states.prefix(live).enumerated() {
                            let s = Space(Setup(name: "New \(i) " + words.prefix(80), task: words), owner: "me", label: "Claude Code " + words.prefix(60))
                            s.pending = state.0
                            if state.1 != .starting && state.1 != .review { s.display = display }
                            if state.2 { s.preview.display = 1 }
                            s.transition(state.1, words)
                            app.spaces.insert(s)
                            if i == 0 { app.arming = (s, Date()) }
                        }
                        XCTAssertEqual(app.spaces.active.count, live)
                        let name = "\(width), \(live) live, \(ended) ended, \(allowed[0]), “\(words.prefix(5))”"
                        let p = Pane()
                        p.frame.size = CGSize(width: width, height: height)
                        app.gallery(p, 0)
                        check(p, layout, name, open: false, inner: true, stacked: true)
                        let page = try XCTUnwrap(app.grid)
                        for s in live == 8 && allowed[0] ? app.spaces.all : [] {
                            let p = Pane()
                            p.frame.size = CGSize(width: width, height: height)
                            app.detail(p, s)
                            check(p, layout, "\(name), page of \(s.phase.rawValue)", open: false, inner: true, stacked: true)
                        }
                        if live == 1 && ended == 4 && allowed[0] {
                            let row = try XCTUnwrap(page.documentView?.subviews.first {
                                $0.accessibilityLabel() == "Remove \(app.spaces.all[1].title) from the list"
                            })
                            XCTAssertLessThan(row.frame.maxY, page.frame.height, "\(name): what has ended is out of sight")
                        }
                    }
                }
            }
        }
    }

    @MainActor func testLongTextUnlocksOnlyAtTheEnd() {
        let short = Passage("Set “Name” to “Ada”", 13, .white, width: 280, height: 100)
        XCTAssertTrue(short.fits)
        let passage = Passage(long, 13, .white, width: 280, height: 100)
        XCTAssertFalse(passage.fits)
        XCTAssertLessThanOrEqual(passage.frame.height, 100)
        var finished = false
        passage.finished = { finished = true }
        passage.step(1)
        XCTAssertFalse(finished)
        passage.step(100)
        XCTAssertTrue(finished)
    }
}

/// The rules that keep the notch from losing replies or approving the wrong thing.
final class NotchTests: XCTestCase {
    @MainActor private func space(_ name: String, _ app: App) -> Space {
        let s = Space(Setup(name: name, task: "Test"), owner: name, label: "Agent")
        app.spaces.insert(s)
        return s
    }
    @MainActor private func makeApp() throws -> App {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first, IslandLayout(screen: screen) != nil else {
            throw XCTSkip("Needs a screen")
        }
        let app = App()
        app.showTab = true
        return app
    }

    @MainActor func testDraftsSurviveOtherSpacesTabsAndClosing() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let other = space("Other", app)
        other.pending = nil
        let s = space("Research", app)
        s.pending = .question("Which one?")
        s.transition(.waiting, "Waiting")
        app.renderIsland()
        app.openIsland()
        XCTAssertTrue(app.current === s)
        app.reply?.stringValue = "The first"
        other.pending = .question("And this?")
        other.transition(.waiting, "Waiting")
        app.renderIsland()
        app.selected = other
        app.renderIsland()
        XCTAssertEqual(app.reply?.stringValue, "")
        app.dismissIsland()
        app.selected = s
        app.peek = s
        app.openIsland()
        XCTAssertEqual(app.reply?.stringValue, "The first")
        // A new question is not the old one.
        s.access.change(.waiting)
        app.renderIsland()
        XCTAssertEqual(app.reply?.stringValue, "")
    }

    @MainActor func testOpeningFromAPeekShowsWhatWasPeeking() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let first = space("First", app)
        let second = space("Second", app)
        app.selected = second
        app.peek = first
        app.announced = [first.id: first.access.revision, second.id: second.access.revision]
        app.openIsland()
        XCTAssertTrue(app.current === first)
        XCTAssertTrue(app.picker?.request === first)
    }

    @MainActor private func press(_ label: String, in view: NSView?) -> Bool {
        guard let view else { return false }
        if let button = view as? ActionButton, button.accessibilityLabel()?.hasPrefix(label) == true {
            button.trigger()
            return true
        }
        return view.subviews.contains { press(label, in: $0) }
    }

    @MainActor func testClickingTheTabKeepsItOpen() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        _ = space("Checkout", app)
        app.renderIsland()
        XCTAssertTrue(press("Inspect Checkout", in: app.island?.contentView))
        XCTAssertTrue(app.expanded)
        XCTAssertEqual(app.island?.pinned, true)
        app.dismissIsland()
        app.openIsland()
        XCTAssertEqual(app.island?.pinned, false, "Hovering does not pin it")
    }

    @MainActor func testNewsThatArrivesWhileOpenDropsDownAfterwards() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let first = space("First", app)
        app.renderIsland()
        app.openIsland()
        let second = space("Second", app)
        app.renderIsland()
        XCTAssertTrue(app.current === first)
        XCTAssertNil(app.peek)
        app.dismissIsland()
        XCTAssertTrue(app.peek === second)
    }

    @MainActor func testAnAgentThatStartedByItselfIsAnnouncedOnce() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let first = space("First", app)
        app.renderIsland()
        app.openIsland()
        let s = space("Checkout", app)
        s.pending = nil
        s.unannounced = true
        s.transition(.working, "Agent is working in Safari")
        app.renderIsland()
        XCTAssertTrue(app.current === first)
        XCTAssertNil(app.peek, "Never interrupts an open panel")
        app.dismissIsland()
        XCTAssertTrue(app.peek === s)
        app.peek = nil
        s.note("Set “Name”")
        app.renderIsland()
        XCTAssertNil(app.peek, "Progress is not news")
    }

    @MainActor func testOtherSpacesAreReachableFromARequest() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let busy = space("Busy", app)
        busy.pending = .question("Which one?")
        busy.transition(.waiting, "Waiting")
        let asking = space("Asking", app)
        app.renderIsland()
        app.selected = asking
        app.peek = asking
        app.openIsland()
        app.picker?.show([])
        let picker = app.picker
        XCTAssertNotNil(picker)
        XCTAssertTrue(press("Busy", in: app.island?.contentView))
        XCTAssertTrue(app.current === busy)
        app.selected = asking
        app.renderIsland()
        XCTAssertTrue(app.picker === picker, "Looking elsewhere keeps the choice")
        app.spaces.decide(asking, allow: false)
        app.renderIsland()
        XCTAssertNil(app.picker)
    }

    @MainActor func testClosingForgetsTheApproval() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let s = space("Checkout", app)
        s.pending = .attach(client: "x", label: nil)
        s.transition(.review, "Asked to join")
        app.toggleIsland()
        XCTAssertNotNil(app.islandApprove)
        // Too soon after appearing to count as a decision.
        app.islandApprove?()
        XCTAssertNotNil(s.pending)
        app.toggleIsland()
        XCTAssertFalse(app.expanded)
        XCTAssertNil(app.islandApprove)
    }

    /// A busy Mac can take seconds to draw the panel. What was clicked before then was not an answer.
    @MainActor func testASlowDrawDoesNotCountAsTimeToRead() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        let s = space("Checkout", app)
        s.pending = .attach(client: "x", label: nil)
        s.transition(.review, "Asked to join")
        app.toggleIsland()
        usleep(700_000)
        app.islandApprove?()
        XCTAssertTrue(press("Approve", in: app.island?.contentView))
        XCTAssertNotNil(s.pending)
        // Once it has been on screen for a moment, it answers.
        let limit = Date() + 10
        while s.pending != nil && Date() < limit {
            RunLoop.main.run(until: Date() + 0.05)
            app.islandApprove?()
        }
        XCTAssertNil(s.pending)
    }

    @MainActor func testStartNeedsAChoice() throws {
        let app = try makeApp()
        defer { app.island?.hide() }
        app.compose()
        XCTAssertTrue(app.composing)
        XCTAssertNil(app.islandApprove)
        app.picker?.pick(.screen)
        XCTAssertNotNil(app.islandApprove)
        app.dismissIsland()
        XCTAssertFalse(app.composing)
    }
}
