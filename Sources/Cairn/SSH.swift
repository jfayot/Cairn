import Foundation
import Darwin

// The authority is also the persistent endpoint ID. No secrets or ssh command
// lines are stored in tabs, bookmarks or transfer history.
struct SSHAddress: Equatable, Sendable {
    let host: String
    let user: String?
    let port: Int?
    let path: String?

    var authority: String {
        let address = host.contains(":") ? "[\(host)]" : host
        return "sftp://" + (user.map { $0 + "@" } ?? "") + address + (port.map { ":\($0)" } ?? "")
    }

    var urlString: String {
        var parts = URLComponents()
        parts.path = path ?? ""
        return authority + parts.percentEncodedPath
    }

    init(_ input: String) throws {
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let invalid = Problem(tr("ssh.invalid"))
        guard let parts = URLComponents(string:value), ["sftp","ssh"].contains(parts.scheme?.lowercased() ?? ""),
              parts.password == nil, parts.query == nil, parts.fragment == nil,
              var host = parts.host, !host.isEmpty else { throw invalid }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.contains(":") {
            var ip = in6_addr()
            guard inet_pton(AF_INET6,host,&ip) == 1 else { throw invalid }
        } else if !Self.valid(host) { throw invalid }
        if let user = parts.user, !Self.valid(user) { throw invalid }
        if let port = parts.port, !(1...65535).contains(port) { throw invalid }
        let path = parts.path
        guard !path.contains("\0"), path.isEmpty || path.hasPrefix("/") else { throw invalid }
        self.host = host
        user = parts.user
        port = parts.port
        self.path = path.isEmpty ? nil : path
        // Reject malformed authorities that URLComponents silently normalizes
        // (including an empty port or a percent-encoded argument).
        guard let prefix = value.range(of:"://"),
              String(value[prefix.upperBound...].prefix(while:{ $0 != "/" })) == String(authority.dropFirst(7)) else { throw invalid }
    }

    private static func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && name.utf8.count <= 255 &&
        name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45,46,95].contains($0) }
    }

    // Only suggest concrete names. OpenSSH itself evaluates Include, Match,
    // agent identities, IdentityFile, ProxyJump and per-host defaults.
    static func aliases(_ config: String) -> [String] {
        var names = Set<String>()
        for line in config.split(whereSeparator:\.isNewline) {
            let words = line.prefix(while:{ $0 != "#" }).split { $0.isWhitespace || $0 == "=" }
            guard words.first?.lowercased() == "host" else { continue }
            for word in words.dropFirst() where valid(String(word)) { names.insert(String(word)) }
        }
        return names.sorted()
    }

    private var connectionArguments: [String] {
        var args = ["-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=12",
                    "-oServerAliveInterval=15","-oServerAliveCountMax=2","-oClearAllForwardings=yes",
                    "-oForwardAgent=no","-oForwardX11=no","-oPermitLocalCommand=no",
                    "-oControlMaster=no","-oControlPath=none","-oRemoteCommand=none"]
        if let port { args += ["-p",String(port)] }
        if let user { args += ["-l",user] }
        return args + ["--",host]
    }

    var arguments: [String] { ["-T","-s"] + connectionArguments + ["sftp"] }

    func terminalArguments(in directory: String) throws -> [String] {
        guard directory.hasPrefix("/"), !directory.contains("\0") else { throw Problem(tr("ssh.folder")) }
        // ssh runs the command via the account's login shell. Quote the
        // entire absolute path as a single POSIX word, including newlines.
        let path = "'" + directory.replacingOccurrences(of:"'",with:"'\"'\"'") + "'"
        let command = "cd " + path + " && exec \"$SHELL\" -i"
        return ["-tt","-oEscapeChar=none"] + connectionArguments + [command]
    }
}

extension Place {
    var isSSH: Bool { remote?.hasPrefix("sftp://") == true }
    var serverName: String {
        guard let remote else { return "Macintosh HD" }
        return isSSH ? String(remote.dropFirst(7)) : remote
    }
}

// One SSH child transports one ordered SFTP stream. Only the owning worker
// touches the pipes. Polling bounds a stalled peer and observes cancellation.
final class SSHTransport {
    private let child = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let log: FileHandle
    private let control: TransferControl?
    private let interrupt: () throws -> Void
    private var interrupted = false
    var live: Bool { !interrupted && child.isRunning }

    init(executable: String, arguments: [String], control: TransferControl? = nil, interrupt: @escaping () throws -> Void) throws {
        self.control = control
        self.interrupt = interrupt
        let url = fm.temporaryDirectory.appendingPathComponent("cairn-ssh-" + UUID().uuidString)
        let fd = open(url.path,O_CREAT | O_EXCL | O_RDWR,0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        log = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        unlink(url.path)
        child.executableURL = URL(fileURLWithPath:executable)
        child.arguments = arguments
        child.standardInput = input
        child.standardOutput = output
        child.standardError = log
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS_REQUIRE"] = "never"
        child.environment = env
        try interrupt()
        try child.run()
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer,F_SETNOSIGPIPE,1) != -1,
              fcntl(writer,F_SETFL,O_NONBLOCK) != -1 else {
            child.terminate()
            throw POSIXError(.EIO)
        }
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if child.isRunning { child.terminate() }
    }

