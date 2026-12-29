import Foundation
import Darwin

// The authority is also the persistent endpoint ID. No secrets or ssh command
// lines are stored in tabs, bookmarks or transfer history.
struct SSHAddress: Equatable, Sendable {
    enum Authentication: Sendable { case key, password }
    // Keep direct destinations separate from SSH config aliases, including
    // after restoring a tab, favorite or interrupted transfer.
    static let directPrefix = "sftp+password://"
    let authentication: Authentication
    let host: String
    let user: String?
    let port: Int?
    let path: String?

    var account: String {
        let address = host.contains(":") ? "[\(host)]" : host
        return (user.map { $0 + "@" } ?? "") + address + (port.map { ":\($0)" } ?? "")
    }

    var authority: String {
        (authentication == .password ? Self.directPrefix : "sftp://") + account
    }

    var urlString: String {
        var parts = URLComponents()
        parts.path = path ?? ""
        return authority + parts.percentEncodedPath
    }

    init(_ input: String, authentication: Authentication = .key) throws {
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let invalid = Problem(tr("ssh.invalid"))
        let direct = value.hasPrefix(Self.directPrefix) || authentication == .password
        guard let parts = URLComponents(string:value),
              value.hasPrefix(Self.directPrefix) || ["sftp","ssh"].contains(parts.scheme?.lowercased() ?? ""),
              parts.password == nil, parts.query == nil, parts.fragment == nil,
              var host = parts.host, !host.isEmpty else { throw invalid }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let literal = host.contains(":") ? "[\(host)]" : host
        if let user = parts.user, !Self.valid(user) { throw invalid }
        if let port = parts.port, !(1...65535).contains(port) { throw invalid }
        let path = parts.path
        guard !path.contains("\0"), path.isEmpty || path.hasPrefix("/") else { throw invalid }
        // Reject malformed authorities that URLComponents silently normalizes
        // (including an empty port or a percent-encoded argument).
        let original = (parts.user.map { $0 + "@" } ?? "") + literal + (parts.port.map { ":\($0)" } ?? "")
        guard let prefix = value.range(of:"://"),
              String(value[prefix.upperBound...].prefix(while:{ $0 != "/" })) == original else { throw invalid }
        if host.contains(":") {
            var ip = in6_addr()
            guard inet_pton(AF_INET6,host,&ip) == 1 else { throw invalid }
            if direct {
                var name = [CChar](repeating:0,count:Int(INET6_ADDRSTRLEN))
                guard inet_ntop(AF_INET6,&ip,&name,socklen_t(name.count)) != nil else { throw invalid }
                host = String(cString:name)
            }
        } else if !Self.valid(host) { throw invalid }
        if direct && parts.user == nil { throw Problem(tr("ssh.userRequired")) }
        self.authentication = direct ? .password : .key
        self.host = direct ? host.lowercased() : host
        user = parts.user
        port = direct ? (parts.port ?? 22) : parts.port
        self.path = path.isEmpty ? nil : path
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
        var args = authentication == .key ? ["-oBatchMode=yes"] :
            ["-F","none","-oBatchMode=no","-oPreferredAuthentications=password",
             "-oPasswordAuthentication=yes","-oNumberOfPasswordPrompts=1",
             "-oPubkeyAuthentication=no","-oKbdInteractiveAuthentication=no","-oUpdateHostKeys=no"]
        args += ["-oStrictHostKeyChecking=yes","-oConnectTimeout=12",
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
    var isSSH: Bool { remote?.hasPrefix("sftp://") == true || remote?.hasPrefix(SSHAddress.directPrefix) == true }
    var serverName: String {
        guard let remote else { return "Macintosh HD" }
        if remote.hasPrefix(SSHAddress.directPrefix) {
            return String(remote.dropFirst(SSHAddress.directPrefix.count)) + " · " + tr("ssh.password")
        }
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
    private let askpass: SSHAskPass?
    private let control: TransferControl?
    private let interrupt: () throws -> Void
    private var interrupted = false
    var live: Bool { !interrupted && child.isRunning }

    init(executable: String, arguments: [String], control: TransferControl? = nil,
         askpass: SSHAskPass? = nil, interrupt: @escaping () throws -> Void) throws {
        self.control = control
        self.askpass = askpass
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
        child.environment = SSHAskPass.environment(askpass)
        try interrupt()
        try child.run()
        askpass?.start(sshPID:child.processIdentifier)
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer,F_SETNOSIGPIPE,1) != -1,
              fcntl(writer,F_SETFL,O_NONBLOCK) != -1 else {
            child.terminate()
            throw POSIXError(.EIO)
        }
    }

    deinit {
        askpass?.cancel()
        try? input.fileHandleForWriting.close()
        if child.isRunning { child.terminate() }
    }

    func checkLogin() throws {
        // A server accepting "none" has not checked the supplied password.
        if let askpass, !askpass.delivered { throw Problem(tr("ssh.passwordUnsupported")) }
    }

    private func failure() -> Problem {
        var bytes = [UInt8](repeating:0,count:2048)
        let count = pread(log.fileDescriptor,&bytes,bytes.count,0)
        let message = String(decoding:bytes.prefix(max(0,count)),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        if let askpass {
            if message.contains("Host key verification failed") || message.contains("HOST IDENTIFICATION HAS CHANGED") {
                return Problem(tr("ssh.hostKey"))
            }
            if message.contains("Permission denied") {
                if askpass.delivered { return Problem(tr("ssh.passwordDenied")) }
                return Problem(message.contains("password") ? tr("ssh.handoff") : tr("ssh.passwordUnsupported"))
            }
            return Problem(tr("ssh.directClosed"))
        }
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
    fileprivate final class Slot {
        let password: SSHPassword?
        init(password: SSHPassword? = nil) { self.password = password }
        let lock = NSLock()
        var session: SFTPClient?
        let state = NSLock()
        private var stopped = false
        func close() { state.withLock { stopped = true } }
        func check() throws {
            try Task.checkCancellation()
            if state.withLock({ stopped }) { throw CancellationError() }
        }
        func open(_ remote: String) throws -> SFTPClient {
            try SFTPClient(remote,password:password) { [weak self] in
                guard let self else { throw CancellationError() }
                try self.check()
            }
        }
    }
    private let lock = NSLock()
    private var slots = [String:Slot]()

    func password(for remote: String) -> SSHPassword? {
        lock.withLock { slots[remote]?.password }
    }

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
        var reused = false
        func execute() throws -> T {
            if let session = slot.session, session.live {
                reused = true
                return try body(session)
            }
            let session = try slot.open(remote)
            slot.session = session
            return try body(session)
        }
        do { return try execute() }
        catch {
            // Discard the stream after an incomplete request. Only retry a
            // stale read, never a write whose result may have been lost.
            slot.session = nil
            guard reused, readOnly, !(error is SFTPError), !(error is CancellationError) else { throw error }
            try slot.check()
            do { return try execute() }
            catch { slot.session = nil; throw error }
        }
    }

    func resolve(_ address: SSHAddress) throws -> Place {
        try use(address.authority) { try Self.folder(address,session:$0) }
    }

    private static func folder(_ address: SSHAddress, session: SFTPClient) throws -> Place {
        let path = try session.realPath(address.path ?? ".")
        let place = Place(path,on:address.authority)
        guard try session.stat(path)?.directory == true else { throw Problem(tr("ssh.folder")) }
        try session.checkFolder(path)
        return place
    }

    // Validate on a fresh stream even if this account is already open. Only
    // Connect publishes that stream, after the caller has checked cancellation.
    struct LoginResult: @unchecked Sendable {
        let place: Place
        let warning: String?
        fileprivate let slot: Slot?
    }

    static func authenticate(_ address: SSHAddress, login: SSHLogin, test: Bool,
                             store: any SSHCredentialStore = SSHKeychain(),
                             open: ((String,SSHPassword) throws -> SFTPClient)? = nil) throws -> LoginResult {
        guard address.authentication == .password else { throw Problem(tr("ssh.invalid")) }
        try Task.checkCancellation()
        let password: SSHPassword
        switch login {
        case .entered(let value,_): password = value
        case .saved: password = try store.read(address.account)
        }
        try Task.checkCancellation()
        let slot = Slot(password:password)
        let session = try open?(address.authority,password) ?? slot.open(address.authority)
        let place = try folder(address,session:session)
        try Task.checkCancellation()
        if test { return LoginResult(place:place,warning:nil,slot:nil) }
        slot.session = session
        var warning: String?
        if case .entered(_,true) = login {
            do { try store.save(password,for:address.account) }
            catch { warning = error.localizedDescription }
        }
        return LoginResult(place:place,warning:warning,slot:slot)
    }

    func install(_ login: LoginResult) {
        guard let slot = login.slot, let remote = login.place.remote else { return }
        // An older stream already executing a write may finish on its own.
        lock.withLock { slots[remote] = slot }
    }
}
