import Darwin
import Foundation
import Security

// Each ssh child has its own single-use listener. The environment identifies
// the socket and the expected prompt, never a secret or a bearer token.
final class SSHAskPass: @unchecked Sendable {
    private static let socketKey = "CAIRN_ASKPASS_SOCKET"
    private static let promptKey = "CAIRN_ASKPASS_PROMPT"
    private let path: String
    private let helper: URL
    private let expectedHash: Data
    private let prompt: String
    private let listener: DispatchSourceRead
    private let lock = NSLock()
    private var password: SSHPassword?
    private var sent = false
    var delivered: Bool { lock.withLock { sent } }

    static func prepare(_ address: SSHAddress, password: SSHPassword?, helper: URL? = Bundle.main.executableURL) throws -> SSHAskPass? {
        guard address.authentication == .password else { return nil }
        guard let password else { throw Problem(tr("ssh.reconnect",["name":address.account])) }
        guard let helper, let user = address.user else {
            print("[askpass] missing argument: helper=\(helper != nil) user=\(address.user != nil)")
            throw Problem(tr("ssh.handoff"))
        }
        return try SSHAskPass(helper:helper,prompt:"\(user)@\(address.host)'s password: ",password:password)
    }

    static func environment(_ channel: SSHAskPass?) -> [String:String] {
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS_REQUIRE"] = channel == nil ? "never" : "force"
        env["SSH_ASKPASS"] = channel?.helper.path
        env["SSH_ASKPASS_PROMPT"] = nil
        env[socketKey] = channel?.path
        env[promptKey] = channel?.prompt
        return env
    }

