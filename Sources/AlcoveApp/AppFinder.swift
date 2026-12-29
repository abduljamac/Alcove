import AlcoveKit
import AppKit

/// Finds the window an agent asked for by name, opening its app if that is what it takes.
enum AppFinder {
    /// The agent named something that does not exist. It can fix that itself, so the user never hears of it.
    struct Unknown: Error, CustomStringConvertible { let description: String }

    static var running: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !isAlcove($0)
        }
    }
    /// alcove is never lent out. An agent could press Approve on its own request.
    static func isAlcove(_ app: NSRunningApplication) -> Bool {
        app.processIdentifier == getpid() || isAlcove(app.bundleIdentifier)
    }
    static func isAlcove(_ id: String?) -> Bool { id?.lowercased() == "com.abduljamac.alcove" }
    private static let folders =
        ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities"]
        + [NSHomeDirectory() + "/Applications"]

    /// 0 for the exact name, 1 when every word of the hint is in the name, nil for no match.
    /// Whole words only, so “Code” never finds Xcode.
    static func rank(_ hint: String, _ name: String) -> Int? {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        if hint.caseInsensitiveCompare(name) == .orderedSame { return 0 }
        let wanted = words(hint)
        return !wanted.isEmpty && wanted.isSubset(of: words(name)) ? 1 : nil
    }
    /// The one best match. Two equally good ones are no match, because guessing opens the wrong app.
    static func best<T>(_ hint: String, _ list: [T], name: (T) -> String) -> (item: T, rank: Int)? {
        let ranked = list.compactMap { item in rank(hint, name(item)).map { (item: item, rank: $0) } }
        guard let top = ranked.map(\.rank).min() else { return nil }
        let first = ranked.filter { $0.rank == top }
        return first.count == 1 ? first[0] : nil
    }
    /// “window 123”, the way a reply names an app's other windows. A title could be the name of another app.
    static func number(_ hint: String) -> CGWindowID? {
        let words = hint.lowercased().split(separator: " ")
        return words.count == 2 && words[0] == "window" ? CGWindowID(words[1]) : nil
    }
    private static func installed() -> [URL] {
        folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: folder + "/" + $0) }
                .filter { !isAlcove(Bundle(url: $0)?.bundleIdentifier) }
        }
    }

    /// Runs away from the main thread, because it asks other apps. `used` are windows other Spaces hold.
    static func find(_ hint: String, used: Set<CGWindowID>) async throws -> WindowTarget {
        let hint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = number(hint) {
            if let match = WindowTarget.available().first(where: { $0.id == id && !used.contains(id) }) { return match }
            throw Unknown(description: "There is no free window \(id). Call start again with the app's name.")
        }
        let open = best(hint, running) { $0.localizedName ?? "" }
        let closed = open?.rank == 0
            ? nil : best(hint, installed()) { $0.deletingPathExtension().lastPathComponent }
        // An exact name beats a partial one, running or not.
        if let app = open?.item, closed == nil || closed!.rank > 0 {
            return try await window(of: app, used: used)
        }
        // Part of a title, such as the page an agent was told about.
        let titled = WindowTarget.available().filter { !used.contains($0.id) && $0.matches(hint) }
        if closed == nil || closed!.rank > 0, let match = pick(titled) { return match }
        guard let url = closed?.item else {
            let names = running.compactMap(\.localizedName).sorted().prefix(20).joined(separator: ", ")
            throw Unknown(
                description:
                    "There is no app or window called “\(hint.prefix(80))”. Call start again with the app's exact name. Open now: \(names)."
            )
        }
        return try await window(of: launch(url), used: used)
    }
    private static func launch(_ url: URL) async throws -> NSRunningApplication {
        let quietly = NSWorkspace.OpenConfiguration()
        quietly.activates = false
        quietly.addsToRecentItems = false
        do { return try await NSWorkspace.shared.openApplication(at: url, configuration: quietly) } catch {
            throw Problem("\(url.deletingPathExtension().lastPathComponent) did not open: \(error.localizedDescription)")
        }
    }
    private static func window(of app: NSRunningApplication, used: Set<CGWindowID>) async throws -> WindowTarget {
        guard !isAlcove(app) else { throw Unknown(description: "alcove cannot be put in a Space.") }
        func look() -> [WindowTarget] { WindowTarget.windows(of: app).filter { !used.contains($0.id) } }
        if app.isHidden { app.unhide() }
        var found = look()
        if found.isEmpty && !WindowTarget.unminimise(app), let url = app.bundleURL {
            // Like a click in the Dock: most apps answer with a window.
            _ = try await launch(url)
        }
        // A cold start can show a splash screen first, so hold out for a real window.
        let limit = Date() + (app.isFinishedLaunching ? 6 : 15)
        while !found.contains(where: \.isStandard) && Date() < limit {
            try await Task.sleep(nanoseconds: 120_000_000)
            found = look()
        }
        if let match = pick(found) { return match }
        let name = app.localizedName ?? "The app"
        guard WindowTarget.windows(of: app).isEmpty else {
            throw Unknown(description: "Every \(name) window is already in a Space. Finish that one first, or use another app.")
        }
        throw Problem("\(name) has no window alcove can use. Open one outside full screen, then choose it here.")
    }
    /// Front to back, but never the window the user is typing in if there is another.
    private static func pick(_ list: [WindowTarget]) -> WindowTarget? {
        let real = list.filter(\.isStandard)
        let choices = real.isEmpty ? list : real
        let match = choices.first { !$0.hasKeyboard } ?? choices.first
        match?.others = choices.filter { $0 !== match }.prefix(8).map { ($0.id, String($0.title.prefix(80))) }
        return match
    }
    /// From the keyboard itself, so an agent's own typing does not count.
    private static var typing: Bool {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < 1.5
    }
    /// Someone touched the keyboard, mouse or trackpad in the last five minutes. Reading takes a while.
    static var userIsHere: Bool {
        guard let any = CGEventType(rawValue: ~0) else { return true }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any) < 5 * 60
    }

    /// Moves the keyboard off a window that is about to leave the user's sight, so their next key
    /// cannot land in it. Another window of the same app comes first, then the app behind it.
    /// False if the window still has the keyboard, or if `live` says the plan has changed.
    @MainActor static func release(
        _ target: WindowTarget, used: Set<CGWindowID>, patience: TimeInterval = 10, while live: () -> Bool
    ) async -> Bool {
        func holds() async -> Bool { (try? await target.run { target.hasKeyboard }) == true }
        func gone() async -> Bool {
            for _ in 0..<10 {
                if await !holds() { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        let limit = Date() + patience
        while true {
            guard live() else { return false }
            guard await holds() else { return true }
            if !typing { break }
            guard Date() < limit else { return false }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        let siblings = try? await target.run {
            WindowTarget.windows(of: target.app).filter { $0.id != target.id && !used.contains($0.id) && $0.isStandard }
        }
        guard live() else { return false }
        if let sibling = siblings?.first {
            try? await target.run { sibling.focus() }
            if await gone() { return true }
            guard live() else { return false }
        }
        guard let next = behind(target, used: used) else { return false }
        // macOS may ignore a background app that activates another. Accessibility is not held to that.
        _ = try? await target.run {
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(next.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        next.activate()
        return await gone()
    }
    /// The app the user would see next. Never one with a window in a Space, because the keyboard could land there.
    private static func behind(_ target: WindowTarget, used: Set<CGWindowID>) -> NSRunningApplication? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let front = (list as? [[String: Any]] ?? []).compactMap { info -> (pid: pid_t, id: CGWindowID)? in
            guard info[kCGWindowLayer as String] as? Int == 0, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let id = info[kCGWindowNumber as String] as? CGWindowID
            else { return nil }
            return (pid, id)
        }
        return next(front, used: used, not: [target.pid, getpid()]).lazy
            .compactMap(NSRunningApplication.init(processIdentifier:)).first { $0.activationPolicy == .regular }
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }
    static func next(_ front: [(pid: pid_t, id: CGWindowID)], used: Set<CGWindowID>, not skipped: Set<pid_t>) -> [pid_t] {
        let taken = skipped.union(front.filter { used.contains($0.id) }.map(\.pid))
        return front.map(\.pid).filter { !taken.contains($0) }
    }
}
