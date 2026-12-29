import AlcoveKit
import AppKit
import CryptoKit
import Security

/// A published version newer than this one.
struct Release: Equatable {
    let version: String
    let zip, checksum: URL

    /// Reads GitHub's description of the latest release. Nil if it is not newer or carries no app yet.
    init?(_ json: Data, newerThan current: String) throws {
        struct Page: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: URL }
            let tag_name: String
            let assets: [Asset]
        }
        guard let page = try? JSONDecoder().decode(Page.self, from: json) else {
            throw Problem("GitHub's answer could not be read. Try again later.")
        }
        func link(_ name: String) -> URL? {
            page.assets.first { $0.name == name }.map(\.browser_download_url)
                .flatMap { $0.scheme == "https" && $0.host == "github.com" ? $0 : nil }
        }
        version = page.tag_name.hasPrefix("v") ? String(page.tag_name.dropFirst()) : page.tag_name
        guard Self.isNewer(version, than: current), let zip = link("alcove.zip"),
            let checksum = link("alcove.zip.sha256")
        else { return nil }
        self.zip = zip
        self.checksum = checksum
    }
    /// 0.10.0 is newer than 0.9.1, and 0.3.0 is newer than 0.3.0-beta.1.
    static func isNewer(_ new: String, than old: String) -> Bool {
        func parts(_ text: String) -> (numbers: [Int], beta: Bool) {
            let halves = text.split(separator: "-", maxSplits: 1)
            var numbers = (halves.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            while numbers.count < 3 { numbers.append(0) }
            return (numbers, halves.count > 1)
        }
        let (a, b) = (parts(new), parts(old))
        if a.numbers != b.numbers { return b.numbers.lexicographicallyPrecedes(a.numbers) }
        return b.beta && !a.beta
    }
}

/// Keeps this copy of alcove current. It never interrupts a Space, and only takes a copy signed by the
/// same certificate. Anything else could be from someone else, and would lose its permissions anyway.
@MainActor final class Updater {
    struct Ready {
        let version: String
        let app: URL
    }
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let feed = URL(string: "https://api.github.com/repos/abduljamac/alcove/releases/latest")!

    private(set) var ready: Ready?
    var changed: () -> Void = {}
    /// True when nothing would be lost by restarting now.
    var idle: () -> Bool = { false }
    private var checking = false
    private var waiting: Timer?
    private let home = Bundle.main.bundleURL
    private let schedule = NSBackgroundActivityScheduler(identifier: "com.abduljamac.alcove.update")
    /// An app that was installed. A build being worked on must not be replaced by a release.
    private var installed: Bool { home.pathExtension == "app" && !home.path.contains("/.build/") }

    func begin() {
        guard installed else { return }
        Task { await check() }
        schedule.repeats = true
        schedule.interval = 6 * 60 * 60
        schedule.schedule { [weak self] done in
            Task { @MainActor in
                await self?.check()
                done(.finished)
            }
        }
    }
    /// Gets a newer version ready if there is one. Returns what to tell a user who asked.
    @discardableResult func check() async -> String {
        guard installed else { return "This copy was built from source, so it does not update itself." }
        guard !checking else { return "alcove is already checking." }
        checking = true
        defer { checking = false }
        do {
            let request = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData)
            let (json, response) = try await URLSession.shared.data(for: request)
            try Self.expect(response)
            guard let release = try Release(json, newerThan: Self.version) else {
                // One that was withdrawn after it was downloaded must not go in.
                drop()
                return "alcove \(Self.version) is the latest version."
            }
            if ready?.version != release.version {
                drop()
                ready = try await Self.fetch(release, for: home)
                changed()
                waitForQuiet()
            }
            return "alcove \(release.version) is ready."
        } catch { return "alcove could not get the update. \((error as? Problem)?.description ?? error.localizedDescription)" }
    }
    /// Looks once a minute, and only while an update is ready to go in by itself.
    private func waitForQuiet() {
        waiting = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.idle() else { return }
                try? self.install()
            }
        }
        waiting?.tolerance = 10
    }
    /// Forgets the download. The next check gets it again.
    func drop() {
        waiting?.invalidate()
        waiting = nil
        guard let old = ready else { return }
        try? FileManager.default.removeItem(at: old.app.deletingLastPathComponent())
        ready = nil
        changed()
    }
    func install() throws {
        do { try replace() } catch {
            drop()
            throw error
        }
    }
    private func replace() throws {
        guard let ready else { return }
        // It has been sitting in a folder that other programs can write to, so look at it again.
        guard Self.isVersion(ready.version, ready.app), try Self.isSameApp(ready.app, as: home) else {
            throw Problem("The update changed after it was downloaded.")
        }
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        opener.arguments = [
            "-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open -g "$2""#, "alcove",
            "\(getpid())", home.path,
        ]
        // It waits for this copy to close. First, because without it the new one would never open.
        try opener.run()
        do {
            _ = try FileManager.default.replaceItemAt(home, withItemAt: ready.app, options: .usingNewMetadataOnly)
        } catch {
            opener.terminate()
            throw error
        }
        NSApp.terminate(nil)
    }

    nonisolated private static func expect(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Problem("GitHub answered with \(code). Try again later.") }
    }
    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Problem("The update could not be unpacked.") }
    }
    /// Downloads beside the app, so putting it in place is a rename and never half done.
    nonisolated private static func fetch(_ release: Release, for home: URL) async throws -> Ready {
        let files = FileManager.default
        let folder = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: home, create: true)
        do {
            let (zip, first) = try await URLSession.shared.download(from: release.zip)
            defer { try? files.removeItem(at: zip) }
            let (sum, second) = try await URLSession.shared.data(from: release.checksum)
            try expect(first)
            try expect(second)
            guard try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max < 100_000_000 else {
                throw Problem("The download is far too large to be alcove.")
            }
            guard matches(try Data(contentsOf: zip), String(decoding: sum, as: UTF8.self)) else {
                throw Problem("The download was damaged.")
            }
            try run("/usr/bin/ditto", ["-xk", zip.path, folder.path])
            let app = folder.appendingPathComponent("alcove.app")
            guard isVersion(release.version, app) else { throw Problem("The download is not alcove \(release.version).") }
            guard try isSameApp(app, as: home) else {
                throw Problem(
                    "Version \(release.version) is not signed with the same certificate as this copy. If you trust it, install it yourself.")
            }
            return Ready(version: release.version, app: app)
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }
    /// `sum` is a line from shasum: the digest, then the name of the file.
    nonisolated static func matches(_ data: Data, _ sum: String) -> Bool {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return sum.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() == digest } ?? false
    }
    /// An older release is signed just as well, so its number has to be right too.
    nonisolated static func isVersion(_ version: String, _ app: URL, id: String? = Bundle.main.bundleIdentifier) -> Bool {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return info?["CFBundleIdentifier"] as? String == id
            && info?["CFBundleShortVersionString"] as? String == version
    }
    /// Whether macOS will see the new copy as this app. Throws if the new copy is damaged.
    nonisolated static func isSameApp(_ new: URL, as old: URL) throws -> Bool {
        func code(_ url: URL) throws -> SecStaticCode {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
                throw Problem("The update is not signed.")
            }
            return code
        }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let fresh = try code(new)
        guard SecStaticCodeCheckValidity(fresh, flags, nil) == errSecSuccess else { throw Problem("The update is damaged.") }
        var identity: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(try code(old), [], &identity) == errSecSuccess, let identity else {
            return false
        }
        return SecStaticCodeCheckValidity(fresh, flags, identity) == errSecSuccess
    }
}