    private static func socketAddress(_ path: String, _ operation: (UnsafePointer<sockaddr>,socklen_t) -> Int32) -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard !path.isEmpty, path.utf8.count < MemoryLayout.size(ofValue:address.sun_path) else { return false }
        withUnsafeMutableBytes(of:&address.sun_path) { $0.copyBytes(from:path.utf8) }
        return withUnsafePointer(to:&address) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) { operation($0,socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
    }

    private init(helper: URL, prompt: String, password: SSHPassword) throws {
        // Pin the running application's code identity before launching ssh.
        // Integration tests run from an xctest bundle with a separate helper.
        var code: SecStaticCode?
        let isSelf = helper == Bundle.main.executableURL
        print("[askpass] helper=\(helper.lastPathComponent) self=\(isSelf)")
        if isSelf {
            var current: SecCode?
            let own = SecCodeCopySelf([],&current)
            print("[askpass] SecCodeCopySelf status=\(own) present=\(current != nil)")
            guard own == errSecSuccess, let current else { throw Problem(tr("ssh.handoff")) }
            let status = SecCodeCopyStaticCode(current,[],&code)
            print("[askpass] SecCodeCopyStaticCode status=\(status) present=\(code != nil)")
            guard status == errSecSuccess else { throw Problem(tr("ssh.handoff")) }
        } else {
            let status = SecStaticCodeCreateWithPath(helper as CFURL,[],&code)
            print("[askpass] SecStaticCodeCreateWithPath status=\(status) present=\(code != nil)")
            guard status == errSecSuccess else { throw Problem(tr("ssh.handoff")) }
        }
        guard let code, let hash = Self.identity(code) else { throw Problem(tr("ssh.handoff")) }
        expectedHash = hash
        self.helper = helper
        self.prompt = prompt
        self.password = password
        let directory = "/tmp/cairn-askpass-" + UUID().uuidString
        let path = directory + "/login"
        self.path = path
        guard mkdir(directory,0o700) == 0 else {
            let failure = errno
            print("[askpass] mkdir errno=\(failure)")
            throw Problem(tr("ssh.handoff"))
        }
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        func check(_ ok: Bool, _ operation: String) -> Bool {
            let failure = errno
            if !ok { print("[askpass] \(operation) errno=\(failure)") }
            return ok
        }
        guard check(fd >= 0,"socket"), check(fcntl(fd,F_SETFD,FD_CLOEXEC) == 0,"F_SETFD"),
              check(fcntl(fd,F_SETFL,O_NONBLOCK) == 0,"F_SETFL"),
              check(Self.socketAddress(path,{ bind(fd,$0,$1) }),"bind"), check(listen(fd,1) == 0,"listen") else {
            if fd >= 0 { close(fd) }
            unlink(path)
            rmdir(directory)
            throw Problem(tr("ssh.handoff"))
        }
        print("[askpass] listener ready")
        listener = DispatchSource.makeReadSource(fileDescriptor:fd,queue:.global(qos:.userInitiated))
        listener.setCancelHandler {
            close(fd)
            unlink(path)
            rmdir(directory)
        }
    }

    // Install the handler only after Process or SwiftTerm has returned the
    // actual child PID. A fast helper can already be waiting in the backlog.
    func start(sshPID: pid_t) {
        listener.setEventHandler { [weak self] in self?.acceptHelper(sshPID) }
        listener.activate()
        if sshPID <= 0 { cancel(); return }
        DispatchQueue.global().asyncAfter(deadline:.now()+30) { [weak self] in self?.cancel() }
    }

    func cancel() {
        lock.withLock { password = nil }
        listener.cancel()
        listener.activate() // Also release an inactive source if launch failed.
    }

    deinit { cancel() }

    private func acceptHelper(_ sshPID: pid_t) {
        let peer = accept(Int32(listener.handle),nil,nil)
        guard peer >= 0 else { return }
        defer { close(peer) }
        guard sshPID > 0, trusted(peer,sshPID:sshPID), fcntl(peer,F_SETNOSIGPIPE,1) == 0 else { return }
        lock.withLock {
            guard let password else { return }
            self.password = nil
            sent = password.bytes.withUnsafeBytes {
                Darwin.send(peer,$0.baseAddress,$0.count,MSG_DONTWAIT) == $0.count
            }
        }
        listener.cancel()
    }

    // Use kernel-supplied identity. Even another copy of Cairn running as
    // this user must be a direct child of the ssh process we just launched.
    private func trusted(_ peer: Int32, sshPID: pid_t) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout.size(ofValue:pid))
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue:info))
        guard getpeereid(peer,&uid,&gid) == 0, uid == geteuid(),
              getsockopt(peer,SOL_LOCAL,LOCAL_PEERPID,&pid,&length) == 0, pid > 0,
              proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,size) == size,
              info.pbi_ppid == UInt32(sshPID) else { return false }
        var token = audit_token_t()
        length = socklen_t(MemoryLayout.size(ofValue:token))
        guard getsockopt(peer,SOL_LOCAL,LOCAL_PEERTOKEN,&token,&length) == 0 else { return false }
        let attributes = [kSecGuestAttributeAudit:Data(bytes:&token,count:Int(length))]
        var guest: SecCode?, actual: SecStaticCode?
        guard SecCodeCopyGuestWithAttributes(nil,attributes as CFDictionary,[],&guest) == errSecSuccess, let guest,
              SecCodeCheckValidity(guest,[],nil) == errSecSuccess,
              SecCodeCopyStaticCode(guest,[],&actual) == errSecSuccess, let actual else { return false }
        return Self.identity(actual) == expectedHash
    }

    private static func identity(_ code: SecStaticCode) -> Data? {
        var info: CFDictionary?
        let status = SecCodeCopySigningInformation(code,[],&info)
        let fields = info as? [CFString:Any]
        let hash = fields?[kSecCodeInfoUnique] as? Data
        print("[askpass] SecCodeCopySigningInformation status=\(status) fields=\(fields != nil) kSecCodeInfoUnique=\(hash != nil)")
        return status == errSecSuccess ? hash : nil
    }

    // Called before SwiftUI initializes. No Keychain lookup, app preferences
    // or interactive fallback is permitted in the helper.
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env[socketKey] else { return }
        guard CommandLine.arguments.count == 2, env["SSH_ASKPASS_PROMPT"] == nil,
              CommandLine.arguments[1] == env[promptKey] else { exit(1) }
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        var timeout = timeval(tv_sec:5,tv_usec:0)
        guard fd >= 0, setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size)) == 0,
              socketAddress(path,{ Darwin.connect(fd,$0,$1) }) else { exit(1) }
        var bytes = [UInt8](repeating:0,count:1024)
        let count = recv(fd,&bytes,bytes.count,MSG_WAITALL)
        guard (1...1023).contains(count), Darwin.write(STDOUT_FILENO,bytes,count) == count else { exit(1) }
        exit(0)
    }
}
