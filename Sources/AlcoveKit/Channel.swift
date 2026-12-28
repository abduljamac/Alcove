import Darwin
import Foundation

// One framed call per connection. No TCP port, polling or shared data files.
public struct LocalChannel: Sendable {
    public static let shared = LocalChannel()
    /// Seconds a reply may wait for the user. Many MCP clients give up at 60.
    public static let patience = 25
    private let folder: String
    init(testID: UUID? = nil) {
        folder = "/tmp/alcove-\(getuid())" + (testID.map { "-" + $0.uuidString } ?? "")
    }
    private var path: String { folder + "/agent.sock" }
    private func withAddress(_ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var addr = sockaddr_un()
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(size)
        _ = withUnsafeMutableBytes(of: &addr.sun_path) { Data(path.utf8).copyBytes(to: $0) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { action($0, size) }
        }
        if rc != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private func verifyFolder() throws {
        var record = stat()
        guard lstat(folder, &record) == 0, record.st_uid == getuid(),
            record.st_mode & S_IFMT == S_IFDIR, record.st_mode & 0o077 == 0
        else {
            throw Problem("Alcove is not running. Ask the user to open it.")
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
    func write(_ data: Data, to fd: Int32) throws {
        var length = UInt32(data.count).bigEndian
        let header = Data(bytes: &length, count: 4)
        for part in [header, data] {
            try part.withUnsafeBytes { buf in
                var i = 0
                while i < buf.count {
                    let n = Darwin.write(fd, buf.baseAddress!.advanced(by: i), buf.count - i)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Problem("Connection lost while writing.") }
                    i += n
                }
            }
        }
    }
    func read(_ fd: Int32, limit: Int) throws -> Data {
        func receive(_ length: Int) throws -> Data {
            var data = Data(count: length)
            try data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                var i = 0
                while i < length {
                    let n = Darwin.read(fd, p.baseAddress!.advanced(by: i), length - i)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Problem("Connection ended. Check Space status before retrying.") }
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
        do { try withAddress { connect(fd, $0, $1) } } catch {
            throw Problem("Alcove is not running. Ask the user to open it.")
        }
        // Replies can wait for the user. Allow for that, plus the work that follows a decision.
        try prepare(fd, wait: Self.patience + 20)
        try write(JSONEncoder().encode(request), to: fd)
        return try JSONDecoder().decode(Reply.self, from: read(fd, limit: 12_000_000))
    }
    public func listen(handler: @escaping (Request, @escaping (Reply) -> Void) -> Void) throws
        -> DispatchSourceRead
    {
        if mkdir(folder, 0o700) != 0 && errno != EEXIST { throw Problem("Cannot create socket directory.") }
        try verifyFolder()
        let lock = open(folder + "/lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw Problem("Another Alcove instance is already listening.")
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
                    let request = try JSONDecoder().decode(Request.self, from: read(peer, limit: 65536))
                    try request.validate()
                    DispatchQueue.main.async {
                        handler(request) { response in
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
