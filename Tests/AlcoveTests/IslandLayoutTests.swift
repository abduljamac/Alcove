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

    func testSpringSettlesAndPreservesVelocityOnMidFlightReversal() {
        for profile in [Spring.Profile.open, .close, .hover, .peek, .unpeek, .shadow] {
            var s = Spring(0, epsilon: 0.05, velocityEpsilon: 0.2)
            s.target = 270
            for _ in 0..<240 where !s.settled { s.step(dt: 1.0 / 120.0, profile: profile) }
            XCTAssertTrue(s.settled, "Spring must settle for \(profile)")
            XCTAssertEqual(s.value, 270, accuracy: 0.001)
            XCTAssertEqual(s.velocity, 0, accuracy: 0.001)
        }
        // Reversing mid-flight keeps momentum continuous instead of snapping.
        var s = Spring(32)
        s.target = 270
        for _ in 0..<10 { s.step(dt: 1.0 / 120.0, profile: .open) }
        let atTurn = s.value
        let velocityAtTurn = s.velocity
        XCTAssertGreaterThan(velocityAtTurn, 0)
        s.target = 32
        s.step(dt: 1.0 / 120.0, profile: .close)
        XCTAssertGreaterThan(s.value, atTurn, "Initial step after reversal follows existing outward velocity")
        for _ in 0..<240 where !s.settled { s.step(dt: 1.0 / 120.0, profile: .close) }
        XCTAssertEqual(s.value, 32, accuracy: 0.001)
    }

    func testOutlineClampsSpringOvershootAndCollapsedShapes() throws {
        let layout = try XCTUnwrap(macBook(frame, 771.5, 956.5))
        let overshoot = IslandLayout.Shape(
            width: layout.canvas.width + 40, height: layout.body(.open).height + 30, flare: 60, corner: 500, shadow: 1.2)
        let box = layout.outline(overshoot).boundingBox
        XCTAssertFalse(box.isNull)
        XCTAssertGreaterThanOrEqual(box.minX, -0.01)
        XCTAssertLessThanOrEqual(box.maxX, layout.canvas.width + 0.01)
        let collapsed = IslandLayout.Shape(width: 150, height: -5, flare: 12, corner: 16, shadow: -0.1)
        XCTAssertEqual(layout.outline(collapsed).boundingBox.height, 0, accuracy: 0.01)
    }

    @MainActor func testClosingYieldsKeyboardWithoutHiding() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first, let layout = IslandLayout(screen: screen) else {
            throw XCTSkip("Needs a screen")
        }
        let panel = IslandPanel()
        defer { panel.hide() }
        panel.alphaValue = 0
        panel.present(layout, mode: .open, key: "open") { _ in }
        panel.makeKey()
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.isKeyWindow)
        panel.present(layout, mode: .closed, key: "closed") { _ in }
        XCTAssertTrue(panel.isVisible, "Closing must keep the panel mapped while it animates")
        XCTAssertFalse(panel.isKeyWindow, "Closing must still yield keyboard focus")
        if !layout.global(.hover).contains(NSEvent.mouseLocation) {
            XCTAssertEqual(panel.mode, .closed)
        }
    }

    @MainActor func testMaskClipHitTestsVisibleBodyAndAllowsOpeningClicks() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first, let layout = IslandLayout(screen: screen) else {
            throw XCTSkip("Needs a screen")
        }
        let panel = IslandPanel()
        defer { panel.hide() }
        panel.alphaValue = 0
        // Present at .closed, then pump the runloop until settled.
        var closedButton: NSButton?
        panel.present(layout, mode: .closed, key: "closed") { p in
            closedButton = p.button("Tab", 0, 0, p.w, p.h) {}
        }
        let root = try XCTUnwrap(panel.contentView)
        // Wait for spring to settle so clip.allowTargetHit is false.
        let deadline = Date() + 1.5
        while Date() < deadline {
            RunLoop.main.run(until: Date() + 0.02)
        }
        let closedBody = layout.body(.closed)
        // `NSView.hitTest` expects coordinates in the receiver's superview (unflipped window coordinates).
        let toSuperview: (NSPoint) -> NSPoint = { root.convert($0, to: root.superview) }
        // Outside the visible closed body on the clear canvas must not reach the tab button.
        let outside = toSuperview(NSPoint(x: 4, y: layout.canvas.height - 4))
        XCTAssertTrue(root.hitTest(outside) === root)
        // Inside the visible closed body reaches the button.
        let insideClosed = toSuperview(NSPoint(x: closedBody.midX, y: closedBody.midY))
        XCTAssertTrue(root.hitTest(insideClosed) === closedButton)

        // Opening to .open must immediately allow hitting controls in the target layout mid-flight.
        var openButton: NSButton?
        panel.present(layout, mode: .open, key: "open") { p in
            openButton = p.button("Action", p.w - 100, p.h - 40, 80, 30) {}
        }
        let openBody = layout.body(.open)
        let targetHit = toSuperview(NSPoint(x: openBody.maxX - 60, y: openBody.maxY - 25))
        XCTAssertTrue(root.hitTest(targetHit) === openButton)
    }

    @MainActor func testRapidToggleReversalsKeepSingleActivePaneAndYieldKey() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first, let layout = IslandLayout(screen: screen) else {
            throw XCTSkip("Needs a screen")
        }
        let panel = IslandPanel()
        defer { panel.hide() }
        panel.alphaValue = 0
        let shared = Pane(.clear)
        let root = try XCTUnwrap(panel.contentView)

        func collect(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? [] + view.subviews.flatMap(collect)
        }

        // Mash open -> idle -> open -> closed -> open rapidly while animations are mid-flight.
        let sequence: [(IslandLayout.Mode, String)] = [
            (.open, "open-1"), (.idle, "idle-1"), (.open, "open-2"),
            (.closed, "closed-2"), (.open, "open-3"), (.idle, "idle-3"), (.open, "open-4"),
        ]
        for (mode, tag) in sequence {
            panel.present(layout, mode: mode, key: tag) { p in
                p.text(tag, 16, 16, 120, 13, .warm, .semibold)
                if mode == .open { p.put(shared, 16, 40, 80, 40) }
            }
            if mode == .open {
                panel.makeKey()
                XCTAssertTrue(panel.isKeyWindow)
                // Reversing back to .open must immediately clear any outgoing exit pane and keep shared views mounted.
                XCTAssertEqual(collect(root).map(\.stringValue), [tag])
                XCTAssertTrue(shared.isDescendant(of: root))
            } else {
                XCTAssertFalse(panel.isKeyWindow, "Rapid close must yield keyboard focus synchronously")
                XCTAssertTrue(panel.isVisible, "Rapid close must stay mapped while animating")
            }
            RunLoop.main.run(until: Date() + 0.03)
        }

        // Final close must clear the outgoing exit view once the transition settles.
        panel.present(layout, mode: .idle, key: "final-idle") { p in
            p.text("final-idle", 16, 16, 120, 13, .warm, .semibold)
        }
        XCTAssertFalse(panel.isKeyWindow)
        let deadline = Date() + 1.0
        while Date() < deadline {
            RunLoop.main.run(until: Date() + 0.02)
        }
        XCTAssertEqual(collect(root).map(\.stringValue), ["final-idle"])
        XCTAssertFalse(shared.isDescendant(of: root))
    }
}

