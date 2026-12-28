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
        case attach(String)
        case action(Control, String?)
        case question(String)
    }
    let id = UUID().uuidString.lowercased()
    var setup: Setup
    var access: Access
    var lifetime = Lifetime()
    var phase: Phase { access.phase }
    var pending: Pending?
    var display: AlcoveDisplay?
    var displayID: CGDirectDisplayID? { display?.identifier }
    let preview = PreviewHub()
    var controls: [String: Control] = [:]
    var busy = false
    var helping = false
    var log: [(Date, String)] = []
    var outcome = ""
    var agent: String {
        guard let owner = access.owner else { return "Local Space" }
        return owner.hasPrefix("mcp-")
            ? "MCP  ·  " + owner.dropFirst(4).prefix(6) : "CLI  ·  " + owner.dropFirst(4).prefix(18)
    }
    var title: String { setup.name }
    var displayTitle: String {
        if let displayID { return "Display \(displayID)  ·  \(setup.mode.title)" }
        return setup.mode.title
    }
    var status: String { [id, title, phase.rawValue, outcome].joined(separator: " | ") }
    var requestText: String {
        switch pending {
        case .start: return "\(agent) requests a window for “\(setup.task)”"
        case .attach(let owner): return "\(owner) requests access to the assigned window."
        case .action(let control, let value):
            let label = control.label.isEmpty ? control.role : control.label
            if let value { return "Replace the text in “\(label)” with:\n\(value)" }
            return "Press “\(label)” in \(setup.target?.name ?? title)?"
        case .question(let question): return question
        case nil: return outcome
        }
    }
    init(_ setup: Setup, owner: String? = nil) {
        self.setup = setup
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
        controls.removeAll()
        note(message)
    }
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
        changed()
    }
    private func check() {
        for s in active {
            if s.lifetime.expired(at: Date()) {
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
                throw Problem("An agent needs an assigned window.")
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
            if [.working, .review, .waiting].contains(s.phase) { self.pause(s, text) } else { self.update() }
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
                try target.place(on: id)
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard s.phase == .starting else { return }
                try target.verify(id)
            }
            s.preview.display = id
            s.transition(.working, setup.target == nil ? "Monitor connected" : "Assigned window ready")
            update()
        } catch { stop(s, String(describing: error), end: .failed) }
    }
    func stop(_ s: Space, _ reason: String = "Space stopped", end: Phase = .stopped, force: Bool = false) {
        s.pending = nil
        s.controls.removeAll()
        if s.display != nil, let target = s.setup.target, !target.restore(), !force {
            s.transition(.unavailable, "Could not restore the window. Move it back manually, then retry cleanup.")
            s.lifetime = Lifetime(idle: 0, maximum: 0)
            update()
            return
        }
        s.preview.stop()
        s.display = nil
        s.setup.target = nil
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
        if case .attach = s.pending { s.access.bind(nil) }
        s.pending = nil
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
        guard let id = s.displayID, s.phase == .paused else { return }
        do {
            if s.preview.problem != nil && !CGPreflightScreenCaptureAccess() {
                throw Problem("Allow Screen Recording first, then reopen Alcove if prompted.")
            }
            guard CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0, CGMainDisplayID() != id else {
                throw Problem("The virtual display is unavailable.")
            }
            if s.helping, let target = s.setup.target {
                try target.place(on: id, remember: false)
                s.helping = false
            }
            try s.setup.target?.verify(id)
            s.preview.display = id
            s.preview.retry()
            s.lifetime.lastUse = Date()
            s.transition(.working, "Resumed by you")
        } catch { s.note(String(describing: error)) }
        update()
    }
    func decide(_ s: Space, allow: Bool, answer: String = "") {
        guard let pending = s.pending else { return }
        s.pending = nil
        s.lifetime.lastUse = Date()
        switch pending {
        case .start:
            stop(s, "Request denied")
            return
        case .attach:
            if !allow { s.access.bind(nil) }
            s.transition(.working, allow ? "Agent connected" : "Connection denied")
        case .question:
            s.transition(.working, allow ? "Answer: " + answer : "User declined to answer")
        case .action(let item, let value):
            s.transition(.working, "Action denied")
            if allow { apply(s, item, value) }
        }
        update()
    }
    func apply(_ s: Space, _ item: Control, _ value: String?) {
        guard let display = s.displayID, let target = s.setup.target else { return }
        s.controls.removeAll()
        do {
            try target.perform(item, value: value, display: display)
            s.note(
                value == nil ? "Press accepted. Inspect to verify." : "Field update accepted. Inspect to verify.")
            s.lifetime.lastUse = Date()
        } catch { s.transition(.paused, String(describing: error)) }
    }
}
