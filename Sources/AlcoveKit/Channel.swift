import Darwin
import Foundation

/// Nothing is listening. The only failure that opening alcove can fix.
public struct NotRunning: Error, CustomStringConvertible {
    public let description = "alcove is not running. Call start to open it, or ask the user to."
}

// One framed call per connection. No TCP port, polling or shared data files.
public struct LocalChannel: Sendable {
    public static let shared = LocalChannel()
    /// Seconds a reply may wait for the user. Many MCP clients give up at 60.
    public static let patience = 25
    private let folder: String
    init(testID: UUID? = nil) {
        if let testID {
            folder = "/tmp/alcove-\(getuid())-" + testID.uuidString
            return
        }
        // Not /tmp, where another user of this Mac could take the name first and keep alcove from starting.
        // From the account itself, because a program can change HOME.
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        folder = home + "/Library/Application Support/alcove"
    }
    private var path: String { folder + "/agent.sock" }
    private func withAddress(_ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var addr = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            throw Problem("The path of your home folder is too long for alcove.")
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(size)
        _ = withUnsafeMutableBytes(of: &addr.sun_path) { Data(path.utf8).copyBytes(to: $0) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { action($0, size) }
        }
        if rc != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    /// Each cause needs a different fix, so never report one as another.
    static func unreachable(_ code: Int32) -> Error {
        switch code {
        case ENOENT, ECONNREFUSED: return NotRunning()
        case EPERM, EACCES:
            return Problem(
                "This program is not allowed to reach alcove, usually because it runs in a sandbox. Opening alcove will not help. Use alcove's MCP tools instead of the command line."
            )
        default: return Problem("Could not reach alcove: \(String(cString: strerror(code))).")
        }
    }
    private func verifyFolder() throws {
        var record = stat()
        guard lstat(folder, &record) == 0 else { throw Self.unreachable(errno) }
        guard record.st_uid == getuid(), record.st_mode & S_IFMT == S_IFDIR, record.st_mode & 0o077 == 0 else {
            throw Problem(
                "\(folder) is not private to this user, so alcove will not use it. Quit alcove, delete that folder and open alcove again."
            )
        }
    }
    private func prepare(_ fd: Int32, wait: Int = 10) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        var flag: Int32 = 1
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { throw Problem("Different local user.") }
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag)))
        var timeout = timeval(tv_sec: wait, tv_usec: 0)
        for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, opt, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
    }
    /// `within` covers the whole message, as it does for read.
    func write(_ data: Data, to fd: Int32, within: TimeInterval = 30) throws {
        let end = DispatchTime.now() + within
        var length = UInt32(data.count).bigEndian
        let header = Data(bytes: &length, count: 4)
        for part in [header, data] {
            try part.withUnsafeBytes { buf in
                var i = 0
                while i < buf.count {
                    let n = Darwin.write(fd, buf.baseAddress!.advanced(by: i), buf.count - i)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0, DispatchTime.now() < end else { throw Problem("Connection lost while writing.") }
                    i += n
                }
            }
        }
    }
    /// `within` covers the whole message. Otherwise a sender of one byte at a time could hold on for days.
    func read(_ fd: Int32, limit: Int, within: TimeInterval) throws -> Data {
        let end = DispatchTime.now() + within
        func receive(_ length: Int) throws -> Data {
            var data = Data(count: length)
            try data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                var i = 0
                while i < length {
                    let n = Darwin.read(fd, p.baseAddress!.advanced(by: i), length - i)
                    if n < 0 && errno == EINTR { continue }
                    if n < 0 && errno == EAGAIN {
                        throw Problem("alcove did not answer in time. Call status before you try again.")
                    }
                    guard n > 0 else { throw Problem("Connection ended. Call status before you try again.") }
                    guard DispatchTime.now() < end else { throw Problem("The message took too long.") }
                    i += n
                }
            }
            return data
        }
        let count = try receive(4).reduce(0) { ($0 << 8) | Int($1) }
        guard count > 0 && count <= limit else { throw Problem("Invalid message length.") }
        return try receive(count)
    }
    public func call(_ request: Request) throws -> Reply {
        try verifyFolder()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Problem("Failed to create local socket.") }
        defer { close(fd) }
        do { try withAddress { connect(fd, $0, $1) } } catch let error as POSIXError {
            throw Self.unreachable(error.code.rawValue)
        }
        // Replies can wait for the user. Allow for that, plus the work that follows a decision.
        let wait = Self.patience + 20
        try prepare(fd, wait: wait)
        try write(JSONEncoder().encode(request), to: fd)
        return try JSONDecoder().decode(Reply.self, from: read(fd, limit: 12_000_000, within: Double(wait)))
    }
    /// Opens alcove if an agent wants a window and nothing is listening. A request that was
    /// delivered is never sent again.
    public func call(_ request: Request, opening: () -> Bool, patience: TimeInterval = 10) throws -> Reply {
        do { return try call(request) } catch let issue as NotRunning {
            guard request.command == "start", opening() else { throw issue }
        }
        let limit = Date() + patience
        while Date() < limit {
            usleep(100_000)
            do { return try call(request) } catch is NotRunning { continue }
        }
        throw Problem("alcove was opened but is not answering. Ask the user to check it.")
    }
    public func listen(handler: @escaping (Request, @escaping (Reply) -> Void) -> Void) throws
        -> DispatchSourceRead
    {
        if mkdir(folder, 0o700) != 0 && errno != EEXIST { throw Problem("Cannot create socket directory.") }
        try verifyFolder()
        let lock = open(folder + "/lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw Problem("Another alcove instance is already listening.")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        unlink(path)
        do {
            try withAddress { bind(fd, $0, $1) }
            guard Darwin.listen(fd, 16) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                throw Problem("Could not start local listener.")
            }
        } catch {
            close(fd)
            close(lock)
            throw error
        }
        let queue = DispatchQueue(label: "local.alcove.listen")
        // A waiting reply holds a slot but no thread.
        let slots = DispatchSemaphore(value: 48)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler {
            close(fd)
            unlink(path)
            close(lock)
        }
        source.setEventHandler {
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard slots.wait(timeout: .now()) == .success else {
                close(peer)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    _ = fcntl(peer, F_SETFL, 0)
                    try prepare(peer)
                    let raw = try JSONDecoder().decode(Request.self, from: read(peer, limit: 65536, within: 10))
                    // Made again rather than trusted, because any program can write to the socket.
                    var request = try Request(raw.client, raw.command, raw.arguments, label: raw.label)
                    var length = socklen_t(MemoryLayout<pid_t>.size)
                    getsockopt(peer, SOL_LOCAL, LOCAL_PEERPID, &request.pid, &length)
                    let received = request
                    DispatchQueue.main.async {
                        handler(received) { response in
                            DispatchQueue.global(qos: .userInitiated).async {
                                defer {
                                    close(peer)
                                    slots.signal()
                                }
                                try? write(JSONEncoder().encode(response), to: peer)
                            }
                        }
                    }
                } catch {
                    close(peer)
                    slots.signal()
                }
            }
        }
        source.resume()
        return source
    }
}
