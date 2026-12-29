import AlcoveKit
import AppKit

extension Spaces {
    func process(_ req: Request, send: @escaping (Reply) -> Void) throws {
        if req.command == "start" { return try start(req, send) }
        let mine = all.filter { $0.access.owner == req.client || $0.applicant == req.client }
        // The answer may have come after the last call gave up waiting. Pass it on once.
        if let no = all.first(where: { $0.refused.contains(req.client) }),
            req["id"].isEmpty ? req.command == "status" || mine.allSatisfy(\.phase.terminal) : req["id"] == no.id
        {
            no.refused.remove(req.client)
            throw refusal(no)
        }
        let s: Space
        if !req["id"].isEmpty {
            guard let found = mine.first(where: { $0.id == req["id"] }) else {
                throw Problem("No Space with that id belongs to you. Call status to list yours.")
            }
            s = found
        } else {
            let live = mine.filter { !$0.phase.terminal }
            if req.command == "status" && live.count != 1 {
                let list = (live.isEmpty ? Array(mine.prefix(3)) : live).map { $0.report() }
                send(Reply(list.isEmpty ? "You have no Spaces. " + invitation : list.joined(separator: "\n\n")))
                return
            }
            guard let only = live.first else { throw Problem("You have no Space. Call start first.") }
            guard live.count == 1 else {
                throw Problem("Say which Space. " + live.map { "\($0.title) is \($0.id)" }.joined(separator: ", ") + ".")
            }
            s = only
        }
        if s.applicant == req.client && s.access.owner != req.client {
            guard req.command == "finish" else {
                guard req.command == "status" else { throw Problem("The user has not let you in yet. Call status.") }
                return hold(s, req, send)
            }
            return send(withdraw(s, req.client))
        }
        try s.access.require(req.client, command: req.command)
        if req.command == "status" { return hold(s, req, send) }
        if req.command == "finish" {
            finish(s, req["summary"])
            send(Reply(s.report(), ok: s.phase == .completed))
            return
        }
        guard !s.busy else { throw Problem("Still working on your last call. Call status to wait for it.") }
        if s.lifetime.expired(at: Date()) {
            stop(s, "Time limit reached")
            throw Problem("This Space reached its time limit. Call start to ask for another.")
        }
        s.lifetime.lastUse = Date()
        if req.command == "ask" {
            s.pending = .question(req["question"])
            s.transition(.waiting, "Waiting for your answer")
            hold(s, req, send)
            return update()
        }
        guard let target = s.setup.target, let display = s.displayID else {
            throw Problem("This Space is an empty screen. To work in an app, call finish, then start with its name.")
        }
        switch req.command {
        case "inspect": inspect(s, target, display, "", send)
        case "read":
            guard let item = s.controls[req["ref"]] else { throw stale(req["ref"], s) }
            let revision = s.access.revision
            s.busy = true
            Task {
                do {
                    let text = try await target.run { try target.read(item, display) }
                    s.busy = false
                    guard s.access.revision == revision else { throw Problem("The Space changed. " + s.phase.next) }
                    guard text.utf8.count <= 200_000 else { throw Problem("That text is too long to read.") }
                    s.controls[req["ref"]]?.seen = true
                    s.controls[req["ref"]]?.text = text
                    send(Reply(text))
                } catch {
                    s.busy = false
                    send(.error(String(describing: error)))
                }
                update()
            }
        case "snapshot":
            guard s.setup.snapshots else { throw Problem("The user did not allow images. Use inspect.") }
            let revision = s.access.revision
            s.busy = true
            Task {
                do {
                    let png = try await picture(target, display)
                    s.busy = false
                    guard s.access.revision == revision else { throw Problem("The Space changed. " + s.phase.next) }
                    // The user may have turned pictures off while this one was being taken.
                    guard s.setup.snapshots else { throw Problem("The user did not allow images. Use inspect.") }
                    send(Reply("The window now.", png: png))
                } catch {
                    s.busy = false
                    send(.error(String(describing: error)))
                }
                update()
            }
        case "set", "press":
            let wanted: [(ref: String, text: String?)] =
                req.command == "press"
                ? [(req["ref"], nil)] : try Field.parse(req["fields"]).map { ($0.ref, $0.text) }
            let steps = try wanted.map { ref, text -> Action in
                guard let item = s.controls[ref] else { throw stale(ref, s) }
                guard text == nil ? item.canPress : item.canSet else {
                    throw Problem("\(ref) “\(item.name)” cannot be \(text == nil ? "pressed" : "edited").")
                }
                // Replacing text nobody has read in full would silently destroy it.
                guard text == nil || item.seen else {
                    throw Problem(
                        "\(ref) holds \(item.length) characters and you have seen \(Control.preview). Call read on it first, because set replaces everything."
                    )
                }
                return Action(ref: ref, control: item, text: text)
            }
            if s.setup.confirm {
                s.pending = .act(steps)
                s.transition(.review, "Asked to " + s.brief(steps))
            } else {
                apply(s, steps)
            }
            hold(s, req, send)
            if s.setup.confirm { update() } else { recordProgress() }
        default: throw Problem("Unsupported command.")
        }
    }

