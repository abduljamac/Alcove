import AlcoveKit
import AppKit
import DisplayBridge

struct Setup {
    var name = ""
    var task = ""
    var mode = Mode.all[0]
    var scale = 1
    /// Minutes. An agent may work with tools of its own, which alcove never hears about.
    var idle = 120
    var maximum = 0
    var autoStop = true
    var snapshots = true
    /// Ask the user before each change. Off, because the user already asked the agent to do the work.
    var confirm = false
    var target: WindowTarget?
}

@MainActor final class Space {
    enum Pending {
        case start
        /// The user stopped this agent and it wants to start again, or it is new since they stopped one.
        case again(new: Bool)
        /// A new agent wants in. It owns nothing until the user says yes.
        case attach(client: String, label: String?, task: String = "")
        case act([Action])
        case question(String)
    }
    /// Short, because agents repeat it in every call. Ownership is what grants access.
    let id = String(UUID().uuidString.prefix(8).lowercased())
    var setup: Setup
    /// Whoever owns the Space and what state it is in. Any change to either stops what was under way.
    var access: Access { didSet { gate.close() } }
    let gate = Gate()
    var lifetime = Lifetime()
    var phase: Phase { access.phase }
    var pending: Pending?
    var display: AlcoveDisplay?
    var displayID: CGDirectDisplayID? { display?.identifier }
    let preview = PreviewHub()
    var controls: [String: Control] = [:]
    var round = 0
    var waiters: [Waiter] = []
    var label: String?
    var hint = ""
    /// The user has turned an agent away from this Space. That one, or a new face, may not ask again.
    var closed = false
    /// Agents that were not let in and have not been told yet.
    var refused = Set<String>()
    var busy = false
    var helping = false
    /// The agent has not seen the window as it now is, so the next reply includes it.
    var owes = false
    /// The last steps did not all work. The next reply says so, once.
    var failed = false
    /// The last outline the agent got, without refs.
    var outline = ""
    /// What stopped alcove from starting by itself. Shown beside the list of windows.
    var trouble = ""
    /// The only window of its app, while the user is in it. alcove carries on once they leave.
    var awaited: WindowTarget?
    /// Started without the user, who has not been told yet.
    var unannounced = false
    /// No agent has worked here yet, so the first to ask can have it.
    var fresh = true
    /// The user pressed Pause before it got to work, so it starts paused. Pressing Start undoes that.
    var held = false
    /// What happened to the window when the Space ended.
    var returned = ""
    var log: [(Date, String)] = []
    var outcome = ""
    /// The user has cleared it from the list.
    var cleared = false
    var agent: String {
        guard access.owner != nil else { return "No agent" }
        return label.flatMap { $0.isEmpty ? nil : $0 } ?? "Agent"
    }
    /// The agent asking to join, who must not see or change anything yet.
    var applicant: String? {
        if case .attach(let client, _, _) = pending { return client }
        return nil
    }
    /// Ends the current request. An agent that was asking to join is told no.
    func dropRequest() {
        if let applicant { refused.insert(applicant) }
        pending = nil
    }
    var title: String { setup.name }
    var displayTitle: String {
        if let displayID { return "Display \(displayID)  ·  \(setup.mode.title)" }
        return setup.mode.title
    }
    /// What an agent sees. Always ends with what to do next.
    func report(_ note: String = "", next: String? = nil) -> String {
        var lines = ["id: \(id)", "space: \(title)", "state: \(phase.rawValue.lowercased())"]
        let detail = note.isEmpty ? outcome : note
        if !detail.isEmpty { lines.append("detail: " + detail) }
        if !returned.isEmpty { lines.append("window: " + returned) }
        let kept = phase == .working && !controls.isEmpty
        let empty = phase == .working && setup.target == nil && displayID != nil
        lines.append(
            "next: "
                + (next
                    ?? (kept
                        ? "Refs you already have still work. Call finish when done."
                        : empty ? "The screen is empty. Move windows there with your own tools, and call finish when done." : phase.next)))
        return lines.joined(separator: "\n")
    }
    /// Says what the user has to sort out, so the agent can tell them where they are talking.
    var stillWaiting: String {
        var why = ""
        if case .start = pending, !trouble.isEmpty { why = trouble + " " }
        if case .again = pending { why = outcome + ". " }
        return why + "Still waiting for the user. Do not repeat the request."
    }
    /// Where the work happens, for agents that bring their own tools for clicking and typing.
    var facts: String {
        guard let displayID else { return "" }
        let area = CGDisplayBounds(displayID)
        let screen = "\nscreen: display \(displayID), \(Int(area.width))×\(Int(area.height)) at \(Int(area.minX)),\(Int(area.minY))"
        guard let target = setup.target else { return screen }
        let window = "\nwindow: \(target.name.filter { !$0.isNewline }), window id \(target.id), pid \(target.pid)"
        guard !target.others.isEmpty else { return screen + window }
        return screen + window + "\nother windows: " + target.others.map { "window \($0.id) “\($0.title)”" }.joined(separator: ", ")
            + ". For one of those, call finish, then start with app “window \(target.others[0].id)”."
    }
    var requestText: String {
        switch pending {
        case .start: return setup.task
        case .again(let new):
            return (new
                ? "You stopped an agent a short while ago. Let \(agent) start?"
                : "You stopped \(agent) earlier. Let it start again?") + (setup.task.isEmpty ? "" : "\n" + setup.task)
        case .attach(_, let label, let task):
            let name = label ?? "An agent"
            return
                (access.owner == nil
                ? "\(name) wants to work in this Space." : "\(name) wants to take over this Space from \(agent).")
                + (task.isEmpty ? "" : "\n" + task)
        case .act(let steps):
            if steps.count == 1 { return steps[0].summary }
            // The number comes first, because a long text could push the steps after it out of sight.
            return "\(steps.count) changes:\n" + steps.enumerated().map { "\($0 + 1). \($1.summary)" }.joined(separator: "\n")
        case .question(let question): return question
        case nil: return outcome
        }
    }
    /// One line that follows the Space's name.
    var headline: String {
        switch pending {
        case .start: return hint.isEmpty ? "wants a window" : "wants a \(hint) window"
        case .again(let new): return new ? "wants to start" : "wants to start again"
        case .attach(_, let label, _): return "has \(label ?? "an agent") asking to join"
        case .act(let steps): return "wants to " + brief(steps)
        case .question(let question): return question
        case nil: return outcome
        }
    }
    init(_ setup: Setup, owner: String? = nil, label: String? = nil) {
        self.setup = setup
        self.label = label
        access = Access(owner)
        if owner != nil {
            pending = .start
            fresh = false
        }
        note(owner == nil ? "Ready to start" : "Waiting for the user")
    }
    func note(_ text: String) {
        outcome = text
        log.insert((Date(), String(text.prefix(260))), at: 0)
        if log.count > 40 { log.removeLast() }
    }
    func transition(_ next: Phase, _ message: String) {
        access.change(next)
        // The user may change the window in any other state, so what the agent saw no longer counts.
        if ![.review, .waiting, .working].contains(next) { controls.removeAll() }
        note(message)
    }
}

