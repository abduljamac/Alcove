import AlcoveKit
import AppKit
import DisplayBridge

struct Setup {
    var name = ""
    var task = ""
    var mode = Mode.all[0]
    var scale = 1
    var idle = 30
    var maximum = 120
    var autoStop = true
    var snapshots = false
    var confirm = true
    var target: WindowTarget?
}

@MainActor final class Space {
    enum Pending {
        case start
        /// A new agent wants in. It owns nothing until the user says yes.
        case attach(client: String, label: String?)
        case act([Action])
        case question(String)
    }
    /// Short, because agents repeat it in every call. Ownership is what grants access.
    let id = String(UUID().uuidString.prefix(8).lowercased())
    var setup: Setup
    var access: Access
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
    /// Agents that were not let in and have not been told yet.
    var refused = Set<String>()
    var busy = false
    var helping = false
    var log: [(Date, String)] = []
    var outcome = ""
    var agent: String {
        guard access.owner != nil else { return "No agent" }
        return label.flatMap { $0.isEmpty ? nil : $0 } ?? "Agent"
    }
    /// The agent asking to join, who must not see or change anything yet.
    var applicant: String? {
        if case .attach(let client, _) = pending { return client }
        return nil
    }
    /// True when the user could neither approve the agent's changes nor see them.
    func mustBeWatched(_ permitted: Bool = CGPreflightScreenCaptureAccess()) -> Bool { !setup.confirm && !permitted }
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
        let kept = phase == .working && !controls.isEmpty
        lines.append(
            "next: " + (next ?? (kept ? "Refs you already have still work. Call finish when done." : phase.next)))
        return lines.joined(separator: "\n")
    }
    var requestText: String {
        switch pending {
        case .start: return setup.task
        case .attach(_, let label):
            let name = label ?? "An agent"
            return access.owner == nil
                ? "\(name) wants to work in this Space." : "\(name) wants to take over this Space from \(agent)."
        case .act(let steps):
            if steps.count == 1 { return steps[0].summary }
            return steps.enumerated().map { "\($0 + 1). \($1.summary)" }.joined(separator: "\n")
        case .question(let question): return question
        case nil: return outcome
        }
    }
    /// One line that follows the Space's name.
    var headline: String {
        switch pending {
        case .start: return hint.isEmpty ? "wants a window" : "wants a \(hint) window"
        case .attach(_, let label): return "has \(label ?? "an agent") asking to join"
        case .act(let steps): return "wants to " + brief(steps)
        case .question(let question): return question
        case nil: return outcome
        }
    }
    init(_ setup: Setup, owner: String? = nil, label: String? = nil) {
        self.setup = setup
        self.label = label
        access = Access(owner)
        if owner != nil { pending = .start }
        note(owner == nil ? "Ready to start" : "Waiting for approval in Alcove")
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
    private(set) var all = [Space]()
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
    var connectionIssue: String?
    var active: [Space] { all.filter { $0.display != nil || $0.pending != nil || $0.phase == .starting } }
    func listen() {
        do {
            listener = try LocalChannel.shared.listen { [weak self] request, send in
                Task { @MainActor in
                    guard let self else {
                        send(.error("Alcove is closing."))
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
            // Never take a window away while the user is using it, or count time spent waiting for them.
            if s.helping { continue }
            if s.lifetime.expired(at: Date(), idling: s.phase == .working && s.access.owner != nil) {
                stop(s, "Time limit reached")
                continue
            }
            guard let display = s.displayID, s.phase != .starting else { continue }
            if CGDisplayIsActive(display) == 0 || CGDisplayIsInMirrorSet(display) != 0
                || display == CGMainDisplayID()
            {
                if s.preview.display != nil { s.preview.stop() }
                pause(s, "Virtual display unavailable. Check Displays in System Settings.")
            } else if s.setup.target != nil && !AXIsProcessTrusted() {
                pause(s, "Accessibility permission needed")
            }
        }
    }
    /// Windows that can be assigned. Asking every app takes a moment, so it happens in the background.
    func windows(_ done: @escaping ([WindowTarget]) -> Void) {
        let used = Set(active.compactMap { $0.setup.target?.id })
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
    func remove(_ s: Space) {
        guard s.display == nil, s.phase.terminal else { return }
        all.removeAll { $0 === s }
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
        s.setup = setup
        s.pending = nil
        s.lifetime = Lifetime(idle: setup.idle, maximum: setup.maximum)
        s.transition(.starting, "Creating virtual screen")
        update()
        s.preview.onFailure = { [weak self, weak s] text in
            guard let self, let s, s.display != nil else { return }
            // Without permission there is no picture, but if every change needs approval the agent can carry on.
            // Any other failure may mean the screen itself has gone.
            if CGPreflightScreenCaptureAccess() || s.mustBeWatched() { self.pause(s, text) }
            self.update()
        }
        Task { [weak self] in await self?.connect(s) }
    }
    private func connect(_ s: Space) async {
        let setup = s.setup
        guard s.phase == .starting else { return }
        guard
            let display = AlcoveDisplay(
                name: "Alcove · " + setup.name, width: UInt32(setup.mode.width),
                height: UInt32(setup.mode.height), scale: UInt32(setup.scale))
        else {
            s.setup.target = nil
            s.transition(.failed, "macOS refused the display mode. Try 1280×720 at 1×.")
            update()
            return
        }
        s.display = display
        let id = display.identifier
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard s.phase == .starting else { return }
            if CGDisplayIsActive(id) != 0 && CGDisplayBounds(id).width > 0 { break }
        }
        do {
            guard CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
                id != CGMainDisplayID(), let mode = CGDisplayCopyDisplayMode(id),
                mode.width == setup.mode.width, mode.height == setup.mode.height,
                mode.pixelWidth == setup.mode.width * setup.scale
            else {
                throw Problem("Couldn’t get a separate display at \(setup.mode.title) / \(setup.scale)×.")
            }
            if let target = setup.target {
                try await target.run { try target.place(on: id) }
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard s.phase == .starting else { return }
                try await target.run { try target.verify(id) }
                guard s.phase == .starting else { return }
            }
            s.preview.display = id
            s.transition(.working, setup.target == nil ? "Screen connected" : "Window ready")
            update()
        } catch { stop(s, String(describing: error), end: .failed) }
    }
    func stop(_ s: Space, _ reason: String = "Space stopped", end: Phase = .stopped, force: Bool = false) {
        s.dropRequest()
        s.controls.removeAll()
        if s.display != nil, let target = s.setup.target, !target.restore(from: s.displayID), !force {
            s.transition(.unavailable, "Could not move the window back. Drag it to your screen, then try again.")
            s.lifetime = Lifetime(idle: 0, maximum: 0)
            update()
            return
        }
        s.preview.stop()
        s.display = nil
        s.setup.target = nil
        s.helping = false
        s.transition(end, reason)
        update()
    }
    func shutdown() {
        listener?.cancel()
        changed = {}
        for s in active { stop(s, force: true) }
    }
    func pause(_ s: Space, _ reason: String = "Paused by you") {
        guard s.display != nil, [.working, .review, .waiting].contains(s.phase) else { return }
        s.dropRequest()
        s.transition(.paused, reason)
        update()
    }
    func takeControl(_ s: Space) {
        guard let target = s.setup.target, s.phase == .working else { return }
        pause(s, "You control this Space")
        guard target.restore() else {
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
        Task { [weak self] in
            defer { self?.update() }
            do {
                if s.mustBeWatched() {
                    throw Problem("Allow Screen Recording first. This agent makes changes without asking.")
                }
                guard CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0, CGMainDisplayID() != id else {
                    throw Problem("The virtual display is unavailable.")
                }
                if let target = s.setup.target {
                    if s.helping {
                        try await target.run { try target.place(on: id, remember: false) }
                        try? await Task.sleep(nanoseconds: 300_000_000)
                    }
                    try await target.run { try target.verify(id) }
                }
                s.busy = false
                guard s.phase == .paused else { return }
                s.helping = false
                s.preview.display = id
                s.preview.retry()
                s.lifetime.lastUse = Date()
                s.transition(.working, "Resumed by you")
            } catch {
                s.busy = false
                s.note(String(describing: error))
            }
        }
    }
    func decide(_ s: Space, allow: Bool, answer: String = "") {
        guard let pending = s.pending else { return }
        s.pending = nil
        s.lifetime.lastUse = Date()
        switch pending {
        case .start:
            stop(s, "The user said no to this request.")
            return
        case .attach(let client, let label):
            if allow { s.rebind(client, label) } else { s.refused.insert(client) }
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
        let pressed = steps.contains { $0.text == nil }
        Task { [weak self] in
            do {
                let (note, lengths) = try await target.run { try target.perform(steps, display: display) }
                s.note([s.brief(steps, done: true), note].filter { !$0.isEmpty }.joined(separator: ". "))
                for (ref, length) in lengths {
                    s.controls[ref]?.length = length
                    s.controls[ref]?.seen = true
                }
            } catch let lost as WindowLost {
                s.busy = false
                self?.pause(s, String(describing: lost))
            } catch {
                s.note(String(describing: error))
            }
            // A press can change everything, so earlier refs stop working.
            if pressed { s.controls.removeAll() }
            s.lifetime.lastUse = Date()
            s.busy = false
            self?.update()
        }
    }
}

extension Space {
    func rebind(_ owner: String?, _ name: String?) {
        access.bind(owner)
        label = name
        controls.removeAll()
    }
    /// Either one press or a list of edits.
    func brief(_ steps: [Action], done: Bool = false) -> String {
        guard let first = steps.first else { return "" }
        if first.text == nil { return (done ? "Pressed" : "press") + " “\(first.control.name)”" }
        let what = steps.count == 1 ? "“\(first.control.name)”" : "\(steps.count) fields"
        return (done ? "Set " : "set ") + what
    }
}
