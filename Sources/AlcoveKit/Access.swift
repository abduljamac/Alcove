import Foundation

public struct Access {
    public private(set) var owner: String?
    public private(set) var phase: Phase
    public private(set) var revision = 0
    public init(_ client: String? = nil, phase: Phase = .review) {
        owner = client
        self.phase = phase
    }
    public mutating func bind(_ client: String?) {
        owner = client
        revision += 1
    }
    public mutating func change(_ phase: Phase) {
        self.phase = phase
        revision += 1
    }
    public func allows(_ client: String, revision expected: Int? = nil) -> Bool {
        owner == client && phase.permitsAgent && (expected == nil || revision == expected)
    }
    public func require(_ client: String, command: String) throws {
        guard owner == client else { throw Problem("No Space with that id belongs to you. Call status to list yours.") }
        // An agent can always look, and can withdraw a request it is still waiting on.
        if command == "status" { return }
        if command == "finish" && [.review, .waiting, .starting, .completed].contains(phase) { return }
        guard phase.permitsAgent else {
            throw Problem("Not now. State: \(phase.rawValue.lowercased()). " + phase.next)
        }
    }
}