    /// The user can press Start first and send an agent there afterwards.
    private var invitation: String {
        let ready = active.filter(\.awaitsAgent).map { "“\($0.title)”" }
        guard !ready.isEmpty else { return "Call start." }
        return "The user has set up \(ready.joined(separator: ", ")) for an agent. To work there, call start with that name."
    }
    private func start(_ req: Request, _ send: @escaping (Reply) -> Void) throws {
        watch(req)
        meet(req.client)
        let name = req["name"].trimmingCharacters(in: .whitespacesAndNewlines)
        let named = active.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
        // The user may have set up a screen for this already.
        if let s = named ?? active.first(where: { $0.awaitsAgent && $0.setup.target?.matches(req["app"]) == true }) {
            if s.access.owner == req.client {
                throw Problem("You already have \(s.title), id \(s.id). " + s.phase.next)
            }
            if s.awaitsAgent && needsClick(req.client) == nil {
                s.rebind(req.client, req.label)
                applyRules(s)
                s.setup.task = req["task"]
                s.unannounced = true
                s.transition(.working, "\(s.agent) joined")
                hold(s, req, send)
                return update()
            }
            guard s.phase == .working, s.setup.target != nil || s.awaitsAgent, !s.busy else {
                throw Problem("Another Space is called \(s.title). Choose a different name.")
            }
            // Asking stops the agent that is at work, so a no has to stay a no.
            if s.closed, s.access.owner != nil, needsClick(req.client) != nil { throw refusal(s) }
            s.refused.remove(req.client)
            s.pending = .attach(client: req.client, label: req.label, task: req["task"])
            s.transition(.review, "\(req.label ?? "An agent") asked to join")
            hold(s, req, send)
            update()
            return
        }
        guard active.count < 8 else { throw Problem("All 8 Spaces are in use. Ask the user to stop one.") }
        // What the user chose for this agent holds until they choose again. Finishing is not a way out of it.
        var setup = all.first { $0.access.owner == req.client }?.setup ?? Setup()
        setup.name = name
        setup.task = req["task"]
        setup.target = nil
        setup.mode = Mode.all[0]
        let s = Space(setup, owner: req.client, label: req.label)
        applyRules(s)
        s.hint = req["app"].trimmingCharacters(in: .whitespacesAndNewlines)
        insert(s)
        if let new = needsClick(req.client) { askAgain(s, new: new) } else { open(s) }
        hold(s, req, send)
        update()
    }

    private func stale(_ ref: String, _ s: Space) -> Problem {
        s.controls.isEmpty
            ? Problem("Refs stop working after a press or a pause. Call inspect for new ones.")
            : Problem("No item \(ref.prefix(20)). Use a ref from the latest inspect, which start with \(s.round).")
    }