/// Everything in the notch must fit: nothing overlapping, cut off, too near the edge or under the camera.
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
        _ p: Pane, _ layout: IslandLayout, _ name: String, open: Bool = true, inner: Bool = false
    ) {
        let camera = inner ? nil : layout.camera.map {
            CGRect(x: (p.w - $0.width) / 2, y: 0, width: $0.width, height: layout.bar)
        }
        // What the eye sees, not the empty part of a label's frame.
        var seen: [(label: String, frame: CGRect)] = []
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
                check(page, layout, name + " list", open: false, inner: true)
            } else if let pane = view as? Pane {
                check(pane, layout, name + " box", open: false, inner: true)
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
            seen.append((label, frame))
            XCTAssertGreaterThan(frame.width, 10, "\(name): “\(label)” has no width")
            let room = open ? p.bounds.insetBy(dx: 15, dy: 0).divided(atDistance: 18, from: .maxYEdge).remainder : p.bounds
            XCTAssertTrue(room.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(name): “\(label)” \(frame) leaves \(room)")
            if let camera {
                XCTAssertFalse(camera.insetBy(dx: 1, dy: 1).intersects(frame), "\(name): “\(label)” is under the camera")
            }
        }
        for (i, a) in seen.enumerated() {
            for b in seen[(i + 1)...] {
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
        let target = try Fixture().target
        func states(_ title: String) -> [(String, Space)] {
            let list: [(String, Space.Pending?, Phase, String)] = [
                ("short approval", .act([Action(ref: "1", control: field, text: "Ada")]), .review, "x"),
                ("long approval", .act([Action(ref: "1", control: field, text: long)]), .review, "x"),
                ("join", .attach(client: "x", label: "Codex"), .review, "x"), ("again", .again(new: false), .review, "x"), ("new", .again(new: true), .review, "x"),
                ("question", .question("Which one?"), .waiting, "x"), ("long question", .question(long), .waiting, "x"),
                ("working", nil, .working, long), ("paused", nil, .paused, "Paused by you"),
                ("long pause", nil, .paused, long), ("unavailable", nil, .unavailable, long),
                ("leaving", nil, .unavailable, long), ("starting", nil, .starting, "Creating virtual screen"),
                ("in a window", nil, .working, long), ("paused in a window", nil, .paused, long),
                ("helping", nil, .paused, "You have control"), ("not allowed", nil, .paused, long),
            ]
            return list.map { name, pending, phase, outcome in
                let s = Space(Setup(name: title, task: long), owner: "me", label: "Claude Code for a long team name")
                s.pending = pending
                if phase != .starting { s.display = display }
                s.transition(phase, outcome)
                if ["in a window", "paused in a window", "helping", "not allowed"].contains(name) { s.setup.target = target }
                s.helping = name == "helping"
                if name == "not allowed" { s.preview.fail(long) }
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
                            app.parting = state == "leaving" ? s : nil
                            app.permissions = { [state != "not allowed", state != "not allowed"] }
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
            for (past, need) in [(0, nil), (25, nil), (3, .accessibility)] as [(Int, App.Need?)] {
                let p = Pane(.clear)
                p.frame.size = layout.body(.closed).size
                app.emptyTab(p, past, need, layout)
                check(p, layout, "\(screen), empty, \(past)", open: false)
            }
        }
    }

    @MainActor func testWhatHasEndedHasRoom() {
        _ = NSApplication.shared
        // The list, the words beside it and the bar above them do not change one another, so each gets every
        // case of its own, not every mix.
        var cases: [(ended: Int, need: App.Need?, others: Int)] = [0, 1, 2, 25].map { ($0, nil, 0) }
        for need in [.agents(long), .accessibility, .recording] as [App.Need] { cases += [(0, need, 0), (2, need, 1)] }
        for others in [1, 8] { cases += [(0, nil, others), (1, nil, others)] }
        for (screen, layout) in screens {
            for words in ["", "Ready", long] {
                for (count, need, others) in cases {
                    let app = App()
                    let list = (0..<count).map { i in
                        let s = Space(
                            Setup(name: "Old \(i) " + words.prefix(80), task: words), owner: "me",
                            label: "Claude Code " + words.prefix(60))
                        s.pending = nil
                        s.transition([.stopped, .failed, .completed][i % 3], words)
                        if i % 2 == 1 { s.at -= 40 * 24 * 60 * 60 }
                        return s
                    }
                    let active = (0..<others).map { Space(Setup(name: "Space \($0)"), owner: "me") }
                    for shown in need == nil ? [list.first] : [nil, list.first] {
                        let p = Pane(.clear)
                        p.frame.size = layout.body(.open).size
                        app.home(p, list, shown, need, active, layout)
                        let what = need.map { "\($0)".prefix(12) } ?? "fine"
                        check(p, layout, "\(screen), \(count) ended, \(others) running, \(what)")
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
        app.permissions = { [true, true] }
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