/// A reply held until the user decides.
struct Waiter {
    let id = UUID()
    let client: String
    let command: String
    let send: (Reply) -> Void
}

@MainActor final class Spaces {
    /// Everything alcove remembers, newest first. An agent's next Space follows what the user chose in its last,
    /// so clearing the list must not empty this.
    private(set) var all = [Space]()
    /// What the user sees.
    var listed: [Space] { all.filter { !$0.cleared } }
    var changed: () -> Void = {}
    private var progressPending = false
    func recordProgress() {
        // Coalesce bursts of successful agent actions. Safety and state changes still render immediately.
        guard !progressPending else { return }
        progressPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.progressPending = false
            self?.changed()
        }
    }
    private var timer: Timer?
    private var listener: DispatchSourceRead?
    /// Tests replace these, because they need permission and other apps.
    var trusted: () -> Bool = { AXIsProcessTrusted() }
    var inUse: (WindowTarget) async -> Bool = { target in
        guard AppFinder.userIsHere else { return false }
        return (try? await target.run { target.hasKeyboard }) == true
    }
    var picture: (WindowTarget, CGDirectDisplayID) async throws -> Data = { try await $0.snapshot($1) }
    var find: (String, Set<CGWindowID>) async throws -> WindowTarget = { try await AppFinder.find($0, used: $1) }
    /// A screen of its own that works. Never one the user looks at.
    var usable: (CGDirectDisplayID) -> Bool = {
        CGDisplayIsActive($0) != 0 && CGDisplayIsInMirrorSet($0) == 0 && $0 != CGMainDisplayID()
    }
    lazy var connect: (Space) async -> Void = { [weak self] in await self?.makeScreen($0) }
    private static let noAccess = "alcove needs Accessibility to use your windows."
    private static let yours = "This is the window you are using. alcove takes it when you switch to another app."
    /// Watches the helper of each agent, by the client name it uses.
    private var helpers = [String: DispatchSourceProcess]()
    var connectionIssue: String?
    /// Agents the user said no to, and when. Each needs one click before it can start again, also after
    /// alcove has been closed and opened, because an agent can open it.
    private(set) var stopped: [String: Date] { didSet { memory?.set(stopped, forKey: "Stopped") } }
    /// Agents alcove knew before the user last stopped one. An agent can come back under a new name, so for
    /// an hour after a Stop anyone new needs the click too.
    private var known = Set<String>()
    private var guarded = [CGWindowID: (confirm: Bool, snapshots: Bool)]()
    private var lastStop: Date { didSet { memory?.set(lastStop, forKey: "LastStop") } }
    /// Nil in tests, which must not leave anything behind.
    private let memory: UserDefaults?
    /// The user's own rules for every Space an agent works in, from the menu.
    var askFirst = UserDefaults.standard.bool(forKey: "AskFirst") { didSet { applyRules() } }
    var noPictures = UserDefaults.standard.bool(forKey: "NoPictures") { didSet { applyRules() } }
    init(memory: UserDefaults? = nil) {
        self.memory = memory
        lastStop = memory?.object(forKey: "LastStop") as? Date ?? .distantPast
        let old = Date() - 30 * 24 * 60 * 60
        // The name of an MCP agent is never used again once it closes.
        stopped = (memory?.dictionary(forKey: "Stopped") as? [String: Date] ?? [:])
            .filter { !$0.key.hasPrefix(MCP.prefix) || $0.value > old }
    }
    var active: [Space] { all.filter { $0.display != nil || $0.pending != nil || $0.phase == .starting } }
    func listen() {
        do {
            listener = try LocalChannel.shared.listen { [weak self] request, send in
                Task { @MainActor in
                    guard let self else {
                        send(.error("alcove is closing."))
                        return
                    }
                    do { try self.process(request, send: send) } catch { send(.error(String(describing: error))) }
                }
            }
        } catch { connectionIssue = String(describing: error) }
    }
    func update() {
        if active.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.check() }
            }
            timer.tolerance = 2
            self.timer = timer
        }
        for s in all where !s.waiters.isEmpty { settle(s) }
        changed()
    }
    func check() {
        for s in active {
            // The user has just done what this request was waiting for.
            if case .start = s.pending, s.trouble == Self.noAccess, trusted() {
                open(s)
                continue
            }
            if let target = s.awaited {
                let revision = s.access.revision
                Task { if await !inUse(target), s.access.revision == revision { open(s) } }
                continue
            }
            // Never take a window away while the user is using it, or count time spent waiting for them.
            if s.helping { continue }
            if s.lifetime.expired(at: Date(), idling: s.phase == .working && s.access.owner != nil) {
                stop(s, "Time limit reached")
                continue
            }
            guard let display = s.displayID, s.phase != .starting else { continue }
            if !usable(display) {
                if s.preview.display != nil { s.preview.stop() }
                pause(s, "Virtual display unavailable. Check Displays in System Settings.")
            } else if s.setup.target != nil && !AXIsProcessTrusted() {
                pause(s, "Accessibility permission needed")
            }
        }
    }
    /// Windows that can be assigned. Asking every app takes a moment, so it happens in the background.
    private var used: Set<CGWindowID> { Set(active.compactMap { $0.setup.target?.id }) }
    func windows(_ done: @escaping ([WindowTarget]) -> Void) {
        let used = used
        DispatchQueue.global(qos: .userInitiated).async {
            let list = WindowTarget.available().filter { !used.contains($0.id) }
            DispatchQueue.main.async { done(list) }
        }
    }
    func freeName(for target: WindowTarget?) -> String {
        let base = String((target?.app.localizedName ?? "Screen").prefix(40))
        let taken = Set(active.map { $0.title.lowercased() })
        return ([base] + (2...9).map { "\(base) \($0)" }).first { !taken.contains($0.lowercased()) } ?? base
    }
    func clear(_ list: [Space]) {
        for s in list where s.display == nil && s.phase.terminal { s.cleared = true }
        changed()
    }
    func insert(_ s: Space) {
        all.insert(s, at: 0)
        if all.count > 25, let oldest = all.last(where: { $0.display == nil && $0.phase.terminal }) {
            all.removeAll { $0 === oldest }
        }
    }
    func create(_ setup: Setup, requested: Space? = nil) throws {
        guard active.count < 8 || requested != nil else { throw Problem("Stop a Space before creating another.") }
        guard !setup.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !active.contains(where: {
                $0 !== requested && $0.title.caseInsensitiveCompare(setup.name) == .orderedSame
            })
        else { throw Problem("Choose a unique Space name.") }
        if let requested {
            guard case .start = requested.pending, setup.target != nil else {
                throw Problem("This request has already been answered.")
            }
        }
        if let target = setup.target, active.contains(where: { $0.setup.target?.id == target.id }) {
            throw Problem("This window already belongs to a Space.")
        }
        let s = requested ?? Space(setup)
        if requested == nil { insert(s) }
        s.held = false
        begin(s, setup)
    }
    /// From an agent's request to a screen, with nothing for the user to do. Only trouble brings up the list.
    func open(_ s: Space) {
        let hint = s.hint
        guard !hint.isEmpty else { return begin(s, s.setup) }
        guard trusted() else { return ask(s, Self.noAccess) }
        s.pending = nil
        s.trouble = ""
        s.awaited = nil
        s.transition(.starting, "Opening \(hint)")
        update()
        let revision = s.access.revision
        Task { [weak self] in
            guard let self else { return }
            do {
                var chosen = try await find(hint, used)
                var size = CGSize.zero
                var taken = false
                // Another agent can be given the same window during any of these waits. So look once more after
                // the last one, and from there to begin() nothing may wait.
                for again in [true, true, false] {
                    let target = chosen
                    size = try await target.run { target.size }
                    // Only when the app has no other window. Nobody wants the page they are reading to vanish.
                    taken = await inUse(target)
                    guard s.access.revision == revision else { return }
                    guard used.contains(chosen.id) else { break }
                    guard again else { throw Problem("That window already belongs to a Space.") }
                    chosen = try await find(hint, used)
                }
                if taken {
                    s.awaited = chosen
                    return ask(s, Self.yours)
                }
                var setup = s.setup
                setup.target = chosen
                setup.mode = .fitting(width: size.width, height: size.height)
                if let rule = guarded[chosen.id] {
                    setup.confirm = setup.confirm || rule.confirm
                    setup.snapshots = setup.snapshots && rule.snapshots
                }
                begin(s, setup)
            } catch let unknown as AppFinder.Unknown {
                guard s.access.revision == revision else { return }
                // A wrong name is for the agent to fix. Nothing happened that the user needs to see.
                all.removeAll { $0 === s }
                s.transition(.failed, String(describing: unknown))
                settle(s)
                update()
            } catch {
                guard s.access.revision == revision else { return }
                ask(s, String(describing: error))
            }
        }
    }
    /// The user has to sort something out. The agent's call keeps waiting.
    private func ask(_ s: Space, _ why: String) {
        s.trouble = why
        s.pending = .start
        s.transition(.review, why)
        update()
    }
    private func begin(_ s: Space, _ setup: Setup) {
        s.setup = setup
        // The sheet may have been open since before the user changed the menu.
        if s.access.owner != nil { applyRules(s) }
        s.pending = nil
        s.trouble = ""
        s.awaited = nil
        s.lifetime = Lifetime(idle: setup.idle, maximum: setup.maximum)
        s.transition(.starting, "Creating virtual screen")
        update()
        s.preview.onFailure = { [weak self, weak s] text in
            guard let self, let s, s.display != nil else { return }
            // Without permission there is no picture, but the agent can carry on.
            // Any other failure may mean the screen itself has gone.
            if CGPreflightScreenCaptureAccess() { self.pause(s, text) }
            self.update()
        }
        Task { [weak self] in await self?.connect(s) }
    }
    private func makeScreen(_ s: Space) async {
        let setup = s.setup
        guard s.phase == .starting else { return }
        let revision = s.access.revision
        let live = { s.access.revision == revision }
        guard
            let display = AlcoveDisplay(
                name: "alcove · " + setup.name, width: UInt32(setup.mode.width),
                height: UInt32(setup.mode.height), scale: UInt32(setup.scale))
        else {
            s.setup.target = nil
            s.transition(.failed, "macOS refused the display mode. Try 1280×720 at 1×.")
            update()
            return
        }
        s.display = display
        let id = display.identifier
        for _ in 0..<75 {
            if CGDisplayIsActive(id) != 0 && CGDisplayBounds(id).width > 0 { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard live() else { return }
        }
        do {
            guard usable(id), let mode = CGDisplayCopyDisplayMode(id),
                mode.width == setup.mode.width, mode.height == setup.mode.height,
                mode.pixelWidth == setup.mode.width * setup.scale
            else {
                throw Problem("Couldn’t get a separate display at \(setup.mode.title) / \(setup.scale)×.")
            }
            if let target = setup.target {
                let free = await AppFinder.release(target, used: used, while: live)
                guard live() else { return }
                guard free else { throw Problem("This window still has your keyboard. Click another window, then press Start.") }
                try await put(target, on: id, for: s, while: live)
                guard live() else { return }
            }
            ready(s, on: id)
        } catch {
            guard live() else { return }
            let why = String(describing: error)
            // An agent's request survives, so the user can choose again while it waits.
            guard s.access.owner != nil, setup.target != nil, giveBack(s) else { return stop(s, why, end: .failed) }
            ask(s, why)
        }
    }
    /// The screen is there, with its window on it. From here the agent can work.
    func ready(_ s: Space, on id: CGDirectDisplayID) {
        s.preview.display = id
        s.owes = s.setup.target != nil
        s.unannounced = s.access.owner != nil && !s.held
        let app = s.setup.target?.app.localizedName
        if s.held {
            s.transition(.paused, "Paused by you")
        } else {
            s.transition(
                .working,
                s.access.owner == nil
                    ? app == nil ? "Screen connected" : "Window ready"
                    : "\(s.agent) is working " + (app.map { "in " + $0 } ?? "on a new screen"))
        }
        s.held = false
        update()
    }
    private func put(
        _ target: WindowTarget, on id: CGDirectDisplayID, for s: Space, while live: () -> Bool
    ) async throws {
        guard live() else { return }
        let open = s.gate.pass()
        let there = try await Self.insist(while: live) {
            try await target.run { try target.place(on: id, while: open) }
        } until: {
            (try? await target.run { try target.verify(id) }) != nil
        }
        if !there && live() { throw try await target.run { target.misfit(on: id) } }
    }
    /// An app keeps part of its window on a screen it knows, and takes a moment to notice a new one. Until
    /// then it stops short or does not answer. So ask again, soon at first, then often enough to
    /// catch a busy app when it does.
    static func insist(
        while live: () -> Bool, step: UInt64 = 50_000_000, _ ask: () async throws -> Void, until there: () async -> Bool
    ) async throws -> Bool {
        var trouble: Error?
        // About five seconds in all.
        for looks in [1, 2, 4] + Array(repeating: 8, count: 12) {
            guard live() else { return false }
            do {
                try await ask()
                trouble = nil
            } catch { trouble = error }
            for _ in 0..<looks {
                guard live() else { return false }
                if await there() { return true }
                try? await Task.sleep(nanoseconds: step)
            }
        }
        if let trouble, live() { throw trouble }
        return false
    }
    /// Returns the window and ends the screen. False if the window is still there, and then so is the screen.
    private func giveBack(_ s: Space, force: Bool = false) -> Bool {
        if s.display != nil, let target = s.setup.target {
            let display = s.displayID
            let result = target.interrupt {
                let result = target.restore(from: display)
                target.ended = result.returned || force
                return result
            }
            guard result.returned || force else { return false }
            s.returned = result.note
        }
        // What the user chose for this window also holds for the next agent that asks for it.
        if let window = s.setup.target?.id {
            guarded[window] = s.setup.confirm || !s.setup.snapshots ? (s.setup.confirm, s.setup.snapshots) : nil
        }
        s.preview.stop()
        s.display = nil
        s.setup.target = nil
        s.helping = false
        return true
    }
    func stop(_ s: Space, _ reason: String = "Space stopped", end: Phase = .stopped, force: Bool = false) {
        s.dropRequest()
        s.controls.removeAll()
        guard giveBack(s, force: force) else {
            s.transition(.unavailable, "Could not move the window back. Drag it to your screen, then try again.")
            s.lifetime = Lifetime(idle: 0, maximum: 0)
            update()
            return
        }
        // Closing the screen of finished work is no news.
        if s.phase != end || s.outcome != reason { s.transition(end, reason) }
        update()
    }
    private func applyRules() {
        for s in active where s.access.owner != nil {
            // Changes that are under way and that nobody was asked about stop here. The agent can ask for the rest.
            if askFirst, !s.setup.confirm, s.phase == .working, s.busy { s.gate.close() }
            applyRules(s)
        }
    }
    /// Only ever stricter than what the Space already has.
    func applyRules(_ s: Space) {
        if askFirst { s.setup.confirm = true }
        if noPictures { s.setup.snapshots = false }
    }
    /// Whether the user has to let this agent start. Nil if not, otherwise whether it is a new face.
    func needsClick(_ client: String) -> Bool? {
        if stopped[client] != nil { return false }
        return known.contains(client) || Date().timeIntervalSince(lastStop) > 60 * 60 ? nil : true
    }
    func meet(_ client: String) {
        guard Date().timeIntervalSince(lastStop) > 60 * 60 else { return }
        if known.count > 500 { known.removeAll() }
        known.insert(client)
    }
    private func refuse(_ client: String) {
        stopped[client] = Date()
        known.remove(client)
        lastStop = Date()
    }
    private func welcome(_ client: String) {
        stopped[client] = nil
        known.insert(client)
    }
    /// The user pressed Stop. That is a no to an agent that was still at work, not only to this Space.
    func stopByUser(_ s: Space, force: Bool = false) {
        // Its screen was kept after the work was done. What came of it still counts.
        if s.phase.terminal { return stop(s, s.outcome, end: s.phase, force: force) }
        if let agent = s.access.owner, s.phase != .unavailable { refuse(agent) }
        stop(s, force: force)
        // No agent ever worked there, so there is nothing to read.
        if s.fresh, s.phase == .stopped { clear([s]) }
    }
    /// Starts only once the user has let the agent back in.
    func askAgain(_ s: Space, new: Bool) {
        s.pending = .again(new: new)
        s.transition(.review, "The user stopped \(new ? "an agent" : "you") earlier, so they have to allow this first")
        update()
    }
    func shutdown() {
        listener?.cancel()
        changed = {}
        for s in active { stop(s, force: true) }
    }
    func pauseAll() { for s in active where s.access.owner != nil { pause(s) } }
    func pause(_ s: Space, _ reason: String = "Paused by you") {
        // Not at work yet, but about to be.
        if s.phase == .starting {
            s.held = true
            s.note("Pausing as soon as it is ready")
            return update()
        }
        // It carries on by itself once the user leaves the window or allows Accessibility.
        if case .start = s.pending { s.held = true }
        let resuming = s.phase == .paused && s.busy
        guard s.display != nil, s.canPause || resuming else { return }
        s.dropRequest()
        s.transition(.paused, reason)
        // Whatever is left of a batch of edits stops here, or of a window's way back to its Space.
        s.setup.target?.interrupt {
            if resuming && s.helping { _ = s.setup.target?.restore(from: s.displayID) }
        }
        update()
    }
    /// The screen and window stay. The agent has to ask to come back.
    func disconnect(_ s: Space) {
        s.rebind(nil, nil)
        s.transition(.working, "Agent disconnected")
        update()
    }
    func takeControl(_ s: Space) {
        guard let target = s.setup.target, s.display != nil, !s.helping,
            [.working, .review, .waiting, .paused].contains(s.phase)
        else { return }
        // Also when it was paused already, so that a resume on its way stops.
        s.dropRequest()
        s.transition(.paused, "You control this Space")
        let display = s.displayID
        guard target.interrupt({ target.restore(from: display) }).returned else {
            s.note("Could not bring the assigned window back.")
            update()
            return
        }
        s.helping = true
        update()
    }
    func resume(_ s: Space) {
        guard let id = s.displayID, s.phase == .paused, !s.busy else { return }
        s.busy = true
        let revision = s.access.revision
        let live = { s.access.revision == revision }
        Task { [weak self] in
            guard let self else { return }
            defer {
                s.busy = false
                self.update()
            }
            do {
                guard self.usable(id) else { throw Problem("The virtual display is unavailable.") }
                if let target = s.setup.target {
                    if s.helping {
                        let free = await AppFinder.release(target, used: self.used, while: live)
                        guard live() else { return }
                        guard free else {
                            throw Problem("This window still has your keyboard. Click another window, then try again.")
                        }
                        try await self.put(target, on: id, for: s, while: live)
                    }
                    guard live() else { return }
                    try await target.run { try target.verify(id) }
                }
                guard live() else { return }
                s.helping = false
                s.preview.display = id
                s.preview.retry()
                s.lifetime.lastUse = Date()
                s.owes = s.setup.target != nil
                s.outline = ""
                s.transition(.working, "Resumed by you")
            } catch {
                if live() { s.note(String(describing: error)) }
            }
        }
    }
    /// The agent says it is done, or has gone.
    func finish(_ s: Space, _ summary: String) {
        s.dropRequest()
        if s.setup.autoStop || s.phase != .working { return stop(s, summary, end: .completed) }
        s.transition(.completed, summary)
        update()
    }
    /// An agent no longer wants to join.
    func withdraw(_ s: Space, _ client: String) -> Reply {
        var name: String?
        if case .attach(_, let label, _) = s.pending { name = label }
        s.pending = nil
        let answer = Reply("You are no longer asking to join \(s.title).")
        let held = s.waiters.filter { $0.client == client }
        s.waiters.removeAll { $0.client == client }
        held.forEach { $0.send(answer) }
        s.transition(.working, "\(name ?? "An agent") stopped asking to join")
        update()
        return answer
    }
    /// An MCP agent lasts as long as its helper. However that ends, its windows come back.
    func watch(_ req: Request) {
        guard req.client.hasPrefix(MCP.prefix), req.pid > 0, helpers[req.client] == nil else { return }
        let client = req.client
        let source = DispatchSource.makeProcessSource(identifier: req.pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.gone(client) }
        }
        helpers[client] = source
        source.resume()
    }
    private func gone(_ client: String) {
        helpers.removeValue(forKey: client)?.cancel()
        stopped[client] = nil
        known.remove(client)
        for s in active where s.applicant == client { _ = withdraw(s, client) }
        for s in active where s.access.owner == client && !s.phase.terminal { finish(s, "The agent has closed") }
    }
    func decide(_ s: Space, allow: Bool, answer: String = "") {
        guard let pending = s.pending else { return }
        s.pending = nil
        s.lifetime.lastUse = Date()
        switch pending {
        case .start, .again:
            if let agent = s.access.owner { if allow { welcome(agent) } else { refuse(agent) } }
            if case .again = pending, allow { return open(s) }
            stop(s, "The user said no to this request.")
            return
        case .attach(let client, let label, let task):
            if allow {
                welcome(client)
                applyRules(s)
                s.rebind(client, label)
                s.setup.task = task
            } else {
                s.refused.insert(client)
                s.closed = true
                refuse(client)
            }
            s.transition(.working, allow ? "\(s.agent) joined" : "The user said no to \(label ?? "a new agent")")
        case .question:
            s.transition(.working, allow ? "Answer: " + answer : "The user chose not to answer")
        case .act(let steps):
            if allow {
                s.transition(.working, "Approved: " + s.brief(steps))
                apply(s, steps)
            } else {
                s.transition(.working, "The user said no: " + s.brief(steps))
            }
        }
        update()
    }
    /// The target app can be slow, so this never blocks the interface.
    func apply(_ s: Space, _ steps: [Action]) {
        guard let display = s.displayID, let target = s.setup.target else { return }
        s.busy = true
        s.failed = false
        let pressed = steps.contains { $0.text == nil }
        let revision = s.access.revision
        let live = { s.access.revision == revision }
        let open = s.gate.pass()
        Task { [weak self] in
            do {
                // Some apps take the keyboard for themselves. The user cannot see this window, so hand it back.
                if let used = self?.used { _ = await AppFinder.release(target, used: used, patience: 2, while: live) }
                // The user may have stepped in during that wait.
                guard live() else {
                    s.busy = false
                    self?.update()
                    return
                }
                let done = try await target.run { try target.perform(steps, display: display, while: open) }
                for (ref, text) in done.values {
                    s.controls[ref]?.text = text
                    s.controls[ref]?.seen = true
                }
                // If the user stepped in meanwhile, what they did is the news.
                if live() {
                    s.failed = done.problem != nil
                    s.note(([done.problem ?? s.brief(steps, done: true)] + done.notes).joined(separator: ". "))
                }
                // Let the app show what the press did before anyone reads it.
                if pressed && done.problem == nil { try? await Task.sleep(nanoseconds: 150_000_000) }
            } catch let lost as WindowLost {
                s.busy = false
                self?.pause(s, String(describing: lost))
            } catch {
                s.failed = true
                s.note(String(describing: error))
            }
            // A press can change everything, so earlier refs stop working.
            if pressed {
                s.controls.removeAll()
                s.owes = true
            }
            s.lifetime.lastUse = Date()
            s.busy = false
            self?.update()
        }
    }
}

extension Space {
    func rebind(_ owner: String?, _ name: String?) {
        access.bind(owner)
        // A screen can wait for hours before an agent joins. That is not the agent being idle.
        lifetime.lastUse = Date()
        label = name
        controls.removeAll()
        outline = ""
        owes = owner != nil && setup.target != nil
        if owner != nil { fresh = false }
    }
    var canPause: Bool { [.working, .review, .waiting].contains(phase) }
    /// A screen the user made by hand, with no agent yet.
    var awaitsAgent: Bool { fresh && access.owner == nil && phase == .working && !busy }
    /// Either one press or a list of edits.
    func brief(_ steps: [Action], done: Bool = false) -> String {
        guard let first = steps.first else { return "" }
        if first.text == nil { return (done ? "Pressed" : "press") + " “\(first.control.name)”" }
        let what = steps.count == 1 ? "“\(first.control.name)”" : "\(steps.count) fields"
        return (done ? "Set " : "set ") + what
    }
}