    func inspect(
        _ s: Space, _ target: WindowTarget, _ display: CGDirectDisplayID, _ intro: String, ok: Bool = true,
        _ send: @escaping (Reply) -> Void
    ) {
        let revision = s.access.revision
        s.busy = true
        s.owes = false
        s.controls.removeAll()
        s.round += 1
        let round = s.round
        Task {
            do {
                func plain(_ text: String) -> String { text.replacingOccurrences(of: "[\(round).", with: "[") }
                var (text, items) = try await target.run { try target.inspect(display, round: round) }
                // After a press, a slow app can still look the same. It may also stay the same, so do not wait long.
                for pause in [250, 500] where !intro.isEmpty && ok && plain(text) == s.outline {
                    try await Task.sleep(nanoseconds: UInt64(pause) * 1_000_000)
                    guard s.access.revision == revision else { break }
                    (text, items) = try await target.run { try target.inspect(display, round: round) }
                }
                s.busy = false
                guard s.access.revision == revision else { throw Problem("The Space changed. " + s.phase.next) }
                s.controls = items
                s.outline = plain(text)
                send(Reply(intro + text, ok: ok))
            } catch {
                s.busy = false
                // After a press the action still happened, even if the window closed because of it.
                send(intro.isEmpty ? .error(String(describing: error)) : Reply(intro + String(describing: error), ok: ok))
            }
            update()
        }
    }

    /// Keep the reply open until there is something to say, so agents never poll.
    private func hold(_ s: Space, _ req: Request, _ send: @escaping (Reply) -> Void) {
        let waiter = Waiter(client: req.client, command: req.command, send: send)
        s.waiters.append(waiter)
        settle(s)
        guard s.waiters.contains(where: { $0.id == waiter.id }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(LocalChannel.patience)) { [weak s] in
            guard let s, let i = s.waiters.firstIndex(where: { $0.id == waiter.id }) else { return }
            s.waiters.remove(at: i)
            waiter.send(Reply(s.report(s.stillWaiting)))
        }
    }

    private func refusal(_ s: Space) -> Problem {
        Problem("The user did not let you join \(s.title). Do not ask again unless they tell you to.")
    }

    func settle(_ s: Space) {
        // Whoever does not hold the Space learns that and nothing else.
        let outsiders = s.waiters.filter { ![s.access.owner, s.applicant].contains($0.client) }
        s.waiters.removeAll { waiter in outsiders.contains { $0.id == waiter.id } }
        for waiter in outsiders {
            let lost = "\(s.title) is no longer yours. Call start if you need a new Space."
            waiter.send(.error(s.refused.contains(waiter.client) ? String(describing: refusal(s)) : lost))
        }
        s.refused.subtract(outsiders.map(\.client))
        guard !s.busy, s.pending == nil, s.phase != .starting else { return }
        // Someone checking on a paused Space wants to know when it resumes.
        let ready = s.waiters.filter { s.phase != .paused || $0.command != "status" }
        guard !ready.isEmpty else { return }
        s.waiters.removeAll { waiter in ready.contains { $0.id == waiter.id } }
        let ok = !s.failed && ![.unavailable, .failed].contains(s.phase)
        s.failed = false
        for waiter in ready {
            let facts = waiter.command == "press" ? "" : s.facts
            // Whoever asks next gets the window, even if the call that led to it gave up waiting.
            if s.owes, s.phase == .working, !s.busy, let target = s.setup.target, let display = s.displayID {
                let next = "Use the refs below with set and press, or your own tools. Call finish when done."
                inspect(s, target, display, s.report(next: next) + facts + "\n\n", ok: ok, waiter.send)
            } else {
                waiter.send(
                    Reply(
                        s.report() + (["start", "status"].contains(waiter.command) ? facts : ""),
                        ok: ok && (![.paused, .stopped].contains(s.phase) || waiter.command == "status")))
            }
        }
    }
}