    private func failure() -> Problem {
        var bytes = [UInt8](repeating:0,count:2048)
        let count = pread(log.fileDescriptor,&bytes,bytes.count,0)
        let message = String(decoding:bytes.prefix(max(0,count)),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        return Problem(message.isEmpty ? tr("ssh.closed") : message)
    }

    private func wait(_ fd: Int32, _ events: Int16, until deadline: TimeInterval) throws {
        // An interrupted packet cannot safely be followed by CLOSE or
        // REMOVE. Avoid paying a second timeout on a broken connection.
        guard !interrupted else { throw failure() }
        var p = pollfd(fd:fd,events:events,revents:0)
        while true {
            try interrupt()
            if ProcessInfo.processInfo.systemUptime > deadline {
                interrupted = true
                throw Problem(tr("ssh.timeout"))
            }
            let n = Darwin.poll(&p,1,100)
            if n > 0 {
                guard p.revents & events != 0 else { throw failure() }
                return
            }
            // Let an immediately responsive peer drain pending replies and
            // remove the stage. A stalled peer must not hold up the queue.
            if n == 0 && control?.isCancelled == true {
                interrupted = true
                throw CancellationError()
            }
            if n < 0 && errno != EINTR { throw failure() }
        }
    }

    func send(_ bytes: Data) throws {
        let fd = input.fileHandleForWriting.fileDescriptor
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        try bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                try wait(fd,Int16(POLLOUT),until:deadline)
                let n = Darwin.write(fd,buffer.baseAddress!.advanced(by:offset),buffer.count - offset)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw failure() }
                offset += n
            }
        }
    }

    func read(_ size: Int) throws -> Data {
        guard size > 0 && size <= 4_194_304 else { throw SFTPError.malformed }
        let fd = output.fileHandleForReading.fileDescriptor
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        var bytes = Data(count:size)
        try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            var offset = 0
            while offset < size {
                try wait(fd,Int16(POLLIN),until:deadline)
                let n = Darwin.read(fd,buffer.baseAddress!.advanced(by:offset),size - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw failure() }
                offset += n
            }
        }
        return bytes
    }
}

// Serialize requests per browsing endpoint, never across hosts. A transfer has
// a separate process, so a held transfer cannot block tabs or the sidebar.
final class SSHConnections: @unchecked Sendable {
    static let shared = SSHConnections()
    private final class Slot {
        let lock = NSLock()
        var session: SFTPClient?
        let state = NSLock()
        private var stopped = false
        func close() { state.withLock { stopped = true } }
        func check() throws {
            try Task.checkCancellation()
            if state.withLock({ stopped }) { throw CancellationError() }
        }
    }
    private let lock = NSLock()
    private var slots = [String:Slot]()

    func disconnect(_ remote: String) {
        lock.withLock { slots.removeValue(forKey:remote) }?.close()
    }

    func closeAll() {
        let old = lock.withLock { let old = slots; slots.removeAll(); return old }
        for slot in old.values { slot.close() }
    }

    func use<T>(_ remote: String, readOnly: Bool = true, _ body: (SFTPClient) throws -> T) throws -> T {
        let slot = lock.withLock {
            if let slot = slots[remote] { return slot }
            let slot = Slot()
            slots[remote] = slot
            return slot
        }
        while !slot.lock.try() {
            try slot.check()
            Thread.sleep(forTimeInterval:0.02)
        }
        defer { slot.lock.unlock() }
        try slot.check()
        let cached = slot.session?.live == true
        func execute() throws -> T {
            if let session = slot.session, session.live { return try body(session) }
            let session = try SFTPClient(remote) { [weak slot] in
                guard let slot else { throw CancellationError() }
                try slot.check()
            }
            slot.session = session
            return try body(session)
        }
        do { return try execute() }
        catch {
            // Discard the stream after an incomplete request. Only retry a
            // stale read, never a write whose result may have been lost.
            slot.session = nil
            guard cached, readOnly, !(error is SFTPError), !(error is CancellationError) else { throw error }
            try slot.check()
            do { return try execute() }
            catch { slot.session = nil; throw error }
        }
    }

    func resolve(_ address: SSHAddress) throws -> Place {
        try use(address.authority) { session in
            let path = try session.realPath(address.path ?? ".")
            let place = Place(path,on:address.authority)
            guard try session.stat(path)?.directory == true else { throw Problem(tr("ssh.folder")) }
            try session.checkFolder(path)
            return place
        }
    }
}
