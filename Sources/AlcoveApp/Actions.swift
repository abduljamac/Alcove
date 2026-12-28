import AlcoveKit
import AppKit

extension Spaces {
    func process(_ req: Request, send: @escaping (Reply) -> Void) throws {
        if req.command == "list" {
            send(Reply(all.filter { $0.access.owner == req.client }.map(\.status).joined(separator: "\n")))
            return
        }
        if req.command == "start" || req.command == "attach" {
            let name = req["name"]
            let existing = active.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
            let s: Space
            if req.command == "start" {
                guard existing == nil, active.count < 8 else {
                    throw Problem("Name taken or Space limit reached.")
                }
                s = Space(Setup(name: name, task: req["task"]), owner: req.client)
                insert(s)
            } else {
                guard let existing, existing.phase == .working, existing.access.owner == nil,
                    existing.setup.target != nil
                else {
                    throw Problem("Choose an unassigned running Space with a window.")
                }
                s = existing
                s.access.bind(req.client)
                s.pending = .attach(req.client)
                s.transition(.review, "Connection waiting for user approval")
            }
            update()
            send(Reply(s.status))
            return
        }
        guard let s = all.first(where: { $0.id == req["id"] }) else { throw Problem("Unknown Space.") }
        try s.access.require(req.client, command: req.command)
        if req.command == "status" {
            send(Reply(s.status))
            return
        }
        guard !s.busy else { throw Problem("Previous inspection still in progress.") }
        guard let target = s.setup.target, let display = s.displayID else { throw Problem("No window assigned.") }
        if s.lifetime.expired(at: Date()) {
            stop(s, "Time limit reached")
            throw Problem("Space expired.")
        }
        let revision = s.access.revision
        s.lifetime.lastUse = Date()
        switch req.command {
        case "stop": stop(s)
        case "finish":
            if s.setup.autoStop {
                stop(s, req["summary"], end: .completed)
            } else {
                s.transition(.completed, req["summary"])
                update()
            }
        case "pause": pause(s, "Agent paused. Resume in Alcove.")
        case "ask":
            s.pending = .question(req["question"])
            s.transition(.waiting, "Waiting for your answer")
            update()
        case "inspect", "snapshot":
            guard req.command != "snapshot" || s.setup.snapshots else {
                throw Problem("Window images were not enabled at setup.")
            }
            s.busy = true
            let done: (Result<(Reply, [String: Control]?), Error>) -> Void = { result in
                DispatchQueue.main.async {
                    s.busy = false
                    guard s.access.allows(req.client, revision: revision) else {
                        send(.error("Space state changed."))
                        return
                    }
                    switch result {
                    case .success((let reply, let controls)):
                        if let controls { s.controls = controls }
                        send(reply)
                    case .failure(let error): send(.error(String(describing: error)))
                    }
                }
            }
            if req.command == "snapshot" {
                Task {
                    do {
                        done(.success((Reply("Assigned window", png: try await target.snapshot(display)), nil)))
                    } catch { done(.failure(error)) }
                }
            } else {
                s.controls.removeAll()
                target.queue.async {
                    do {
                        let (text, items) = try target.inspect(display)
                        done(.success((Reply(text), items)))
                    } catch { done(.failure(error)) }
                }
            }
            return
        case "set", "press":
            guard let item = s.controls[req["ref"]] else { throw Problem("Stale control. Inspect again.") }
            let value = req.arguments["value"]
            if s.setup.confirm {
                s.pending = .action(item, value)
                s.transition(.review, "Review this action in Alcove")
                update()
            } else {
                apply(s, item, value)
                if s.phase != .working { update() } else { recordProgress() }
            }
        default: throw Problem("Unsupported action.")
        }
        send(Reply(s.status, ok: s.phase != .unavailable && !(s.phase == .paused && req.command != "pause")))
    }
}
