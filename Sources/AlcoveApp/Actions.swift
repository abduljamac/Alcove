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
                send(Reply(list.isEmpty ? "You have no Spaces. Call start." : list.joined(separator: "\n\n")))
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
            s.pending = nil
            let answer = Reply("You are no longer asking to join \(s.title).")
            let held = s.waiters.filter { $0.client == req.client }
            s.waiters.removeAll { $0.client == req.client }
            held.forEach { $0.send(answer) }
            s.transition(.working, "\(req.label ?? "An agent") stopped asking to join")
            update()
            return send(answer)
        }
        try s.access.require(req.client, command: req.command)
        if req.command == "status" { return hold(s, req, send) }
        if req.command == "finish" {
            s.dropRequest()
            if s.phase == .review || s.phase == .waiting || s.setup.autoStop || s.phase == .completed {
                stop(s, req["summary"], end: .completed)
            } else {
                s.transition(.completed, req["summary"])
                update()
            }
            send(Reply(s.report(), ok: s.phase == .completed))
            return
        }
        guard !s.busy else { throw Problem("Still working on your last call. Call status to wait for it.") }
        guard let target = s.setup.target, let display = s.displayID else {
            throw Problem("This Space has no window. Ask the user to assign one.")
        }
        if s.lifetime.expired(at: Date()) {
            stop(s, "Time limit reached")
            throw Problem("This Space reached its time limit. Call start to ask for another.")
        }
        s.lifetime.lastUse = Date()
        switch req.command {
        case "ask":
            s.pending = .question(req["question"])
            s.transition(.waiting, "Waiting for your answer")
            hold(s, req, send)
            update()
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
                    s.controls[req["ref"]]?.length = text.count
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
                    let png = try await target.snapshot(display)
                    s.busy = false
                    guard s.access.revision == revision else { throw Problem("The Space changed. " + s.phase.next) }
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

    private func start(_ req: Request, _ send: @escaping (Reply) -> Void) throws {
        let name = req["name"].trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = active.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) {
            if s.access.owner == req.client {
                throw Problem("You already have \(s.title), id \(s.id). " + s.phase.next)
            }
            guard s.phase == .working, s.setup.target != nil, !s.busy else {
                throw Problem("Another Space is called \(s.title). Choose a different name.")
            }
            s.refused.remove(req.client)
            s.pending = .attach(client: req.client, label: req.label)
            s.transition(.review, "\(req.label ?? "An agent") asked to join")
            hold(s, req, send)
            update()
            return
        }
        guard active.count < 8 else { throw Problem("All 8 Spaces are in use. Ask the user to stop one.") }
        let s = Space(Setup(name: name, task: req["task"]), owner: req.client, label: req.label)
        s.hint = req["app"]
        insert(s)
        hold(s, req, send)
        update()
    }

    private func stale(_ ref: String, _ s: Space) -> Problem {
        s.controls.isEmpty
            ? Problem("Refs stop working after a press or a pause. Call inspect for new ones.")
            : Problem("No item \(ref.prefix(20)). Use a ref from the latest inspect, which start with \(s.round).")
    }

    func inspect(
        _ s: Space, _ target: WindowTarget, _ display: CGDirectDisplayID, _ intro: String,
        _ send: @escaping (Reply) -> Void
    ) {
        let revision = s.access.revision
        s.busy = true
        s.controls.removeAll()
        s.round += 1
        let round = s.round
        Task {
            do {
                let (text, items) = try await target.run { try target.inspect(display, round: round) }
                s.busy = false
                guard s.access.revision == revision else { throw Problem("The Space changed. " + s.phase.next) }
                s.controls = items
                send(Reply(intro + text))
            } catch {
                s.busy = false
                // After a press the action still happened, even if the window closed because of it.
                send(intro.isEmpty ? .error(String(describing: error)) : Reply(intro + String(describing: error)))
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
            waiter.send(Reply(s.report("Still waiting. Do not repeat the request.")))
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
        for waiter in ready {
            // A press clears the refs. If they are still here, the user said no and nothing changed.
            let news = waiter.command == "start" || (waiter.command == "press" && s.controls.isEmpty)
            if news, s.phase == .working, !s.busy, let target = s.setup.target, let display = s.displayID {
                inspect(
                    s, target, display,
                    s.report(next: "Use the refs below with set and press. Call finish when done.") + "\n\n",
                    waiter.send)
            } else {
                let ok = s.phase != .unavailable && (s.phase != .paused || waiter.command == "status")
                waiter.send(Reply(s.report(), ok: ok))
            }
        }
    }
}
